//
//  JoinRequestStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `join_requests`, with the requester's name for the organizer's list.
struct StoredJoinRequest: Sendable, Equatable {
    let userID: UUID
    /// Empty only if the requester somehow has no name; onboarding requires one.
    let displayName: String
    let secretName: String?
    let createdAt: Date
}

/// All SQL for `join_requests`.
struct JoinRequestStore: Sendable {
    let logger: Logger

    func insert(groupID: UUID, userID: UUID, secretName: String?, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            """
            INSERT INTO join_requests (group_id, user_id, secret_name, created_at)
            VALUES (\(groupID), \(userID), \(secretName), \(now))
            """,
            logger: logger
        ).collect()
    }

    func exists(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> Bool {
        try await db.run(
            "SELECT 1 FROM join_requests WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).decode(Int.self).collect().isEmpty == false
    }

    /// The group's pending requests, oldest first.
    func list(groupID: UUID, on db: some QueryRunner) async throws -> [StoredJoinRequest] {
        try await db.run(
            """
            SELECT r.user_id, COALESCE(u.display_name, ''), r.secret_name, r.created_at
            FROM join_requests r JOIN users u ON u.id = r.user_id
            WHERE r.group_id = \(groupID)
            ORDER BY r.created_at, r.user_id
            """,
            logger: logger
        ).decode((UUID, String, String?, Date).self).collect().map {
            StoredJoinRequest(userID: $0.0, displayName: $0.1, secretName: $0.2, createdAt: $0.3)
        }
    }

    func count(groupID: UUID, on db: some QueryRunner) async throws -> Int {
        try await db.run(
            "SELECT count(*) FROM join_requests WHERE group_id = \(groupID)",
            logger: logger
        ).decode(Int.self).collect()[0]
    }

    /// The secret names pending requests hold.
    func secretNames(groupID: UUID, on db: some QueryRunner) async throws -> [String] {
        try await db.run(
            "SELECT secret_name FROM join_requests WHERE group_id = \(groupID) AND secret_name IS NOT NULL",
            logger: logger
        ).decode(String.self).collect()
    }

    /// Deletes a request. False if there was none.
    func delete(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> Bool {
        try await db.run(
            "DELETE FROM join_requests WHERE group_id = \(groupID) AND user_id = \(userID) RETURNING 1",
            logger: logger
        ).decode(Int.self).collect().isEmpty == false
    }
}
