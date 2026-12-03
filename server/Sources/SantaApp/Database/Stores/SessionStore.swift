//
//  SessionStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `sessions`.
struct StoredSession: Sendable, Equatable {
    let id: UUID
    let userID: UUID
    let expiresAt: Date
    let revokedAt: Date?

    /// Not revoked, and not past its expiry (spec §4.1).
    func isUsable(at now: Date) -> Bool {
        revokedAt == nil && now < expiresAt
    }
}

/// All SQL for the `sessions` and `retired_refresh_tokens` tables.
struct SessionStore: Sendable {
    let logger: Logger

    private static let columns = "s.id, s.user_id, s.expires_at, s.revoked_at"
    private typealias Row = (UUID, UUID, Date, Date?)

    private static func decode(_ row: Row) -> StoredSession {
        StoredSession(id: row.0, userID: row.1, expiresAt: row.2, revokedAt: row.3)
    }

    /// A session row joined with its user: `columns`, then `UserStore.columns(alias: "u")`.
    private typealias JoinedRow = (UUID, UUID, Date, Date?, UUID, String?, String?, Int?, Date?)

    private static func decodeJoined(_ row: JoinedRow) -> (session: StoredSession, user: StoredUser) {
        (decode((row.0, row.1, row.2, row.3)), UserStore.decode((row.4, row.5, row.6, row.7, row.8)))
    }

    /// Opens a session. `refreshTokenHash` must not be in use.
    func insert(
        userID: UUID,
        refreshTokenHash: Data,
        createdAt: Date,
        expiresAt: Date,
        on db: some QueryRunner
    ) async throws -> UUID {
        try await db.run(
            """
            INSERT INTO sessions (user_id, refresh_token_hash, created_at, last_used_at, expires_at)
            VALUES (\(userID), \(refreshTokenHash), \(createdAt), \(createdAt), \(expiresAt))
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect()[0]
    }

    /// The session whose current refresh token has this hash, with its user and whether
    /// they're suspended, locked until the transaction ends so concurrent refreshes queue up.
    /// Run inside a transaction.
    func lockByCurrentToken(
        hash: Data,
        on connection: PostgresConnection
    ) async throws -> (session: StoredSession, user: StoredUser)? {
        try await connection.run(
            """
            SELECT \(unescaped: Self.columns), \(unescaped: UserStore.columns(alias: "u"))
            FROM sessions s JOIN users u ON u.id = s.user_id
            WHERE s.refresh_token_hash = \(hash)
            FOR UPDATE OF s
            """,
            logger: logger
        ).decode(JoinedRow.self).collect().first.map(Self.decodeJoined)
    }

    /// A session with its user, for checking an access token.
    func findWithUser(
        sessionID: UUID,
        userID: UUID,
        on db: some QueryRunner
    ) async throws -> (session: StoredSession, user: StoredUser)? {
        try await db.run(
            """
            SELECT \(unescaped: Self.columns), \(unescaped: UserStore.columns(alias: "u"))
            FROM sessions s JOIN users u ON u.id = s.user_id
            WHERE s.id = \(sessionID) AND s.user_id = \(userID)
            """,
            logger: logger
        ).decode(JoinedRow.self).collect().first.map(Self.decodeJoined)
    }

    /// Replaces the session's refresh token, keeping the old hash as retired, and records the use.
    func rotateToken(
        sessionID: UUID,
        from oldHash: Data,
        to newHash: Data,
        usedAt: Date,
        expiresAt: Date,
        on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            """
            INSERT INTO retired_refresh_tokens (token_hash, session_id, retired_at)
            VALUES (\(oldHash), \(sessionID), \(usedAt))
            """,
            logger: logger
        ).collect()
        _ = try await db.run(
            """
            UPDATE sessions
            SET refresh_token_hash = \(newHash), last_used_at = \(usedAt), expires_at = \(expiresAt)
            WHERE id = \(sessionID)
            """,
            logger: logger
        ).collect()
    }

    /// The session that once had this refresh token, revoked now unless it already was.
    /// Returns nil if no session ever had it.
    @discardableResult
    func revokeSession(withRetiredToken hash: Data, at now: Date, on db: some QueryRunner) async throws -> UUID? {
        let sessionID = try await db.run(
            "SELECT session_id FROM retired_refresh_tokens WHERE token_hash = \(hash)",
            logger: logger
        ).decode(UUID.self).collect().first
        guard let sessionID else { return nil }
        try await revoke(sessionID: sessionID, at: now, on: db)
        return sessionID
    }

    /// Revokes one session, and deletes its push token (spec §9). An already revoked session
    /// keeps its original revocation time.
    func revoke(sessionID: UUID, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            """
            WITH revoked AS (
                UPDATE sessions SET revoked_at = \(now) WHERE id = \(sessionID) AND revoked_at IS NULL RETURNING id
            )
            DELETE FROM devices WHERE session_id = \(sessionID)
            """,
            logger: logger
        ).collect()
    }

    /// Revokes every open session of a user, and deletes their push tokens.
    func revokeAll(userID: UUID, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            """
            WITH revoked AS (
                UPDATE sessions SET revoked_at = \(now) WHERE user_id = \(userID) AND revoked_at IS NULL RETURNING id
            )
            DELETE FROM devices WHERE user_id = \(userID)
            """,
            logger: logger
        ).collect()
    }
}
