//
//  AccessTokenTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Crypto
import Foundation
import JWTKit
import Testing
@testable import SantaApp

@Suite("Access tokens: Ed25519 JWTs in the RFC 9068 profile (spec §4.1)")
struct AccessTokenTests {
    static let issuer = "test-issuer"
    static let audience = "test-audience"

    static func makeTokens(
        key: SigningKey = SigningKey(privateKey: .init()),
        issuer: String = issuer,
        audience: String = audience,
        clock: TestClock = TestClock()
    ) async -> AccessTokens {
        await AccessTokens(key: key, issuer: issuer, audience: audience, timeSource: clock)
    }

    /// The decoded JSON of one part of a JWT.
    static func part(_ index: Int, of token: String) throws -> [String: Any] {
        let segment = String(token.split(separator: ".", omittingEmptySubsequences: false)[index])
        let data = try #require(Data(base64URLEncoded: segment))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// `token` with its payload replaced by `claims`, keeping the original header and signature.
    static func replacingPayload(of token: String, with claims: [String: Any]) throws -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        let payload = try JSONSerialization.data(withJSONObject: claims).base64URLEncoded()
        return "\(parts[0]).\(payload).\(parts[2])"
    }

    static func expectRejected(
        _ token: String,
        by tokens: AccessTokens,
        as code: ErrorCode = .unauthenticated,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await tokens.verify(token)
            Issue.record("Token was accepted", sourceLocation: sourceLocation)
        } catch {
            #expect(error.code == code, sourceLocation: sourceLocation)
        }
    }

    @Test("A token issued for a session verifies to that user and session")
    func roundTrip() async throws {
        let tokens = await Self.makeTokens()
        let user = UUID()
        let session = UUID()
        let verified = try await tokens.verify(try await tokens.issue(userID: user, sessionID: session))
        #expect(verified == VerifiedAccessToken(userID: user, sessionID: session))
    }

    @Test("The header is typ at+jwt, alg EdDSA, and the key's kid; the claims are the RFC 9068 set")
    func format() async throws {
        let clock = TestClock()
        let key = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: key, clock: clock)
        let user = UUID()
        let session = UUID()
        let token = try await tokens.issue(userID: user, sessionID: session)

        let header = try Self.part(0, of: token)
        #expect(header["typ"] as? String == AuthRules.accessTokenType)
        #expect(header["alg"] as? String == AuthRules.signingAlgorithm)
        #expect(header["kid"] as? String == key.keyID)

        let claims = try Self.part(1, of: token)
        #expect(Set(claims.keys) == ["iss", "aud", "sub", "sid", "iat", "exp", "jti"])
        #expect(claims["iss"] as? String == Self.issuer)
        #expect((claims["aud"] as? [String] ?? [claims["aud"] as? String].compactMap { $0 }) == [Self.audience])
        #expect(claims["sub"] as? String == user.wire)
        #expect(claims["sid"] as? String == session.wire)
        let issuedAt = try #require(claims["iat"] as? Double)
        let expiresAt = try #require(claims["exp"] as? Double)
        #expect(issuedAt == clock.now.timeIntervalSince1970)
        #expect(expiresAt - issuedAt == AuthRules.accessTokenLifetime)
    }

    @Test("A token is valid until the second before it expires, and token_expired from then on")
    func expiryBoundary() async throws {
        let clock = TestClock()
        let tokens = await Self.makeTokens(clock: clock)
        let token = try await tokens.issue(userID: UUID(), sessionID: UUID())

        clock.advance(by: AuthRules.accessTokenLifetime - 1)
        _ = try await tokens.verify(token)
        clock.advance(by: 1)
        await Self.expectRejected(token, by: tokens, as: .tokenExpired)
    }

    @Test("Every token has its own jti")
    func uniqueTokenIDs() async throws {
        let tokens = await Self.makeTokens()
        var ids: Set<String> = []
        for _ in 0..<100 {
            let token = try await tokens.issue(userID: UUID(), sessionID: UUID())
            ids.insert(try #require(try Self.part(1, of: token)["jti"] as? String))
        }
        #expect(ids.count == 100)
    }

    @Test("Changing the payload breaks the signature")
    func tamperedPayload() async throws {
        let tokens = await Self.makeTokens()
        let token = try await tokens.issue(userID: UUID(), sessionID: UUID())
        var claims = try Self.part(1, of: token)
        claims["sub"] = UUID().wire
        await Self.expectRejected(try Self.replacingPayload(of: token, with: claims), by: tokens)
    }

    @Test("A different signature is rejected")
    func tamperedSignature() async throws {
        let tokens = await Self.makeTokens()
        let token = try await tokens.issue(userID: UUID(), sessionID: UUID())
        let other = try await tokens.issue(userID: UUID(), sessionID: UUID())
        let parts = token.split(separator: ".")
        let otherSignature = other.split(separator: ".")[2]
        await Self.expectRejected("\(parts[0]).\(parts[1]).\(otherSignature)", by: tokens)
    }

    @Test("A token signed with another key is rejected, even when it claims this key's kid")
    func otherKey() async throws {
        let ours = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: ours)
        let attacker = try await Self.makeTokens().issue(userID: UUID(), sessionID: UUID())
        await Self.expectRejected(attacker, by: tokens)

        // Same claims and header, our kid, the attacker's signature.
        var forged = JWTHeader()
        forged.typ = AuthRules.accessTokenType
        forged.kid = ours.keyID
        let attackerKeys = await JWTKeyCollection().add(eddsa: try EdDSA.PrivateKey(), kid: JWKIdentifier(string: ours.keyID))
        let claims = try await tokens.verify(try await tokens.issue(userID: UUID(), sessionID: UUID()))
        let forgedToken = try await attackerKeys.sign(
            AccessTokenClaims(
                iss: .init(value: Self.issuer), aud: .init(value: [Self.audience]), sub: .init(value: claims.userID.wire),
                sid: claims.sessionID.wire, iat: .init(value: TestClock.start),
                exp: .init(value: TestClock.start.addingTimeInterval(60)), jti: .init(value: UUID().wire)
            ),
            header: forged
        )
        await Self.expectRejected(forgedToken, by: tokens)
    }

    @Test("An unsigned token (alg none) is rejected")
    func algNone() async throws {
        let tokens = await Self.makeTokens()
        let token = try await tokens.issue(userID: UUID(), sessionID: UUID())
        var header = try Self.part(0, of: token)
        header["alg"] = "none"
        let encodedHeader = try JSONSerialization.data(withJSONObject: header).base64URLEncoded()
        let parts = token.split(separator: ".")
        await Self.expectRejected("\(encodedHeader).\(parts[1]).", by: tokens)
        await Self.expectRejected("\(encodedHeader).\(parts[1]).\(parts[2])", by: tokens)
    }

    @Test("A token signed with HMAC using the public key as the secret is rejected")
    func algorithmConfusion() async throws {
        let key = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: key)
        let hmacKeys = await JWTKeyCollection().add(
            hmac: HMACKey(key: SymmetricKey(data: key.privateKey.publicKey.rawRepresentation)),
            digestAlgorithm: .sha256,
            kid: JWKIdentifier(string: key.keyID)
        )
        var header = JWTHeader()
        header.typ = AuthRules.accessTokenType
        let forged = try await hmacKeys.sign(
            AccessTokenClaims(
                iss: .init(value: Self.issuer), aud: .init(value: [Self.audience]), sub: .init(value: UUID().wire),
                sid: UUID().wire, iat: .init(value: TestClock.start),
                exp: .init(value: TestClock.start.addingTimeInterval(60)), jti: .init(value: UUID().wire)
            ),
            kid: JWKIdentifier(string: key.keyID),
            header: header
        )
        await Self.expectRejected(forged, by: tokens)
    }

    @Test("A token with another typ is rejected, even when correctly signed")
    func wrongType() async throws {
        let key = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: key)
        let keys = await JWTKeyCollection().add(eddsa: EdDSA.PrivateKey(backing: key.privateKey), kid: JWKIdentifier(string: key.keyID))
        for type in ["JWT", "id_token+jwt", "AT+JWT "] {
            var header = JWTHeader()
            header.typ = type
            let token = try await keys.sign(
                AccessTokenClaims(
                    iss: .init(value: Self.issuer), aud: .init(value: [Self.audience]), sub: .init(value: UUID().wire),
                    sid: UUID().wire, iat: .init(value: TestClock.start),
                    exp: .init(value: TestClock.start.addingTimeInterval(60)), jti: .init(value: UUID().wire)
                ),
                kid: JWKIdentifier(string: key.keyID),
                header: header
            )
            await Self.expectRejected(token, by: tokens)
        }
    }

    @Test("A token for another issuer or audience is rejected, even with the same key")
    func wrongIssuerOrAudience() async throws {
        let key = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: key)
        let otherIssuer = try await Self.makeTokens(key: key, issuer: "other").issue(userID: UUID(), sessionID: UUID())
        let otherAudience = try await Self.makeTokens(key: key, audience: "other").issue(userID: UUID(), sessionID: UUID())
        await Self.expectRejected(otherIssuer, by: tokens)
        await Self.expectRejected(otherAudience, by: tokens)
    }

    @Test("Claims that aren't IDs are rejected")
    func malformedClaims() async throws {
        let key = SigningKey(privateKey: .init())
        let tokens = await Self.makeTokens(key: key)
        let keys = await JWTKeyCollection().add(eddsa: EdDSA.PrivateKey(backing: key.privateKey), kid: JWKIdentifier(string: key.keyID))
        var header = JWTHeader()
        header.typ = AuthRules.accessTokenType
        for (subject, session) in [("not-a-uuid", UUID().wire), (UUID().wire, "not-a-uuid")] {
            let token = try await keys.sign(
                AccessTokenClaims(
                    iss: .init(value: Self.issuer), aud: .init(value: [Self.audience]), sub: .init(value: subject),
                    sid: session, iat: .init(value: TestClock.start),
                    exp: .init(value: TestClock.start.addingTimeInterval(60)), jti: .init(value: UUID().wire)
                ),
                kid: JWKIdentifier(string: key.keyID),
                header: header
            )
            await Self.expectRejected(token, by: tokens)
        }
    }

    @Test("Strings that aren't JWTs are rejected", arguments: ["", "abc", "a.b", "a.b.c", "a.b.c.d", "...", "eyJ.eyJ.sig"])
    func notATokenAtAll(token: String) async {
        await Self.expectRejected(token, by: await Self.makeTokens())
    }

    @Test("A key's kid is stable, and different keys get different kids")
    func keyIDs() {
        let key = Curve25519.Signing.PrivateKey()
        #expect(SigningKey(privateKey: key).keyID == SigningKey(privateKey: key).keyID)
        let kids = Set((0..<100).map { _ in SigningKey(privateKey: .init()).keyID })
        #expect(kids.count == 100)
        #expect(kids.allSatisfy { $0.count == AuthRules.keyIDLength })
    }
}

