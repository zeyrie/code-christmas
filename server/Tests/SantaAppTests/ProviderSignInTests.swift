//
//  ProviderSignInTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Configuration
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import Synchronization
import JWTKit
import Logging
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// A harness with Apple and Google turned on, backed by fakes.
struct ProviderHarness: Sendable {
    let harness: AuthHarness
    let keys: FakeProviderKeys
    let appleTokens: FakeAppleTokens

    var now: TimeInterval { harness.clock.now.timeIntervalSince1970 }

    func googleClaims(sub: String = "google-sub", email: String? = "ann@example.com", verified: Any = true, name: String? = "Ann Lee") -> [String: Any] {
        var claims: [String: Any] = [
            "iss": "https://accounts.google.com", "aud": TestProviders.googleClientIDs[0],
            "sub": sub, "iat": now, "exp": now + 3600, "email_verified": verified,
        ]
        if let email { claims["email"] = email }
        if let name { claims["name"] = name }
        return claims
    }

    func appleClaims(sub: String = "apple-sub", nonce: String? = ProviderSignIn.sha256Hex("raw-nonce"), email: String? = "x1@privaterelay.appleid.com") -> [String: Any] {
        var claims: [String: Any] = [
            "iss": ProviderRules.appleIssuer, "aud": TestProviders.appleBundleID,
            "sub": sub, "iat": now, "exp": now + 600, "email_verified": "true",
        ]
        if let nonce { claims["nonce"] = nonce }
        if let email { claims["email"] = email }
        return claims
    }

    func google(_ claims: [String: Any]) async throws -> TestResponse {
        try await harness.send(.post, Endpoint.google, json: Components.Schemas.GoogleSignInRequest(idToken: try await keys.token(claims)))
    }

    func apple(
        _ claims: [String: Any],
        nonce: String = "raw-nonce",
        code: String = "code-1",
        givenName: String? = "Ann",
        familyName: String? = "Lee"
    ) async throws -> TestResponse {
        try await harness.send(.post, Endpoint.apple, json: Components.Schemas.AppleSignInRequest(
            identityToken: try await keys.token(claims), authorizationCode: code, nonce: nonce,
            givenName: givenName, familyName: familyName
        ))
    }

    func storedAppleToken(for userID: String) async throws -> String? {
        try await harness.services.appleTokenStore.refreshToken(userID: UUID(wire: userID)!, on: harness.postgres)
    }

    func userCount() async throws -> Int {
        try await AccountTests.userCount(harness)
    }
}

func withProviderHarness(_ body: @escaping @Sendable (ProviderHarness) async throws -> Void) async throws {
    let keys = FakeProviderKeys()
    let appleTokens = FakeAppleTokens()
    try await withAuthHarness(
        configure: TestProviders.configure,
        providerClients: ProviderClients(keys: keys, appleTokens: appleTokens)
    ) { harness in
        try await body(ProviderHarness(harness: harness, keys: keys, appleTokens: appleTokens))
    }
}

extension Endpoint {
    static let google = path("/auth/google")
    static let apple = path("/auth/apple")
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Sign in with Google (spec §4.3)")
struct GoogleSignInTests {
    typealias Expect = SessionTests
    typealias Auth = Components.Schemas.AuthResponse

    @Test("A valid ID token signs in with the verified email and name; the same account signs in the same user")
    func signsIn() async throws {
        try await withProviderHarness { providers in
            let first = try await providers.google(providers.googleClaims())
            Expect.expectStatus(first, .ok)
            let user = try first.decode(Auth.self).user
            #expect(user.email == "ann@example.com")
            #expect(user.displayName == "Ann Lee")
            #expect(user.providers == [.google])

            let again = try await providers.google(providers.googleClaims())
            #expect(try again.decode(Auth.self).user.id == user.id)
            #expect(try await providers.userCount() == 1)
        }
    }

    @Test("Either configured client ID is accepted", arguments: TestProviders.googleClientIDs)
    func eitherClientID(clientID: String) async throws {
        try await withProviderHarness { providers in
            var claims = providers.googleClaims()
            claims["aud"] = clientID
            Expect.expectStatus(try await providers.google(claims), .ok)
        }
    }

    @Test("Both issuer spellings Google uses are accepted", arguments: ["accounts.google.com", "https://accounts.google.com"])
    func issuers(issuer: String) async throws {
        try await withProviderHarness { providers in
            var claims = providers.googleClaims()
            claims["iss"] = issuer
            Expect.expectStatus(try await providers.google(claims), .ok)
        }
    }

