//
//  EmailSignInTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Configuration
import Crypto
import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Magic-link sign-in (spec §4.4)")
struct EmailSignInTests {
    typealias Expect = SessionTests
    typealias Verify = Components.Schemas.EmailVerifyRequest

    static let address = "ann@example.com"

    static func start(_ email: String, in harness: AuthHarness) async throws -> TestResponse {
        try await harness.send(.post, Endpoint.emailStart, json: Components.Schemas.EmailStartRequest(email: email))
    }

    static func verify(_ request: Verify, in harness: AuthHarness) async throws -> TestResponse {
        try await harness.send(.post, Endpoint.emailVerify, json: request)
    }

    /// Starts a sign-in and returns the token and code from the email.
    static func startAndRead(_ email: String = address, in harness: AuthHarness) async throws -> (token: String, code: String) {
        Expect.expectStatus(try await start(email, in: harness), .accepted)
        let message = try #require(harness.outbox.latest(to: ProfileRules.normalizedEmail(email)))
        return (try #require(EmailOutbox.token(in: message)), try #require(EmailOutbox.code(in: message)))
    }

    @Test("A start sends one email to the normalized address, with a link to the landing page and a 6-digit code")
    func startSendsEmail() async throws {
        try await withAuthHarness { harness in
            Expect.expectStatus(try await Self.start("  Ann@Example.COM ", in: harness), .accepted)
            #expect(harness.outbox.messages.count == 1)
            let message = try #require(harness.outbox.latest(to: Self.address))
            #expect(message.subject == MagicLinkEmail.subject)
            let link = "\(harness.config.http.publicBaseURL)\(EmailRules.landingPath)?\(EmailRules.tokenQueryItem)="
            #expect(message.textBody.contains(link))
            let token = try #require(EmailOutbox.token(in: message))
            #expect(Data(base64URLEncoded: token)?.count == EmailRules.linkTokenByteCount)
            #expect(EmailOutbox.code(in: message).map(EmailRules.isWellFormedCode) == true)
        }
    }

    @Test("Known and unknown addresses get the same answer")
    func noAccountEnumeration() async throws {
        try await withAuthHarness { harness in
            _ = try await harness.signIn(.google(email: "known@example.com"))
            let known = try await Self.start("known@example.com", in: harness)
            let unknown = try await Self.start("unknown@example.com", in: harness)
            #expect(known.status == .accepted && unknown.status == .accepted)
            #expect(known.body == unknown.body)
            #expect(harness.outbox.messages.count == 2)
        }
    }

    @Test("Implausible addresses are refused with a field error", arguments: [
        "", "ann", "ann@", "@example.com", "ann@example", "ann@.com", "ann@example.", "a b@example.com",
        "ann@@example.com", String(repeating: "a", count: 250) + "@x.co",
    ])
    func implausibleAddress(email: String) async throws {
        try await withAuthHarness { harness in
            let response = try await Self.start(email, in: harness)
            Expect.expectStatus(response, .badRequest, .validationFailed)
            #expect(try MeTests.fieldErrors(response) == ["email"])
            #expect(harness.outbox.messages.isEmpty)
        }
    }

    @Test("The link token signs in as a verified email identity, once")
    func tokenSignsInOnce() async throws {
        try await withAuthHarness { harness in
            let (token, _) = try await Self.startAndRead(in: harness)
            let response = try await Self.verify(.init(token: token), in: harness)
            Expect.expectStatus(response, .ok)
            let signedIn = try response.decode(Components.Schemas.AuthResponse.self)
            #expect(signedIn.user.email == Self.address)
            #expect(signedIn.user.providers == [.email])
            Expect.expectStatus(try await harness.send(.get, Endpoint.me, token: signedIn.tokens.accessToken), .ok)

            Expect.expectStatus(try await Self.verify(.init(token: token), in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("The code signs in with the address in any case or spacing, once")
    func codeSignsInOnce() async throws {
        try await withAuthHarness { harness in
            let (_, code) = try await Self.startAndRead(in: harness)
            Expect.expectStatus(try await Self.verify(.init(email: " ANN@example.com ", code: code), in: harness), .ok)
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: code), in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("Redeeming by link uses up the code too, and the other way round")
    func oneRedemptionPerChallenge() async throws {
        try await withAuthHarness { harness in
            var (token, code) = try await Self.startAndRead(in: harness)
            Expect.expectStatus(try await Self.verify(.init(token: token), in: harness), .ok)
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: code), in: harness), .unauthorized)

            (token, code) = try await Self.startAndRead(in: harness)
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: code), in: harness), .ok)
            Expect.expectStatus(try await Self.verify(.init(token: token), in: harness), .unauthorized)
        }
    }

