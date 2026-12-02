//
//  LoggingTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Configuration
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import PostgresNIO
import SantaAPI
import Synchronization
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Logging: useful, and never secret (spec §8)")
struct LoggingTests {
    typealias Expect = SessionTests

    static func accessLines(_ harness: AuthHarness) -> [LogRecorder.Entry] {
        harness.logs.entries(LogMessage.request, from: .http)
    }

    @Test("A whole session of use logs no token, code, email address or name, at any level")
    func noSecrets() async throws {
        try await withAuthHarness { harness in
            let email = "secret.person@example.com"
            let name = "Ann Secretname"
            let (token, code) = try await EmailSignInTests.startAndRead(email, in: harness)
            _ = try await EmailSignInTests.verify(.init(email: email, code: "000001" == code ? "000002" : "000001"), in: harness)
            let signedIn = try await EmailSignInTests.verify(.init(token: token), in: harness)
                .decode(Components.Schemas.AuthResponse.self)
            let access = signedIn.tokens.accessToken
            _ = try await harness.send(.patch, Endpoint.me, token: access, json: Components.Schemas.UpdateMeRequest(displayName: name))
            _ = try await harness.send(.get, Endpoint.me, token: access)
            let rotated = try await SessionTests.refresh(signedIn.tokens.refreshToken, in: harness)
                .decode(Components.Schemas.TokenPair.self)
            _ = try await SessionTests.refresh(signedIn.tokens.refreshToken, in: harness)  // reuse
            _ = try await harness.send(.get, Endpoint.me, token: "\(access)tampered")
            _ = try await harness.send(.post, Endpoint.logout, token: rotated.accessToken)

            let secrets = [
                email, "secret.person", name, token, code, access, signedIn.tokens.refreshToken,
                rotated.accessToken, rotated.refreshToken,
            ]
            let entries = harness.logs.entries
            #expect(entries.count > 10, "The flow should have logged plenty")
            for entry in entries {
                for secret in secrets where entry.text.contains(secret) {
                    Issue.record("A log line contains a secret: \(entry.label) \(entry.message)")
                }
            }
        }
    }

    @Test("Every request gets one access line with method, route template, status and duration")
    func accessLine() async throws {
        try await withAuthHarness { harness in
            let groupID = UUID().wire
            let token = try await harness.onboardedUser().tokens.accessToken
            _ = try await harness.send(.get, Endpoint.path("/groups/\(groupID)"), token: token)
            _ = try await harness.send(.get, Endpoint.unknown)
            _ = try await harness.send(.get, Endpoint.health)

            let lines = Self.accessLines(harness)
            #expect(lines.count == 3)
            let routes = lines.map { $0.metadata[LogKey.route]?.description }
            // Hummingbird names requests that matched no route "NotFound".
            #expect(routes == ["/v1/groups/{groupId}", "NotFound", "/v1/health"])
            #expect(lines.map { $0.metadata[LogKey.status]?.description } == ["501", "404", "204"])
            #expect(lines.allSatisfy { $0.metadata[LogKey.method]?.description == "GET" })
            #expect(lines.allSatisfy { Double($0.metadata[LogKey.durationMilliseconds]?.description ?? "") != nil })
            // The path's ID never reaches the log.
            #expect(!harness.logs.entries.contains { $0.text.contains(groupID) })
        }
    }

    @Test("Server errors are access-logged at error, everything else at info")
    func accessLineLevels() async throws {
        struct Failure: Error {}
        let recorder = LogRecorder()
        let logs = try Logs(defaultLevel: .trace, componentLevels: nil, format: .text, factory: recorder.factory)
        let router = Router()
        router.add(middleware: RequestLoggingMiddleware(logger: logs.logger(.http)))
        router.add(middleware: ProblemMiddleware(logger: logs.logger(.http)))
        router.get("/ok") { _, _ in HTTPResponse.Status.noContent }
        router.get("/fails") { _, _ -> HTTPResponse.Status in throw Failure() }
        try await Application(router: router).test(.router) { client in
            for path in ["/ok", "/missing", "/fails"] {
                try await client.execute(uri: path, method: .get) { _ in }
            }
        }
        let lines = recorder.entries(LogMessage.request, from: .http)
        #expect(lines.map { $0.metadata[LogKey.status]?.description } == ["204", "404", "500"])
        #expect(lines.map(\.level) == [.info, .info, .error])
        // The unexpected error itself is logged at error, with what it was.
        #expect(recorder.entries(LogMessage.unhandledError, from: .http).map(\.level) == [.error])
    }

