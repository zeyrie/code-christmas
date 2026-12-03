//
//  GroupService.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The rules for groups themselves (spec §5.1–5.3, §5.6): creating, reading, editing,
/// deleting, and invite codes. Also who may see and change a group, for the other group services.
struct GroupService: Sendable {
    let postgres: PostgresClient
    let groups: GroupStore
    let memberships: MembershipStore
    let notifications: any NotificationEventQueue
    let timeSource: any TimeSource
    let logger: Logger
    /// Makes invite codes; tests replace it to force a collision.
    var makeInviteCode: @Sendable () -> String = InviteCode.generate

    /// Attempts at a fresh invite code when one is already taken. With 40-bit codes a single
    /// collision is already vanishingly rare.
    static let inviteCodeAttempts = 3

    // MARK: Access

    /// The group as `userID` sees it.
    ///
    /// - Throws: `APIError(.notFound)` if there's no such group or they aren't a member, so a
    ///   non-member can't tell whether it exists (spec §10).
    func member(of groupID: UUID, userID: UUID) async throws -> GroupForMember {
        guard let view = try await groups.find(id: groupID, forMember: userID, on: postgres) else {
            throw APIError(.notFound)
        }
        return view
    }

    /// The group, for its organizer.
    ///
    /// - Throws: `APIError(.notFound)` for non-members, `APIError(.forbidden)` for members.
    func organizer(of groupID: UUID, userID: UUID) async throws -> GroupForMember {
        let view = try await member(of: groupID, userID: userID)
        guard view.myRole == .organizer else { throw APIError(.forbidden) }
        return view
    }

    /// For changes: the group, locked until the transaction ends so changes to it and its
    /// members queue up, and the caller's membership. Checking membership after taking the lock
    /// means a group deleted meanwhile is simply not found.
    ///
    /// - Throws: `APIError(.notFound)` if there's no such group or the caller isn't a member.
    func lockForMember(_ groupID: UUID, userID: UUID, on connection: PostgresConnection) async throws -> (
        group: StoredGroup, membership: StoredMembership
    ) {
        guard let group = try await groups.lock(id: groupID, on: connection),
              let membership = try await memberships.find(groupID: groupID, userID: userID, on: connection)
        else { throw APIError(.notFound) }
        return (group, membership)
    }

    /// `lockForMember`, for the organizer only.
    ///
    /// - Throws: also `APIError(.forbidden)` for members.
    func lockForOrganizer(_ groupID: UUID, userID: UUID, on connection: PostgresConnection) async throws -> StoredGroup {
        let locked = try await lockForMember(groupID, userID: userID, on: connection)
        guard locked.membership.role == .organizer else { throw APIError(.forbidden) }
        return locked.group
    }

    // MARK: Create, read

    /// `POST /groups`: the caller becomes organizer and first member (spec §5.1).
    func create(_ request: Components.Schemas.CreateGroupRequest, by userID: UUID) async throws -> Components.Schemas.Group {
        let now = timeSource.now
        var errors = FieldErrors()
        let name = GroupValidation.name(request.name, into: &errors)
        let description = request.description.flatMap { GroupValidation.description($0, into: &errors) }
        let budget = request.budget.map { GroupValidation.budget($0, into: &errors) }
        let exchangeDate = GroupValidation.exchangeDate(request.exchangeDate, now: now, into: &errors)
        var secretName = GroupValidation.secretName(
            request.mySecretName, groupUsesSecretNames: request.secretNames, field: GroupField.mySecretName, into: &errors
        )
        try errors.check()
        if request.secretNames, secretName == nil {
            var random = SystemRandomNumberGenerator()
            secretName = SecretNameGenerator.name(excluding: [], using: &random)
        }

        let groupID = try await insertWithFreshCode { inviteCode in
            try await postgres.withTransaction(logger: logger) { connection in
                let id = try await groups.insert(
                    name: name, description: description, budget: budget, exchangeDate: exchangeDate,
                    secretNames: request.secretNames, organizerID: userID, inviteCode: inviteCode,
                    createdAt: now, on: connection
                )
                try await memberships.insert(
                    groupID: id, userID: userID, role: .organizer, secretName: secretName, joinedAt: now, on: connection
                )
                return id
            }
        }
        logger.info(LogMessage.groupCreated, metadata: [LogKey.groupID: .string(groupID.wire)])
        return GroupResponses.group(try await member(of: groupID, userID: userID))
    }

    /// `GET /groups`: the caller's groups, newest first.
    func list(for userID: UUID) async throws -> Components.Schemas.GroupList {
        Components.Schemas.GroupList(groups: try await groups.list(forMember: userID, on: postgres).map(GroupResponses.group))
    }

    // MARK: Edit