    @Test("Starting again cancels the earlier email: only the newest link and code work")
    func newestOnly() async throws {
        try await withAuthHarness { harness in
            let first = try await Self.startAndRead(in: harness)
            let second = try await Self.startAndRead(in: harness)
            Expect.expectStatus(try await Self.verify(.init(token: first.token), in: harness), .unauthorized, .unauthenticated)
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: first.code), in: harness), .unauthorized)
            Expect.expectStatus(try await Self.verify(.init(token: second.token), in: harness), .ok)
        }
    }

    @Test("A challenge works until a second before 15 minutes, and not at 15 minutes", arguments: [true, false])
    func expiry(byToken: Bool) async throws {
        try await withAuthHarness { harness in
            let early = try await Self.startAndRead(in: harness)
            harness.clock.advance(by: EmailRules.challengeLifetime - 1)
            let request: Verify = byToken ? .init(token: early.token) : .init(email: Self.address, code: early.code)
            Expect.expectStatus(try await Self.verify(request, in: harness), .ok)

            let late = try await Self.startAndRead(in: harness)
            harness.clock.advance(by: EmailRules.challengeLifetime)
            let lateRequest: Verify = byToken ? .init(token: late.token) : .init(email: Self.address, code: late.code)
            Expect.expectStatus(try await Self.verify(lateRequest, in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("Four wrong codes still allow the right one; the fifth burns the challenge")
    func wrongCodes() async throws {
        try await withAuthHarness { harness in
            let first = try await Self.startAndRead(in: harness)
            let wrong = first.code == "000000" ? "111111" : "000000"
            for _ in 1..<EmailRules.maximumCodeAttempts {
                Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: wrong), in: harness), .unauthorized)
            }
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: first.code), in: harness), .ok)

            let second = try await Self.startAndRead(in: harness)
            let otherWrong = second.code == "000000" ? "111111" : "000000"
            for _ in 1...EmailRules.maximumCodeAttempts {
                Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: otherWrong), in: harness), .unauthorized)
            }
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: second.code), in: harness), .unauthorized)
            // Burned means burned: the link token is dead too.
            Expect.expectStatus(try await Self.verify(.init(token: second.token), in: harness), .unauthorized)
        }
    }

    @Test("Wrong codes for one address don't touch another address's challenge")
    func wrongCodesAreScoped() async throws {
        try await withAuthHarness { harness in
            let bob = try await Self.startAndRead("bob@example.com", in: harness)
            _ = try await Self.startAndRead(in: harness)
            for _ in 1...EmailRules.maximumCodeAttempts {
                _ = try await Self.verify(.init(email: Self.address, code: "999999"), in: harness)
            }
            Expect.expectStatus(try await Self.verify(.init(email: "bob@example.com", code: bob.code), in: harness), .ok)
        }
    }

    @Test("Requests that aren't a token alone, or an email with a 6-digit code, are refused", arguments: [
        Verify(),
        Verify(token: "t", email: "ann@example.com", code: "123456"),
        Verify(token: "t", email: "ann@example.com"),
        Verify(token: "t", code: "123456"),
        Verify(email: "ann@example.com"),
        Verify(code: "123456"),
        Verify(email: "ann@example.com", code: "12345"),
        Verify(email: "ann@example.com", code: "1234567"),
        Verify(email: "ann@example.com", code: "12345a"),
        Verify(email: "ann@example.com", code: "١٢٣٤٥٦"),
    ])
    func malformedVerify(request: Verify) async throws {
        try await withAuthHarness { harness in
            Expect.expectStatus(try await Self.verify(request, in: harness), .badRequest, .validationFailed)
        }
    }

    @Test("Five starts per hour per address; the sixth waits until the first is an hour old")
    func perAddressLimit() async throws {
        try await withAuthHarness { harness in
            for index in 0..<EmailRules.startsPerEmail {
                // Mixed case and spacing count as the same address.
                let email = index.isMultiple(of: 2) ? Self.address : " ANN@example.com"
                Expect.expectStatus(try await Self.start(email, in: harness), .accepted)
                harness.clock.advance(by: 60)
            }
            let limited = try await Self.start(Self.address, in: harness)
            Expect.expectStatus(limited, .tooManyRequests, .rateLimited)
            let elapsed = TimeInterval(60 * EmailRules.startsPerEmail)
            #expect(limited.headers[.retryAfter] == "\(Int(EmailRules.rateLimitWindow - elapsed))")
            #expect(harness.outbox.messages.count == EmailRules.startsPerEmail)

            // Another address isn't affected.
            Expect.expectStatus(try await Self.start("bob@example.com", in: harness), .accepted)
            // Once the first start is an hour old, there's room again.
            harness.clock.advance(by: EmailRules.rateLimitWindow - elapsed)
            Expect.expectStatus(try await Self.start(Self.address, in: harness), .accepted)
        }
    }

    @Test("Twenty starts per hour per client address, across any addresses; other clients and unknown ones aren't affected")
    func perClientLimit() async throws {
        try await withAuthHarness { harness in
            let signIn = harness.services.emailSignIn
            for index in 0..<EmailRules.startsPerClient {
                try await signIn.start(email: "user\(index)@example.com", clientAddress: "203.0.113.7")
            }
            do {
                try await signIn.start(email: "one-more@example.com", clientAddress: "203.0.113.7")
                Issue.record("The 21st start was allowed")
            } catch let error as APIError {
                #expect(error.code == .rateLimited)
                #expect(error.retryAfter == Int(EmailRules.rateLimitWindow))
            }
            try await signIn.start(email: "other@example.com", clientAddress: "198.51.100.1")
            try await signIn.start(email: "unknown@example.com", clientAddress: nil)
        }
    }

    @Test("Two redemptions of one link at once: exactly one signs in")
    func concurrentVerify() async throws {
        try await withAuthHarness { harness in
            let (token, _) = try await Self.startAndRead(in: harness)
            let statuses = try await withThrowingTaskGroup(of: HTTPResponse.Status.self) { group in
                for _ in 0..<5 { group.addTask { try await Self.verify(.init(token: token), in: harness).status } }
                return try await group.collect()
            }
            #expect(statuses.filter { $0 == .ok }.count == 1)
            #expect(statuses.filter { $0 == .unauthorized }.count == 4)
        }
    }

    @Test("An email sign-in joins the existing account with the same verified address")
    func linksToExistingAccount() async throws {
        try await withAuthHarness { harness in
            let google = try await harness.signIn(.google(email: Self.address, name: "Ann"))
            let (token, _) = try await Self.startAndRead(in: harness)
            let viaEmail = try await Self.verify(.init(token: token), in: harness).decode(Components.Schemas.AuthResponse.self)
            #expect(viaEmail.user.id == google.user.id)
            #expect(viaEmail.user.displayName == "Ann")
            #expect(viaEmail.user.providers == [.google, .email])
        }
    }

    @Test("A suspended user's redemption is refused, and the challenge is used up")
    func suspendedUser() async throws {
        try await withAuthHarness { harness in
            let user = try await harness.signIn(.google(email: Self.address))
            try await harness.execute("UPDATE users SET suspended_at = \(harness.clock.now) WHERE id = \(UUID(wire: user.user.id)!)")
            let (token, code) = try await Self.startAndRead(in: harness)
            Expect.expectStatus(try await Self.verify(.init(token: token), in: harness), .forbidden, .accountSuspended)
            Expect.expectStatus(try await Self.verify(.init(email: Self.address, code: code), in: harness), .unauthorized)
        }
    }

    @Test("Only the token's SHA-256 and the code's keyed HMAC are stored, never the token or code")
    func storedOnlyAsDigests() async throws {
        try await withAuthHarness { harness in
            let (token, code) = try await Self.startAndRead(in: harness)
            let (tokenHash, codeHMAC) = try await harness.postgres.query(
                "SELECT token_hash, code_hmac FROM email_challenges", logger: TestDatabase.logger
            ).decode((Data, Data).self).collect()[0]
            #expect(tokenHash == RefreshToken.hash(token))
            let configuredKey = try #require(harness.config.auth.emailCodeKey)
            let key = SymmetricKey(data: try #require(Data(base64Encoded: configuredKey)))
            #expect(codeHMAC == Data(HMAC<SHA256>.authenticationCode(for: Data(code.utf8), using: key)))
            // An unkeyed hash of the code would be reversible by trying all 10⁶ codes.
            #expect(codeHMAC != Data(SHA256.hash(data: Data(code.utf8))))
        }
    }

    @Test("Codes are six digits, each uniformly random; leading zeros happen")
    func codeDistribution() {
        let codes = (0..<10_000).map { _ in EmailSignIn.generateCode() }
        #expect(codes.allSatisfy(EmailRules.isWellFormedCode))
        // Each digit leads about 1,000 times (standard deviation ≈ 30).
        let leading = Dictionary(grouping: codes, by: \.first).mapValues(\.count)
        #expect(leading.count == 10)
        #expect(leading.values.allSatisfy { (850...1_150).contains($0) }, "\(leading)")
    }

    @Test("The landing page never uses the token, never shows it, and keeps it out of caches and referrers")
    func landingPage() async throws {
        try await withAuthHarness { harness in
            let (token, _) = try await Self.startAndRead(in: harness)
            let page = try await harness.send(.get, "\(EmailRules.landingPath)?\(EmailRules.tokenQueryItem)=\(token)")
            #expect(page.status == .ok)
            #expect(page.headers[.contentType] == LandingPage.htmlMediaType)
            #expect(page.headers[.cacheControl] == "no-store")
            #expect(page.headers[HTTPField.Name("Referrer-Policy")!] == "no-referrer")
            #expect(page.headers[HTTPField.Name("Content-Security-Policy")!]?.contains("default-src 'none'") == true)
            #expect(!String(buffer: page.body).contains(token))
            // Opening it, even twice, leaves the token usable.
            _ = try await harness.send(.get, "\(EmailRules.landingPath)?\(EmailRules.tokenQueryItem)=\(token)")
            Expect.expectStatus(try await Self.verify(.init(token: token), in: harness), .ok)
        }
    }
}

