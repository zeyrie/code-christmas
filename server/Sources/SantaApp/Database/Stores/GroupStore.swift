//
//  GroupStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `groups`.
struct StoredGroup: Sendable, Equatable {
    enum State: String, Sendable {
        case open
        case drawn
    }

    let id: UUID
    let name: String
    let description: String?
    let budgetAmountMinor: Int64?
    let budgetCurrency: String?
    /// `YYYY-MM-DD`.
    let exchangeDate: String
    let secretNames: Bool
    let state: State
    let organizerID: UUID
    let inviteCode: String
    let createdAt: Date
    let drawnAt: Date?
    let lastReminderAt: Date?
}

/// A group as one of its members sees it, with the parts of a `Group` response that come
/// from other tables.
struct GroupForMember: Sendable, Equatable {
    let group: StoredGroup
    let myRole: MemberRole
    let mySecretName: String?
    /// Empty only if the organizer somehow has no name; onboarding requires one.
    let organizerName: String
    let memberCount: Int
    let organizerHasWishlist: Bool
}

/// A group as anyone holding its invite code sees it (spec §5.3).
struct GroupByInvite: Sendable, Equatable {
    let group: StoredGroup
    let organizerName: String
    let memberCount: Int
}

enum MemberRole: String, Sendable {
    case organizer
    case member
}

/// A change to one optional field: leave it, set it, or remove it.
enum FieldChange<Value: Sendable>: Sendable {
    case keep
    case set(Value)
    case clear

    var newValue: Value? {
        if case .set(let value) = self { value } else { nil }
    }

    var clears: Bool {
        if case .clear = self { true } else { false }
    }
}

/// All SQL for the `groups` table.
struct GroupStore: Sendable {
    let logger: Logger

    private static let columns = """
        g.id, g.name, g.description, g.budget_amount_minor, g.budget_currency, g.exchange_date::text,
        g.secret_names, g.state, g.organizer_id, g.invite_code, g.created_at, g.drawn_at, g.last_reminder_at
        """
    private typealias Row = (UUID, String, String?, Int64?, String?, String, Bool, String, UUID, String, Date, Date?, Date?)

    private static func decode(_ row: Row) -> StoredGroup {
        StoredGroup(
            id: row.0, name: row.1, description: row.2, budgetAmountMinor: row.3, budgetCurrency: row.4,
            exchangeDate: row.5, secretNames: row.6, state: StoredGroup.State(rawValue: row.7)!,
            organizerID: row.8, inviteCode: row.9, createdAt: row.10, drawnAt: row.11, lastReminderAt: row.12
        )
    }