    @Test("A token for someone else, from someone else, or out of date is refused, and creates nobody", arguments: [
        "wrong issuer", "wrong audience", "one audience not ours", "no audience", "expired",
    ])
    func refusedClaims(case name: String) async throws {
        try await withProviderHarness { providers in
            var claims = providers.googleClaims()
            switch name {
            case "wrong issuer": claims["iss"] = "https://evil.example"
            case "wrong audience": claims["aud"] = "someone-else.apps.googleusercontent.com"
            case "one audience not ours": claims["aud"] = [TestProviders.googleClientIDs[0], "someone-else"]
            case "no audience": claims["aud"] = [String]()
            default: claims["exp"] = providers.now  // expires this very second
            }
            Expect.expectStatus(try await providers.google(claims), .unauthorized, .unauthenticated)
            #expect(try await providers.userCount() == 0)
        }
    }

    @Test("A token is accepted until the second before it expires")
    func expiryBoundary() async throws {
        try await withProviderHarness { providers in
            var claims = providers.googleClaims()
            claims["exp"] = providers.now + 1
            Expect.expectStatus(try await providers.google(claims), .ok)
        }
    }

    @Test("A token signed with a key the provider doesn't publish is refused, even under a published key ID")
    func forgedSignature() async throws {
        try await withProviderHarness { providers in
            let forged = try await providers.keys.token(providers.googleClaims(), unservedKey: ES256PrivateKey())
            let response = try await providers.harness.send(.post, Endpoint.google, json: Components.Schemas.GoogleSignInRequest(idToken: forged))
            Expect.expectStatus(response, .unauthorized, .unauthenticated)
            #expect(try await providers.userCount() == 0)
        }
    }

    @Test("Strings that aren't tokens are refused", arguments: ["", "abc", "a.b.c", "eyJhbGciOiJub25lIn0.e30."])
    func garbage(token: String) async throws {
        try await withProviderHarness { providers in
            let response = try await providers.harness.send(.post, Endpoint.google, json: Components.Schemas.GoogleSignInRequest(idToken: token))
            Expect.expectStatus(response, .unauthorized, .unauthenticated)
        }
    }

    @Test("An unverified email, or one with no verification claim, is neither stored nor used to join another account", arguments: [
        false, "false", nil,
    ] as [(any Sendable)?])
    func unverifiedEmail(verified: (any Sendable)?) async throws {
        try await withProviderHarness { providers in
            let existing = try await providers.harness.signIn(.apple(email: "ann@example.com"))
            var claims = providers.googleClaims()
            claims["email_verified"] = verified
            let response = try await providers.google(claims)
            let user = try response.decode(Auth.self).user
            #expect(user.id != existing.user.id)
            #expect(user.email == nil)
        }
    }