@Suite("Client address for rate limits")
struct ClientAddressTests {
    static let proxies: Set<String> = ["127.0.0.1", "::1"]

    @Test("X-Forwarded-For counts only from a trusted proxy, and then its rightmost untrusted hop is the client", arguments: [
        (peer: "203.0.113.7" as String?, forwarded: nil as String?, client: "203.0.113.7" as String?),
        (peer: "203.0.113.7", forwarded: "198.51.100.1", client: "203.0.113.7"),
        (peer: "127.0.0.1", forwarded: nil, client: "127.0.0.1"),
        (peer: "127.0.0.1", forwarded: "198.51.100.1", client: "198.51.100.1"),
        (peer: "::1", forwarded: "198.51.100.1", client: "198.51.100.1"),
        (peer: "127.0.0.1", forwarded: "6.6.6.6, 198.51.100.1", client: "198.51.100.1"),
        (peer: "127.0.0.1", forwarded: "198.51.100.1, 127.0.0.1", client: "198.51.100.1"),
        (peer: "127.0.0.1", forwarded: "127.0.0.1, ::1", client: "127.0.0.1"),
        (peer: "127.0.0.1", forwarded: " , ", client: "127.0.0.1"),
        (peer: nil, forwarded: "198.51.100.1", client: nil),
    ])
    func resolve(peer: String?, forwarded: String?, client: String?) {
        #expect(ClientAddress.resolve(peer: peer, forwardedFor: forwarded, trustedProxies: Self.proxies) == client)
    }
}

