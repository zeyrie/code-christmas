//
//  MembershipStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `memberships`.
struct StoredMembership: Sendable, Equatable {
    let groupID: UUID
    let userID: UUID
    let role: MemberRole
    let secretName: String?
}

/// A member as the member list shows them (spec §5.3, §5.6): no secret name, no join time.
struct ListedMember: Sendable, Equatable {
    let userID: UUID
    /// Empty only if the member somehow has no name; onboarding requires one.
    let displayName: String
    let role: MemberRole
    let hasWishlist: Bool
}

/// All SQL for the `memberships` table.
struct MembershipStore: Sendable {
    let logger: Logger

    /// Adds a member. Fails with a unique violation if they're already one, or if the secret
    /// name is taken in the group (ignoring case).
    func insert(
        groupID: UUID,
        userID: UUID,
        role: MemberRole,
        secretName: String?,
        joinedAt: Date,
        on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            """
            INSERT INTO memberships (group_id, user_id, role, secret_name, joined_at)
            VALUES (\(groupID), \(userID), \(role.rawValue), \(secretName), \(joinedAt))
            """,
            logger: logger
        ).collect()
    }

    func find(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> StoredMembership? {
        try await db.run(
            "SELECT role, secret_name FROM memberships WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).decode((String, String?).self).collect().first.map {
            StoredMembership(groupID: groupID, userID: userID, role: MemberRole(rawValue: $0.0)!, secretName: $0.1)
        }
    }

    /// The membership, locked until the transaction ends, so the member's own changes (wishlist
    /// items) queue up. Run inside a transaction.
    func lock(groupID: UUID, userID: UUID, on connection: PostgresConnection) async throws -> StoredMembership? {
        try await connection.run(
            "SELECT role, secret_name FROM memberships WHERE group_id = \(groupID) AND user_id = \(userID) FOR UPDATE",
            logger: logger
        ).decode((String, String?).self).collect().first.map {
            StoredMembership(groupID: groupID, userID: userID, role: MemberRole(rawValue: $0.0)!, secretName: $0.1)
        }
    }

    func setRole(groupID: UUID, userID: UUID, to role: MemberRole, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE memberships SET role = \(role.rawValue) WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).collect()
    }

    /// The member who joined first, other than `userID`: who inherits the group (spec §3.3).
    func longestStanding(groupID: UUID, excluding userID: UUID, on db: some QueryRunner) async throws -> UUID? {
        try await db.run(
            """
            SELECT user_id FROM memberships WHERE group_id = \(groupID) AND user_id <> \(userID)
            ORDER BY joined_at, user_id LIMIT 1
            """,
            logger: logger
        ).decode(UUID.self).collect().first
    }

    /// The group's members, by user ID.
    func memberIDs(groupID: UUID, on db: some QueryRunner) async throws -> [UUID] {
        try await db.run(
            "SELECT user_id FROM memberships WHERE group_id = \(groupID) ORDER BY user_id",
            logger: logger
        ).decode(UUID.self).collect()
    }

    func count(groupID: UUID, on db: some QueryRunner) async throws -> Int {
        try await db.run("SELECT count(*) FROM memberships WHERE group_id = \(groupID)", logger: logger)
            .decode(Int.self).collect()[0]
    }

    /// Members sorted by display name ignoring case, then by user ID so the order is stable.
    /// Join times never decide the order (spec §5.6).
    func list(groupID: UUID, on db: some QueryRunner) async throws -> [ListedMember] {
        try await db.run(
            """
            SELECT m.user_id, COALESCE(u.display_name, ''), m.role,
                   EXISTS (SELECT 1 FROM wishlist_items w WHERE w.group_id = m.group_id AND w.user_id = m.user_id)
            FROM memberships m JOIN users u ON u.id = m.user_id
            WHERE m.group_id = \(groupID)
            ORDER BY lower(u.display_name), m.user_id
            """,
            logger: logger
        ).decode((UUID, String, String, Bool).self).collect().map {
            ListedMember(userID: $0.0, displayName: $0.1, role: MemberRole(rawValue: $0.2)!, hasWishlist: $0.3)
        }
    }

    /// Members with no wishlist items.
    func withoutWishlist(groupID: UUID, on db: some QueryRunner) async throws -> [UUID] {
        try await db.run(
            """
            SELECT m.user_id FROM memberships m
            WHERE m.group_id = \(groupID)
              AND NOT EXISTS (SELECT 1 FROM wishlist_items w WHERE w.group_id = m.group_id AND w.user_id = m.user_id)
            ORDER BY m.user_id
            """,
            logger: logger
        ).decode(UUID.self).collect()
    }

    /// The secret names members hold in the group, other than `userID`'s.
    func secretNames(groupID: UUID, except userID: UUID?, on db: some QueryRunner) async throws -> [String] {
        try await db.run(
            """
            SELECT secret_name FROM memberships
            WHERE group_id = \(groupID) AND secret_name IS NOT NULL AND user_id IS DISTINCT FROM \(userID)
            """,
            logger: logger
        ).decode(String.self).collect()
    }

    /// Sets a secret name. Fails with a unique violation if it's taken in the group.
    func setSecretName(groupID: UUID, userID: UUID, to name: String, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE memberships SET secret_name = \(name) WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).collect()
    }

    /// Removes every secret name in the group, when the group stops using them.
    func clearSecretNames(groupID: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE memberships SET secret_name = NULL WHERE group_id = \(groupID)",
            logger: logger
        ).collect()
    }

    /// Removes a member, and with them their wishlist.
    func delete(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "DELETE FROM memberships WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).collect()
    }
}
