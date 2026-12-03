//
//  CreateNotifications.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Push devices, and the timers that batch wishlist notifications (spec §9).
///
/// - A device is one session's push token: each session has at most one, and each token
///   belongs to one session. Ending the session deletes it.
/// - A wishlist notice is one Santa→giftee pair's timers: when the next batched notification
///   is due, and when the last one went out.
struct CreateNotifications: DatabaseMigration {
    var name: String { "0007_create_notifications" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE devices (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
                session_id uuid NOT NULL UNIQUE REFERENCES sessions (id) ON DELETE CASCADE,
                platform text NOT NULL CHECK (platform IN ('ios', 'android')),
                token text NOT NULL UNIQUE,
                app_version text,
                updated_at timestamptz NOT NULL
            )
            """,
            logger: logger
        )
        try await connection.query("CREATE INDEX devices_user ON devices (user_id)", logger: logger)
        try await connection.query(
            """
            CREATE TABLE wishlist_notices (
                group_id uuid NOT NULL REFERENCES groups (id) ON DELETE CASCADE,
                giftee_id uuid NOT NULL,
                santa_id uuid NOT NULL,
                due_at timestamptz,
                last_sent_at timestamptz,
                PRIMARY KEY (group_id, giftee_id, santa_id)
            )
            """,
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE wishlist_notices, devices", logger: logger)
    }
}
