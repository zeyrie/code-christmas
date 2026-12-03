//
//  CreateDraws.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

/// Exclusions and assignments (spec §5.1, §6.6).
///
/// - An exclusion is stored once per pair, the lower user ID first, and belongs to both
///   memberships, so it goes when either person leaves (spec §5.5).
/// - Each member gives once and receives once in a group. Assignments name memberships too,
///   but without a cascade: a member can only leave a drawn group through repair (plan S7),
///   which rewrites the assignments first. Deleting the group deletes everything at once.
struct CreateDraws: DatabaseMigration {
    var name: String { "0005_create_draws" }

    func apply(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query(
            """
            CREATE TABLE exclusions (
                group_id uuid NOT NULL,
                user_low uuid NOT NULL,
                user_high uuid NOT NULL,
                PRIMARY KEY (group_id, user_low, user_high),
                CHECK (user_low < user_high),
                FOREIGN KEY (group_id, user_low) REFERENCES memberships (group_id, user_id) ON DELETE CASCADE,
                FOREIGN KEY (group_id, user_high) REFERENCES memberships (group_id, user_id) ON DELETE CASCADE
            )
            """,
            logger: logger
        )
        try await connection.query(
            """
            CREATE TABLE assignments (
                id uuid PRIMARY KEY DEFAULT uuidv7(),
                group_id uuid NOT NULL REFERENCES groups (id) ON DELETE CASCADE,
                giver_id uuid NOT NULL,
                receiver_id uuid NOT NULL,
                created_at timestamptz NOT NULL,
                UNIQUE (group_id, giver_id),
                UNIQUE (group_id, receiver_id),
                CHECK (giver_id <> receiver_id),
                FOREIGN KEY (group_id, giver_id) REFERENCES memberships (group_id, user_id),
                FOREIGN KEY (group_id, receiver_id) REFERENCES memberships (group_id, user_id)
            )
            """,
            logger: logger
        )
    }

    func revert(connection: PostgresConnection, logger: Logger) async throws {
        try await connection.query("DROP TABLE assignments, exclusions", logger: logger)
    }
}
