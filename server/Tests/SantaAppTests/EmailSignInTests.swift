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
import Hummingbird
import HummingbirdTesting
import PostgresNIO
import SantaAPI
import SMTPClient
import Synchronization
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

@Suite("Trusted proxy ranges")
struct IPAddressRangeTests {
    @Test("Addresses and CIDR ranges match exactly the addresses inside them", arguments: [
        ("10.0.0.0/8", "10.255.3.4", true), ("10.0.0.0/8", "11.0.0.1", false),
        ("172.16.0.0/12", "172.31.255.255", true), ("172.16.0.0/12", "172.32.0.0", false),
        ("192.168.1.0/25", "192.168.1.127", true), ("192.168.1.0/25", "192.168.1.128", false),
        ("127.0.0.1", "127.0.0.1", true), ("127.0.0.1", "127.0.0.2", false),
        ("0.0.0.0/0", "8.8.8.8", true),
        ("fd00::/8", "fd12:3456::1", true), ("fd00::/8", "fe80::1", false),
        ("::1", "::1", true), ("::1", "::2", false),
        // An IPv4-mapped IPv6 peer counts as its IPv4 address.
        ("10.0.0.0/8", "::ffff:10.1.2.3", true),
        // IPv4 ranges never match IPv6 addresses, and the reverse.
        ("10.0.0.0/8", "fd00::1", false), ("fd00::/8", "10.0.0.1", false),
        ("10.0.0.0/8", "not an address", false),
    ])
    func contains(range: String, address: String, expected: Bool) throws {
        #expect(try #require(IPAddressRange(range)).contains(address) == expected)
    }

    @Test("Things that aren't addresses or ranges are refused", arguments: [
        "", "10.0.0", "10.0.0.0/33", "fd00::/129", "10.0.0.0/-1", "10.0.0.0/x", "localhost", "10.0.0.0/8/8",
    ])
    func invalid(text: String) {
        #expect(IPAddressRange(text) == nil)
    }

    @Test("A proxy inside a trusted range has its X-Forwarded-For believed; one outside doesn't")
    func resolveWithRanges() {
        let trusted: Set<String> = ["10.0.0.0/8", "not-a-range"]
        #expect(ClientAddress.resolve(peer: "10.0.1.5", forwardedFor: "203.0.113.9, 10.0.1.9", trustedProxies: trusted) == "203.0.113.9")
        #expect(ClientAddress.resolve(peer: "192.0.2.1", forwardedFor: "203.0.113.9", trustedProxies: trusted) == "192.0.2.1")
    }
}

@Suite("SMTP email and configurable limits")
struct SandboxSupportTests {
    static let from = SMTPAddress("santa@example.com", name: "Secret Santa")
    static let email = MagicLinkEmail.message(to: "ann@example.com", link: "https://x/auth/email?t=tok", code: "123456")

    final class Delivered: Sendable {
        let messages = Mutex<[SMTPMessage]>([])
    }

    /// A sender whose deliveries are recorded or fail with `error`, logging to `recorder`.
    static func sender(_ recorder: LogRecorder, failingWith error: (any Error)? = nil, delivered: Delivered? = nil) throws -> SMTPEmailSender {
        let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
        return SMTPEmailSender(from: from, logger: logs.logger(.email)) { message in
            if let error { throw error }
            delivered?.messages.withLock { $0.append(message) }
        }
    }

