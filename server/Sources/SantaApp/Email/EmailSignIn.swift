//
//  EmailSignIn.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The rules of magic-link sign-in (spec §4.4). Storage is `EmailChallengeStore`.
struct EmailSignIn: Sendable {
    let postgres: PostgresClient
    let store: EmailChallengeStore
    let codeKey: EmailCodeKey
    let sender: any EmailSender
    let accounts: Accounts
    let publicBaseURL: String
    let limits: AppConfig.Limits
    let timeSource: any TimeSource
    let logger: Logger

    // MARK: Start

    /// Why a start was turned away, for the response and the log.
    private enum StartOutcome {
        case created(challengeID: UUID, token: String, code: String)
        case rateLimited(scope: RateLimitScope, retryAfter: Int)
    }

    enum RateLimitScope: String {
        case email
        case client
    }

    /// Why a start or a redemption was refused, for the log.
    enum Refusal: String {
        case implausibleEmail = "implausible_email"
        case noLiveChallenge = "no_live_challenge"
        case wrongCode = "wrong_code"
    }

    /// Starts a sign-in for `email` (spec §4.4): cancels any earlier challenge for the address,
    /// creates a new one, and sends the link and code. Answers the same whether or not the
    /// address has an account.
    ///
    /// - Throws: `APIError(.validationFailed)` for an implausible address, or
    ///   `APIError(.rateLimited)` with `Retry-After` past the configured starts per hour for the
    ///   address (5 by default) or from the client (20 by default).
    func start(email rawEmail: String, clientAddress: String?) async throws {
        let email = ProfileRules.normalizedEmail(rawEmail)
        guard EmailRules.isPlausibleEmail(email) else {
            logger.debug(LogMessage.magicLinkRejected, metadata: [LogKey.reason: .string(Refusal.implausibleEmail.rawValue)])
            throw APIError(.validationFailed, fieldErrors: [
                .init(field: Components.Schemas.EmailStartRequest.CodingKeys.email.rawValue, message: FieldErrorMessage.email),
            ])
        }

        let now = timeSource.now
        let windowStart = now.addingTimeInterval(-EmailRules.rateLimitWindow)
        let outcome: StartOutcome = try await postgres.withTransaction(logger: logger) { connection in
            try await store.lock(email: email, on: connection)
            let byEmail = try await store.starts(email: email, since: windowStart, on: connection)
            if byEmail.count >= limits.emailStartsPerAddress {
                return .rateLimited(scope: .email, retryAfter: Self.retryAfter(byEmail.earliest!, now: now))
            }
            if let clientAddress {
                let byClient = try await store.starts(clientAddress: clientAddress, since: windowStart, on: connection)
                if byClient.count >= limits.emailStartsPerClient {
                    return .rateLimited(scope: .client, retryAfter: Self.retryAfter(byClient.earliest!, now: now))
                }
            }

            let token = Self.generateLinkToken()
            let code = Self.generateCode()
            try await store.consumeUnused(email: email, at: now, on: connection)
            let challengeID = try await store.insert(
                email: email,
                tokenHash: RefreshToken.hash(token),
                codeHMAC: codeKey.authenticationCode(for: code),
                clientAddress: clientAddress,
                createdAt: now,
                expiresAt: now.addingTimeInterval(EmailRules.challengeLifetime),
                on: connection
            )
            return .created(challengeID: challengeID, token: token, code: code)
        }

        switch outcome {
        case .rateLimited(let scope, let retryAfter):
            logger.notice(LogMessage.magicLinkRateLimited, metadata: [
                LogKey.scope: .string(scope.rawValue), LogKey.retryAfter: "\(retryAfter)",
            ])
            throw APIError(.rateLimited, retryAfter: retryAfter)
        case .created(let challengeID, let token, let code):
            try await sender.send(MagicLinkEmail.message(to: email, link: link(for: token), code: code))
            logger.info(LogMessage.magicLinkSent, metadata: [LogKey.challengeID: .string(challengeID.wire)])
        }
    }

    /// Whole seconds until the earliest event in a rate-limit window ages out, at least one. A
    /// limit is only reached when there are events in the window, so callers always have one.
    static func retryAfter(_ earliest: Date, window: TimeInterval = EmailRules.rateLimitWindow, now: Date) -> Int {
        let freesAt = earliest.addingTimeInterval(window)
        return max(1, Int(freesAt.timeIntervalSince(now).rounded(.up)))
    }

    /// The link in the email: the landing page with the token.
    func link(for token: String) -> String {
        "\(publicBaseURL)\(EmailRules.landingPath)?\(EmailRules.tokenQueryItem)=\(token)"
    }