    @Test("Every line we write during a request carries its request ID, and the user and session once authenticated")
    func requestContext() async throws {
        try await withAuthHarness { harness in
            let signedIn = try await harness.onboardedUser()
            let caller = try await harness.services.tokens.verify(signedIn.tokens.accessToken)
            let before = harness.logs.entries.count
            _ = try await harness.send(.patch, Endpoint.me, token: signedIn.tokens.accessToken, json: Components.Schemas.UpdateMeRequest(displayName: "New"))

            let during = harness.logs.entries.dropFirst(before)
            let access = try #require(during.first { $0.message == LogMessage.request.description })
            let requestID = try #require(access.metadata[LogKey.requestID])
            // The Postgres driver also writes trace lines from its network threads, where the
            // request's context doesn't reach; everything at debug and above is ours.
            for line in during where line.level >= .debug && line.metadata[LogKey.requestID] != requestID {
                Issue.record("No request ID: \(line.label) \(line.message)")
            }
            #expect(during.filter { $0.metadata[LogKey.requestID] == nil }.allSatisfy { $0.level == .trace })

            let updated = try #require(during.first { $0.message == LogMessage.profileUpdated.description })
            #expect(updated.metadata[LogKey.userID]?.description == caller.userID.wire)
            #expect(updated.metadata[LogKey.sessionID]?.description == caller.sessionID.wire)
            #expect(updated.metadata[LogKey.fields] == .array([.string("displayName")]))
            // The access line, written after the handler, names the caller too.
            #expect(access.metadata[LogKey.userID]?.description == caller.userID.wire)
            #expect(access.metadata[LogKey.sessionID]?.description == caller.sessionID.wire)
        }
    }

