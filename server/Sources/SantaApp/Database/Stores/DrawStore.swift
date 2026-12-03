//
//  DrawStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A pair who mustn't be assigned to each other, lower user ID first.
struct StoredExclusion: Sendable, Hashable {
    let userLow: UUID
    let userHigh: UUID

    /// The pair in stored order, or nil for someone paired with themselves.
    init?(_ first: UUID, _ second: UUID) {
        guard first != second else { return nil }
        (userLow, userHigh) = first.uuidString < second.uuidString ? (first, second) : (second, first)
    }
}

/// Who a member gives to, as their assignment shows it (spec §5.6): no user ID.
struct StoredGiftee: Sendable, Equatable {
    let userID: UUID
    /// Empty only if the giftee somehow has no name; onboarding requires one.
    let displayName: String
    let secretName: String?
}

/// All SQL for `exclusions` and `assignments`.
struct DrawStore: Sendable {
    let logger: Logger

    /// The group's exclusions, in a stable order.
    func exclusions(groupID: UUID, on db: some QueryRunner) async throws -> [StoredExclusion] {
        try await db.run(
            "SELECT user_low, user_high FROM exclusions WHERE group_id = \(groupID) ORDER BY user_low, user_high",
            logger: logger
        ).decode((UUID, UUID).self).collect().compactMap { StoredExclusion($0.0, $0.1) }
    }

    /// Replaces the group's exclusions with `pairs`.
    func replaceExclusions(groupID: UUID, with pairs: Set<StoredExclusion>, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM exclusions WHERE group_id = \(groupID)", logger: logger).collect()
        guard !pairs.isEmpty else { return }
        let ordered = pairs.sorted { ($0.userLow.uuidString, $0.userHigh.uuidString) < ($1.userLow.uuidString, $1.userHigh.uuidString) }
        _ = try await db.run(
            """
            INSERT INTO exclusions (group_id, user_low, user_high)
            SELECT \(groupID), low, high FROM unnest(\(ordered.map(\.userLow))::uuid[], \(ordered.map(\.userHigh))::uuid[]) AS p (low, high)
            """,
            logger: logger
        ).collect()
    }

    /// Records a draw: who gives to whom.
    func insertAssignments(groupID: UUID, giftees: [UUID: UUID], at now: Date, on db: some QueryRunner) async throws {
        let givers = Array(giftees.keys)
        _ = try await db.run(
            """
            INSERT INTO assignments (group_id, giver_id, receiver_id, created_at)
            SELECT \(groupID), giver, receiver, \(now)
            FROM unnest(\(givers)::uuid[], \(givers.map { giftees[$0]! })::uuid[]) AS a (giver, receiver)
            """,
            logger: logger
        ).collect()
    }

    /// Replaces every assignment in the group: after a newcomer is slotted in, or a member
    /// leaves (spec §5.4, §6.4).
    func replaceAssignments(groupID: UUID, giftees: [UUID: UUID], at now: Date, on db: some QueryRunner) async throws {
        try await deleteAssignments(groupID: groupID, on: db)
        try await insertAssignments(groupID: groupID, giftees: giftees, at: now, on: db)
    }

    /// Adds exclusions to the ones the group has.
    func addExclusions(groupID: UUID, _ pairs: Set<StoredExclusion>, on db: some QueryRunner) async throws {
        let ordered = Array(pairs)
        _ = try await db.run(
            """
            INSERT INTO exclusions (group_id, user_low, user_high)
            SELECT \(groupID), low, high FROM unnest(\(ordered.map(\.userLow))::uuid[], \(ordered.map(\.userHigh))::uuid[]) AS p (low, high)
            ON CONFLICT DO NOTHING
            """,
            logger: logger
        ).collect()
    }

    func deleteAssignments(groupID: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM assignments WHERE group_id = \(groupID)", logger: logger).collect()
    }

    /// Who `giverID` gives to, or nil if they have no assignment.
    func giftee(groupID: UUID, giverID: UUID, on db: some QueryRunner) async throws -> StoredGiftee? {
        try await db.run(
            """
            SELECT a.receiver_id, COALESCE(u.display_name, ''), m.secret_name
            FROM assignments a
            JOIN memberships m ON m.group_id = a.group_id AND m.user_id = a.receiver_id
            JOIN users u ON u.id = a.receiver_id
            WHERE a.group_id = \(groupID) AND a.giver_id = \(giverID)
            """,
            logger: logger
        ).decode((UUID, String, String?).self).collect().first.map {
            StoredGiftee(userID: $0.0, displayName: $0.1, secretName: $0.2)
        }
    }

    /// Who gives to `receiverID`, or nil if nobody does.
    func santa(groupID: UUID, receiverID: UUID, on db: some QueryRunner) async throws -> UUID? {
        try await db.run(
            "SELECT giver_id FROM assignments WHERE group_id = \(groupID) AND receiver_id = \(receiverID)",
            logger: logger
        ).decode(UUID.self).collect().first
    }

    /// Every assignment in the group, giver to receiver.
    func assignments(groupID: UUID, on db: some QueryRunner) async throws -> [UUID: UUID] {
        Dictionary(uniqueKeysWithValues: try await db.run(
            "SELECT giver_id, receiver_id FROM assignments WHERE group_id = \(groupID)",
            logger: logger
        ).decode((UUID, UUID).self).collect())
    }
}
