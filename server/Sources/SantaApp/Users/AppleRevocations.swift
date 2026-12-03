//
//  AppleRevocations.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Jobs
import Logging
import PostgresNIO

/// Revoking deleted accounts' Apple links (spec §3.3): tried as soon as the deletion has
/// committed, then retried in the background, 1 minute after a failure, doubling, at most 6
/// hours apart, until Apple accepts it or says the token is already invalid.
struct AppleRevocations: Sendable {
    let postgres: PostgresClient
    let store: AppleTokenStore
    /// Nil when Apple isn't configured: revocations wait until it is.
    let revoker: (any AppleTokenRevoker)?
    /// The client ID for tokens stored before client IDs were: the configured bundle ID.
    let fallbackClientID: String?
    let timeSource: any TimeSource
    let logger: Logger

    static let firstRetryDelay: TimeInterval = 60
    static let maximumRetryDelay: TimeInterval = 6 * 60 * 60
    /// A revocation still pending after this long is logged at `error` so the operator can follow up.
    static let overdueAfter: TimeInterval = 7 * 24 * 60 * 60
    /// Revocations handled per background run; the rest wait for the next minute.
    static let batchSize = 50

    /// The delay before attempt `attempts + 1`, after `attempts` failures.
    static func delay(afterFailures attempts: Int) -> TimeInterval {
        min(firstRetryDelay * pow(2, Double(attempts - 1)), maximumRetryDelay)
    }

    /// Tries the pending revocation `id` now, if it's still pending.
    func attempt(_ id: UUID) async throws {
        try await postgres.withTransaction(logger: logger) { connection in
            guard let pending = try await store.lockPending(id: id, on: connection) else { return }
            try await attempt(pending, on: connection)
        }
    }

    /// Tries every revocation that's due: the background job, every minute.
    func retryDue() async throws {
        try await postgres.withTransaction(logger: logger) { connection in
            for pending in try await store.lockDue(at: timeSource.now, limit: Self.batchSize, on: connection) {
                try await attempt(pending, on: connection)
            }
        }
    }

    private func attempt(_ pending: PendingAppleRevocation, on connection: PostgresConnection) async throws {
        guard let revoker else { return }
        let now = timeSource.now
        do {
            guard let clientID = pending.token.clientID ?? fallbackClientID else { throw RevocationError.noClientID }
            let result = try await revoker.revoke(refreshToken: pending.token.refreshToken, clientID: clientID)
            try await store.deletePending(id: pending.id, on: connection)
            logger.info(result == .revoked ? LogMessage.appleRevoked : LogMessage.appleTokenAlreadyInvalid)
        } catch {
            let attempts = pending.attempts + 1
            try await store.reschedule(
                id: pending.id, attempts: attempts, nextAttemptAt: now.addingTimeInterval(Self.delay(afterFailures: attempts)), on: connection
            )
            let metadata: Logger.Metadata = [LogKey.attempt: "\(attempts)", LogKey.error: "\(String(reflecting: error))"]
            if now.timeIntervalSince(pending.createdAt) > Self.overdueAfter {
                logger.error(LogMessage.appleRevocationOverdue, metadata: metadata)
            } else {
                logger.warning(LogMessage.appleRevocationFailed, metadata: metadata)
            }
        }
    }

    enum RevocationError: Error {
        /// Neither the token nor the configuration names a client ID.
        case noClientID
    }
}

/// The background run that retries due revocations.
struct AppleRevocationJob: JobParameters {
    static let jobName = "apple-revocations"
}