    /// Inserts a group. Fails with a unique violation if `inviteCode` is taken.
    func insert(
        name: String,
        description: String?,
        budget: (amountMinor: Int64, currency: String)?,
        exchangeDate: String,
        secretNames: Bool,
        organizerID: UUID,
        inviteCode: String,
        createdAt: Date,
        on db: some QueryRunner
    ) async throws -> UUID {
        try await db.run(
            """
            INSERT INTO groups (name, description, budget_amount_minor, budget_currency, exchange_date,
                                secret_names, organizer_id, invite_code, created_at)
            VALUES (\(name), \(description), \(budget?.amountMinor), \(budget?.currency), \(exchangeDate)::date,
                    \(secretNames), \(organizerID), \(inviteCode), \(createdAt))
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect()[0]
    }

    /// The group, locked until the transaction ends, so changes to it and its members queue
    /// up. Run inside a transaction.
    func lock(id: UUID, on connection: PostgresConnection) async throws -> StoredGroup? {
        try await connection.run(
            "SELECT \(unescaped: Self.columns) FROM groups g WHERE g.id = \(id) FOR UPDATE",
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// Every group `userID` is a member of, locked like `lock(id:on:)`, in ID order so that
    /// two transactions locking several groups can't deadlock.
    func lockAll(forMember userID: UUID, on connection: PostgresConnection) async throws -> [StoredGroup] {
        try await connection.run(
            """
            SELECT \(unescaped: Self.columns) FROM groups g
            WHERE g.id IN (SELECT group_id FROM memberships WHERE user_id = \(userID))
            ORDER BY g.id FOR UPDATE
            """,
            logger: logger
        ).decode(Row.self).collect().map(Self.decode)
    }

    /// Makes `userID` the group's organizer, on the group's side; the membership's role is
    /// `MembershipStore.setRole`.
    func setOrganizer(groupID: UUID, to userID: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run("UPDATE groups SET organizer_id = \(userID) WHERE id = \(groupID)", logger: logger).collect()
    }

    /// The group with this invite code, locked like `lock(id:on:)`.
    func lock(inviteCode: String, on connection: PostgresConnection) async throws -> StoredGroup? {
        try await connection.run(
            "SELECT \(unescaped: Self.columns) FROM groups g WHERE g.invite_code = \(inviteCode) FOR UPDATE",
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// Marks the group drawn at `now`.
    func markDrawn(id: UUID, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE groups SET state = 'drawn', drawn_at = \(now) WHERE id = \(id)",
            logger: logger
        ).collect()
    }

    /// Opens the group again after a draw.
    func markOpen(id: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE groups SET state = 'open', drawn_at = NULL WHERE id = \(id)",
            logger: logger
        ).collect()
    }

    /// The group as the member `userID` sees it, or nil if they aren't a member.
    func find(id: UUID, forMember userID: UUID, on db: some QueryRunner) async throws -> GroupForMember? {
        try await forMember(userID, onlyGroup: id, on: db).first
    }

    /// Every group `userID` is a member of, newest first.
    func list(forMember userID: UUID, on db: some QueryRunner) async throws -> [GroupForMember] {
        try await forMember(userID, onlyGroup: nil, on: db)
    }

    private func forMember(_ userID: UUID, onlyGroup groupID: UUID?, on db: some QueryRunner) async throws -> [GroupForMember] {
        try await db.run(
            """
            SELECT \(unescaped: Self.columns), m.role, m.secret_name, COALESCE(o.display_name, ''),
                   (SELECT count(*) FROM memberships c WHERE c.group_id = g.id),
                   EXISTS (SELECT 1 FROM wishlist_items w WHERE w.group_id = g.id AND w.user_id = g.organizer_id)
            FROM groups g
            JOIN memberships m ON m.group_id = g.id AND m.user_id = \(userID)
            JOIN users o ON o.id = g.organizer_id
            WHERE \(groupID)::uuid IS NULL OR g.id = \(groupID)
            ORDER BY g.created_at DESC, g.id DESC
            """,
            logger: logger
        ).decode((UUID, String, String?, Int64?, String?, String, Bool, String, UUID, String, Date, Date?, Date?,
                  String, String?, String, Int, Bool).self).collect().map { row in
            GroupForMember(
                group: Self.decode((row.0, row.1, row.2, row.3, row.4, row.5, row.6, row.7, row.8, row.9, row.10, row.11, row.12)),
                myRole: MemberRole(rawValue: row.13)!,
                mySecretName: row.14,
                organizerName: row.15,
                memberCount: row.16,
                organizerHasWishlist: row.17
            )
        }
    }

    /// The group with this invite code, as anyone holding the code sees it.
    func find(inviteCode: String, on db: some QueryRunner) async throws -> GroupByInvite? {
        try await db.run(
            """
            SELECT \(unescaped: Self.columns), COALESCE(o.display_name, ''),
                   (SELECT count(*) FROM memberships c WHERE c.group_id = g.id)
            FROM groups g JOIN users o ON o.id = g.organizer_id
            WHERE g.invite_code = \(inviteCode)
            """,
            logger: logger
        ).decode((UUID, String, String?, Int64?, String?, String, Bool, String, UUID, String, Date, Date?, Date?,
                  String, Int).self).collect().first.map { row in
            GroupByInvite(
                group: Self.decode((row.0, row.1, row.2, row.3, row.4, row.5, row.6, row.7, row.8, row.9, row.10, row.11, row.12)),
                organizerName: row.13,
                memberCount: row.14
            )
        }
    }

    /// Writes the changed fields and keeps the rest.
    func update(
        id: UUID,
        name: String?,
        description: FieldChange<String>,
        budget: FieldChange<(amountMinor: Int64, currency: String)>,
        exchangeDate: String?,
        secretNames: Bool?,
        on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            """
            UPDATE groups SET
                name = COALESCE(\(name), name),
                description = CASE WHEN \(description.clears) THEN NULL ELSE COALESCE(\(description.newValue), description) END,
                budget_amount_minor = CASE WHEN \(budget.clears) THEN NULL
                                           ELSE COALESCE(\(budget.newValue?.amountMinor), budget_amount_minor) END,
                budget_currency = CASE WHEN \(budget.clears) THEN NULL
                                       ELSE COALESCE(\(budget.newValue?.currency), budget_currency) END,
                exchange_date = COALESCE(\(exchangeDate)::date, exchange_date),
                secret_names = COALESCE(\(secretNames), secret_names)
            WHERE id = \(id)
            """,
            logger: logger
        ).collect()
    }

    /// Replaces the invite code. Fails with a unique violation if `inviteCode` is taken.
    func replaceInviteCode(groupID: UUID, with inviteCode: String, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE groups SET invite_code = \(inviteCode) WHERE id = \(groupID)",
            logger: logger
        ).collect()
    }

    func recordReminder(groupID: UUID, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE groups SET last_reminder_at = \(now) WHERE id = \(groupID)",
            logger: logger
        ).collect()
    }

    /// Deletes the group with its members and wishlists.
    func delete(id: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM groups WHERE id = \(id)", logger: logger).collect()
    }
}
