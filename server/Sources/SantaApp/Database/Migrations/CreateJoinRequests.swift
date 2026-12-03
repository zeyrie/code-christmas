//
//  CreateJoinRequests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Requests to join a drawn group, waiting for the organizer (spec §5.4). A secret name is
/// unique across members and pending requests together; the database can only enforce it
/// within each table, so the server checks both with the group locked (spec §5.6).
struct CreateJoinRequests: DatabaseMigration {
    var name: String { "0006_create_join_requests" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE join_requests (
                group_id uuid NOT NULL REFERENCES groups (id) ON DELETE CASCADE,
                user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
                secret_name text,
                created_at timestamptz NOT NULL,
                PRIMARY KEY (group_id, user_id)
            )
            """,
            logger: logger
        )
        try await connection.query(
            """
            CREATE UNIQUE INDEX join_requests_secret_name ON join_requests (group_id, lower(secret_name))
            WHERE secret_name IS NOT NULL
            """,
            logger: logger
        )
        // Deleting a user cascades to their requests; the primary key leads with the group.
        try await connection.query("CREATE INDEX join_requests_user ON join_requests (user_id)", logger: logger)
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE join_requests", logger: logger)
    }
}
