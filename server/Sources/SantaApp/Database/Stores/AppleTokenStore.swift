//
//  AppleTokenStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// An Apple refresh token, and the client ID (bundle ID) it was issued for.
struct StoredAppleToken: Sendable, Equatable {
    let refreshToken: String
    /// Nil for tokens stored before client IDs were (migration 0008).
    let clientID: String?
}

/// A revocation still to do after an account is gone (spec §3.3).
struct PendingAppleRevocation: Sendable, Equatable {
    let id: UUID
    let token: StoredAppleToken
    let attempts: Int
    let createdAt: Date
}

/// All SQL for `apple_tokens` and `pending_apple_revocations`.
struct AppleTokenStore: Sendable {
    let logger: Logger

    /// Stores `refreshToken` as the user's token, replacing any earlier one.
    func save(userID: UUID, refreshToken: String, clientID: String, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            """
            INSERT INTO apple_tokens (user_id, refresh_token, client_id, updated_at)
            VALUES (\(userID), \(refreshToken), \(clientID), \(now))
            ON CONFLICT (user_id) DO UPDATE
            SET refresh_token = EXCLUDED.refresh_token, client_id = EXCLUDED.client_id, updated_at = EXCLUDED.updated_at
            """,
            logger: logger
        ).collect()
    }

    func token(userID: UUID, on db: some QueryRunner) async throws -> StoredAppleToken? {
        try await db.run("SELECT refresh_token, client_id FROM apple_tokens WHERE user_id = \(userID)", logger: logger)
            .decode((String, String?).self).collect().first.map { StoredAppleToken(refreshToken: $0.0, clientID: $0.1) }
    }

    // MARK: Pending revocations

    /// Records a revocation to do, due at once. Returns its ID.
    func addPending(_ token: StoredAppleToken, at now: Date, on db: some QueryRunner) async throws -> UUID {
        try await db.run(
            """
            INSERT INTO pending_apple_revocations (refresh_token, client_id, next_attempt_at, created_at)
            VALUES (\(token.refreshToken), \(token.clientID), \(now), \(now))
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect()[0]
    }

    /// The revocations due by `now`, locked until the transaction ends; ones another worker
    /// holds are skipped.
    func lockDue(at now: Date, limit: Int, on connection: PostgresConnection) async throws -> [PendingAppleRevocation] {
        try await connection.run(
            """
            SELECT id, refresh_token, client_id, attempts, created_at FROM pending_apple_revocations
            WHERE next_attempt_at <= \(now) ORDER BY next_attempt_at LIMIT \(limit)
            FOR UPDATE SKIP LOCKED
            """,
            logger: logger
        ).decode((UUID, String, String?, Int, Date).self).collect().map {
            PendingAppleRevocation(id: $0.0, token: StoredAppleToken(refreshToken: $0.1, clientID: $0.2), attempts: $0.3, createdAt: $0.4)
        }
    }

    /// The revocation, locked, if it's still pending.
    func lockPending(id: UUID, on connection: PostgresConnection) async throws -> PendingAppleRevocation? {
        try await connection.run(
            """
            SELECT id, refresh_token, client_id, attempts, created_at FROM pending_apple_revocations
            WHERE id = \(id) FOR UPDATE SKIP LOCKED
            """,
            logger: logger
        ).decode((UUID, String, String?, Int, Date).self).collect().first.map {
            PendingAppleRevocation(id: $0.0, token: StoredAppleToken(refreshToken: $0.1, clientID: $0.2), attempts: $0.3, createdAt: $0.4)
        }
    }

    func reschedule(id: UUID, attempts: Int, nextAttemptAt: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE pending_apple_revocations SET attempts = \(attempts), next_attempt_at = \(nextAttemptAt) WHERE id = \(id)",
            logger: logger
        ).collect()
    }

    func deletePending(id: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM pending_apple_revocations WHERE id = \(id)", logger: logger).collect()
    }

    func refreshToken(userID: UUID, on db: some QueryRunner) async throws -> String? {
        try await db.run("SELECT refresh_token FROM apple_tokens WHERE user_id = \(userID)", logger: logger)
            .decode(String.self).collect().first
    }
}
