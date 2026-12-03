//
//  CreateAppleRevocations.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Revoking the Apple link on account deletion (spec §3.3).
///
/// - An Apple token remembers the client ID (bundle ID) it was issued for, which revoking it
///   needs. Tokens stored before this have none; the configured bundle ID stands in.
/// - A pending revocation outlives the account it came from: it holds the token itself, and
///   is retried until Apple accepts it.
struct CreateAppleRevocations: DatabaseMigration {
    var name: String { "0008_create_apple_revocations" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("ALTER TABLE apple_tokens ADD COLUMN client_id text", logger: logger)
        try await connection.query(
            """
            CREATE TABLE pending_apple_revocations (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                refresh_token text NOT NULL,
                client_id text,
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
        try await connection.query("DROP TABLE pending_apple_revocations", logger: logger)
        try await connection.query("ALTER TABLE apple_tokens DROP COLUMN client_id", logger: logger)
    }
}
