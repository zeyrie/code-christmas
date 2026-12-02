//
//  IdentityStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// All SQL for the `auth_identities` table.
struct IdentityStore: Sendable {
    let logger: Logger

    /// The user an identity belongs to, if it's known.
    func userID(
        provider: Components.Schemas.AuthProvider,
        subject: String,
        on db: some QueryRunner
    ) async throws -> UUID? {
        try await db.run(
            "SELECT user_id FROM auth_identities WHERE provider = \(provider.rawValue) AND subject = \(subject)",
            logger: logger
        ).decode(UUID.self).collect().first
    }

    /// Attaches an identity to a user. Fails with a unique violation if the identity is
    /// already attached to anyone.
    func insert(
        userID: UUID,
        provider: Components.Schemas.AuthProvider,
        subject: String,
        email: String?,
        emailVerified: Bool,
        createdAt: Date,
        on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            """
            INSERT INTO auth_identities (user_id, provider, subject, email, email_verified, created_at)
            VALUES (\(userID), \(provider.rawValue), \(subject), \(email), \(emailVerified), \(createdAt))
            """,
            logger: logger
        ).collect()
    }

    /// The providers a user can sign in with, in the order they were added.
    func providers(userID: UUID, on db: some QueryRunner) async throws -> [Components.Schemas.AuthProvider] {
        try await db.run(
            "SELECT provider FROM auth_identities WHERE user_id = \(userID) ORDER BY created_at, id",
            logger: logger
        ).decode(String.self).collect().compactMap(Components.Schemas.AuthProvider.init)
    }
}
