//
//  OpenShipEmailTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 04/12/26.
//

import Configuration
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
@testable import SantaApp
import SMTPClient
import Synchronization
import Testing

@Suite("Sending through OpenShip")
struct OpenShipEmailTests {
    static let email = EmailMessage(to: "ann@example.com", subject: "Your link", textBody: "Code 123456")
    static let path = "/api/mail/send"

    /// What the stand-in received, and what it answers: from `replies` in order, then 202.
    final class Service: Sendable {
        struct Sent: Decodable, Equatable, Sendable {
            let from: String
            let to: [String]
            let replyTo: [String]?
            let subject: String
            let text: String
            let idempotencyKey: String
        }

        struct Request: Sendable {
            let headers: HTTPFields
            let text: String
            let body: Sent
        }

        private let received = Mutex<[Request]>([])
        private let replies: Mutex<[HTTPResponse.Status]>
        init(_ replies: [HTTPResponse.Status]) { self.replies = Mutex(replies) }

        var requests: [Request] { received.withLock { $0 } }

        func record(headers: HTTPFields, body: ByteBuffer) throws -> HTTPResponse.Status {
            let sent = try JSONDecoder().decode(Sent.self, from: Data(body.readableBytesView))
            received.withLock { $0.append(Request(headers: headers, text: String(buffer: body), body: sent)) }
            return replies.withLock { $0.isEmpty ? .accepted : $0.removeFirst() }
        }
    }

    /// The pauses a sender took.
    final class Pauses: Sendable {
        private let storage = Mutex<[Duration]>([])
        var taken: [Duration] { storage.withLock { $0 } }
        func take(_ duration: Duration) { storage.withLock { $0.append(duration) } }
    }