    @Test("Security events are logged at levels that stand out, naming the session or reason")
    func securityEvents() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google(subject: "events")).tokens
            let session = try await harness.services.tokens.verify(first.accessToken).sessionID
            _ = try await SessionTests.refresh(first.refreshToken, in: harness)
            _ = try await SessionTests.refresh(first.refreshToken, in: harness)
            _ = try await harness.send(.get, Endpoint.me, token: "x.y.z")

            let reuse = try #require(harness.logs.entries(LogMessage.refreshTokenReused, from: .sessions).first)
            #expect(reuse.level == .warning)
            #expect(reuse.metadata[LogKey.sessionID]?.description == session.wire)

            let rejected = try #require(harness.logs.entries(LogMessage.accessTokenRejected, from: .auth).last)
            #expect(rejected.level == .notice)
            #expect(rejected.metadata[LogKey.reason]?.description == AccessTokens.Rejection.malformed.rawValue)
        }
    }

    @Test("Sign-ins log how the account was found")
    func signInOutcome() async throws {
        try await withAuthHarness { harness in
            _ = try await harness.signIn(.google(subject: "a", email: "o@example.com"))
            _ = try await harness.signIn(.google(subject: "a", email: "o@example.com"))
            _ = try await harness.signIn(.apple(email: "o@example.com"))
            let outcomes = harness.logs.entries(LogMessage.signedIn, from: .accounts).map { $0.metadata[LogKey.outcome]?.description }
            #expect(outcomes == [
                Accounts.Resolution.newUser.rawValue, Accounts.Resolution.knownIdentity.rawValue,
                Accounts.Resolution.linkedByEmail.rawValue,
            ])
        }
    }

    @Test("The startup line describes the configuration without revealing either key")
    func startupLine() async throws {
        try await withAuthHarness { harness in
            let line = try #require(harness.logs.entries(LogMessage.configured, from: .server).first)
            let keys = [harness.config.auth.signingKey, harness.config.auth.emailCodeKey].compactMap { $0 }
            #expect(keys.count == 2)
            for key in keys { #expect(!line.text.contains(key)) }
            #expect(line.text.contains("email_sender"))
            #expect(line.text.contains("log_levels"))
        }
    }

    @Test("Log mode warns at startup, and is the only place an email's link and code are logged")
    func logSenderWarns() async throws {
        let recorder = LogRecorder()
        let config = TestDatabase.baseConfig()
        _ = try await buildApplication(config: config, logHandlers: recorder.factory)
        #expect(recorder.entries(LogMessage.emailLogMode, from: .server).map(\.level) == [.warning])

        let logs = try Logs(defaultLevel: .info, componentLevels: nil, format: .text, factory: recorder.factory)
        let sender = LogEmailSender(logger: logs.logger(.email))
        try await sender.send(MagicLinkEmail.message(to: "dev@example.com", link: "https://x/auth/email?t=abc", code: "123456"))
        let logged = try #require(recorder.entries(LogMessage.emailLogged, from: .email).first)
        #expect(logged.level == .notice)
        #expect(logged.text.contains("123456"))
    }

    @Test("Component levels override the default, per component")
    func componentLevels() throws {
        let logs = try Logs(defaultLevel: .info, componentLevels: " auth=debug , database=error", format: .text)
        #expect(logs.logger(.auth).logLevel == .debug)
        #expect(logs.logger(.database).logLevel == .error)
        for component in LogComponent.allCases where ![.auth, .database].contains(component) {
            #expect(logs.logger(component).logLevel == .info, "\(component)")
        }
    }

    @Test("A component level a logger is below is not written; one it's at or above is")
    func levelFiltering() throws {
        let recorder = LogRecorder()
        let logs = try Logs(defaultLevel: .warning, componentLevels: "auth=debug", format: .text, factory: recorder.factory)
        logs.logger(.sessions).info("hidden")
        logs.logger(.sessions).warning("shown")
        logs.logger(.auth).debug("shown")
        logs.logger(.auth).trace("hidden")
        #expect(recorder.entries.map(\.message) == ["shown", "shown"])
    }

    @Test("Unknown components or levels in LOG_COMPONENT_LEVELS stop the server", arguments: [
        "auth", "auth=", "=debug", "auth=loud", "billing=debug", "auth=debug,email", "auth:debug",
    ])
    func invalidComponentLevels(value: String) async throws {
        #expect(throws: ConfigurationError.self) {
            _ = try Logs(defaultLevel: .info, componentLevels: value, format: .text)
        }
        var config = TestDatabase.baseConfig()
        config.logComponentLevels = value
        await #expect(throws: ConfigurationError.self) { _ = try await buildApplication(config: config) }
    }

    @Test("Environment variables choose the format and component levels; an unknown format falls back to text", arguments: [
        ("json", LogFormat.json), ("text", .text), ("xml", .text),
    ])
    func formatFromEnvironment(value: String, expected: LogFormat) {
        let config = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: ["LOG_FORMAT": value, "LOG_COMPONENT_LEVELS": "auth=debug"])))
        #expect(config.logFormat == expected)
        #expect(config.logComponentLevels == "auth=debug")
    }

    @Test("JSON lines are single JSON objects with the standard fields, request context and nested metadata")
    func jsonFormat() throws {
        let lines = Mutex<[String]>([])
        var logger = Logger(label: LogComponent.auth.label) { label in
            JSONLogHandler(label: label, metadataProvider: RequestLogContext.metadataProvider) { line in
                lines.withLock { $0.append(line) }
            }
        }
        logger.logLevel = .debug
        logger[metadataKey: "handler_key"] = "handler"
        RequestLogContext.$requestID.withValue("req-1") {
            logger.notice("Something happened", metadata: ["count": "3", "nested": ["a": "b"], "list": ["x", "y"]])
        }

        let written = lines.withLock { $0 }
        #expect(written.count == 1)
        #expect(!written[0].contains("\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(written[0].utf8)) as? [String: Any])
        #expect(object["level"] as? String == "notice")
        #expect(object["label"] as? String == "santa.auth")
        #expect(object["message"] as? String == "Something happened")
        #expect(object[LogKey.requestID] as? String == "req-1")
        #expect(object["handler_key"] as? String == "handler")
        #expect(object["count"] as? String == "3")
        #expect((object["nested"] as? [String: String]) == ["a": "b"])
        #expect((object["list"] as? [String]) == ["x", "y"])
        #expect(object["source"] as? String == "SantaAppTests")
        let timestamp = try #require(object["timestamp"] as? String)
        #expect(try Date(timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) <= Date())
    }

    @Test("LOG_FORMAT=json makes every component write JSON lines; text makes it write text")
    func formatChoosesHandler() {
        let provider = RequestLogContext.metadataProvider
        #expect(Logs.standardOutput(.json)("santa.auth", provider) is JSONLogHandler)
        #expect(Logs.standardOutput(.text)("santa.auth", provider) is StreamLogHandler)
    }

    @Test("A JSON line without metadata or request context still has the standard fields")
    func jsonWithoutMetadata() throws {
        let lines = Mutex<[String]>([])
        let logger = Logger(label: "santa.server") { label in
            JSONLogHandler(label: label) { line in lines.withLock { $0.append(line) } }
        }
        logger.info("Plain")
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(lines.withLock { $0 }[0].utf8)) as? [String: Any]
        )
        #expect(Set(object.keys) == ["timestamp", "level", "label", "message", "source"])
    }

    @Test("The default JSON writer writes whole lines to standard output")
    func jsonStandardOutput() {
        // Writing must not throw or trap; the line itself goes to the test run's output.
        JSONLogHandler.standardOutput(#"{"message":"JSON writer test line"}"#)
    }

    @Test("A session ended early refuses its still-valid access token, logged with the reason")
    func expiredSession() async throws {
        try await withAuthHarness { harness in
            let tokens = try await harness.signIn(.google()).tokens
            let caller = try await harness.services.tokens.verify(tokens.accessToken)
            // An operator ends the session now, before the access token runs out.
            try await harness.execute("UPDATE sessions SET expires_at = \(harness.clock.now) WHERE id = \(caller.sessionID)")

            Expect.expectStatus(try await harness.send(.get, Endpoint.me, token: tokens.accessToken), .unauthorized, .unauthenticated)
            let refusal = try #require(harness.logs.entries(LogMessage.sessionCheckFailed, from: .sessions).last)
            #expect(refusal.metadata[LogKey.reason]?.description == Sessions.SessionRefusal.expired.rawValue)
            #expect(refusal.metadata[LogKey.sessionID]?.description == caller.sessionID.wire)
        }
    }
}
