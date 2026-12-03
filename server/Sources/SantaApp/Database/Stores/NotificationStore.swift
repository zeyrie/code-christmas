//
//  NotificationStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A group as a notification needs it.
struct NotifiedGroup: Sendable, Equatable {
    let name: String
    let state: StoredGroup.State
    let organizerID: UUID
}

/// A Santa→giftee pair's batching timers (spec §9).
struct WishlistNotice: Sendable, Equatable {
    /// When the batched notification goes out; nil when none is waiting.
    let dueAt: Date?
    let lastSentAt: Date?
}

/// SQL for working out who a notification goes to, and for the wishlist batching timers.
struct NotificationStore: Sendable {
    let logger: Logger

    func group(_ id: UUID, on db: some QueryRunner) async throws -> NotifiedGroup? {
        try await db.run(
            "SELECT name, state, organizer_id FROM groups WHERE id = \(id)",
            logger: logger
        ).decode((String, String, UUID).self).collect().first.map {
            NotifiedGroup(name: $0.0, state: StoredGroup.State(rawValue: $0.1)!, organizerID: $0.2)
        }
    }

    /// A member's display name, or nil if they aren't a member.
    func memberName(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> String? {
        try await db.run(
            """
            SELECT COALESCE(u.display_name, '') FROM memberships m JOIN users u ON u.id = m.user_id
            WHERE m.group_id = \(groupID) AND m.user_id = \(userID)
            """,
            logger: logger
        ).decode(String.self).collect().first
    }

    /// A requester's display name, or nil if they have no pending request.
    func requesterName(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> String? {
        try await db.run(
            """
            SELECT COALESCE(u.display_name, '') FROM join_requests r JOIN users u ON u.id = r.user_id
            WHERE r.group_id = \(groupID) AND r.user_id = \(userID)
            """,
            logger: logger
        ).decode(String.self).collect().first
    }

    /// The (verified) email addresses of these users, for those who have one.
    func emails(of userIDs: [UUID], on db: some QueryRunner) async throws -> [String] {
        try await db.run(
            "SELECT email FROM users WHERE id = ANY(\(userIDs)) AND email IS NOT NULL ORDER BY id",
            logger: logger
        ).decode(String.self).collect()
    }

    /// The pair's timers, locked until the transaction ends; created empty if there are none.
    func lockNotice(groupID: UUID, gifteeID: UUID, santaID: UUID, on connection: PostgresConnection) async throws -> WishlistNotice {
        _ = try await connection.run(
            """
            INSERT INTO wishlist_notices (group_id, giftee_id, santa_id) VALUES (\(groupID), \(gifteeID), \(santaID))
            ON CONFLICT DO NOTHING
            """,
            logger: logger
        ).collect()
        return try await connection.run(
            """
            SELECT due_at, last_sent_at FROM wishlist_notices
            WHERE group_id = \(groupID) AND giftee_id = \(gifteeID) AND santa_id = \(santaID) FOR UPDATE
            """,
            logger: logger
        ).decode((Date?, Date?).self).collect().map { WishlistNotice(dueAt: $0.0, lastSentAt: $0.1) }[0]
    }

    func setNotice(
        groupID: UUID, gifteeID: UUID, santaID: UUID, dueAt: Date?, lastSentAt: Date?, on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            """
            UPDATE wishlist_notices SET due_at = \(dueAt), last_sent_at = \(lastSentAt)
            WHERE group_id = \(groupID) AND giftee_id = \(gifteeID) AND santa_id = \(santaID)
            """,
            logger: logger
        ).collect()
    }
}