    @Test("Each email goes out as one plain-text message from the configured sender to its address")
    func smtpSend() async throws {
        let recorder = LogRecorder()
        let delivered = Delivered()
        try await Self.sender(recorder, delivered: delivered).send(Self.email)
        #expect(delivered.messages.withLock { $0 } == [
            SMTPMessage(from: Self.from, to: [SMTPAddress("ann@example.com")], subject: Self.email.subject, textBody: Self.email.textBody),
        ])
        let logged = try #require(recorder.entries(LogMessage.emailSent, from: .email).first)
        #expect(logged.level == .debug)
        #expect(!logged.text.contains("ann@example.com") && !logged.text.contains("123456"))
    }

    @Test("A refusal is logged as its step and code, without the server's words, and sending fails")
    func smtpRefused() async throws {
        let recorder = LogRecorder()
        let refusal = SMTPError.rejected(step: .recipient, code: 550, message: "5.1.1 <ann@example.com> no such user")
        await #expect(throws: EmailDeliveryError.failed) { try await Self.sender(recorder, failingWith: refusal).send(Self.email) }
        let logged = try #require(recorder.entries(LogMessage.emailFailed, from: .email).first)
        #expect(logged.level == .error)
        #expect(logged.metadata[SMTPEmailSender.EmailLogKey.smtpStep] == "recipient")
        #expect(logged.metadata[SMTPEmailSender.EmailLogKey.smtpCode] == "550")
        #expect(!logged.text.contains("ann@example.com"))
    }

    @Test("Other failures are logged as the error, and sending fails")
    func smtpOtherFailure() async throws {
        let recorder = LogRecorder()
        await #expect(throws: EmailDeliveryError.failed) { try await Self.sender(recorder, failingWith: SMTPError.timeout).send(Self.email) }
        let logged = try #require(recorder.entries(LogMessage.emailFailed, from: .email).first)
        #expect(logged.metadata[LogKey.error] == "\(String(reflecting: SMTPError.timeout))")
    }

    @Test("The configured sender talks to the configured SMTP server")
    func smtpClientWired() async throws {
        // Nothing listens on port 9, so the attempt fails, which proves it was made.
        let client = SMTPClient(configuration: SMTPConfiguration(host: "127.0.0.1", port: 9, security: .none))
        let logs = try Logs(defaultLevel: .critical, componentLevels: nil, format: .text)
        let sender = SMTPEmailSender(client: client, from: Self.from, logger: logs.logger(.email))
        await #expect(throws: EmailDeliveryError.failed) { try await sender.send(Self.email) }
    }

    static func settings(
        host: String? = "smtp.example.com", port: Int? = nil, security: String = "starttls",
        username: String? = nil, password: String? = nil
    ) -> AppConfig.SMTP {
        AppConfig.SMTP(host: host, port: port, security: security, username: username, password: password, clientName: "santa.example.com")
    }

    @Test("SMTP settings are checked: a host, a known security, both credentials or neither, none never with credentials", arguments: [
        (settings(host: nil), ConfigurationError.missingSMTPHost),
        (settings(host: ""), .missingSMTPHost),
        (settings(security: "ssl"), .invalidSMTPSecurity("ssl")),
        (settings(username: "u"), .incompleteSMTPCredentials),
        (settings(password: "p"), .incompleteSMTPCredentials),
        (settings(security: "none", username: "u", password: "p"), .insecureSMTPCredentials),
    ])
    func smtpSettingsRefused(settings: AppConfig.SMTP, expected: ConfigurationError) {
        #expect(throws: expected) { try SMTPConfiguration(settings) }
    }

    @Test("Valid SMTP settings become the client's configuration")
    func smtpSettingsAccepted() throws {
        let login = try SMTPConfiguration(Self.settings(port: 2525, security: "tls", username: "u", password: "p"))
        #expect(login.host == "smtp.example.com" && login.port == 2525 && login.security == .tls)
        #expect(login.credentials == SMTPConfiguration.Credentials(username: "u", password: "p"))
        #expect(login.clientName == "santa.example.com")
        let mailbox = try SMTPConfiguration(Self.settings(security: "none"))
        #expect(mailbox.port == 25 && mailbox.credentials == nil)
    }

    @Test("EMAIL_SENDER=smtp is checked at startup, and an unencrypted connection is warned about", arguments: ["none", "starttls"])
    func smtpStartup(security: String) async throws {
        var config = TestDatabase.baseConfig()
        config.email.sender = "smtp"
        await #expect(throws: ConfigurationError.missingSMTPHost) { _ = try await buildApplication(config: config) }

        config.email.smtp = Self.settings(port: 2525, security: security)
        let recorder = LogRecorder()
        _ = try await buildApplication(config: config, logHandlers: recorder.factory)
        #expect(recorder.entries(LogMessage.smtpUnencrypted, from: .server).map(\.level) == (security == "none" ? [.warning] : []))
        #expect(recorder.entries(LogMessage.emailLogMode).isEmpty)
        let line = try #require(recorder.entries(LogMessage.configured, from: .server).first)
        let summary = try #require(line.metadata["configuration"].map { "\($0)" })
        #expect(summary.contains("smtp.example.com") && summary.contains("2525"))
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the email, SMTP and limit settings, with the spec's limits as defaults")
    func environmentNames() {
        let set = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "EMAIL_FROM_ADDRESS": "s@x.co", "EMAIL_FROM_NAME": "S",
            "SMTP_HOST": "mailpit", "SMTP_PORT": "1025", "SMTP_SECURITY": "none",
            "SMTP_USERNAME": "u", "SMTP_PASSWORD": "p", "SMTP_CLIENT_NAME": "santa.test",
            "LIMITS_EMAIL_STARTS_PER_ADDRESS": "7", "LIMITS_EMAIL_STARTS_PER_CLIENT": "1000", "LIMITS_FAILED_INVITE_LOOKUPS": "50",
        ])))
        #expect(set.email.fromAddress == "s@x.co" && set.email.fromName == "S")
        let smtp = set.email.smtp
        #expect(smtp.host == "mailpit" && smtp.port == 1025 && smtp.security == "none")
        #expect(smtp.username == "u" && smtp.password == "p" && smtp.clientName == "santa.test")
        #expect(set.limits.emailStartsPerAddress == 7)
        #expect(set.limits.emailStartsPerClient == 1000)
        #expect(set.limits.failedInviteLookups == 50)

        let defaults = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [:])))
        #expect(defaults.email.smtp.host == nil && defaults.email.smtp.port == nil)
        #expect(defaults.email.smtp.security == "starttls" && defaults.email.smtp.clientName == "localhost")
        #expect(defaults.limits.emailStartsPerAddress == 5)
        #expect(defaults.limits.emailStartsPerClient == 20)
        #expect(defaults.limits.failedInviteLookups == 10)
    }

    @Test("A configured limit is the one enforced", arguments: [2, 8])
    func configuredLimitsApply(perAddress: Int) async throws {
        try await withAuthHarness(configure: { $0.limits.emailStartsPerAddress = perAddress }) { harness in
            for _ in 0..<perAddress {
                SessionTests.expectStatus(try await EmailSignInTests.start("ann@example.com", in: harness), .accepted)
            }
            SessionTests.expectStatus(try await EmailSignInTests.start("ann@example.com", in: harness), .tooManyRequests, .rateLimited)
        }
    }

    @Test("A raised per-client limit lets one client start many sign-ins")
    func raisedClientLimit() async throws {
        try await withAuthHarness(configure: { $0.limits.emailStartsPerClient = 100 }) { harness in
            for index in 0..<30 {
                try await harness.services.emailSignIn.start(email: "user\(index)@example.com", clientAddress: "203.0.113.7")
            }
        }
    }

    @Test("A configured invite-lookup limit is the one enforced")
    func configuredInviteLimit() async throws {
        try await withAuthHarness(configure: { $0.limits.failedInviteLookups = 2 }) { harness in
            let bob = try await harness.user("Bob")
            for _ in 0..<2 { SessionTests.expectStatus(try await harness.send(.get, Endpoint.invite("ZZZZZZZZ"), token: bob), .notFound) }
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.invite("ZZZZZZZZ"), token: bob), .tooManyRequests, .rateLimited)
        }
    }
}
