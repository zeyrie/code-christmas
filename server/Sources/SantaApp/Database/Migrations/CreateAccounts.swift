//
//  CreateAccounts.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Users, their sign-in identities, and sessions (spec §3.1, §4.1).
///
/// A session is one sign-in on one device and keeps its ID for its whole life, which is
/// the `sid` in access tokens. Each refresh replaces `refresh_token_hash` and keeps the old
/// hash in `retired_refresh_tokens`, so a reused token can be recognised (spec §4.1).
struct CreateAccounts: DatabaseMigration {
    var name: String { "0001_create_accounts" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE users (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                display_name text,
                email text UNIQUE,
                accepted_terms_version integer,
                created_at timestamptz NOT NULL,
                suspended_at timestamptz
            )
            """,
            logger: logger
        )
        try await connection.query(
            """
            CREATE TABLE auth_identities (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
                provider text NOT NULL CHECK (provider IN ('apple', 'google', 'email')),
                subject text NOT NULL,
                email text,
                email_verified boolean NOT NULL,
                created_at timestamptz NOT NULL,
                UNIQUE (provider, subject)
            )
            """,
            logger: logger
        )
        try await connection.query("CREATE INDEX auth_identities_user_id ON auth_identities (user_id)", logger: logger)
        try await connection.query(
            """
            CREATE TABLE sessions (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
                refresh_token_hash bytea NOT NULL UNIQUE,
                created_at timestamptz NOT NULL,
                last_used_at timestamptz NOT NULL,
                expires_at timestamptz NOT NULL,
                revoked_at timestamptz
            )
            """,
            logger: logger
        )
        try await connection.query("CREATE INDEX sessions_user_id ON sessions (user_id)", logger: logger)
        try await connection.query(
            """
            CREATE TABLE retired_refresh_tokens (
                token_hash bytea PRIMARY KEY,
                session_id uuid NOT NULL REFERENCES sessions (id) ON DELETE CASCADE,
                retired_at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
        // Deleting a session (with its user) cascades to its retired tokens.
        try await connection.query(
            "CREATE INDEX retired_refresh_tokens_session ON retired_refresh_tokens (session_id)",
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE retired_refresh_tokens, sessions, auth_identities, users", logger: logger)
    }
}