    static func generateLinkToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<EmailRules.linkTokenByteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64URLEncoded()
    }

    /// Six digits, each uniformly random, leading zeros kept.
    static func generateCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<EmailRules.codeDigits).map { _ in Character(String(Int.random(in: 0...9, using: &generator))) })
    }

    // MARK: Verify

    /// How a sign-in is being redeemed.
    enum Redemption: Sendable {
        case token(String)
        case code(email: String, code: String)

        /// For the log.
        var method: String {
            switch self {
            case .token: Method.link.rawValue
            case .code: Method.code.rawValue
            }
        }

        enum Method: String {
            case link
            case code
        }
    }

    /// Why a redemption failed, for the log.
    private enum VerifyOutcome {
        case accepted(challengeID: UUID, email: String)
        /// No live challenge: never issued, already used, replaced, burned, or expired.
        case noLiveChallenge
        case wrongCode(challengeID: UUID, attempts: Int)
        case burned(challengeID: UUID)
    }

    /// Reads a verify request: a link token, or an email and a code, never both.
    ///
    /// - Throws: `APIError(.validationFailed)` for any other shape, or a code that isn't six digits.
    static func redemption(from request: Components.Schemas.EmailVerifyRequest) throws(APIError) -> Redemption {
        typealias Field = Components.Schemas.EmailVerifyRequest.CodingKeys
        switch (request.token, request.email, request.code) {
        case (let token?, nil, nil):
            return .token(token)
        case (nil, let email?, let code?) where EmailRules.isWellFormedCode(code):
            return .code(email: email, code: code)
        case (nil, _?, _?):
            throw APIError(.validationFailed, fieldErrors: [.init(field: Field.code.rawValue, message: FieldErrorMessage.code)])
        default:
            throw APIError(.validationFailed, fieldErrors: [
                .init(field: Field.token.rawValue, message: FieldErrorMessage.verifyShape),
            ])
        }
    }

    /// Redeems a link token or a code (spec §4.4), then signs in through account resolution
    /// (spec §4.5) as a verified email identity.
    ///
    /// - Each challenge works once; after `EmailRules.maximumCodeAttempts` wrong codes it's burned.
    /// - Throws: `APIError(.unauthenticated)` if nothing live matches, or what sign-in throws.
    func verify(_ redemption: Redemption) async throws -> Components.Schemas.AuthResponse {
        let now = timeSource.now
        let outcome: VerifyOutcome = try await postgres.withTransaction(logger: logger) { connection in
            switch redemption {
            case .token(let token):
                guard let challenge = try await store.lockLive(tokenHash: RefreshToken.hash(token), at: now, on: connection)
                else { return .noLiveChallenge }
                try await store.consume(challengeID: challenge.id, at: now, on: connection)
                return .accepted(challengeID: challenge.id, email: challenge.email)

            case .code(let rawEmail, let code):
                let email = ProfileRules.normalizedEmail(rawEmail)
                guard let challenge = try await store.lockLive(email: email, at: now, on: connection) else {
                    return .noLiveChallenge
                }
                guard codeKey.matches(code, stored: challenge.codeHMAC) else {
                    let attempts = try await store.recordWrongCode(challengeID: challenge.id, on: connection)
                    guard attempts < EmailRules.maximumCodeAttempts else {
                        try await store.consume(challengeID: challenge.id, at: now, on: connection)
                        return .burned(challengeID: challenge.id)
                    }
                    return .wrongCode(challengeID: challenge.id, attempts: attempts)
                }
                try await store.consume(challengeID: challenge.id, at: now, on: connection)
                return .accepted(challengeID: challenge.id, email: challenge.email)
            }
        }

        let method: Logger.Metadata.Value = .string(redemption.method)
        switch outcome {
        case .accepted(let challengeID, let email):
            logger.info(LogMessage.magicLinkRedeemed, metadata: [
                LogKey.challengeID: .string(challengeID.wire), LogKey.redemption: method,
            ])
            return try await accounts.signIn(
                VerifiedIdentity(provider: .email, subject: email, email: email, emailVerified: true, displayName: nil)
            )
        case .noLiveChallenge:
            logger.info(LogMessage.magicLinkRejected, metadata: [
                LogKey.reason: .string(Refusal.noLiveChallenge.rawValue), LogKey.redemption: method,
            ])
        case .wrongCode(let challengeID, let attempts):
            logger.info(LogMessage.magicLinkRejected, metadata: [
                LogKey.reason: .string(Refusal.wrongCode.rawValue), LogKey.challengeID: .string(challengeID.wire), LogKey.attempt: "\(attempts)",
            ])
        case .burned(let challengeID):
            logger.notice(LogMessage.magicLinkBurned, metadata: [LogKey.challengeID: .string(challengeID.wire)])
        }
        throw APIError(.unauthenticated)
    }
}
