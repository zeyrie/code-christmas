//
//  AppleTokenStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// All SQL for the `apple_tokens` table.
struct AppleTokenStore: Sendable {
    let logger: Logger

    /// Stores `refreshToken` as the user's token, replacing any earlier one.
    func save(userID: UUID, refreshToken: String, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            """
            INSERT INTO apple_tokens (user_id, refresh_token, updated_at)
            VALUES (\(userID), \(refreshToken), \(now))
            ON CONFLICT (user_id) DO UPDATE SET refresh_token = EXCLUDED.refresh_token, updated_at = EXCLUDED.updated_at
            """,
            logger: logger
        ).collect()
    }

    func refreshToken(userID: UUID, on db: some QueryRunner) async throws -> String? {
        try await db.run("SELECT refresh_token FROM apple_tokens WHERE user_id = \(userID)", logger: logger)
            .decode(String.self).collect().first
    }
}
