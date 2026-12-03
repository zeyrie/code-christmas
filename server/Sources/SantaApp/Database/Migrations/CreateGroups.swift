//
//  CreateGroups.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Groups, their members and wishlists (spec §5.1), and the events that rate limits count.
///
/// - A membership is a user in a group; wishlist items belong to a membership, so leaving a
///   group deletes the wishlist with it (spec §5.5).
/// - Secret names are unique per group ignoring case (spec §5.6).
/// - A group's organizer can't be deleted as a user while they organize it; account deletion
///   moves ownership first (spec §3.3).
struct CreateGroups: DatabaseMigration {
    var name: String { "0004_create_groups" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE groups (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                name text NOT NULL,
                description text,
                budget_amount_minor bigint CHECK (budget_amount_minor >= 0),
                budget_currency text,
                exchange_date date NOT NULL,
                secret_names boolean NOT NULL,
                state text NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'drawn')),
                organizer_id uuid NOT NULL REFERENCES users (id),
                invite_code text NOT NULL UNIQUE,
                created_at timestamptz NOT NULL,
                drawn_at timestamptz,
                last_reminder_at timestamptz,
                CHECK ((budget_amount_minor IS NULL) = (budget_currency IS NULL))
            )
            """,
            logger: logger
        )
        // Deleting a user checks they organize no group.
        try await connection.query("CREATE INDEX groups_organizer ON groups (organizer_id)", logger: logger)
        try await connection.query(
            """
            CREATE TABLE memberships (
                group_id uuid NOT NULL REFERENCES groups (id) ON DELETE CASCADE,
                user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
                role text NOT NULL CHECK (role IN ('organizer', 'member')),
                secret_name text,
                joined_at timestamptz NOT NULL,
                PRIMARY KEY (group_id, user_id)
            )
            """,
            logger: logger
        )
        try await connection.query(
            """
            CREATE UNIQUE INDEX memberships_secret_name ON memberships (group_id, lower(secret_name))
            WHERE secret_name IS NOT NULL
            """,
            logger: logger
        )
        try await connection.query("CREATE INDEX memberships_user ON memberships (user_id)", logger: logger)
        try await connection.query(
            """
            CREATE TABLE wishlist_items (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                group_id uuid NOT NULL,
                user_id uuid NOT NULL,
                title text NOT NULL,
                url text,
                note text,
                created_at timestamptz NOT NULL,
                updated_at timestamptz NOT NULL,
                FOREIGN KEY (group_id, user_id) REFERENCES memberships (group_id, user_id) ON DELETE CASCADE
            )
            """,
            logger: logger
        )
        try await connection.query(
            "CREATE INDEX wishlist_items_owner ON wishlist_items (group_id, user_id, created_at)",
            logger: logger
        )
        try await connection.query(
            """
            CREATE TABLE rate_limit_events (
                scope text NOT NULL,
                key text NOT NULL,
                at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
        try await connection.query(
            "CREATE INDEX rate_limit_events_lookup ON rate_limit_events (scope, key, at)",
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE rate_limit_events, wishlist_items, memberships, groups", logger: logger)
    }
}
