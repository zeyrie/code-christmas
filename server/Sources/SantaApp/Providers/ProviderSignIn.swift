//
//  ProviderSignIn.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Crypto
import Foundation
import JWTKit
import Logging
import PostgresNIO
import SantaAPI

/// The rules of signing in with Apple and Google (spec §4.2, §4.3, §4.3.1): verify the
/// provider's ID token, then sign in through account resolution (spec §4.5).
struct ProviderSignIn: Sendable {
    let google: GoogleSettings?
    let apple: AppleSettings?
    let googleKeys: ProviderKeys
    let appleKeys: ProviderKeys
    /// Present whenever Apple is configured.
    let appleTokens: (any AppleTokenExchanger)?
    let appleTokenStore: AppleTokenStore
    let postgres: PostgresClient
    let accounts: Accounts
    let timeSource: any TimeSource
    let logger: Logger

    /// Why a provider token was refused, for the log.
    enum Rejection: String {
        case unknownKey = "unknown_key"
        case invalidSignature = "invalid_signature"
        case wrongIssuer = "wrong_issuer"
        case wrongAudience = "wrong_audience"
        case expired
        case nonceMismatch = "nonce_mismatch"
    }

    // MARK: Google

    /// `POST /auth/google` (spec §4.3).
    ///
    /// - Throws: `APIError(.notImplemented)` if Google isn't configured, `.unauthenticated` if
    ///   the token fails any check, or `.internalError` if Google's keys can't be fetched.
    func signInWithGoogle(idToken: String) async throws -> Components.Schemas.AuthResponse {
        guard let google else { throw notConfigured(.google) }
        let claims = try await verify(idToken, as: GoogleIDTokenClaims.self, with: googleKeys, provider: .google)
        try check(
            provider: .google,
            issuerIsValid: ProviderRules.googleIssuers.contains(claims.iss.value),
            audiences: claims.aud.value,
            allowed: google.clientIDs,
            expiresAt: claims.exp.value
        )
        return try await accounts.signIn(VerifiedIdentity(
            provider: .google,
            subject: claims.sub.value,
            email: claims.email,
            emailVerified: claims.emailVerified?.value ?? false,
            displayName: claims.name
        ))
    }

    // MARK: Apple

    /// `POST /auth/apple` (spec §4.2). After signing in, exchanges the authorization code and
    /// stores Apple's refresh token, replacing any earlier one. If the exchange fails, the
    /// user is still signed in and the failure is logged (spec §4.2 step 5).
    ///
    /// - Throws: `APIError(.notImplemented)` if Apple isn't configured, `.unauthenticated` if
    ///   the token fails any check, or `.internalError` if Apple's keys can't be fetched.
    func signInWithApple(_ request: Components.Schemas.AppleSignInRequest) async throws -> Components.Schemas.AuthResponse {
        guard let apple, let appleTokens else { throw notConfigured(.apple) }
        let claims = try await verify(request.identityToken, as: AppleIDTokenClaims.self, with: appleKeys, provider: .apple)
        try check(
            provider: .apple,
            issuerIsValid: claims.iss.value == ProviderRules.appleIssuer,
            audiences: claims.aud.value,
            allowed: apple.bundleIDs,
            expiresAt: claims.exp.value
        )
        guard let nonce = claims.nonce, nonce == Self.sha256Hex(request.nonce) else {
            throw reject(.nonceMismatch, provider: .apple)
        }

        let names = [request.givenName, request.familyName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
        let response = try await accounts.signIn(VerifiedIdentity(
            provider: .apple,
            subject: claims.sub.value,
            email: claims.email,
            emailVerified: claims.emailVerified?.value ?? false,
            displayName: names.filter { !$0.isEmpty }.joined(separator: " ")
        ))

        // Signed in; the audience was checked to be one of our bundle IDs.
        let userID = UUID(wire: response.user.id)!
        do {
            let refreshToken = try await appleTokens.exchange(code: request.authorizationCode, clientID: claims.aud.value[0])
            try await appleTokenStore.save(
                userID: userID, refreshToken: refreshToken, clientID: claims.aud.value[0], at: timeSource.now, on: postgres
            )
            logger.info(LogMessage.appleTokenStored, metadata: [LogKey.userID: .string(userID.wire)])
        } catch {
            logger.error(LogMessage.appleExchangeFailed, metadata: [
                LogKey.userID: .string(userID.wire), LogKey.error: "\(String(reflecting: error))",
            ])
        }
        return response
    }

    /// Lowercase hex SHA-256, the form the app passes to Apple as the nonce.
    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Checks

    private func verify<Claims: JWTPayload>(
        _ token: String,
        as type: Claims.Type,
        with keys: ProviderKeys,
        provider: Components.Schemas.AuthProvider
    ) async throws(APIError) -> Claims {
        do {
            return try await keys.verify(token, as: type)
        } catch {
            switch error {
            case .unknownKey: throw reject(.unknownKey, provider: provider)
            case .invalidSignature: throw reject(.invalidSignature, provider: provider)
            case .unavailable: throw APIError(.internalError)
            }
        }
    }

    /// Issuer, audience (every `aud` must be ours) and expiry, against the server's clock.
    private func check(
        provider: Components.Schemas.AuthProvider,
        issuerIsValid: Bool,
        audiences: [String],
        allowed: Set<String>,
        expiresAt: Date
    ) throws(APIError) {
        guard issuerIsValid else { throw reject(.wrongIssuer, provider: provider) }
        guard !audiences.isEmpty, audiences.allSatisfy(allowed.contains) else {
            throw reject(.wrongAudience, provider: provider)
        }
        guard timeSource.now < expiresAt else { throw reject(.expired, provider: provider) }
    }

    private func reject(_ rejection: Rejection, provider: Components.Schemas.AuthProvider) -> APIError {
        logger.log(
            level: rejection == .expired ? .info : .notice,
            LogMessage.providerTokenRejected,
            metadata: [LogKey.provider: .string(provider.rawValue), LogKey.reason: .string(rejection.rawValue)]
        )
        return APIError(.unauthenticated)
    }

    private func notConfigured(_ provider: Components.Schemas.AuthProvider) -> APIError {
        logger.debug(LogMessage.providerNotConfigured, metadata: [LogKey.provider: .string(provider.rawValue)])
        return APIError(.notImplemented, detail: provider == .apple ? ErrorDetail.appleNotConfigured : ErrorDetail.googleNotConfigured)
    }
}
