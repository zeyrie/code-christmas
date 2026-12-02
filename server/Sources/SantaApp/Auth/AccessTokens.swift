//
//  AccessTokens.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import JWTKit
import Logging

/// Claims of an access token (RFC 9068 §2.2), plus `sid`, the session it belongs to.
struct AccessTokenClaims: JWTPayload, Equatable {
    var iss: IssuerClaim
    var aud: AudienceClaim
    var sub: SubjectClaim
    var sid: String
    var iat: IssuedAtClaim
    var exp: ExpirationClaim
    var jti: IDClaim

    /// Time-based checks need the server's `TimeSource`, so `AccessTokens.verify` does them.
    func verify(using algorithm: some JWTAlgorithm) async throws {}
}

/// Who an access token says the caller is.
struct VerifiedAccessToken: Sendable, Equatable {
    let userID: UUID
    let sessionID: UUID
}

/// Issues and verifies access tokens: Ed25519-signed JWTs in the RFC 9068 profile (spec §4.1).
struct AccessTokens: Sendable {
    let key: SigningKey
    let issuer: String
    let audience: String
    let timeSource: any TimeSource
    let logger: Logger
    private let keys: JWTKeyCollection

    /// Why a token was rejected, for the log. Never includes the token.
    enum Rejection: String {
        case malformed
        case unexpectedHeader = "unexpected_header"
        case badSignature = "bad_signature"
        case wrongIssuerOrAudience = "wrong_issuer_or_audience"
        case invalidClaims = "invalid_claims"
        case expired
    }

    init(
        key: SigningKey,
        issuer: String,
        audience: String,
        timeSource: any TimeSource,
        logger: Logger = Logger(label: LogComponent.auth.label)
    ) async {
        self.key = key
        self.issuer = issuer
        self.audience = audience
        self.timeSource = timeSource
        self.logger = logger
        // Stored under its `kid` only, with no default key, so a token naming any other
        // `kid` is rejected.
        self.keys = await JWTKeyCollection().add(
            eddsa: EdDSA.PrivateKey(backing: key.privateKey),
            kid: JWKIdentifier(string: key.keyID)
        )
    }

    /// A new access token for `sessionID`, valid for `AuthRules.accessTokenLifetime`.
    func issue(userID: UUID, sessionID: UUID) async throws -> String {
        // JWT times are whole seconds (RFC 7519 §2), so start from a whole second.
        let issuedAt = Date(timeIntervalSince1970: timeSource.now.timeIntervalSince1970.rounded(.down))
        let claims = AccessTokenClaims(
            iss: IssuerClaim(value: issuer),
            aud: AudienceClaim(value: [audience]),
            sub: SubjectClaim(value: userID.wire),
            sid: sessionID.wire,
            iat: IssuedAtClaim(value: issuedAt),
            exp: ExpirationClaim(value: issuedAt.addingTimeInterval(AuthRules.accessTokenLifetime)),
            jti: IDClaim(value: UUID().wire)
        )
        var header = JWTHeader()
        header.typ = AuthRules.accessTokenType
        return try await keys.sign(claims, kid: JWKIdentifier(string: key.keyID), header: header)
    }

    /// Checks a token and returns who it's for.
    ///
    /// - Throws: `APIError(.tokenExpired)` if it was valid but its time is up, otherwise
    ///   `APIError(.unauthenticated)` for anything wrong: malformed, another `typ`, `alg` or
    ///   `kid`, a bad signature, or another issuer or audience.
    ///
    /// Expiry is routine and logged at `debug`. Anything else could be tampering and is logged
    /// at `notice` with its reason.
    func verify(_ token: String) async throws(APIError) -> VerifiedAccessToken {
        guard let header = Self.header(of: token) else { throw reject(.malformed) }
        guard header.typ == AuthRules.accessTokenType,
            header.alg == AuthRules.signingAlgorithm,
            header.kid == key.keyID
        else { throw reject(.unexpectedHeader) }

        let claims: AccessTokenClaims
        do {
            claims = try await keys.verify(token, as: AccessTokenClaims.self)
        } catch {
            throw reject(.badSignature)
        }
        guard claims.iss.value == issuer, claims.aud.value.contains(audience) else {
            throw reject(.wrongIssuerOrAudience)
        }
        guard let userID = UUID(wire: claims.sub.value), let sessionID = UUID(wire: claims.sid) else {
            throw reject(.invalidClaims)
        }
        guard timeSource.now < claims.exp.value else { throw reject(.expired) }
        return VerifiedAccessToken(userID: userID, sessionID: sessionID)
    }

    /// Logs a rejection and returns the error to throw.
    private func reject(_ rejection: Rejection) -> APIError {
        logger.log(
            level: rejection == .expired ? .debug : .notice,
            LogMessage.accessTokenRejected,
            metadata: [LogKey.reason: .string(rejection.rawValue)]
        )
        return APIError(rejection == .expired ? .tokenExpired : .unauthenticated)
    }

    /// The JOSE header fields we check, without trusting anything else in the token yet.
    struct Header: Decodable {
        let alg: String?
        let typ: String?
        let kid: String?
    }

    static func header(of token: String) -> Header? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = Data(base64URLEncoded: String(parts[0])) else { return nil }
        return try? JSONDecoder().decode(Header.self, from: data)
    }
}
