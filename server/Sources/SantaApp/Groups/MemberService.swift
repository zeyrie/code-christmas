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

/// The rules for joining and leaving groups (spec §5.3–5.6): invite codes, the member list,
/// leaving and removal, and secret names.
struct MemberService: Sendable {
    let postgres: PostgresClient
    let groupService: GroupService
    let groups: GroupStore
    let memberships: MembershipStore
    let rateLimits: RateLimitStore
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
        let isMember = try await memberships.find(groupID: found.group.id, userID: userID, on: postgres) != nil
        return Components.Schemas.InvitePreview(
            groupName: found.group.name,
            organizerName: found.organizerName,
            memberCount: found.memberCount,
            exchangeDate: found.group.exchangeDate,
            state: found.group.state == .open ? .open : .drawn,
            secretNames: found.group.secretNames,
            myStatus: isMember ? .member : .none
        )
    }

    /// `POST /invites/{code}/join` for an open group (spec §5.3): the caller becomes a member.
    /// Joining a drawn group creates a join request, which arrives with plan S7.
    ///
    /// - Throws: `APIError(.alreadyMember)`, `.groupFull` at `maxMembers`, `.validationFailed`
    ///   for an unwanted or bad secret name, `.secretNameTaken`, or what `lookUp` throws. In a
    ///   secret-names group, a name left out is generated.
    func join(code typed: String, secretName raw: String?, userID: UUID) async throws -> Components.Schemas.Group {
        let now = timeSource.now
        try await checkLookupLimit(for: userID, now: now)
        let joined: UUID?
        do {
            joined = try await postgres.withTransaction(logger: logger) { connection -> UUID? in
                // Locked, so concurrent joins can't overfill the group or race the organizer.
                guard let code = InviteCode.normalize(typed), let group = try await groups.lock(inviteCode: code, on: connection) else {
                    return nil
                }
                let groupID = group.id
                var errors = FieldErrors()
                var secretName = GroupValidation.secretName(
                    raw, groupUsesSecretNames: group.secretNames, field: GroupField.secretName, into: &errors
                )
                try errors.check()
                // Joining a drawn group creates a join request: plan S7.
                guard group.state == .open else { throw APIError.notImplemented }
                if try await memberships.find(groupID: groupID, userID: userID, on: connection) != nil {
                    throw APIError(.alreadyMember)
                }
                guard try await memberships.count(groupID: groupID, on: connection) < maxMembers else {
                    throw APIError(.groupFull)
                }
                // Chosen while the group is locked, so concurrent joins can't get the same one.
                if group.secretNames, secretName == nil {
                    secretName = try await Self.generatedName(in: groupID, memberships: memberships, on: connection)
                }
                try await memberships.insert(
                    groupID: groupID, userID: userID, role: .member, secretName: secretName, joinedAt: now, on: connection
                )
                return groupID
            }
        } catch {
            throw Self.unwrap(error)
        }
        guard let groupID = joined else {
            try await recordFailedLookup(for: userID, now: now)
            throw APIError(.notFound)
        }
        logger.info(LogMessage.memberJoined, metadata: [LogKey.groupID: .string(groupID.wire)])
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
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
    /// removes someone. The organizer can't leave. Their wishlist goes with them. Leaving a
    /// drawn group repairs the draw, which arrives with plan S7.
    ///
    /// - Throws: `APIError(.organizerCannotLeave)`, `.forbidden` when a member tries to remove
    ///   someone else, or `.notFound` when the target isn't a member.
    func remove(_ targetID: UUID, from groupID: UUID, by userID: UUID) async throws {
        let leaving = targetID == userID
        try await postgres.withTransaction(logger: logger) { connection in
            let (group, me) = try await groupService.lockForMember(groupID, userID: userID, on: connection)
            if leaving {
                guard me.role != .organizer else { throw APIError(.organizerCannotLeave) }
            } else {
                guard me.role == .organizer else { throw APIError(.forbidden) }
            }
            // Leaving a drawn group repairs the draw: plan S7.
            guard group.state == .open else { throw APIError.notImplemented }
            guard try await memberships.find(groupID: groupID, userID: targetID, on: connection) != nil else {
                throw APIError(.notFound)
            }
            try await memberships.delete(groupID: groupID, userID: targetID, on: connection)
        }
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
        do {
            try await postgres.withTransaction(logger: logger) { connection in
                let group = try await groupService.lockForMember(groupID, userID: userID, on: connection).group
                var errors = FieldErrors()
                let name = GroupValidation.secretName(
                    raw, groupUsesSecretNames: group.secretNames, field: GroupField.secretName, into: &errors
                )
                try errors.check()
                guard group.state == .open else { throw APIError(.groupNotOpen) }
                try await memberships.setSecretName(groupID: groupID, userID: userID, to: name!, on: connection)
            }
        } catch {
            throw Self.unwrap(error)
        }
        // The name itself is never logged: it's the one thing that must stay unlinkable (spec §5.6).
        logger.info(LogMessage.secretNameChanged, metadata: [LogKey.groupID: .string(groupID.wire)])
        return GroupResponses.group(try await groupService.member(of: groupID, userID: userID))
    }

    /// The API error for a failed write: a taken secret name becomes `secret_name_taken`.
    static func unwrap(_ error: any Error) -> any Error {
        if error.isUniqueViolation(of: UniqueConstraint.secretName) { return APIError(.secretNameTaken) }
        return error
    }

    /// A generated secret name not taken in the group. Call with the group locked.
    static func generatedName(in groupID: UUID, memberships: MembershipStore, on connection: PostgresConnection) async throws -> String {
        var random = SystemRandomNumberGenerator()
        return SecretNameGenerator.name(excluding: try await memberships.secretNames(groupID: groupID, on: connection), using: &random)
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
            taken = try await memberships.secretNames(groupID: found.group.id, on: postgres)
        }
        var random = SystemRandomNumberGenerator()
        return SecretNameGenerator.names(count, excluding: taken, using: &random)
    }
}
