//
//  UserStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `users`.
struct StoredUser: Sendable, Equatable {
    let profile: UserProfile
    let suspendedAt: Date?

    var isSuspended: Bool { suspendedAt != nil }
}

/// All SQL for the `users` table. Holds no rules: callers decide what to write.
struct UserStore: Sendable {
    let logger: Logger

    /// The columns `decode` reads, in order, for a `users` table aliased `alias`.
    static func columns(alias: String) -> String {
        ["id", "display_name", "email", "accepted_terms_version", "suspended_at"]
            .map { "\(alias).\($0)" }
            .joined(separator: ", ")
    }

    typealias Row = (UUID, String?, String?, Int?, Date?)

    static func decode(_ row: Row) -> StoredUser {
        StoredUser(
            profile: UserProfile(id: row.0, displayName: row.1, email: row.2, acceptedTermsVersion: row.3),
            suspendedAt: row.4
        )
    }

    func find(id: UUID, on db: some QueryRunner) async throws -> StoredUser? {
        try await db.run(
            "SELECT \(unescaped: Self.columns(alias: "u")) FROM users u WHERE u.id = \(id)",
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// The user whose stored email is exactly `email`. Callers pass it normalized.
    func id(forEmail email: String, on db: some QueryRunner) async throws -> UUID? {
        try await db.run("SELECT id FROM users WHERE email = \(email)", logger: logger)
            .decode(UUID.self).collect().first
    }

    /// Inserts a user. Fails with a unique violation if `email` already belongs to someone.
    func create(displayName: String?, email: String?, createdAt: Date, on db: some QueryRunner) async throws -> UUID {
        try await db.run(
            """
            INSERT INTO users (display_name, email, created_at)
            VALUES (\(displayName), \(email), \(createdAt))
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect()[0]
    }

    /// Sets the display name only if the user has none.
    func fillMissingDisplayName(userID: UUID, with name: String?, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "UPDATE users SET display_name = COALESCE(display_name, \(name)) WHERE id = \(userID)",
            logger: logger
        ).collect()
    }

    /// Writes the fields that aren't nil and keeps the rest. Returns the updated user, or
    /// nil if there is no such user.
    func updateProfile(
        userID: UUID,
        displayName: String?,
        acceptedTermsVersion: Int?,
        on db: some QueryRunner
    ) async throws -> StoredUser? {
        try await db.run(
            """
            UPDATE users u
            SET display_name = COALESCE(\(displayName), u.display_name),
                accepted_terms_version = COALESCE(\(acceptedTermsVersion), u.accepted_terms_version)
            WHERE u.id = \(userID)
            RETURNING \(unescaped: Self.columns(alias: "u"))
            """,
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// Deletes the user. Their identities, sessions, devices, memberships, wishlists, join
    /// requests and Apple token go with them; groups they organize must have a new organizer first.
    func delete(userID: UUID, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM users WHERE id = \(userID)", logger: logger).collect()
    }
}
