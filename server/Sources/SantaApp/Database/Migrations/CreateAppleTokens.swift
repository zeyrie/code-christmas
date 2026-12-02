//
//  CreateAppleTokens.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// The newest Apple refresh token per user, kept only to revoke the Apple link when the account
/// is deleted (spec §3.3, §4.2). Stored as Apple issued it: revoking needs it in the clear,
/// and spec §8 decided against field encryption.
struct CreateAppleTokens: DatabaseMigration {
    var name: String { "0003_create_apple_tokens" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE apple_tokens (
                user_id uuid PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
                refresh_token text NOT NULL,
                updated_at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE apple_tokens", logger: logger)
    }
}