@Suite("Signing key configuration")
struct SigningKeyConfigurationTests {
    @Test("A missing or empty key is refused")
    func missing() {
        #expect(throws: ConfigurationError.missingSigningKey) { try SigningKey(configured: nil) }
        #expect(throws: ConfigurationError.missingSigningKey) { try SigningKey(configured: "") }
    }

    @Test("Anything but base64 of exactly 32 bytes is refused", arguments: [
        "not base64!",
        Data(count: 31).base64EncodedString(),
        Data(count: 33).base64EncodedString(),
        Data(count: 64).base64EncodedString(),
    ])
    func invalid(value: String) {
        #expect(throws: ConfigurationError.invalidSigningKey) { try SigningKey(configured: value) }
    }

    @Test("The configured seed is the key: the same seed signs tokens the other accepts")
    func seedIsTheKey() async throws {
        let seed = TestKeys.newSigningKey()
        let first = await AccessTokenTests.makeTokens(key: try SigningKey(configured: seed))
        let second = await AccessTokenTests.makeTokens(key: try SigningKey(configured: seed))
        let user = UUID()
        #expect(try await second.verify(try await first.issue(userID: user, sessionID: UUID())).userID == user)
    }

    @Test("The server refuses to start without a signing key")
    func serverRefusesToStart() async throws {
        var config = TestDatabase.baseConfig()
        config.auth.signingKey = nil
        await #expect(throws: ConfigurationError.missingSigningKey) {
            _ = try await buildApplication(config: config)
        }
    }
}
