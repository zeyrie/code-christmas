//
//  Sessions.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The caller of an authenticated request: their session, checked against the database on
/// every request (spec §4.1), and their current profile.
struct AuthenticatedUser: Sendable, Equatable {
    let sessionID: UUID
    let user: UserProfile
}

/// The rules for sessions and their token pairs (spec §3.4, §4.1). Storage is `SessionStore`.
struct Sessions: Sendable {
    let postgres: PostgresClient
    let store: SessionStore
    let tokens: AccessTokens
    let timeSource: any TimeSource
    let logger: Logger

    /// Opens a session for a user who has just signed in.
    func create(userID: UUID) async throws -> Components.Schemas.TokenPair {
        let refreshToken = RefreshToken.generate()
        let now = timeSource.now
        let sessionID = try await store.insert(
            userID: userID,
            refreshTokenHash: refreshToken.hash,
            createdAt: now,
            expiresAt: now.addingTimeInterval(AuthRules.refreshTokenLifetime),
            on: postgres
        )
        logger.info(LogMessage.sessionCreated, metadata: [
            LogKey.userID: .string(userID.wire), LogKey.sessionID: .string(sessionID.wire),
        ])
        return try await tokenPair(userID: userID, sessionID: sessionID, refreshToken: refreshToken)
    }

    /// Why a refresh was turned down, for the log.
    enum RefreshRejection: String {
        /// Never issued, or from a session that no longer exists.
        case unknown
        case revoked
        case expired
    }

    /// What happened to a presented refresh token. Decided inside a transaction, which must
    /// commit before the caller is told, so that a revocation sticks.
    private enum RefreshOutcome {
        case rotated(userID: UUID, sessionID: UUID, refreshToken: RefreshToken)
        case suspended(userID: UUID)
        case reused(sessionID: UUID)
        case rejected(RefreshRejection, sessionID: UUID?)
    }

    /// Rotates a refresh token (spec §4.1): the presented token stops working at once and a new
    /// pair is returned. Expiry slides to 30 days from now.
    ///
    /// - A token that was already rotated is a reuse: its whole session is revoked.
    /// - A suspended user's sessions are all revoked (spec §3.4).
    /// - Throws: `APIError(.unauthenticated)`, or `APIError(.accountSuspended)`.
    func refresh(_ presented: String) async throws -> Components.Schemas.TokenPair {
        let presentedHash = RefreshToken.hash(presented)
        let now = timeSource.now
        let outcome: RefreshOutcome = try await postgres.withTransaction(logger: logger) { connection in
            guard let (session, user) = try await store.lockByCurrentToken(hash: presentedHash, on: connection) else {
                // Not a current token. If it's a retired one, it's being reused.
                guard let reused = try await store.revokeSession(withRetiredToken: presentedHash, at: now, on: connection)
                else { return .rejected(.unknown, sessionID: nil) }
                return .reused(sessionID: reused)
            }
            if user.isSuspended {
                try await store.revokeAll(userID: user.profile.id, at: now, on: connection)
                return .suspended(userID: user.profile.id)
            }
            guard session.isUsable(at: now) else {
                return .rejected(session.revokedAt != nil ? .revoked : .expired, sessionID: session.id)
            }

            let next = RefreshToken.generate()
            try await store.rotateToken(
                sessionID: session.id,
                from: presentedHash,
                to: next.hash,
                usedAt: now,
                expiresAt: now.addingTimeInterval(AuthRules.refreshTokenLifetime),
                on: connection
            )
            return .rotated(userID: session.userID, sessionID: session.id, refreshToken: next)
        }

        switch outcome {
        case .rotated(let userID, let sessionID, let refreshToken):
            logger.debug(LogMessage.refreshTokenRotated, metadata: [
                LogKey.userID: .string(userID.wire), LogKey.sessionID: .string(sessionID.wire),
            ])
            return try await tokenPair(userID: userID, sessionID: sessionID, refreshToken: refreshToken)
        case .suspended(let userID):
            logger.notice(LogMessage.suspendedRefresh, metadata: [LogKey.userID: .string(userID.wire)])
            throw APIError(.accountSuspended)
        case .reused(let sessionID):
            // A stolen token, or a client that retried a refresh it had already made.
            logger.warning(LogMessage.refreshTokenReused, metadata: [LogKey.sessionID: .string(sessionID.wire)])
            throw APIError(.unauthenticated)
        case .rejected(let reason, let sessionID):
            var metadata: Logger.Metadata = [LogKey.reason: .string(reason.rawValue)]
            if let sessionID { metadata[LogKey.sessionID] = .string(sessionID.wire) }
            logger.info(LogMessage.refreshRejected, metadata: metadata)
            throw APIError(.unauthenticated)
        }
    }

    /// Revokes one session (spec §4.1.1). Other sessions are untouched.
    func revoke(sessionID: UUID) async throws {
        try await store.revoke(sessionID: sessionID, at: timeSource.now, on: postgres)
        logger.info(LogMessage.sessionRevoked, metadata: [LogKey.sessionID: .string(sessionID.wire)])
    }

    /// Checks an access token's session against the database (spec §4.1).
    ///
    /// - Throws: `APIError(.accountSuspended)` if the user is suspended, otherwise
    ///   `APIError(.unauthenticated)` if the session is gone, revoked or expired, or the user
    ///   was deleted.
    func authenticate(_ token: VerifiedAccessToken) async throws -> AuthenticatedUser {
        guard let (session, user) = try await store.findWithUser(
            sessionID: token.sessionID, userID: token.userID, on: postgres
        ) else { throw refuse(.unknown, token) }
        // Suspension is checked first: suspending revokes the user's sessions, and their
        // requests should still say why (spec §3.4).
        guard !user.isSuspended else { throw refuse(.suspended, token) }
        guard session.isUsable(at: timeSource.now) else {
            throw refuse(session.revokedAt != nil ? .revoked : .expired, token)
        }
        return AuthenticatedUser(sessionID: session.id, user: user.profile)
    }

    /// Why a valid access token's session didn't pass, for the log.
    enum SessionRefusal: String {
        /// The session or the user no longer exists.
        case unknown
        case suspended
        case revoked
        case expired
    }

    /// Logs a refused session check and returns the error to throw.
    private func refuse(_ refusal: SessionRefusal, _ token: VerifiedAccessToken) -> APIError {
        logger.log(
            level: refusal == .suspended ? .notice : .debug,
            LogMessage.sessionCheckFailed,
            metadata: [
                LogKey.reason: .string(refusal.rawValue),
                LogKey.userID: .string(token.userID.wire),
                LogKey.sessionID: .string(token.sessionID.wire),
            ]
        )
        return APIError(refusal == .suspended ? .accountSuspended : .unauthenticated)
    }

    private func tokenPair(userID: UUID, sessionID: UUID, refreshToken: RefreshToken) async throws
        -> Components.Schemas.TokenPair
    {
        Components.Schemas.TokenPair(
            accessToken: try await tokens.issue(userID: userID, sessionID: sessionID),
            refreshToken: refreshToken.value,
            accessTokenExpiresIn: Int(AuthRules.accessTokenLifetime)
        )
    }
}