    /// `PATCH /groups/{id}` (spec §5.3): only the fields sent change; every field is checked and
    /// nothing is saved unless all are valid. `secretNames` can only change while the organizer
    /// is the only member. Turning it off removes the organizer's secret name; turning it on
    /// gives them a generated one.
    func update(
        _ groupID: UUID,
        with request: Components.Schemas.GroupUpdate,
        by userID: UUID
    ) async throws -> Components.Schemas.Group {
        let now = timeSource.now
        try await postgres.withTransaction(logger: logger) { connection in
            // Locked, so a join can't slip in between the member count and the change.
            let group = try await lockForOrganizer(groupID, userID: userID, on: connection)
            let changes = try Self.changes(request, now: now)
            let changesSecretNames = request.secretNames.map { $0 != group.secretNames } ?? false
            if changesSecretNames {
                guard try await memberships.count(groupID: groupID, on: connection) == 1 else {
                    throw APIError(.settingLocked)
                }
                if request.secretNames == false {
                    try await memberships.clearSecretNames(groupID: groupID, on: connection)
                } else {
                    // The organizer is alone, so no name is taken.
                    var random = SystemRandomNumberGenerator()
                    let name = SecretNameGenerator.name(excluding: [], using: &random)
                    try await memberships.setSecretName(groupID: groupID, userID: userID, to: name, on: connection)
                }
            }
            try await groups.update(
                id: groupID, name: changes.name, description: changes.description, budget: changes.budget,
                exchangeDate: changes.exchangeDate, secretNames: request.secretNames, on: connection
            )
        }
        logger.info(LogMessage.groupUpdated, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.fields: .array(Self.sentFields(request).map { .string($0) }),
        ])
        return GroupResponses.group(try await member(of: groupID, userID: userID))
    }

    /// The checked changes a `PATCH` asks for.
    ///
    /// - Throws: `APIError(.validationFailed)` listing every bad field.
    static func changes(_ request: Components.Schemas.GroupUpdate, now: Date) throws(APIError) -> (
        name: String?,
        description: FieldChange<String>,
        budget: FieldChange<(amountMinor: Int64, currency: String)>,
        exchangeDate: String?
    ) {
        let clear = Set(request.clear ?? [])
        var errors = FieldErrors()

        let name = request.name.map { GroupValidation.name($0, into: &errors) }
        var description = FieldChange<String>.keep
        if clear.contains(.description) {
            if request.description != nil { errors.add(GroupField.description, FieldErrorMessage.clearAndSet) }
            description = .clear
        } else if let sent = request.description {
            description = GroupValidation.description(sent, into: &errors).map { .set($0) } ?? .clear
        }
        var budget = FieldChange<(amountMinor: Int64, currency: String)>.keep
        if clear.contains(.budget) {
            if request.budget != nil { errors.add(GroupField.budgetCurrency, FieldErrorMessage.clearAndSet) }
            budget = .clear
        } else if let sent = request.budget {
            budget = .set(GroupValidation.budget(sent, into: &errors))
        }
        let exchangeDate = request.exchangeDate.map { GroupValidation.exchangeDate($0, now: now, into: &errors) }
        try errors.check()
        return (name, description, budget, exchangeDate)
    }

    /// The names of the fields a `PATCH` sent or cleared, for the log.
    static func sentFields(_ request: Components.Schemas.GroupUpdate) -> [String] {
        [
            request.name.map { _ in GroupField.name },
            request.description.map { _ in GroupField.description },
            request.budget.map { _ in GroupField.budget },
            request.exchangeDate.map { _ in GroupField.exchangeDate },
            request.secretNames.map { _ in GroupField.secretNames },
            request.clear.map { _ in GroupField.clear },
        ].compactMap { $0 }
    }

    // MARK: Invite code, delete

    /// `POST /groups/{id}/invite-code`: a new code; the old one stops working at once.
    func rotateInviteCode(_ groupID: UUID, by userID: UUID) async throws -> Components.Schemas.Group {
        _ = try await organizer(of: groupID, userID: userID)
        try await insertWithFreshCode { inviteCode in
            try await groups.replaceInviteCode(groupID: groupID, with: inviteCode, on: postgres)
        }
        logger.info(LogMessage.inviteCodeRotated, metadata: [LogKey.groupID: .string(groupID.wire)])
        return GroupResponses.group(try await member(of: groupID, userID: userID))
    }

    /// `DELETE /groups/{id}`: deletes the group with its members and wishlists, for good.
    func delete(_ groupID: UUID, by userID: UUID) async throws {
        let (name, recipients) = try await postgres.withTransaction(logger: logger) { connection in
            let group = try await lockForOrganizer(groupID, userID: userID, on: connection)
            // Collected first: once the group is gone, its members can't be looked up (spec §9).
            let recipients = try await memberships.memberIDs(groupID: groupID, on: connection).filter { $0 != userID }
            try await groups.delete(id: groupID, on: connection)
            return (group.name, recipients)
        }
        logger.info(LogMessage.groupDeleted, metadata: [LogKey.groupID: .string(groupID.wire)])
        await notifications.enqueue(.groupDeleted(groupName: name, recipientIDs: recipients), at: nil)
    }

    /// Runs `write` with fresh invite codes until one isn't taken.
    private func insertWithFreshCode<T: Sendable>(
        attempt: Int = 1,
        _ write: (String) async throws -> T
    ) async throws -> T {
        do {
            return try await write(makeInviteCode())
        } catch where error.isUniqueViolation(of: UniqueConstraint.inviteCode) && attempt < Self.inviteCodeAttempts {
            logger.debug(LogMessage.inviteCodeCollision, metadata: [LogKey.attempt: "\(attempt + 1)"])
            return try await insertWithFreshCode(attempt: attempt + 1, write)
        }
    }
}