    /// Runs a stand-in for the API answering `replies`, with a sender pointed at it.
    static func withService(
        replies: [HTTPResponse.Status] = [], replyTo: String? = "hello@example.com",
        _ run: @Sendable (OpenShipEmailSender, Service, LogRecorder, Pauses) async throws -> Void
    ) async throws {
        let service = Service(replies)
        let router = Router()
        router.post(RouterPath(path)) { request, _ -> Response in
            var request = request
            let body = try await request.collectBody(upTo: 64 * 1024)
            // A refusal's receipt can name the address; the sender must not log it.
            return Response(
                status: try service.record(headers: request.headers, body: body),
                body: .init(byteBuffer: ByteBuffer(string: #"{"id":"msg_1","state":"queued","reason":"ann@example.com"}"#))
            )
        }
        let recorder = LogRecorder()
        let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
        let pauses = Pauses()
        try await Application(router: router).test(.live) { client in
            var sender = OpenShipEmailSender(apiKey: "os_key", from: "no-reply@example.com", replyTo: replyTo, logger: logs.logger(.email))
            sender.sendURL = "http://localhost:\(client.port!)\(path)"
            sender.pause = { pauses.take($0) }
            try await run(sender, service, recorder, pauses)
        }
    }

    static func expectNothingPrivate(in recorder: LogRecorder) {
        for entry in recorder.entries {
            #expect(!entry.text.contains("ann@example.com") && !entry.text.contains("123456") && !entry.text.contains("os_key"))
        }
    }

    @Test("An email is one request: the key as bearer, the address, reply address, subject, text and an idempotency key")
    func sends() async throws {
        try await Self.withService { sender, service, recorder, pauses in
            try await sender.send(Self.email)
            let request = try #require(service.requests.first)
            #expect(service.requests.count == 1)
            #expect(request.headers[.authorization] == "Bearer os_key")
            #expect(request.headers[.contentType] == "application/json")
            #expect(request.body.from == "no-reply@example.com" && request.body.to == ["ann@example.com"])
            #expect(request.body.replyTo == ["hello@example.com"])
            #expect(request.body.subject == "Your link" && request.body.text == "Code 123456")
            #expect(UUID(uuidString: request.body.idempotencyKey) != nil)
            #expect(pauses.taken.isEmpty)
            #expect(recorder.entries(LogMessage.emailSent, from: .email).map(\.level) == [.debug])
            Self.expectNothingPrivate(in: recorder)
        }
    }

    @Test("Without a reply address, the field is left out")
    func noReplyTo() async throws {
        try await Self.withService(replyTo: nil) { sender, service, _, _ in
            try await sender.send(Self.email)
            let request = try #require(service.requests.first)
            #expect(request.body.replyTo == nil && !request.text.contains("replyTo"))
        }
    }

    @Test("Each email has its own idempotency key")
    func distinctKeys() async throws {
        try await Self.withService { sender, service, _, _ in
            try await sender.send(Self.email)
            try await sender.send(Self.email)
            let keys = service.requests.map(\.body.idempotencyKey)
            #expect(keys.count == 2 && Set(keys).count == 2)
        }
    }

    @Test("A throttle, a timeout or a server error is retried after a pause, with the same key and body")
    func retries() async throws {
        try await Self.withService(replies: [.serviceUnavailable, .tooManyRequests]) { sender, service, recorder, pauses in
            try await sender.send(Self.email)
            #expect(service.requests.count == 3)
            #expect(Set(service.requests.map(\.text)).count == 1)
            #expect(pauses.taken == OpenShipRules.retryDelays)
            let retried = recorder.entries(LogMessage.emailRetried, from: .email)
            #expect(retried.map(\.level) == [.warning, .warning])
            #expect(retried.map { $0.metadata[LogKey.status] } == ["503", "429"])
            #expect(retried.map { $0.metadata[LogKey.attempt] } == ["1", "2"])
            #expect(recorder.entries(LogMessage.emailSent, from: .email).count == 1)
            Self.expectNothingPrivate(in: recorder)
        }
        try await Self.withService(replies: [.requestTimeout]) { sender, service, _, _ in
            try await sender.send(Self.email)
            #expect(service.requests.count == 2)
        }
    }

    @Test("After the last retry, sending fails and the last status is logged")
    func givesUp() async throws {
        try await Self.withService(replies: [.internalServerError, .badGateway, .serviceUnavailable]) { sender, service, recorder, _ in
            await #expect(throws: EmailDeliveryError.failed) { try await sender.send(Self.email) }
            #expect(service.requests.count == OpenShipRules.retryDelays.count + 1)
            let failed = try #require(recorder.entries(LogMessage.emailFailed, from: .email).first)
            #expect(failed.level == .error)
            #expect(failed.metadata[LogKey.status] == "503" && failed.metadata[LogKey.attempt] == "3")
            Self.expectNothingPrivate(in: recorder)
        }
    }

    @Test("Any other refusal fails at once, logged as its status", arguments: [
        HTTPResponse.Status.badRequest, .unauthorized, .forbidden, .conflict, .unprocessableContent,
    ])
    func refused(status: HTTPResponse.Status) async throws {
        try await Self.withService(replies: [status]) { sender, service, recorder, pauses in
            await #expect(throws: EmailDeliveryError.failed) { try await sender.send(Self.email) }
            #expect(service.requests.count == 1 && pauses.taken.isEmpty)
            let failed = try #require(recorder.entries(LogMessage.emailFailed, from: .email).first)
            #expect(failed.metadata[LogKey.status] == "\(status.code)")
            Self.expectNothingPrivate(in: recorder)
        }
    }

    @Test("When the API can't be reached, that's retried too, then logged as the error")
    func unreachable() async throws {
        let recorder = LogRecorder()
        let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
        let pauses = Pauses()
        // Nothing listens on port 9.
        var sender = OpenShipEmailSender(apiKey: "os_key", from: "no-reply@example.com", replyTo: nil, logger: logs.logger(.email))
        sender.sendURL = "http://127.0.0.1:9/api/mail/send"
        sender.timeout = .milliseconds(200)
        sender.pause = { pauses.take($0) }
        await #expect(throws: EmailDeliveryError.failed) { try await sender.send(Self.email) }
        #expect(pauses.taken == OpenShipRules.retryDelays)
        let failed = try #require(recorder.entries(LogMessage.emailFailed, from: .email).first)
        #expect(failed.metadata[LogKey.error] != nil && failed.metadata[LogKey.status] == nil)
        Self.expectNothingPrivate(in: recorder)
    }

    @Test("The real pause waits")
    func realPause() async throws {
        let sender = OpenShipEmailSender(apiKey: "k", from: "f@x.co", replyTo: nil, logger: Logger(label: "t"))
        let clock = ContinuousClock()
        let start = clock.now
        try await sender.pause(.milliseconds(20))
        #expect(clock.now - start >= .milliseconds(20))
        #expect(sender.sendURL == "https://api.openship.io/api/mail/send" && sender.timeout == OpenShipRules.timeout)
    }

    @Test("EMAIL_SENDER=openship needs a key; with one, it's the sender, and the key is never logged")
    func startup() async throws {
        var config = TestDatabase.baseConfig()
        config.email.sender = "openship"
        await #expect(throws: ConfigurationError.missingOpenShipAPIKey) { _ = try await buildApplication(config: config) }
        config.email.openShipAPIKey = ""
        await #expect(throws: ConfigurationError.missingOpenShipAPIKey) { _ = try await buildApplication(config: config) }
        #expect(ConfigurationError.missingOpenShipAPIKey.description.contains("OPENSHIP_MAIL_API_KEY"))

        config.email.openShipAPIKey = "os_secret_key"
        config.email.replyTo = "hello@example.com"
        let recorder = LogRecorder()
        _ = try await buildApplication(config: config, logHandlers: recorder.factory)
        #expect(recorder.entries(LogMessage.emailLogMode).isEmpty)
        let summary = "\(try #require(recorder.entries(LogMessage.configured, from: .server).first).metadata)"
        #expect(summary.contains("openship_key_set") && summary.contains("hello@example.com"))
        #expect(!recorder.entries.contains { $0.text.contains("os_secret_key") })

        let sender = try #require(try AppServices.emailSender(config.email, logger: Logger(label: "t")) as? OpenShipEmailSender)
        #expect(sender.apiKey == "os_secret_key" && sender.from == config.email.fromAddress && sender.replyTo == "hello@example.com")
    }

    @Test("Over SMTP, the reply address becomes the message's Reply-To")
    func smtpReplyTo() throws {
        var config = TestDatabase.baseConfig().email
        config.sender = "smtp"
        config.smtp.host = "smtp.example.com"
        config.replyTo = "hello@example.com"
        let sender = try #require(try AppServices.emailSender(config, logger: Logger(label: "t")) as? SMTPEmailSender)
        #expect(sender.message(for: Self.email).replyTo == SMTPAddress("hello@example.com"))
        config.replyTo = nil
        let plain = try #require(try AppServices.emailSender(config, logger: Logger(label: "t")) as? SMTPEmailSender)
        #expect(plain.message(for: Self.email).replyTo == nil)
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the reply address and the OpenShip key")
    func environmentNames() {
        let set = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "EMAIL_SENDER": "openship", "EMAIL_REPLY_TO": "hello@example.com", "OPENSHIP_MAIL_API_KEY": "k",
        ])))
        #expect(set.email.sender == "openship" && set.email.replyTo == "hello@example.com" && set.email.openShipAPIKey == "k")
        let unset = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [:])))
        #expect(unset.email.replyTo == nil && unset.email.openShipAPIKey == nil)
    }
}
