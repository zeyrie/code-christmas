//
//  AppleTokenClient.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import AsyncHTTPClient
import Foundation
import JWTKit
import NIOCore
import NIOHTTP1

/// Exchanges a Sign in with Apple authorization code for Apple's refresh token (spec §4.2).
/// The server uses `AppleTokenClient`; tests use their own.
public protocol AppleTokenExchanger: Sendable {
    /// - Parameter clientID: The bundle ID the identity token was issued for.
    /// - Returns: Apple's refresh token, kept to revoke the link on account deletion.
    func exchange(code: String, clientID: String) async throws -> String
}

/// What became of a revocation.
public enum AppleRevocation: Sendable, Equatable {
    case revoked
    /// Apple says the token is no longer valid: there's nothing left to revoke.
    case alreadyInvalid
}

/// Revokes an Apple refresh token, unlinking the app from the person's Apple ID (spec §3.3).
public protocol AppleTokenRevoker: Sendable {
    /// - Throws: When Apple can't be reached or refuses for another reason; try again later.
    func revoke(refreshToken: String, clientID: String) async throws -> AppleRevocation
}

/// Calls Apple's token and revoke endpoints with a client secret signed by the `.p8` key.
struct AppleTokenClient: AppleTokenExchanger, AppleTokenRevoker {
    let settings: AppleSettings
    let timeSource: any TimeSource
    /// Apple's token endpoint; tests point it at a local server.
    var tokenURL = ProviderRules.appleTokenURL
    /// Apple's revoke endpoint; tests point it at a local server.
    var revokeURL = ProviderRules.appleRevokeURL

    static let timeout: TimeAmount = .seconds(10)
    static let maximumBodySize = 64 * 1024

    func exchange(code: String, clientID: String) async throws -> String {
        var request = HTTPClientRequest(url: tokenURL)
        request.method = .POST
        request.headers.add(name: "Content-Type", value: Field.formMediaType)
        request.body = .bytes(ByteBuffer(string: Self.formBody([
            Field.clientID: clientID,
            Field.clientSecret: try await clientSecret(clientID: clientID),
            Field.code: code,
            Field.grantType: Field.authorizationCode,
        ])))
        let response = try await HTTPClient.shared.execute(request, timeout: Self.timeout)
        let body = try await response.body.collect(upTo: Self.maximumBodySize)
        guard response.status == .ok else { throw AppleTokenError.rejected(status: Int(response.status.code)) }
        return try Self.refreshToken(from: Data(body.readableBytesView))
    }

    func revoke(refreshToken: String, clientID: String) async throws -> AppleRevocation {
        var request = HTTPClientRequest(url: revokeURL)
        request.method = .POST
        request.headers.add(name: "Content-Type", value: Field.formMediaType)
        request.body = .bytes(ByteBuffer(string: Self.formBody([
            Field.clientID: clientID,
            Field.clientSecret: try await clientSecret(clientID: clientID),
            Field.token: refreshToken,
            Field.tokenTypeHint: Field.refreshToken,
        ])))
        let response = try await HTTPClient.shared.execute(request, timeout: Self.timeout)
        let body = try await response.body.collect(upTo: Self.maximumBodySize)
        if response.status == .ok { return .revoked }
        struct ErrorBody: Decodable { let error: String }
        if response.status == .badRequest,
           (try? JSONDecoder().decode(ErrorBody.self, from: Data(body.readableBytesView)))?.error == Field.invalidGrant {
            return .alreadyInvalid
        }
        throw AppleTokenError.rejected(status: Int(response.status.code))
    }

    /// Names in Apple's token and revoke requests (Apple's "Generate and validate tokens" and
    /// "Revoke tokens").
    enum Field {
        static let token = "token"
        static let tokenTypeHint = "token_type_hint"
        static let refreshToken = "refresh_token"
        static let invalidGrant = "invalid_grant"
        static let formMediaType = "application/x-www-form-urlencoded"
        static let clientID = "client_id"
        static let clientSecret = "client_secret"
        static let code = "code"
        static let grantType = "grant_type"
        static let authorizationCode = "authorization_code"
    }

    /// The client secret: an ES256 JWT signed with the `.p8` key, with the team as issuer,
    /// the bundle ID as subject, and Apple as audience (Apple's "Creating a client secret").
    func clientSecret(clientID: String) async throws -> String {
        let issuedAt = Date(timeIntervalSince1970: timeSource.now.timeIntervalSince1970.rounded(.down))
        let claims = AppleClientSecretClaims(
            iss: IssuerClaim(value: settings.teamID),
            iat: IssuedAtClaim(value: issuedAt),
            exp: ExpirationClaim(value: issuedAt.addingTimeInterval(ProviderRules.appleClientSecretLifetime)),
            aud: AudienceClaim(value: [ProviderRules.appleClientSecretAudience]),
            sub: SubjectClaim(value: clientID)
        )
        let keys = await JWTKeyCollection().add(ecdsa: settings.privateKey, kid: JWKIdentifier(string: settings.keyID))
        return try await keys.sign(claims, kid: JWKIdentifier(string: settings.keyID))
    }

    /// `application/x-www-form-urlencoded`, with keys in a stable order.
    static func formBody(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&")
    }

    /// The `refresh_token` of Apple's token response.
    static func refreshToken(from body: Data) throws -> String {
        struct TokenResponse: Decodable {
            let refreshToken: String
            enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }
        }
        return try JSONDecoder().decode(TokenResponse.self, from: body).refreshToken
    }
}

struct AppleClientSecretClaims: JWTPayload {
    let iss: IssuerClaim
    let iat: IssuedAtClaim
    let exp: ExpirationClaim
    let aud: AudienceClaim
    let sub: SubjectClaim

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}

enum AppleTokenError: Error, Equatable {
    case rejected(status: Int)
}
