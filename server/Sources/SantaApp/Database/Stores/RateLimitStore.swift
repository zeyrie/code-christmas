//
//  RateLimitStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// What a rate limit counts.
enum RateLimitScope: String, Sendable {
    /// Invite codes a user looked up that didn't exist (spec §5.3).
    case failedInviteLookup = "failed_invite_lookup"
}

/// All SQL for the `rate_limit_events` table: events counted per scope and key over a window.
struct RateLimitStore: Sendable {
    let logger: Logger

    func record(_ scope: RateLimitScope, key: String, at now: Date, on db: some QueryRunner) async throws {
        _ = try await db.run(
            "INSERT INTO rate_limit_events (scope, key, at) VALUES (\(scope.rawValue), \(key), \(now))",
            logger: logger
        ).collect()
    }

    /// Events for `scope` and `key` after `since`, and when the earliest of them was.
    func count(_ scope: RateLimitScope, key: String, since: Date, on db: some QueryRunner) async throws -> StartCount {
        let row = try await db.run(
            "SELECT count(*), min(at) FROM rate_limit_events WHERE scope = \(scope.rawValue) AND key = \(key) AND at > \(since)",
            logger: logger
        ).decode((Int, Date?).self).collect()[0]
        return StartCount(count: row.0, earliest: row.1)
    }
}
