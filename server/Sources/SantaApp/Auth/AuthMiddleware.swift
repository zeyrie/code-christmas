//
//  AuthMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import HTTPTypes
import Logging
import OpenAPIRuntime
import SantaAPI

/// What an operation requires of the caller.
enum AccessPolicy: Sendable, Equatable {
    /// No token (`security: []` in the contract).
    case open
    /// A valid session, onboarded or not: the endpoints that onboarding itself uses.
    case signedIn
    /// A valid session and finished onboarding (spec §3.2). The default for every operation.
    case onboarded

    /// Operations that don't take a token.
    static let openOperations: Set<String> = [
        Operations.GetHealth.id,
        Operations.SignInWithApple.id,
        Operations.SignInWithGoogle.id,
        Operations.StartEmailSignIn.id,
        Operations.VerifyEmailSignIn.id,
        Operations.RefreshTokens.id,
    ]

    /// Operations available before onboarding is finished.
    static let signedInOperations: Set<String> = [
        Operations.Logout.id,
        Operations.GetMe.id,
        Operations.UpdateMe.id,
        Operations.DeleteMe.id,
        Operations.RegisterDevice.id,
    ]

    /// Anything not listed is `.onboarded`, so a new operation is never left open by mistake.
    static func of(operationID: String) -> AccessPolicy {
        if openOperations.contains(operationID) { return .open }
        if signedInOperations.contains(operationID) { return .signedIn }
        return .onboarded
    }
}

/// The caller of the request being handled, set by `AuthMiddleware`.
enum RequestUser {
    @TaskLocal static var current: AuthenticatedUser?

    /// The caller, in handlers of operations that aren't `.open`. `AuthMiddleware` sets it
    /// before any such handler runs, so it is always present there.
    static var authenticated: AuthenticatedUser { current! }
}

/// Authenticates every request whose operation isn't `.open` (spec §4.1): verifies the bearer
/// token, checks its session against the database, and applies the onboarding gate.
struct AuthMiddleware: ServerMiddleware {
    let tokens: AccessTokens
    let sessions: Sessions
    let currentTermsVersion: Int
    let rateLimiter: RequestRateLimiter
    let logger: Logger

    /// Why a protected request got no further than the gate, for the log.
    enum Refusal: String {
        case missingToken = "missing_token"
    }

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        metadata: ServerRequestMetadata,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let policy = AccessPolicy.of(operationID: operationID)
        guard policy != .open else { return try await next(request, body, metadata) }

        guard let token = Self.bearerToken(in: request) else {
            logger.debug(LogMessage.accessTokenRejected, metadata: [LogKey.reason: .string(Refusal.missingToken.rawValue)])
            throw APIError(.unauthenticated)
        }
        let caller = try await sessions.authenticate(try await tokens.verify(token))
        if let retryAfter = rateLimiter.admit(caller.user.id) {
            logger.notice(LogMessage.requestRateLimited, metadata: [LogKey.userID: .string(caller.user.id.wire), LogKey.retryAfter: "\(retryAfter)"])
            throw APIError(.rateLimited, retryAfter: retryAfter)
        }
        if policy == .onboarded, caller.user.needsOnboarding(currentTermsVersion: currentTermsVersion) {
            logger.debug(LogMessage.onboardingRequired, metadata: [LogKey.userID: .string(caller.user.id.wire)])
            throw APIError(.onboardingRequired)
        }
        RequestLogContext.caller?.set(caller)
        return try await RequestUser.$current.withValue(caller) {
            try await next(request, body, metadata)
        }
    }

    /// The token from `Authorization: Bearer <token>`. The scheme is case-insensitive.
    static func bearerToken(in request: HTTPRequest) -> String? {
        guard let value = request.headerFields[.authorization] else { return nil }
        // Header values arrive trimmed (RFC 9110 §5.5), so a second part is never blank.
        let parts = value.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == AuthRules.bearerScheme else { return nil }
        return String(parts[1])
    }
}