    @Test("A verified email joins the existing account with that address")
    func linksByEmail() async throws {
        try await withProviderHarness { providers in
            let existing = try await providers.harness.signIn(.apple(email: "ann@example.com"))
            let user = try await providers.google(providers.googleClaims()).decode(Auth.self).user
            #expect(user.id == existing.user.id)
            #expect(user.providers == [.apple, .google])
        }
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Sign in with Apple (spec §4.2)")
struct AppleSignInTests {
    typealias Expect = SessionTests
    typealias Auth = Components.Schemas.AuthResponse

    @Test("A valid identity token with the right nonce signs in, names the user, and stores Apple's refresh token")
    func signsIn() async throws {
        try await withProviderHarness { providers in
            let response = try await providers.apple(providers.appleClaims(), code: "code-1")
            Expect.expectStatus(response, .ok)
            let user = try response.decode(Auth.self).user
            #expect(user.displayName == "Ann Lee")
            #expect(user.email == "x1@privaterelay.appleid.com")
            #expect(user.providers == [.apple])

            let calls = providers.appleTokens.calls
            #expect(calls.count == 1)
            #expect(calls.first?.code == "code-1")
            #expect(calls.first?.clientID == TestProviders.appleBundleID)
            #expect(try await providers.storedAppleToken(for: user.id) == "apple-refresh-1-for-code-1")
        }
    }

    @Test("A nonce that doesn't match, or none in the token, is refused before anything is created or exchanged", arguments: [
        "other-nonce", "",
    ])
    func nonceMismatch(rawNonce: String) async throws {
        try await withProviderHarness { providers in
            Expect.expectStatus(try await providers.apple(providers.appleClaims(), nonce: rawNonce), .unauthorized, .unauthenticated)
            Expect.expectStatus(try await providers.apple(providers.appleClaims(nonce: nil)), .unauthorized, .unauthenticated)
            #expect(try await providers.userCount() == 0)
            #expect(providers.appleTokens.calls.isEmpty)
        }
    }

    @Test("The nonce is compared as the lowercase hex SHA-256 of the raw nonce")
    func nonceFormat() {
        #expect(ProviderSignIn.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("A token for another app, from another issuer, or expired is refused", arguments: ["issuer", "audience", "expired"])
    func refusedClaims(case name: String) async throws {
        try await withProviderHarness { providers in
            var claims = providers.appleClaims()
            switch name {
            case "issuer": claims["iss"] = "https://accounts.google.com"
            case "audience": claims["aud"] = "com.example.other"
            default: claims["exp"] = providers.now
            }
            Expect.expectStatus(try await providers.apple(claims), .unauthorized, .unauthenticated)
            #expect(providers.appleTokens.calls.isEmpty)
        }
    }

    @Test("If the code exchange fails, the user is still signed in, without a stored token, and the failure is logged")
    func exchangeFailure() async throws {
        try await withProviderHarness { providers in
            providers.appleTokens.setFailing(true)
            let response = try await providers.apple(providers.appleClaims())
            Expect.expectStatus(response, .ok)
            let user = try response.decode(Auth.self).user
            #expect(try await providers.storedAppleToken(for: user.id) == nil)
            let failure = try #require(providers.harness.logs.entries(LogMessage.appleExchangeFailed, from: .accounts).first)
            #expect(failure.level == .error)
            #expect(failure.metadata[LogKey.userID]?.description == user.id)
        }
    }

    @Test("Each sign-in replaces the stored token with the newest; the name is only taken the first time")
    func newestTokenFirstName() async throws {
        try await withProviderHarness { providers in
            let first = try await providers.apple(providers.appleClaims(), code: "a").decode(Auth.self)
            let second = try await providers.apple(
                providers.appleClaims(), code: "b", givenName: "Other", familyName: "Name"
            ).decode(Auth.self)
            #expect(second.user.id == first.user.id)
            #expect(second.user.displayName == "Ann Lee")
            #expect(try await providers.storedAppleToken(for: first.user.id) == "apple-refresh-2-for-b")
        }
    }

    @Test("Names are trimmed and joined; missing or blank parts are left out", arguments: [
        (given: " Ann " as String?, family: nil as String?, saved: "Ann" as String?),
        (given: nil, family: "Lee", saved: "Lee"),
        (given: "  ", family: "  ", saved: nil),
        (given: nil, family: nil, saved: nil),
    ])
    func names(given: String?, family: String?, saved: String?) async throws {
        try await withProviderHarness { providers in
            let user = try await providers.apple(providers.appleClaims(), givenName: given, familyName: family).decode(Auth.self).user
            #expect(user.displayName == saved)
        }
    }

    @Test("Deleting the user removes their stored Apple token")
    func tokenGoesWithUser() async throws {
        try await withProviderHarness { providers in
            let user = try await providers.apple(providers.appleClaims()).decode(Auth.self).user
            try await providers.harness.execute("DELETE FROM users WHERE id = \(UUID(wire: user.id)!)")
            #expect(try await providers.storedAppleToken(for: user.id) == nil)
        }
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Provider keys: caching, rotation, outages (spec §4.3.1)")
struct ProviderKeysTests {
    typealias Expect = SessionTests

    @Test("Keys are fetched once per provider, from each provider's own address, and reused")
    func cached() async throws {
        try await withProviderHarness { providers in
            for _ in 0..<3 {
                Expect.expectStatus(try await providers.google(providers.googleClaims()), .ok)
                Expect.expectStatus(try await providers.apple(providers.appleClaims()), .ok)
            }
            #expect(providers.keys.fetchedURLs.sorted() == [ProviderRules.appleKeysURL, ProviderRules.googleKeysURL])
        }
    }

    @Test("Keys are kept for max-age, or an hour without one, then fetched again", arguments: [600 as TimeInterval?, nil])
    func lifetime(maxAge: TimeInterval?) async throws {
        try await withProviderHarness { providers in
            providers.keys.setMaxAge(maxAge)
            let lifetime = maxAge ?? ProviderRules.defaultKeyLifetime
            _ = try await providers.google(providers.googleClaims())
            providers.harness.clock.advance(by: lifetime - 1)
            _ = try await providers.google(providers.googleClaims())
            #expect(providers.keys.fetchCount == 1)
            providers.harness.clock.advance(by: 1)
            _ = try await providers.google(providers.googleClaims())
            #expect(providers.keys.fetchCount == 2)
        }
    }

    @Test("A token under a newly published key is accepted at once: the unknown key triggers a fetch")
    func rotation() async throws {
        try await withProviderHarness { providers in
            Expect.expectStatus(try await providers.google(providers.googleClaims()), .ok)
            // Some time later (an unknown key refetches at most once a minute)...
            providers.harness.clock.advance(by: ProviderRules.minimumRefetchInterval)
            providers.keys.addKey(kid: "key-2")
            providers.keys.dropAllButNewestKey()
            Expect.expectStatus(try await providers.google(providers.googleClaims()), .ok)
            #expect(providers.keys.fetchCount == 2)
        }
    }

    @Test("Unknown key IDs trigger at most one fetch a minute")
    func refetchThrottled() async throws {
        try await withProviderHarness { providers in
            _ = try await providers.google(providers.googleClaims())
            providers.harness.clock.advance(by: ProviderRules.minimumRefetchInterval)
            let unknown = try await providers.keys.token(providers.googleClaims(), kid: "made-up", unservedKey: ES256PrivateKey())
            let request = Components.Schemas.GoogleSignInRequest(idToken: unknown.replacingKeyID(with: "made-up"))
            for _ in 0..<5 {
                Expect.expectStatus(try await providers.harness.send(.post, Endpoint.google, json: request), .unauthorized)
            }
            #expect(providers.keys.fetchCount == 2)
            providers.harness.clock.advance(by: ProviderRules.minimumRefetchInterval)
            _ = try await providers.harness.send(.post, Endpoint.google, json: request)
            #expect(providers.keys.fetchCount == 3)
        }
    }

    @Test("With no keys and the provider down, sign-in fails as a server error, logged at error")
    func outageWithoutKeys() async throws {
        try await withProviderHarness { providers in
            providers.keys.setFailing(true)
            Expect.expectStatus(try await providers.google(providers.googleClaims()), .internalServerError, .internalError)
            #expect(providers.harness.logs.entries(LogMessage.providerKeysUnavailable).map(\.level) == [.error])
        }
    }

    @Test("With keys cached and the provider down, the cached keys keep sign-in working, with a warning")
    func outageWithCachedKeys() async throws {
        try await withProviderHarness { providers in
            _ = try await providers.google(providers.googleClaims())
            providers.harness.clock.advance(by: ProviderRules.defaultKeyLifetime)
            providers.keys.setFailing(true)
            Expect.expectStatus(try await providers.google(providers.googleClaims()), .ok)
            #expect(providers.harness.logs.entries(LogMessage.providerKeysStale).map(\.level) == [.warning])
        }
    }

    @Test("Cache-Control max-age is read from the header", arguments: [
        ("max-age=3600", 3600 as TimeInterval?), ("public, max-age=21600, must-revalidate", 21600),
        ("MAX-AGE = 60", 60), ("no-cache", nil), ("max-age=abc", nil), ("max-age=-5", nil), (nil, nil),
    ] as [(String?, TimeInterval?)])
    func maxAge(header: String?, expected: TimeInterval?) {
        #expect(HTTPKeysFetcher.maxAge(fromCacheControl: header) == expected)
    }
}

@Suite("Real provider key documents")
struct RealProviderKeysTests {
    static func fixture(_ name: String) throws -> String {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Snapshots of `https://appleid.apple.com/auth/keys` and Google's certs, taken December 2026.
    /// Both publish RSA (RS256) keys; the tests' fake provider uses EC keys.
    @Test("Apple's and Google's real JWKS documents load, with every key ID found", arguments: [
        ("apple-jwks.json", 3), ("google-jwks.json", 2),
    ])
    func realDocuments(file: String, keyCount: Int) async throws {
        let json = try Self.fixture(file)
        let keyIDs = try ProviderKeys.keyIDs(in: json)
        #expect(keyIDs.count == keyCount)
        _ = try await JWTKeyCollection().add(jwksJSON: json)
    }

    @Test("The Cache-Control headers the providers really send are read correctly", arguments: [
        // Apple says not to store; the server still keeps keys for the default hour.
        ("no-store", nil as TimeInterval?),
        ("public, max-age=24814, must-revalidate, no-transform", 24814),
    ])
    func realCacheHeaders(header: String, expected: TimeInterval?) {
        #expect(HTTPKeysFetcher.maxAge(fromCacheControl: header) == expected)
    }
}

@Suite("Apple token endpoint client")
struct AppleTokenClientTests {
    static let settings = try! AppleSettings(AppConfig.Apple(
        bundleIDs: [TestProviders.appleBundleID], teamID: TestProviders.appleTeamID,
        keyID: TestProviders.appleKeyID, privateKey: TestProviders.applePrivateKey
    ))!

    @Test("The client secret is an ES256 JWT from the team, about the app, for Apple, signed with the .p8 key")
    func clientSecret() async throws {
        let clock = TestClock()
        let secret = try await AppleTokenClient(settings: Self.settings, timeSource: clock).clientSecret(clientID: TestProviders.appleBundleID)

        let header = try AccessTokenTests.part(0, of: secret)
        #expect(header["alg"] as? String == "ES256")
        #expect(header["kid"] as? String == TestProviders.appleKeyID)
        let claims = try AccessTokenTests.part(1, of: secret)
        #expect(claims["iss"] as? String == TestProviders.appleTeamID)
        #expect(claims["sub"] as? String == TestProviders.appleBundleID)
        #expect((claims["aud"] as? String ?? (claims["aud"] as? [String])?.first) == ProviderRules.appleClientSecretAudience)
        let issuedAt = try #require(claims["iat"] as? Double)
        #expect(issuedAt == clock.now.timeIntervalSince1970)
        #expect(try #require(claims["exp"] as? Double) - issuedAt == ProviderRules.appleClientSecretLifetime)

        let verifier = await JWTKeyCollection().add(ecdsa: Self.settings.privateKey.publicKey, kid: JWKIdentifier(string: TestProviders.appleKeyID))
        _ = try await verifier.verify(secret, as: AppleClientSecretClaims.self)
    }

    @Test("The token request is form-encoded, with every value escaped")
    func formBody() {
        let body = AppleTokenClient.formBody(["code": "a b&c=d/é", "client_id": "com.example.santa"])
        #expect(body == "client_id=com.example.santa&code=a%20b%26c%3Dd%2F%C3%A9")
    }

    @Test("Apple's refresh token is read from its response; a response without one is an error")
    func refreshToken() throws {
        #expect(try AppleTokenClient.refreshToken(from: Data(#"{"access_token":"a","refresh_token":"r.1","expires_in":3600}"#.utf8)) == "r.1")
        #expect(throws: (any Error).self) { try AppleTokenClient.refreshToken(from: Data(#"{"error":"invalid_grant"}"#.utf8)) }
    }
}

/// The real network clients, run against a local server standing in for Apple and Google.
@Suite("Provider network clients")
struct ProviderNetworkTests {
    /// Runs `body` with the base URL of a local server that answers like Apple's and Google's
    /// endpoints, recording what it receives.
    /// What the local server received.
    final class Received: Sendable {
        private let storage = Mutex<[String]>([])
        var forms: [String] { storage.withLock { $0 } }
        func append(_ form: String) { storage.withLock { $0.append(form) } }
    }

    static func withLocalProvider(
        tokenStatus: HTTPResponse.Status = .ok,
        _ body: @escaping @Sendable (String, Received) async throws -> Void
    ) async throws {
        let received = Received()
        let router = Router()
        router.get("/keys") { _, _ -> Response in
            Response(
                status: .ok,
                headers: [.cacheControl: "public, max-age=1234"],
                body: .init(byteBuffer: ByteBuffer(string: try RealProviderKeysTests.fixture("google-jwks.json")))
            )
        }
        router.get("/missing") { _, _ in HTTPResponse.Status.notFound }
        router.post("/token") { request, _ -> Response in
            var request = request
            let form = String(buffer: try await request.collectBody(upTo: 64 * 1024))
            received.append(form)
            let body = tokenStatus == .ok ? #"{"refresh_token":"r.from.apple","access_token":"a"}"# : #"{"error":"invalid_grant"}"#
            return Response(status: tokenStatus, body: .init(byteBuffer: ByteBuffer(string: body)))
        }
        try await Application(router: router).test(.live) { client in
            // The test framework serves on "localhost", which may be IPv6 only.
            try await body("http://localhost:\(client.port!)", received)
        }
    }

    @Test("Keys are fetched over HTTP with their max-age; an error status is an error")
    func fetchKeys() async throws {
        try await Self.withLocalProvider { base, _ in
            let fetched = try await HTTPKeysFetcher().fetchKeys(from: "\(base)/keys")
            #expect(fetched.maxAge == 1234)
            #expect(try ProviderKeys.keyIDs(in: fetched.json).count == 2)
            await #expect(throws: HTTPFetchError.status(404)) { _ = try await HTTPKeysFetcher().fetchKeys(from: "\(base)/missing") }
        }
    }

    @Test("The code exchange posts the form with a valid client secret and returns Apple's refresh token")
    func exchange() async throws {
        try await Self.withLocalProvider { base, received in
            var client = AppleTokenClient(settings: AppleTokenClientTests.settings, timeSource: TestClock())
            client.tokenURL = "\(base)/token"
            #expect(try await client.exchange(code: "the-code", clientID: TestProviders.appleBundleID) == "r.from.apple")

            let form = try #require(received.forms.first)
            let fields = Dictionary(uniqueKeysWithValues: form.split(separator: "&").map { pair in
                let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
                return (parts[0], parts[1])
            })
            #expect(fields["code"] == "the-code")
            #expect(fields["client_id"] == TestProviders.appleBundleID)
            #expect(fields["grant_type"] == "authorization_code")
            let verifier = await JWTKeyCollection().add(
                ecdsa: AppleTokenClientTests.settings.privateKey.publicKey, kid: JWKIdentifier(string: TestProviders.appleKeyID)
            )
            _ = try await verifier.verify(try #require(fields["client_secret"]), as: AppleClientSecretClaims.self)
        }
    }

    @Test("Apple refusing the code is an error carrying the status")
    func exchangeRefused() async throws {
        try await Self.withLocalProvider(tokenStatus: .badRequest) { base, _ in
            var client = AppleTokenClient(settings: AppleTokenClientTests.settings, timeSource: TestClock())
            client.tokenURL = "\(base)/token"
            await #expect(throws: AppleTokenError.rejected(status: 400)) {
                _ = try await client.exchange(code: "used", clientID: TestProviders.appleBundleID)
            }
        }
    }

    @Test("With Apple configured and no test fakes, the server uses the real Apple token client")
    func realClientWhenConfigured() async throws {
        var config = TestDatabase.baseConfig()
        TestProviders.configure(&config)
        let logs = try Logs(defaultLevel: .critical, componentLevels: nil, format: .text)
        let services = try await AppServices(
            config: config, postgres: Database.makeClient(config: config.postgres, logger: TestDatabase.logger),
            timeSource: TestClock(), logs: logs, notificationQueue: NotificationRecorder()
        )
        #expect(services.providerSignIn.appleTokens is AppleTokenClient)
    }
}

@Suite("Provider configuration (spec §4.3.1)")
struct ProviderConfigurationTests {
    static let full = AppConfig.Apple(
        bundleIDs: [TestProviders.appleBundleID], teamID: TestProviders.appleTeamID,
        keyID: TestProviders.appleKeyID, privateKey: TestProviders.applePrivateKey
    )

    @Test("Apple is off with no settings, on with all, and a startup error with some, naming what's missing")
    func appleAllOrNothing() throws {
        #expect(try AppleSettings(AppConfig.Apple(bundleIDs: [], teamID: nil, keyID: nil, privateKey: nil)) == nil)
        #expect(try AppleSettings(Self.full) != nil)

        var partial = Self.full
        partial.teamID = nil
        partial.privateKey = ""
        #expect(throws: ConfigurationError.incompleteAppleConfiguration(missing: [
            ProviderSettingName.appleTeamID, ProviderSettingName.applePrivateKey,
        ])) { try AppleSettings(partial) }

        var onlyBundle = AppConfig.Apple(bundleIDs: ["x"], teamID: nil, keyID: nil, privateKey: nil)
        onlyBundle.keyID = ""
        #expect(throws: ConfigurationError.self) { try AppleSettings(onlyBundle) }
    }

    @Test("The private key must be a P-256 key in PEM; newlines written as \\n are accepted")
    func applePrivateKey() throws {
        var escaped = Self.full
        escaped.privateKey = TestProviders.applePrivateKey.replacingOccurrences(of: "\n", with: "\\n")
        #expect(try AppleSettings(escaped) != nil)

        var invalid = Self.full
        invalid.privateKey = "-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----"
        #expect(throws: ConfigurationError.invalidApplePrivateKey) { try AppleSettings(invalid) }
    }

    @Test("An unconfigured provider answers 501 saying so, and the server warns at startup")
    func unconfigured() async throws {
        try await withAuthHarness { harness in
            let google = try await harness.send(.post, Endpoint.google, json: Components.Schemas.GoogleSignInRequest(idToken: "x"))
            SessionTests.expectStatus(google, .notImplemented, .notImplemented)
            #expect(try google.decode(Components.Schemas.Problem.self).detail == ErrorDetail.googleNotConfigured)
            let apple = try await harness.send(.post, Endpoint.apple, json: Components.Schemas.AppleSignInRequest(
                identityToken: "x", authorizationCode: "c", nonce: "n"
            ))
            #expect(try apple.decode(Components.Schemas.Problem.self).detail == ErrorDetail.appleNotConfigured)

            let warning = try #require(harness.logs.entries(LogMessage.providersNotConfigured, from: .server).first)
            #expect(warning.level == .warning)
            #expect(warning.metadata[LogKey.providers] == .array([.string("apple"), .string("google")]))
        }
    }

    @Test("With both providers configured there's no warning")
    func configuredNoWarning() async throws {
        try await withProviderHarness { providers in
            #expect(providers.harness.logs.entries(LogMessage.providersNotConfigured).isEmpty)
        }
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the provider settings")
    func environmentNames() {
        let config = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "GOOGLE_CLIENT_IDS": "a.apps.googleusercontent.com,b.apps.googleusercontent.com",
            "APPLE_BUNDLE_IDS": "com.example.santa",
            "APPLE_TEAM_ID": "T", "APPLE_KEY_ID": "K", "APPLE_PRIVATE_KEY": "P",
        ])))
        #expect(config.google.clientIDs == ["a.apps.googleusercontent.com", "b.apps.googleusercontent.com"])
        #expect(config.apple.bundleIDs == ["com.example.santa"])
        #expect(config.apple.teamID == "T")
        #expect(config.apple.keyID == "K")
        #expect(config.apple.privateKey == "P")
    }

