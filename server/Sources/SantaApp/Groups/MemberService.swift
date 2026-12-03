//
//  MemberService.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The rules for joining and leaving groups (spec §5.3–5.6): invite codes, joining or asking
/// to join, the member list, leaving and removal, and secret names.
struct MemberService: Sendable {
    let postgres: PostgresClient
    let groupService: GroupService
    let draws: DrawService
    let groups: GroupStore
    let memberships: MembershipStore
    let requests: JoinRequestStore
    let rateLimits: RateLimitStore
    let notifications: any NotificationEventQueue
    let maxMembers: Int
    let failedInviteLookups: Int
    let timeSource: any TimeSource
    let logger: Logger

    // MARK: Invites

    /// `GET /invites/{code}`: what a group is, before joining (spec §5.3).
    ///
    /// - Throws: `APIError(.notFound)` for an unknown code, or `.rateLimited` after
    ///   the configured number of unknown codes in an hour (10 by default).
    func preview(code typed: String, for userID: UUID) async throws -> Components.Schemas.InvitePreview {
        let found = try await lookUp(code: typed, for: userID)
        let status: Components.Schemas.InvitePreview.MyStatusPayload =
            if try await memberships.find(groupID: found.group.id, userID: userID, on: postgres) != nil {
                .member
            } else if try await requests.exists(groupID: found.group.id, userID: userID, on: postgres) {
                .pending
            } else {
                .none
            }
        return Components.Schemas.InvitePreview(
            groupName: found.group.name,
            organizerName: found.organizerName,
            memberCount: found.memberCount,
            exchangeDate: found.group.exchangeDate,
            state: found.group.state == .open ? .open : .drawn,
            secretNames: found.group.secretNames,
            myStatus: status
        )
    }

    /// What joining did.
    enum JoinOutcome: Sendable, Equatable {
        /// An open group: the caller is a member.
        case joined(Components.Schemas.Group)
        /// A drawn group: a join request waits for the organizer (spec §5.4).
        case pending
    }

    /// `POST /invites/{code}/join` (spec §5.3, §5.4): an open group takes the caller as a member;
    /// a drawn one gets a join request for the organizer to decide. Repeating it while the
    /// request is pending changes nothing. Capacity counts members and pending requests.
    ///
    /// - Throws: `APIError(.alreadyMember)`, `.groupFull` at `maxMembers`, `.validationFailed`
    ///   for an unwanted or bad secret name, `.secretNameTaken`, or what `lookUp` throws. In a
    ///   secret-names group, a name left out is generated.
    func join(code typed: String, secretName raw: String?, userID: UUID) async throws -> JoinOutcome {
        let now = timeSource.now
        try await checkLookupLimit(for: userID, now: now)
        // `requested` is false when a pending request was simply asked for again.
        let result: (groupID: UUID, joined: Bool, requested: Bool)? = try await postgres.withTransaction(logger: logger) { connection in
            // Locked, so concurrent joins can't overfill the group, take the same secret name,
            // or race the organizer.
            guard let code = InviteCode.normalize(typed), let group = try await groups.lock(inviteCode: code, on: connection) else {
                return nil
            }
            let groupID = group.id
            if try await memberships.find(groupID: groupID, userID: userID, on: connection) != nil {
                throw APIError(.alreadyMember)
            }
            if try await requests.exists(groupID: groupID, userID: userID, on: connection) { return (groupID, false, false) }
            var errors = FieldErrors()
            var secretName = GroupValidation.secretName(
                raw, groupUsesSecretNames: group.secretNames, field: GroupField.secretName, into: &errors
            )
            try errors.check()
            let members = try await memberships.count(groupID: groupID, on: connection)
            guard members + (try await requests.count(groupID: groupID, on: connection)) < maxMembers else {
                throw APIError(.groupFull)
            }
            if group.secretNames {
                secretName = try await claim(secretName, in: groupID, for: userID, on: connection)
            }
            if group.state == .drawn {
                try await requests.insert(groupID: groupID, userID: userID, secretName: secretName, at: now, on: connection)
                return (groupID, false, true)
            }
            try await memberships.insert(
                groupID: groupID, userID: userID, role: .member, secretName: secretName, joinedAt: now, on: connection
            )
            return (groupID, true, false)
        }
        guard let result else {
            try await recordFailedLookup(for: userID, now: now)
            throw APIError(.notFound)
        }
        guard result.joined else {
            if result.requested {
                logger.info(LogMessage.joinRequested, metadata: [LogKey.groupID: .string(result.groupID.wire)])
                await notifications.enqueue(.joinRequested(groupID: result.groupID, requesterID: userID), at: nil)
            }
            return .pending
        }
        logger.info(LogMessage.memberJoined, metadata: [LogKey.groupID: .string(result.groupID.wire)])
        await notifications.enqueue(.memberJoined(groupID: result.groupID, memberID: userID), at: nil)
        return .joined(GroupResponses.group(try await groupService.member(of: result.groupID, userID: userID)))
    }

