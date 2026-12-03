//
//  CreateAppleTokens.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Apple refresh tokens, kept only to revoke the Apple link when an account is deleted
/// (spec §3.3, §4.2).
///
/// - A user's newest token, with the client ID (bundle ID) it was issued for, which revoking
///   it needs. Stored as Apple issued it: revoking needs it in the clear, and spec §8 decided
///   against field encryption.
/// - A pending revocation outlives the account it came from: it holds the token itself, and is
///   retried until Apple accepts it.
struct CreateAppleTokens: DatabaseMigration {
    var name: String { "0003_create_apple_tokens" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE apple_tokens (
                user_id uuid PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
                refresh_token text NOT NULL,
                client_id text NOT NULL,
                updated_at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
        try await connection.query(
            """
            CREATE TABLE pending_apple_revocations (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                refresh_token text NOT NULL,
                client_id text NOT NULL,
                attempts integer NOT NULL DEFAULT 0,
                next_attempt_at timestamptz NOT NULL,
                created_at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
        try await connection.query(
            "CREATE INDEX pending_apple_revocations_due ON pending_apple_revocations (next_attempt_at)",
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE pending_apple_revocations, apple_tokens", logger: logger)
    }
}
