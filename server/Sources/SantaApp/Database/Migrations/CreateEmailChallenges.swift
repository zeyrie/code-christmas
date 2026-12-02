//
//  CreateEmailChallenges.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Magic-link challenges (spec §4.4): the link token as its SHA-256, the code as its HMAC,
/// and the normalized email and client address that rate limits count by.
struct CreateEmailChallenges: DatabaseMigration {
    var name: String { "0002_create_email_challenges" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE email_challenges (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                email text NOT NULL,
                token_hash bytea NOT NULL UNIQUE,
                code_hmac bytea NOT NULL,
                attempts integer NOT NULL DEFAULT 0,
                client_address text,
                created_at timestamptz NOT NULL,
                expires_at timestamptz NOT NULL,
                consumed_at timestamptz
            )
            """,
            logger: logger
        )
        try await connection.query(
            "CREATE INDEX email_challenges_email_created ON email_challenges (email, created_at)",
            logger: logger
        )
        try await connection.query(
            "CREATE INDEX email_challenges_client_created ON email_challenges (client_address, created_at)",
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE email_challenges", logger: logger)
    }
}
