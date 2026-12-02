//
//  EmailChallengeStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `email_challenges`.
struct StoredChallenge: Sendable, Equatable {
    let id: UUID
    let email: String
    let codeHMAC: Data
    let attempts: Int
}

/// How many sign-ins were started in a window, and when the earliest of them was.
struct StartCount: Sendable, Equatable {
    let count: Int
    let earliest: Date?
}

/// All SQL for the `email_challenges` table.
struct EmailChallengeStore: Sendable {
    let logger: Logger

    private static let columns = "id, email, code_hmac, attempts"
    private typealias Row = (UUID, String, Data, Int)

    private static func decode(_ row: Row) -> StoredChallenge {
        StoredChallenge(id: row.0, email: row.1, codeHMAC: row.2, attempts: row.3)
    }

    /// Holds a lock on `email` until the transaction ends, so starts for one address run one at
    /// a time and its rate limit is exact. Run inside a transaction.
    func lock(email: String, on connection: PostgresConnection) async throws {
        _ = try await connection.run(
            "SELECT pg_advisory_xact_lock(hashtextextended(\(email), 0))",
            logger: logger
        ).collect()
    }

    /// Challenges created for `email` since `since`.
    func starts(email: String, since: Date, on db: some QueryRunner) async throws -> StartCount {
        let row = try await db.run(
            "SELECT count(*), min(created_at) FROM email_challenges WHERE email = \(email) AND created_at > \(since)",
            logger: logger
        ).decode((Int, Date?).self).collect()[0]
        return StartCount(count: row.0, earliest: row.1)
    }

    /// Challenges created from `clientAddress` since `since`.
    func starts(clientAddress: String, since: Date, on db: some QueryRunner) async throws -> StartCount {
        let row = try await db.run(
            """
            SELECT count(*), min(created_at) FROM email_challenges
            WHERE client_address = \(clientAddress) AND created_at > \(since)
            """,
            logger: logger
        ).decode((Int, Date?).self).collect()[0]
        return StartCount(count: row.0, earliest: row.1)
    }

    /// Marks every unused challenge for `email` as used, so only a newer one can work.
    func consumeUnused(email: String, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE email_challenges SET consumed_at = \(now) WHERE email = \(email) AND consumed_at IS NULL",
            logger: logger
        ).collect()
    }

    func insert(
        email: String,
        tokenHash: Data,
        codeHMAC: Data,
        clientAddress: String?,
        createdAt: Date,
        expiresAt: Date,
        on db: some QueryRunner
    ) async throws -> UUID {
        try await db.run(
            """
            INSERT INTO email_challenges (email, token_hash, code_hmac, client_address, created_at, expires_at)
            VALUES (\(email), \(tokenHash), \(codeHMAC), \(clientAddress), \(createdAt), \(expiresAt))
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect()[0]
    }

    /// The unused, unexpired challenge whose link token has this hash, locked until the
    /// transaction ends. Run inside a transaction.
    func lockLive(tokenHash: Data, at now: Date, on connection: PostgresConnection) async throws -> StoredChallenge? {
        try await connection.run(
            """
            SELECT \(unescaped: Self.columns) FROM email_challenges
            WHERE token_hash = \(tokenHash) AND consumed_at IS NULL AND expires_at > \(now)
            FOR UPDATE
            """,
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// The newest unused, unexpired challenge for `email`, locked until the transaction ends.
    /// Run inside a transaction.
    func lockLive(email: String, at now: Date, on connection: PostgresConnection) async throws -> StoredChallenge? {
        try await connection.run(
            """
            SELECT \(unescaped: Self.columns) FROM email_challenges
            WHERE email = \(email) AND consumed_at IS NULL AND expires_at > \(now)
            ORDER BY created_at DESC, id DESC
            LIMIT 1
            FOR UPDATE
            """,
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// Counts a wrong code. Returns the attempts so far.
    func recordWrongCode(challengeID: UUID, on db: some QueryRunner) async throws -> Int {
        try await db.run(
            "UPDATE email_challenges SET attempts = attempts + 1 WHERE id = \(challengeID) RETURNING attempts",
            logger: logger
        ).decode(Int.self).collect()[0]
    }

    func consume(challengeID: UUID, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE email_challenges SET consumed_at = \(now) WHERE id = \(challengeID)",
            logger: logger
        ).collect()
    }
}
