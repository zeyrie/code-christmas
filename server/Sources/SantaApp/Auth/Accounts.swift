//
//  Accounts.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// A sign-in that a provider has already vouched for: Apple or Google verified the ID
/// token, or the user redeemed a magic link (spec §4.2–4.4).
struct VerifiedIdentity: Sendable {
    let provider: Components.Schemas.AuthProvider
    /// The provider's stable ID for the person (`sub`, or the normalized email for magic links).
    let subject: String
    let email: String?
    let emailVerified: Bool
    /// Only Google, and Apple on the first sign-in, provide one.
    let displayName: String?
}

/// The rules for finding or creating the account behind a verified identity, and signing
/// in (spec §3.4, §4.5). Storage is `UserStore` and `IdentityStore`.
struct Accounts: Sendable {
    let postgres: PostgresClient
    let userStore: UserStore
    let identityStore: IdentityStore
    let sessions: Sessions
    let users: Users
    let timeSource: any TimeSource
    let logger: Logger

    /// How many times resolution is retried when a concurrent sign-in created the same
    /// identity or email first.
    static let resolutionAttempts = 3

    /// Signs in: resolves the account (spec §4.5), refuses suspended users (spec §3.4), and
    /// opens a new session.
    ///
    /// - Throws: `APIError(.accountSuspended)`.
    func signIn(_ identity: VerifiedIdentity) async throws -> Components.Schemas.AuthResponse {
        let (userID, outcome) = try await resolve(identity)
        // The user was resolved just now, in a committed transaction, so the row exists.
        let user = try await userStore.find(id: userID, on: postgres)!
        let metadata: Logger.Metadata = [
            LogKey.userID: .string(userID.wire),
            LogKey.provider: .string(identity.provider.rawValue),
            LogKey.outcome: .string(outcome.rawValue),
        ]
        guard !user.isSuspended else {
            logger.notice(LogMessage.suspendedSignIn, metadata: metadata)
            throw APIError(.accountSuspended)
        }

        let tokens = try await sessions.create(userID: userID)
        logger.info(LogMessage.signedIn, metadata: metadata)
        return Components.Schemas.AuthResponse(tokens: tokens, user: try await users.me(user.profile))
    }

    /// Account resolution and linking (spec §4.5):
    /// 1. A known identity signs in its user.
    /// 2. Otherwise a verified email that matches a user attaches the identity to them.
    /// 3. Otherwise a new user is created. Only a verified email is stored on the user.
    ///
    /// A missing display name is filled in from the provider. Concurrent sign-ins of the same
    /// new identity or email resolve to one user.
    func resolve(_ identity: VerifiedIdentity) async throws -> (userID: UUID, outcome: Resolution) {
        try await resolve(identity, attempt: 1)
    }

    /// Which rule of spec §4.5 found the user.
    enum Resolution: String, Sendable {
        case knownIdentity = "known_identity"
        case linkedByEmail = "linked_by_email"
        case newUser = "new_user"
    }

    private func resolve(_ identity: VerifiedIdentity, attempt: Int) async throws -> (userID: UUID, outcome: Resolution) {
        do {
            return try await resolveOnce(identity)
        } catch where error.isUniqueViolation && attempt < Self.resolutionAttempts {
            // Another sign-in created this identity or email first; try again and find it.
            logger.debug(LogMessage.resolutionRetried, metadata: [
                LogKey.provider: .string(identity.provider.rawValue), LogKey.attempt: "\(attempt + 1)",
            ])
            return try await resolve(identity, attempt: attempt + 1)
        }
    }

    private func resolveOnce(_ identity: VerifiedIdentity) async throws -> (userID: UUID, outcome: Resolution) {
        let email = identity.email.map(ProfileRules.normalizedEmail)
        let verifiedEmail = identity.emailVerified ? email : nil
        let displayName = ProfileRules.providerDisplayName(identity.displayName)
        let now = timeSource.now

        return try await postgres.withTransaction(logger: logger) { connection in
            if let known = try await identityStore.userID(
                provider: identity.provider, subject: identity.subject, on: connection
            ) {
                return (known, .knownIdentity)
            }

            let userID: UUID
            let outcome: Resolution
            if let verifiedEmail, let existing = try await userStore.id(forEmail: verifiedEmail, on: connection) {
                userID = existing
                outcome = .linkedByEmail
                try await userStore.fillMissingDisplayName(userID: existing, with: displayName, on: connection)
            } else {
                userID = try await userStore.create(
                    displayName: displayName, email: verifiedEmail, createdAt: now, on: connection
                )
                outcome = .newUser
            }
            try await identityStore.insert(
                userID: userID,
                provider: identity.provider,
                subject: identity.subject,
                email: email,
                emailVerified: identity.emailVerified,
                createdAt: now,
                on: connection
            )
            return (userID, outcome)
        }
    }
}

extension Error {
    /// The Postgres error behind this one: itself, or what made a transaction fail.
    private var postgresError: PSQLError? {
        (self as? PSQLError) ?? ((self as? PostgresTransactionError)?.closureError as? PSQLError)
    }

    /// Whether this is Postgres's unique-constraint violation, directly or inside a transaction.
    var isUniqueViolation: Bool {
        postgresError?.serverInfo?[.sqlState] == PostgresError.Code.uniqueViolation.raw
    }

    /// Whether this is a unique violation of the named constraint or index.
    func isUniqueViolation(of constraint: String) -> Bool {
        isUniqueViolation && postgresError?.serverInfo?[.constraintName] == constraint
    }
}

/// Names of unique constraints and indexes that the server turns into specific errors.
enum UniqueConstraint {
    static let secretName = "memberships_secret_name"
    static let inviteCode = "groups_invite_code_key"
}