    /// The group behind a typed invite code, counting unknown codes against the caller's limit.
    private func lookUp(code typed: String, for userID: UUID) async throws -> GroupByInvite {
        let now = timeSource.now
        try await checkLookupLimit(for: userID, now: now)
        guard let code = InviteCode.normalize(typed), let found = try await groups.find(inviteCode: code, on: postgres) else {
            try await recordFailedLookup(for: userID, now: now)
            throw APIError(.notFound)
        }
        return found
    }

    /// - Throws: `APIError(.rateLimited)` with `Retry-After` once the caller has looked up the
    ///   configured number of unknown codes in an hour.
    private func checkLookupLimit(for userID: UUID, now: Date) async throws {
        let failures = try await rateLimits.count(
            .failedInviteLookup, key: userID.wire, since: now.addingTimeInterval(-GroupRules.inviteLookupWindow), on: postgres
        )
        if failures.count >= failedInviteLookups {
            let retryAfter = EmailSignIn.retryAfter(failures.earliest!, window: GroupRules.inviteLookupWindow, now: now)
            logger.notice(LogMessage.inviteLookupRateLimited, metadata: [LogKey.retryAfter: "\(retryAfter)"])
            throw APIError(.rateLimited, retryAfter: retryAfter)
        }
    }

    private func recordFailedLookup(for userID: UUID, now: Date) async throws {
        try await rateLimits.record(.failedInviteLookup, key: userID.wire, at: now, on: postgres)
        logger.info(LogMessage.inviteLookupFailed)
    }

    // MARK: Members

    /// `GET /groups/{id}/members` (spec §5.3, §5.6).
    func list(_ groupID: UUID, for userID: UUID) async throws -> Components.Schemas.MemberList {
        let view = try await groupService.member(of: groupID, userID: userID)
        return GroupResponses.members(
            try await memberships.list(groupID: groupID, on: postgres), secretNames: view.group.secretNames
        )
    }