    @Test("Provider sign-ins log no ID token, authorization code or Apple refresh token")
    func noSecretsLogged() async throws {
        try await withProviderHarness { providers in
            let googleToken = try await providers.keys.token(providers.googleClaims())
            _ = try await providers.harness.send(.post, Endpoint.google, json: Components.Schemas.GoogleSignInRequest(idToken: googleToken))
            let appleToken = try await providers.keys.token(providers.appleClaims())
            _ = try await providers.harness.send(.post, Endpoint.apple, json: Components.Schemas.AppleSignInRequest(
                identityToken: appleToken, authorizationCode: "secret-code", nonce: "raw-nonce"
            ))
            let secrets = [googleToken, appleToken, "secret-code", "apple-refresh-1-for-secret-code", "raw-nonce"]
            for entry in providers.harness.logs.entries {
                for secret in secrets where entry.text.contains(secret) {
                    Issue.record("A log line contains a secret: \(entry.label) \(entry.message)")
                }
            }
        }
    }
}

extension AppleSettings: Equatable {
    static func == (lhs: AppleSettings, rhs: AppleSettings) -> Bool {
        lhs.bundleIDs == rhs.bundleIDs && lhs.teamID == rhs.teamID && lhs.keyID == rhs.keyID
    }
}

extension String {
    /// This JWT with its header's `kid` replaced, signature untouched.
    func replacingKeyID(with kid: String) -> String {
        let parts = split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard var header = (try? JSONSerialization.jsonObject(with: Data(base64URLEncoded: parts[0]) ?? Data())) as? [String: Any]
        else { return self }
        header["kid"] = kid
        let encoded = (try? JSONSerialization.data(withJSONObject: header))?.base64URLEncoded() ?? parts[0]
        return ([encoded] + parts.dropFirst()).joined(separator: ".")
    }
}
