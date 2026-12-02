//
//  AccessTokens.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import JWTKit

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
    private let keys: JWTKeyCollection

    init(key: SigningKey, issuer: String, audience: String, timeSource: any TimeSource) async {
        self.key = key
        self.issuer = issuer
        self.audience = audience
        self.timeSource = timeSource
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
    func verify(_ token: String) async throws(APIError) -> VerifiedAccessToken {
        guard let header = Self.header(of: token),
            header.typ == AuthRules.accessTokenType,
            header.alg == AuthRules.signingAlgorithm,
            header.kid == key.keyID
        else { throw APIError(.unauthenticated) }

        let claims: AccessTokenClaims
        do {
            claims = try await keys.verify(token, as: AccessTokenClaims.self)
        } catch {
            throw APIError(.unauthenticated)
        }
        guard claims.iss.value == issuer, claims.aud.value.contains(audience),
            let userID = UUID(wire: claims.sub.value), let sessionID = UUID(wire: claims.sid)
        else { throw APIError(.unauthenticated) }
        guard timeSource.now < claims.exp.value else { throw APIError(.tokenExpired) }
        return VerifiedAccessToken(userID: userID, sessionID: sessionID)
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