    /// `DELETE /groups/{id}/members/{userId}` (spec §5.5): a member leaves, or the organizer
    /// removes someone. The organizer can't leave. Their wishlist and exclusions go with them.
    /// Leaving a drawn group repairs the draw first (spec §6.4).
    ///
    /// - Throws: `APIError(.organizerCannotLeave)`, `.forbidden` when a member tries to remove
    ///   someone else, `.notFound` when the target isn't a member, or
    ///   `.wouldDropBelowMinimum` when a drawn group would keep fewer than 3.
    func remove(_ targetID: UUID, from groupID: UUID, by userID: UUID) async throws {
        let leaving = targetID == userID
        let events = try await postgres.withTransaction(logger: logger) { connection -> [NotificationEvent] in
            let (group, me) = try await groupService.lockForMember(groupID, userID: userID, on: connection)
            if leaving {
                guard me.role != .organizer else { throw APIError(.organizerCannotLeave) }
            } else {
                guard me.role == .organizer else { throw APIError(.forbidden) }
            }
            guard try await memberships.find(groupID: groupID, userID: targetID, on: connection) != nil else {
                throw APIError(.notFound)
            }
            let repair = group.state == .drawn ? try await draws.repair(groupID, removing: targetID, on: connection) : .none
            try await memberships.delete(groupID: groupID, userID: targetID, on: connection)
            var events = repair.events(in: groupID)
            // A repair that found no valid draw reopened the group: pending requests become members.
            if repair == .reopened {
                events += try await draws.convertPendingRequests(groupID, on: connection).map {
                    .joinApproved(groupID: groupID, requesterID: $0)
                }
            }
            if !leaving { events.append(.removed(groupID: groupID, memberID: targetID)) }
            return events
        }
        await notifications.enqueue(events)
        logger.info(leaving ? LogMessage.memberLeft : LogMessage.memberRemoved, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.targetUserID: .string(targetID.wire),
        ])
    }

    // MARK: Secret names

    /// `PUT /groups/{id}/secret-name` (spec §5.6): only in secret-names groups, only until the draw.
    /// The group is locked, as for joins, so a generated name and a chosen one can't collide.
    ///
    /// - Throws: `APIError(.notFound)` for non-members, `.validationFailed` in a plain group or
    ///   for a bad name, `.groupNotOpen` after the draw, or `.secretNameTaken`.
    func setSecretName(_ raw: String, in groupID: UUID, for userID: UUID) async throws -> Components.Schemas.Group {
        try await postgres.withTransaction(logger: logger) { connection in
            let group = try await groupService.lockForMember(groupID, userID: userID, on: connection).group
            var errors = FieldErrors()
            let name = GroupValidation.secretName(
                raw, groupUsesSecretNames: group.secretNames, field: GroupField.secretName, into: &errors
            )
            try errors.check()
            guard group.state == .open else { throw APIError(.groupNotOpen) }
            let claimed = try await claim(name, in: groupID, for: userID, on: connection)
            try await memberships.setSecretName(groupID: groupID, userID: userID, to: claimed, on: connection)
        }
        // The name itself is never logged: it's the one thing that must stay unlinkable (spec §5.6).
        logger.info(LogMessage.secretNameChanged, metadata: [LogKey.groupID: .string(groupID.wire)])
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
    }

    /// The secret names held in the group by members and pending requests, other than `userID`'s.
    func takenSecretNames(in groupID: UUID, except userID: UUID?, on db: some QueryRunner) async throws -> [String] {
        try await memberships.secretNames(groupID: groupID, except: userID, on: db)
            + requests.secretNames(groupID: groupID, on: db)
    }

    /// `name` for `userID` if nobody else in the group holds it (ignoring case), or a
    /// generated one when it's nil. Call with the group locked: members and pending requests
    /// are in different tables, so only the lock keeps this unique (spec §5.6).
    ///
    /// - Throws: `APIError(.secretNameTaken)`.
    func claim(_ name: String?, in groupID: UUID, for userID: UUID, on connection: PostgresConnection) async throws -> String {
        let taken = try await takenSecretNames(in: groupID, except: userID, on: connection)
        guard let name else {
            var random = SystemRandomNumberGenerator()
            return SecretNameGenerator.name(excluding: taken, using: &random)
        }
        guard !taken.contains(where: { $0.lowercased() == name.lowercased() }) else { throw APIError(.secretNameTaken) }
        return name
    }

    // MARK: Suggestions

    /// `GET /secret-names/suggestions` (spec §5.6): `count` festive names (5 by default, at
    /// most 10), leaving out those taken in the invite's group.
    ///
    /// - Throws: `APIError(.validationFailed)` for a count outside 1 to 10, or what `lookUp` throws.
    func suggestSecretNames(invite: String?, count: Int?, for userID: UUID) async throws -> [String] {
        let count = count ?? GroupRules.defaultSecretNameSuggestions
        guard GroupRules.secretNameSuggestionCounts.contains(count) else {
            throw APIError(.validationFailed, fieldErrors: [.init(field: GroupField.count, message: FieldErrorMessage.suggestionCount)])
        }
        var taken: [String] = []
        if let invite {
            let found = try await lookUp(code: invite, for: userID)
            taken = try await takenSecretNames(in: found.group.id, except: nil, on: postgres)
        }
        var random = SystemRandomNumberGenerator()
        return SecretNameGenerator.names(count, excluding: taken, using: &random)
    }
}
