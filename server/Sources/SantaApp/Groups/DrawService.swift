//
//  DrawService.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import DrawEngine
import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// Exclusions, the draw, its reset, and assignments (spec §5.3, §6.1–6.3, §6.5, §6.7).
/// The matching itself is `DrawEngine`'s.
struct DrawService: Sendable {
    let postgres: PostgresClient
    let groupService: GroupService
    let groups: GroupStore
    let memberships: MembershipStore
    let draws: DrawStore
    let wishlists: WishlistStore
    let requests: JoinRequestStore
    let notifications: any NotificationEventQueue
    let maxMembers: Int
    let maxExclusions: Int
    let timeSource: any TimeSource
    let logger: Logger

    // MARK: Exclusions

    /// `GET /groups/{id}/exclusions` (organizer): the pairs, and whether the group can be drawn.
    func exclusions(_ groupID: UUID, for userID: UUID) async throws -> Components.Schemas.ExclusionsResponse {
        _ = try await groupService.organizer(of: groupID, userID: userID)
        let members = try await memberships.memberIDs(groupID: groupID, on: postgres)
        return Self.response(members: members, exclusions: try await draws.exclusions(groupID: groupID, on: postgres))
    }

    /// `PUT /groups/{id}/exclusions` (organizer, open groups): replaces every pair. Repeated and
    /// reversed pairs mean the same pair. Saved even when it makes the draw impossible: the
    /// draw check in the response says why (spec §6.7).
    ///
    /// - Throws: `APIError(.validationFailed)` for someone excluded from themselves, someone who
    ///   isn't a member, or more than `maxExclusions` pairs; `.groupNotOpen` after the draw.
    func replaceExclusions(
        _ groupID: UUID,
        with list: Components.Schemas.ExclusionList,
        by userID: UUID
    ) async throws -> Components.Schemas.ExclusionsResponse {
        let (members, pairs) = try await postgres.withTransaction(logger: logger) { connection in
            let group = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            let members = try await memberships.memberIDs(groupID: groupID, on: connection)
            let pairs = try Self.pairs(list, members: Set(members), maximum: maxExclusions)
            guard group.state == .open else { throw APIError(.groupNotOpen) }
            try await draws.replaceExclusions(groupID: groupID, with: pairs, on: connection)
            return (members, pairs)
        }
        logger.info(LogMessage.exclusionsReplaced, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.count: "\(pairs.count)",
        ])
        return Self.response(members: members, exclusions: Array(pairs))
    }

    /// The pairs in `list`, merged and checked against the members.
    ///
    /// - Throws: `APIError(.validationFailed)` naming each bad pair by its position.
    static func pairs(
        _ list: Components.Schemas.ExclusionList,
        members: Set<UUID>,
        maximum: Int
    ) throws(APIError) -> Set<StoredExclusion> {
        var errors = FieldErrors()
        var pairs = Set<StoredExclusion>()
        for (index, exclusion) in list.exclusions.enumerated() {
            let field = DrawField.exclusion(index)
            guard let first = UUID(wire: exclusion.userA), let second = UUID(wire: exclusion.userB),
                  members.contains(first), members.contains(second)
            else {
                errors.add(field, FieldErrorMessage.exclusionNotMembers)
                continue
            }
            guard let pair = StoredExclusion(first, second) else {
                errors.add(field, FieldErrorMessage.exclusionSelf)
                continue
            }
            pairs.insert(pair)
        }
        if pairs.count > maximum { errors.add(DrawField.exclusions, FieldErrorMessage.tooManyExclusions(maximum)) }
        try errors.check()
        return pairs
    }

    // MARK: Draw

    /// `POST /groups/{id}/draw` (organizer, open groups): draws everyone at once, in one
    /// transaction with the group locked, so two draws can't both happen (spec §6.3).
    ///
    /// - Throws: `APIError(.groupNotOpen)` if it's already drawn, `.drawInfeasible` with the
    ///   problems when no valid draw exists.
    func draw(_ groupID: UUID, by userID: UUID) async throws -> Components.Schemas.Group {
        let now = timeSource.now
        let count = try await postgres.withTransaction(logger: logger) { connection in
            let group = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            guard group.state == .open else { throw APIError(.groupNotOpen) }
            let graph = try await graph(groupID, on: connection)
            let assignments: Assignments<UUID>
            do throws(DrawFailure<UUID>) {
                assignments = try DrawEngine.draw(graph)
            } catch {
                switch error {
                case .infeasible(let problems):
                    throw APIError(.drawInfeasible, drawProblems: problems.map(Self.problem))
                }
            }
            try await draws.insertAssignments(groupID: groupID, giftees: assignments.gifteeBySanta, at: now, on: connection)
            try await groups.markDrawn(id: groupID, at: now, on: connection)
            return assignments.count
        }
        // Who gives to whom is never logged.
        logger.info(LogMessage.groupDrawn, metadata: [LogKey.groupID: .string(groupID.wire), LogKey.count: "\(count)"])
        await notifications.enqueue(.drawCompleted(groupID: groupID), at: nil)
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
    }

    /// `DELETE /groups/{id}/draw` (organizer, drawn groups): deletes the assignments, opens the
    /// group again, and turns pending join requests into members (spec §6.5).
    ///
    /// - Throws: `APIError(.groupNotDrawn)` for an open group.
    func reset(_ groupID: UUID, by userID: UUID) async throws -> Components.Schemas.Group {
        let converted = try await postgres.withTransaction(logger: logger) { connection in
            let group = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            guard group.state == .drawn else { throw APIError(.groupNotDrawn) }
            try await reopen(groupID, on: connection)
            return try await convertPendingRequests(groupID, on: connection)
        }
        logger.info(LogMessage.drawReset, metadata: [LogKey.groupID: .string(groupID.wire)])
        await notifications.enqueue([.drawReset(groupID: groupID)] + converted.map { .joinApproved(groupID: groupID, requesterID: $0) })
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
    }

    // MARK: Returning to open

    /// Deletes the assignments and opens the group. Call with the group locked, then
    /// `convertPendingRequests` once the members are final (spec §6.5).
    func reopen(_ groupID: UUID, on connection: PostgresConnection) async throws {
        try await draws.deleteAssignments(groupID: groupID, on: connection)
        try await groups.markOpen(id: groupID, on: connection)
    }

    /// Turns pending join requests into memberships, oldest first, while there's room under
    /// `maxMembers`; the rest stay pending for the organizer (spec §5.4 step 4). Call with
    /// the group locked and open.
    ///
    /// - Returns: Who became a member, to be told their request was approved.
    func convertPendingRequests(_ groupID: UUID, on connection: PostgresConnection) async throws -> [UUID] {
        let now = timeSource.now
        var members = try await memberships.count(groupID: groupID, on: connection)
        var converted: [UUID] = []
        for request in try await requests.list(groupID: groupID, on: connection) where members < maxMembers {
            try await memberships.insert(
                groupID: groupID, userID: request.userID, role: .member, secretName: request.secretName, joinedAt: now, on: connection
            )
            _ = try await requests.delete(groupID: groupID, userID: request.userID, on: connection)
            converted.append(request.userID)
            members += 1
        }
        return converted
    }

    // MARK: Repair

    /// Keeps a drawn group valid when `leaverID` leaves (spec §6.4): X → leaver → Y becomes
    /// X → Y when that's allowed, otherwise everyone is redrawn; if no valid draw is left, the
    /// group reopens. Call with the group locked, before deleting the membership.
    ///
    /// - Returns: What changed, for the notifications; `.reopened` means pending requests can
    ///   now become members.
    /// - Throws: `APIError(.wouldDropBelowMinimum)` when fewer than 3 would remain.
    func repair(_ groupID: UUID, removing leaverID: UUID, on connection: PostgresConnection) async throws -> RepairChange {
        let members = try await memberships.memberIDs(groupID: groupID, on: connection)
        let exclusions = try await draws.exclusions(groupID: groupID, on: connection)
        let remaining = Self.graph(
            members: members.filter { $0 != leaverID },
            exclusions: exclusions.filter { $0.userLow != leaverID && $0.userHigh != leaverID }
        )
        // Every member of a drawn group has an assignment that fits the current exclusions.
        let current = try! Assignments(gifteeBySanta: try await draws.assignments(groupID: groupID, on: connection))
        let outcome = try! DrawEngine.repair(removing: leaverID, from: current, graph: remaining)
        let assignments: Assignments<UUID>
        let change: RepairChange
        switch outcome {
        case .belowMinimum:
            throw APIError(.wouldDropBelowMinimum)
        case .closedGap(let closed, let santa, let giftee):
            (assignments, change) = (closed, .closedGap(santa: santa, giftee: giftee))
        case .redrawn(let redrawn):
            (assignments, change) = (redrawn, .redrawn)
        case .infeasible:
            try await reopen(groupID, on: connection)
            logger.notice(LogMessage.drawRepaired, metadata: [LogKey.groupID: .string(groupID.wire), LogKey.outcome: .string(RepairLog.reopened)])
            return .reopened
        }
        try await draws.replaceAssignments(groupID: groupID, giftees: assignments.gifteeBySanta, at: timeSource.now, on: connection)
        logger.info(LogMessage.drawRepaired, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.outcome: .string(change == .redrawn ? RepairLog.redrawn : RepairLog.closedGap),
        ])
        return change
    }

    /// What a member leaving did to the draw.
    enum RepairChange: Sendable, Equatable {
        /// The group wasn't drawn.
        case none
        /// X → leaver → Y became X → Y.
        case closedGap(santa: UUID, giftee: UUID)
        case redrawn
        /// No valid draw was left: the group is open again.
        case reopened

        /// Who is told (spec §9): X and Y after a closed gap, everyone after a redraw or reset.
        func events(in groupID: UUID) -> [NotificationEvent] {
            switch self {
            case .none: []
            case .closedGap(let santa, let giftee): [.gifteeChanged(groupID: groupID, santaID: santa), .santaChanged(groupID: groupID, gifteeID: giftee)]
            case .redrawn: [.redrawn(groupID: groupID)]
            case .reopened: [.drawReset(groupID: groupID)]
            }
        }
    }

    /// How a repair went, for the log.
    enum RepairLog {
        static let closedGap = "closed_gap"
        static let redrawn = "redrawn"
        static let reopened = "reopened"
    }

    // MARK: Join requests

    /// `GET /groups/{id}/join-requests` (organizer): pending requests, oldest first, with real
    /// names only (spec §5.6).
    func joinRequests(_ groupID: UUID, for userID: UUID) async throws -> Components.Schemas.JoinRequestList {
        _ = try await groupService.organizer(of: groupID, userID: userID)
        return .init(requests: try await requests.list(groupID: groupID, on: postgres).map {
            .init(userId: $0.userID.wire, displayName: $0.displayName, requestedAt: $0.createdAt)
        })
    }

    /// `DELETE /groups/{id}/join-requests/{userId}` (organizer).
    ///
    /// - Throws: `APIError(.notFound)` if there's no such request.
    func decline(_ requesterID: UUID, in groupID: UUID, by userID: UUID) async throws {
        try await postgres.withTransaction(logger: logger) { connection in
            _ = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            guard try await requests.delete(groupID: groupID, userID: requesterID, on: connection) else { throw APIError(.notFound) }
        }
        logger.info(LogMessage.joinRequestDeclined, metadata: [LogKey.groupID: .string(groupID.wire)])
        await notifications.enqueue(.joinDeclined(groupID: groupID, requesterID: requesterID), at: nil)
    }

    /// `POST /groups/{id}/join-requests/{userId}/approve` (organizer, spec §5.4). In a drawn
    /// group, `mode` slots the newcomer in (`insert`: only one Santa's giftee changes) or
    /// redraws everyone (`redraw`). In an open group (a request left over after a reopen),
    /// there's no `mode`: the requester simply becomes a member. `excludedUserIds` are added to
    /// the group's exclusions. On any failure nothing changes and the request stays pending.
    ///
    /// - Throws: `APIError(.notFound)` without such a request, `.validationFailed` for a missing
    ///   or unwanted `mode` or bad `excludedUserIds`, `.groupFull`, `.insertionInfeasible`, or
    ///   `.drawInfeasible` with the problems.
    func approve(
        _ requesterID: UUID,
        in groupID: UUID,
        with request: Components.Schemas.ApproveJoinRequest,
        by userID: UUID
    ) async throws -> Components.Schemas.Group {
        let now = timeSource.now
        let events = try await postgres.withTransaction(logger: logger) { connection -> [NotificationEvent] in
            let group = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            guard let pending = try await requests.list(groupID: groupID, on: connection).first(where: { $0.userID == requesterID }) else {
                throw APIError(.notFound)
            }
            let members = try await memberships.memberIDs(groupID: groupID, on: connection)
            let existing = try await draws.exclusions(groupID: groupID, on: connection)
            let added = try Self.approvalExclusions(
                request, newcomer: requesterID, members: Set(members), existing: Set(existing), drawn: group.state == .drawn,
                maxMembers: maxMembers, maxExclusions: maxExclusions
            )
            guard members.count < maxMembers else { throw APIError(.groupFull) }

            try await memberships.insert(
                groupID: groupID, userID: requesterID, role: .member, secretName: pending.secretName, joinedAt: now, on: connection
            )
            _ = try await requests.delete(groupID: groupID, userID: requesterID, on: connection)
            if !added.isEmpty { try await draws.addExclusions(groupID: groupID, added, on: connection) }
            let approved = NotificationEvent.joinApproved(groupID: groupID, requesterID: requesterID)
            guard group.state == .drawn, let mode = request.mode else { return [approved] }

            let graph = Self.graph(members: members + [requesterID], exclusions: Array(Set(existing).union(added)))
            let giftees: [UUID: UUID]
            let changes: [NotificationEvent]
            switch mode {
            case .insert:
                // Every member of a drawn group has an assignment that fits the current exclusions.
                let current = try! Assignments(gifteeBySanta: try await draws.assignments(groupID: groupID, on: connection))
                let insertion: Insertion<UUID>
                do {
                    insertion = try DrawEngine.insert(requesterID, into: current, graph: graph)
                } catch {
                    // The graph and assignments come from the same locked group, so the only
                    // possible failure is that nobody can take the newcomer.
                    throw APIError(.insertionInfeasible)
                }
                giftees = insertion.assignments.gifteeBySanta
                changes = [.gifteeChanged(groupID: groupID, santaID: insertion.santa), .santaChanged(groupID: groupID, gifteeID: insertion.giftee)]
            case .redraw:
                do throws(DrawFailure<UUID>) {
                    giftees = try DrawEngine.draw(graph).gifteeBySanta
                } catch {
                    switch error {
                    case .infeasible(let problems): throw APIError(.drawInfeasible, drawProblems: problems.map(Self.problem))
                    }
                }
                changes = [.redrawn(groupID: groupID)]
            }
            try await draws.replaceAssignments(groupID: groupID, giftees: giftees, at: now, on: connection)
            return [approved] + changes
        }
        logger.info(LogMessage.joinRequestApproved, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.mode: .string(request.mode?.rawValue ?? ""),
        ])
        await notifications.enqueue(events)
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
    }

    /// The exclusions an approval adds, checked: `mode` is required in drawn groups and
    /// unwanted in open ones; every excluded ID is a current member; at most `maxMembers` − 1 of
    /// them; and the group stays within `maxExclusions`.
    ///
    /// - Throws: `APIError(.validationFailed)` listing every problem.
    static func approvalExclusions(
        _ request: Components.Schemas.ApproveJoinRequest,
        newcomer: UUID,
        members: Set<UUID>,
        existing: Set<StoredExclusion>,
        drawn: Bool,
        maxMembers: Int,
        maxExclusions: Int
    ) throws(APIError) -> Set<StoredExclusion> {
        var errors = FieldErrors()
        if drawn, request.mode == nil { errors.add(DrawField.mode, FieldErrorMessage.modeRequired) }
        if !drawn, request.mode != nil { errors.add(DrawField.mode, FieldErrorMessage.modeUnwanted) }
        let excluded = request.excludedUserIds ?? []
        if excluded.count > maxMembers - 1 { errors.add(DrawField.excludedUserIds, FieldErrorMessage.tooManyExcludedUsers(maxMembers - 1)) }
        var added = Set<StoredExclusion>()
        for (index, text) in excluded.enumerated() {
            // A member is never the newcomer, who isn't one yet.
            guard let id = UUID(wire: text), members.contains(id), let pair = StoredExclusion(newcomer, id) else {
                errors.add(DrawField.excludedUser(index), FieldErrorMessage.excludedUserNotMember)
                continue
            }
            added.insert(pair)
        }
        if existing.union(added).count > maxExclusions {
            errors.add(DrawField.excludedUserIds, FieldErrorMessage.tooManyExclusions(maxExclusions))
        }
        try errors.check()
        return added
    }

    // MARK: Assignment

    /// `GET /groups/{id}/assignment` (member, drawn groups): my giftee and their wishlist,
    /// without anything that could link a secret name to a person (spec §5.6): no user ID,
    /// item IDs or timestamps, and only the secret name in secret-names groups.
    ///
    /// - Throws: `APIError(.groupNotDrawn)` before the draw.
    func assignment(_ groupID: UUID, for userID: UUID) async throws -> Components.Schemas.Assignment {
        let view = try await groupService.member(of: groupID, userID: userID)
        // Every member of a drawn group has an assignment, written with the draw.
        guard view.group.state == .drawn, let giftee = try await draws.giftee(groupID: groupID, giverID: userID, on: postgres) else {
            throw APIError(.groupNotDrawn)
        }
        let items = try await wishlists.items(groupID: groupID, userID: giftee.userID, on: postgres)
        let secret = view.group.secretNames
        return Components.Schemas.Assignment(
            // Every member of a secret-names group has a secret name (spec §5.6).
            gifteeName: secret ? giftee.secretName! : giftee.displayName,
            isSecretName: secret,
            wishlist: items.map { .init(title: $0.title, url: $0.url, note: $0.note) }
        )
    }

    // MARK: Helpers

    /// The current members and exclusions, as the draw engine takes them.
    private func graph(_ groupID: UUID, on connection: PostgresConnection) async throws -> DrawGraph<UUID> {
        let members = try await memberships.memberIDs(groupID: groupID, on: connection)
        let exclusions = try await draws.exclusions(groupID: groupID, on: connection)
        return Self.graph(members: members, exclusions: exclusions)
    }

    /// Exclusions only ever name members (the database removes them with the member), so the
    /// graph is always valid.
    static func graph(members: [UUID], exclusions: [StoredExclusion]) -> DrawGraph<UUID> {
        try! DrawGraph(members: members, exclusions: exclusions.map { ($0.userLow, $0.userHigh) })
    }

    static func response(members: [UUID], exclusions: [StoredExclusion]) -> Components.Schemas.ExclusionsResponse {
        let sorted = exclusions.sorted { ($0.userLow.uuidString, $0.userHigh.uuidString) < ($1.userLow.uuidString, $1.userHigh.uuidString) }
        let check = DrawEngine.check(graph(members: members, exclusions: sorted))
        return Components.Schemas.ExclusionsResponse(
            exclusions: sorted.map { .init(userA: $0.userLow.wire, userB: $0.userHigh.wire) },
            drawCheck: .init(drawable: check.isDrawable, problems: check.problems.map(problem))
        )
    }

    static func problem(_ problem: DrawProblem<UUID>) -> Components.Schemas.DrawProblem {
        let code: Components.Schemas.DrawProblem.CodePayload = switch problem {
        case .notEnoughMembers: .notEnoughMembers
        case .memberFullyExcluded: .memberFullyExcluded
        case .noValidDraw: .noValidDraw
        }
        return .init(code: code, memberIds: problem.memberIDs.map(\.wire))
    }
}

/// Field names in exclusion errors.
enum DrawField {
    static let exclusions = "exclusions"
    static let mode = "mode"
    static let excludedUserIds = "excludedUserIds"

    static func exclusion(_ index: Int) -> String { "\(exclusions)[\(index)]" }
    static func excludedUser(_ index: Int) -> String { "\(excludedUserIds)[\(index)]" }
}