extension Endpoint {
    static let emailStart = path("/auth/email/start")
    static let emailVerify = path("/auth/email/verify")
}

@Suite("Magic-link configuration")
struct EmailConfigurationTests {
    @Test("The server refuses to start without a valid email-code key", arguments: [
        (nil as String?, ConfigurationError.missingEmailCodeKey),
        ("", .missingEmailCodeKey),
        ("not base64!", .invalidEmailCodeKey),
        (Data(count: 16).base64EncodedString(), .invalidEmailCodeKey),
    ])
    func emailCodeKey(value: String?, error: ConfigurationError) async throws {
        var config = TestDatabase.baseConfig()
        config.auth.emailCodeKey = value
        await #expect(throws: error) { _ = try await buildApplication(config: config) }
    }

    @Test("An unknown EMAIL_SENDER stops the server instead of falling back to the log")
    func unknownSender() async throws {
        var config = TestDatabase.baseConfig()
        config.email.sender = "postmark-typo"
        await #expect(throws: ConfigurationError.unknownEmailSender("postmark-typo")) {
            _ = try await buildApplication(config: config)
        }
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the magic-link settings")
    func environmentNames() {
        let config = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "AUTH_EMAIL_CODE_KEY": "k",
            "EMAIL_SENDER": "log",
            "HTTP_TRUSTED_PROXIES": "10.0.0.1,10.0.0.2",
            "HTTP_PUBLIC_BASE_URL": "https://santa.example",
        ])))
        #expect(config.auth.emailCodeKey == "k")
        #expect(config.email.sender == "log")
        #expect(config.http.trustedProxies == ["10.0.0.1", "10.0.0.2"])
        #expect(config.http.publicBaseURL == "https://santa.example")
    }
}
