//
//  AccountDeletion.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import DrawEngine
import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// Deleting an account for good (spec §3.3). Deleting our data always succeeds once it
/// starts; the one refusal is an Apple user with no Apple token, before anything is deleted.
struct AccountDeletion: Sendable {
    let postgres: PostgresClient
    let users: UserStore
    let identities: IdentityStore
    let appleTokens: AppleTokenStore
    /// Nil when Apple isn't configured.
    let appleExchanger: (any AppleTokenExchanger)?
    let revocations: AppleRevocations
    /// The client ID to exchange a fresh authorization code with when no token is stored:
    /// the configured bundle ID.
    let fallbackClientID: String?
    let groups: GroupStore
    let memberships: MembershipStore
    let draws: DrawService
    let notifications: any NotificationEventQueue
    let timeSource: any TimeSource
    let logger: Logger

    /// `DELETE /me` (spec §3.3):
    /// 1. For Apple users, the token to revoke: from the fresh authorization code, else the
    ///    stored one, else `409 apple_reauthorization_required` and nothing is deleted.
    /// 2. In every group, the leave rules: an organizer's group passes to the longest-standing
    ///    member, or is deleted if nobody is left; a drawn group is repaired, or reopened when
    ///    fewer than 3 would remain.
    /// 3. The user and everything of theirs is deleted.
    /// 4. After it commits, Apple is asked to revoke the token; if that fails, it's retried in
    ///    the background.
    ///
    /// - Throws: `APIError(.appleReauthorizationRequired)`.
    func delete(_ userID: UUID, appleAuthorizationCode code: String?) async throws {
        let appleToken = try await tokenToRevoke(for: userID, code: code)
        let now = timeSource.now
        let (events, revocation) = try await postgres.withTransaction(logger: logger) { connection in
            var events: [NotificationEvent] = []
            for group in try await groups.lockAll(forMember: userID, on: connection) {
                events += try await leave(group, userID: userID, on: connection)
            }
            // Recorded with the deletion, so the revocation can't be lost if the server stops
            // before Apple answers.
            var revocation: UUID?
            if let appleToken { revocation = try await appleTokens.addPending(appleToken, at: now, on: connection) }
            try await users.delete(userID: userID, on: connection)
            return (events, revocation)
        }
        logger.notice(LogMessage.accountDeleted, metadata: [LogKey.userID: .string(userID.wire)])
        await notifications.enqueue(events)
        if let revocation { try await revocations.attempt(revocation) }
    }

    /// The Apple token to revoke, for users with an Apple identity; nil for everyone else.
    ///
    /// - Throws: `APIError(.appleReauthorizationRequired)` for an Apple user with neither a
    ///   usable code nor a stored token.
    func tokenToRevoke(for userID: UUID, code: String?) async throws -> StoredAppleToken? {
        guard try await identities.providers(userID: userID, on: postgres).contains(.apple) else { return nil }
        let stored = try await appleTokens.token(userID: userID, on: postgres)
        if let code, let appleExchanger, let clientID = stored?.clientID ?? fallbackClientID {
            do {
                return StoredAppleToken(refreshToken: try await appleExchanger.exchange(code: code, clientID: clientID), clientID: clientID)
            } catch {
                // Expired or Apple unreachable: the stored token will do, if there is one.
                logger.warning(LogMessage.appleExchangeFailed, metadata: [LogKey.error: "\(String(reflecting: error))"])
            }
        }
        guard let stored else { throw APIError(.appleReauthorizationRequired) }
        return stored
    }

    /// The leave rules for one group (spec §3.3 step 2, §5.5, §6.4). Call with the group locked.
    private func leave(_ group: StoredGroup, userID: UUID, on connection: PostgresConnection) async throws -> [NotificationEvent] {
        let groupID = group.id
        if group.organizerID == userID {
            guard let heir = try await memberships.longestStanding(groupID: groupID, excluding: userID, on: connection) else {
                // Nobody else is left: the group goes, with its pending requests.
                try await groups.delete(id: groupID, on: connection)
                return []
            }
            try await memberships.setRole(groupID: groupID, userID: heir, to: .organizer, on: connection)
            try await groups.setOrganizer(groupID: groupID, to: heir, on: connection)
        }
        var change = DrawService.RepairChange.none
        if group.state == .drawn {
            if try await memberships.count(groupID: groupID, on: connection) - 1 < DrawRules.minimumMembers {
                // Leaving would drop the group below 3: for a deletion it reopens instead.
                try await draws.reopen(groupID, on: connection)
                change = .reopened
            } else {
                change = try await draws.repair(groupID, removing: userID, on: connection)
            }
        }
        try await memberships.delete(groupID: groupID, userID: userID, on: connection)
        var events = change.events(in: groupID)
        if change == .reopened {
            events += try await draws.convertPendingRequests(groupID, on: connection).map { .joinApproved(groupID: groupID, requesterID: $0) }
        }
        return events
    }
}
