//
//  DeviceStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A push token, and whose it is.
struct StoredDevice: Sendable, Equatable {
    enum Platform: String, Sendable {
        case ios
        case android
    }

    let userID: UUID
    let platform: Platform
    let token: String
}

/// All SQL for `devices`. Ending a session deletes its device in `SessionStore`, in the same
/// statement that revokes the session.
struct DeviceStore: Sendable {
    let logger: Logger

    /// Links `token` to the session, replacing the session's previous token. A token linked to
    /// another session moves here.
    func register(
        userID: UUID,
        sessionID: UUID,
        platform: StoredDevice.Platform,
        token: String,
        appVersion: String?,
        at now: Date,
        on db: some QueryRunner
    ) async throws {
        _ = try await db.run(
            "DELETE FROM devices WHERE token = \(token) AND session_id <> \(sessionID)",
            logger: logger
        ).collect()
        _ = try await db.run(
            """
            INSERT INTO devices (user_id, session_id, platform, token, app_version, updated_at)
            VALUES (\(userID), \(sessionID), \(platform.rawValue), \(token), \(appVersion), \(now))
            ON CONFLICT (session_id) DO UPDATE
            SET platform = EXCLUDED.platform, token = EXCLUDED.token, app_version = EXCLUDED.app_version,
                updated_at = EXCLUDED.updated_at
            """,
            logger: logger
        ).collect()
    }

    /// The devices of these users.
    func devices(of userIDs: [UUID], on db: some QueryRunner) async throws -> [StoredDevice] {
        try await db.run(
            "SELECT user_id, platform, token FROM devices WHERE user_id = ANY(\(userIDs)) ORDER BY user_id, token",
            logger: logger
        ).decode((UUID, String, String).self).collect().map {
            StoredDevice(userID: $0.0, platform: StoredDevice.Platform(rawValue: $0.1)!, token: $0.2)
        }
    }

    /// Forgets a token APNs or FCM rejected as invalid.
    func delete(token: String, on db: some QueryRunner) async throws {
        _ = try await db.run("DELETE FROM devices WHERE token = \(token)", logger: logger).collect()
    }

    /// The session's device, for tests and the session manager.
    func device(sessionID: UUID, on db: some QueryRunner) async throws -> StoredDevice? {
        try await db.run(
            "SELECT user_id, platform, token FROM devices WHERE session_id = \(sessionID)",
            logger: logger
        ).decode((UUID, String, String).self).collect().first.map {
            StoredDevice(userID: $0.0, platform: StoredDevice.Platform(rawValue: $0.1)!, token: $0.2)
        }
    }
}
