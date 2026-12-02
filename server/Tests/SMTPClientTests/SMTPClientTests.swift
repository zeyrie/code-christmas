//
//  SMTPClientTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import NIOCore
import NIOPosix
@testable import SMTPClient
import Testing

/// Base64 of `text`, as the tests expect to see it on the wire.
func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

@Suite("SMTP conversation")
struct SMTPConversationTests {
    static let message = SMTPMessage(
        from: SMTPAddress("santa@example.com", name: "Secret Santa"),
        to: [SMTPAddress("ann@example.com"), SMTPAddress("bob@example.org", name: "Bob")],
        subject: "Your sign-in link",
        textBody: "Line one\n.\nLine three"
    )
    static let credentials = SMTPConfiguration.Credentials(username: "user@example.com", password: "p4ss word")
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Without encryption or login: greeting, EHLO, MAIL, RCPT for each recipient, DATA, the message, QUIT")
    func plainConversation() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.greetAndHello(["PIPELINING", "8BITMIME"])
            #expect(try await session.line() == "MAIL FROM:<santa@example.com>")
            try await session.reply("250 2.1.0 ok")
            #expect(try await session.line() == "RCPT TO:<ann@example.com>")
            try await session.reply("250 2.1.5 ok")
            #expect(try await session.line() == "RCPT TO:<bob@example.org>")
            try await session.reply("251 2.1.5 will forward")
            #expect(try await session.line() == "DATA")
            try await session.reply("354 go ahead")
            let received = try await session.message()
            let expected = SMTPMessageEncoder.encode(Self.message, date: Self.date, messageID: "x")
            // Everything but the generated Message-ID is as encoded.
            let withoutID = { (text: String) in text.split(separator: "\r\n").filter { !$0.hasPrefix("Message-ID:") } }
            #expect(withoutID(received) == withoutID(expected))
            let generatedID = try Regex(#"Message-ID: <[0-9a-f-]{36}@example\.com>"#)
            #expect(received.contains(generatedID))
            try await session.reply("250 2.0.0 queued as 1234")
            #expect(try await session.line() == "QUIT")
            try await session.reply("221 bye")
            #expect(try await session.waitForClose() == [])
        }, client: { port in
            let client = SMTPClient(configuration: try FakeSMTPServer.configuration(port: port, security: .none))
            try await client.send(Self.message, date: Self.date)
        })
        try result.get()
    }

    @Test("STARTTLS upgrades before anything else, EHLO is asked again, and AUTH PLAIN logs in over TLS")
    func startTLSWithPlain() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.greetAndHello(["STARTTLS", "AUTH LOGIN"])
            #expect(try await session.line() == "STARTTLS")
            try await session.startTLS(after: "220 2.0.0 ready for TLS")
            #expect(try await session.line() == "EHLO localhost")
            // Only the extensions offered over TLS count: PLAIN appears just now.
            try await session.hello(["AUTH LOGIN plain"])
            #expect(try await session.line() == "AUTH PLAIN " + base64("\u{0}user@example.com\u{0}p4ss word"))
            try await session.reply("235 2.7.0 authenticated")
            try await session.acceptMessage()
            // The server hangs up instead of answering QUIT: the message was accepted, so
            // that's not a failure.
            #expect(try await session.line() == "QUIT")
            try await session.close()
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .startTLS, credentials: Self.credentials)
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        try result.get()
    }

    @Test("Implicit TLS from the first byte, with AUTH LOGIN when it's the only mechanism offered")
    func implicitTLSWithLogin() async throws {
        let result = try await FakeSMTPServer.run(implicitTLS: true, script: { session in
            try await session.greetAndHello(["AUTH LOGIN"])
            #expect(try await session.line() == "AUTH LOGIN")
            try await session.reply("334 VXNlcm5hbWU6")
            #expect(try await session.line() == base64("user@example.com"))
            try await session.reply("334 UGFzc3dvcmQ6")
            #expect(try await session.line() == base64("p4ss word"))
            try await session.reply("235 2.7.0 authenticated")
            try await session.acceptMessage()
            #expect(try await session.line() == "QUIT")
            try await session.reply("221 bye")
            try await session.waitForClose()
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .tls, credentials: Self.credentials)
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        try result.get()
    }

    /// Each step in turn answered with a refusal, on a STARTTLS connection that logs in.
    @Test("A refusal at any step stops the conversation, naming the step and the server's code", arguments: SMTPStep.allCases)
    func refusals(at step: SMTPStep) async throws {
        let refusal = (code: 554, text: "5.0.0 no thanks")
        let result = try await FakeSMTPServer.run(script: { session in
            func answer(_ wanted: SMTPStep, _ reply: String) async throws -> Bool {
                guard wanted == step else {
                    try await session.reply(reply)
                    return true
                }
                try await session.reply("\(refusal.code) \(refusal.text)")
                try await session.waitForClose()
                return false
            }
            guard try await answer(.greeting, "220 fake.test ready") else { return }
            _ = try await session.line()
            if step == .hello {
                _ = try await answer(.hello, "")
                return
            }
            try await session.hello(["STARTTLS"])
            _ = try await session.line()
            if step == .startTLS {
                _ = try await answer(.startTLS, "")
                return
            }
            try await session.startTLS(after: "220 go ahead")
            _ = try await session.line()
            try await session.hello(["AUTH PLAIN"])
            _ = try await session.line()
            guard try await answer(.authentication, "235 ok"),
                  try await session.line().hasPrefix("MAIL"), try await answer(.sender, "250 ok"),
                  try await session.line().hasPrefix("RCPT"), try await answer(.recipient, "250 ok")
            else { return }
            _ = try await session.line()
            guard try await answer(.data, "354 go") else { return }
            _ = try await session.message()
            _ = try await answer(.message, "250 ok")
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .startTLS, credentials: Self.credentials)
            let message = SMTPMessage(from: Self.message.from, to: [Self.message.to[0]], subject: "Hi", textBody: "Hello")
            try await SMTPClient(configuration: configuration).send(message)
        })
        #expect(throws: SMTPError.rejected(step: step, code: refusal.code, message: refusal.text)) { try result.get() }
    }

    @Test("AUTH LOGIN refused at the password step")
    func loginRefused() async throws {
        let result = try await FakeSMTPServer.run(implicitTLS: true, script: { session in
            try await session.greetAndHello(["AUTH LOGIN"])
            for _ in 0..<2 {
                _ = try await session.line()
                try await session.reply("334 next")
            }
            _ = try await session.line()
            try await session.reply("535 5.7.8 bad credentials")
            try await session.waitForClose()
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .tls, credentials: Self.credentials)
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        #expect(throws: SMTPError.rejected(step: .authentication, code: 535, message: "5.7.8 bad credentials")) { try result.get() }
    }

    @Test("A server that doesn't offer STARTTLS is refused before anything else is sent")
    func startTLSMissing() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.greetAndHello(["AUTH PLAIN"])
            #expect(try await session.waitForClose() == [])
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .startTLS, credentials: Self.credentials)
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        #expect(throws: SMTPError.startTLSUnavailable) { try result.get() }
    }

    @Test("Credentials with a server that offers neither PLAIN nor LOGIN stop before MAIL", arguments: [
        ["SIZE 1000"], ["AUTH CRAM-MD5 XOAUTH2"],
    ])
    func noUsableMechanism(extensions: [String]) async throws {
        let result = try await FakeSMTPServer.run(implicitTLS: true, script: { session in
            try await session.greetAndHello(extensions)
            #expect(try await session.waitForClose() == [])
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .tls, credentials: Self.credentials)
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        #expect(throws: SMTPError.authenticationUnavailable) { try result.get() }
    }

    @Test("Anything the server sends after agreeing to STARTTLS fails the connection instead of being read as TLS")
    func dataAfterStartTLS() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.greetAndHello(["STARTTLS"])
            _ = try await session.line()
            try await session.raw("220 ready\r\n250-injected\r\n")
            try await session.waitForClose()
        }, client: { port in
            try await SMTPClient(configuration: try FakeSMTPServer.configuration(port: port, security: .startTLS)).send(Self.message)
        })
        #expect(throws: SMTPError.unexpectedResponse) { try result.get() }
    }

    @Test("A reply nobody asked for fails the next command")
    func unsolicitedReply() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.raw("220 ready\r\n250 surprise\r\n")
            #expect(try await session.waitForClose() == [])
        }, client: { port in
            try await SMTPClient(configuration: try FakeSMTPServer.configuration(port: port, security: .none)).send(Self.message)
        })
        #expect(throws: SMTPError.unexpectedResponse) { try result.get() }
    }

    @Test("A greeting that isn't SMTP, or that never ends, fails the connection", arguments: [
        ("HTTP/1.1 400 Bad Request\r\n", SMTPError.malformedResponse),
        (String(repeating: "x", count: SMTPLineBuffer.maximumLineLength + 1), SMTPError.responseTooLong),
    ])
    func brokenGreeting(sent: String, expected: SMTPError) async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.raw(sent)
            try await session.waitForClose()
        }, client: { port in
            try await SMTPClient(configuration: try FakeSMTPServer.configuration(port: port, security: .none)).send(Self.message)
        })
        #expect(throws: expected) { try result.get() }
    }

    @Test("No reply within the timeout ends the attempt")
    func timeout() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.waitForClose()
        }, client: { port in
            let configuration = try FakeSMTPServer.configuration(port: port, security: .none, timeout: .milliseconds(200))
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        #expect(throws: SMTPError.timeout) { try result.get() }
    }

    @Test("A server that hangs up before accepting the message is an error")
    func hangUp() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.greetAndHello([])
            // Read the client's next command first: closing with it unread would reset the
            // connection instead, which the client reports as the network's error.
            #expect(try await session.line().hasPrefix("MAIL FROM:"))
            try await session.close()
        }, client: { port in
            try await SMTPClient(configuration: try FakeSMTPServer.configuration(port: port, security: .none)).send(Self.message)
        })
        #expect(throws: SMTPError.connectionClosed) { try result.get() }
    }

    @Test("An untrusted certificate fails the TLS handshake")
    func untrustedCertificate() async throws {
        let result = try await FakeSMTPServer.run(implicitTLS: true, script: { session in
            _ = try? await session.waitForClose()
        }, client: { port in
            // The system's roots, which don't include the fixture certificate.
            let configuration = SMTPConfiguration(host: "localhost", port: port, security: .tls, timeout: .seconds(5))
            try await SMTPClient(configuration: configuration).send(Self.message)
        })
        #expect(throws: (any Error).self) { try result.get() }
        if case .failure(let error) = result { #expect(!(error is SMTPError), "\(error)") }
    }

    @Test("Refused before connecting: credentials without encryption, bad addresses, no recipients", arguments: [
        (SMTPConfiguration.Security.none, credentials, message, SMTPError.insecureAuthentication),
        (.startTLS, nil, SMTPMessage(from: message.from, to: [], subject: "s", textBody: "b"), .noRecipients),
        (.startTLS, nil, SMTPMessage(from: SMTPAddress("bad\r\nRCPT TO:<x@y.z>"), to: message.to, subject: "s", textBody: "b"), .invalidAddress),
        (.startTLS, nil, SMTPMessage(from: message.from, to: [SMTPAddress("a@b.c>")], subject: "s", textBody: "b"), .invalidAddress),
    ] as [(SMTPConfiguration.Security, SMTPConfiguration.Credentials?, SMTPMessage, SMTPError)])
    func refusedBeforeConnecting(
        security: SMTPConfiguration.Security, credentials: SMTPConfiguration.Credentials?, message: SMTPMessage, expected: SMTPError
    ) async throws {
        // Port 9 (discard) on localhost: nothing listens, so any attempt to connect would fail differently.
        let client = SMTPClient(configuration: SMTPConfiguration(host: "127.0.0.1", port: 9, security: security, credentials: credentials))
        await #expect(throws: expected) { try await client.send(message) }
    }

    @Test("Once the connection has closed, sending fails with why it closed")
    func sendAfterClose() async throws {
        let result = try await FakeSMTPServer.run(script: { session in
            try await session.reply("220 ready")
            try await session.waitForClose()
        }, client: { port in
            let connection = try await SMTPConnection.open(try FakeSMTPServer.configuration(port: port, security: .none), on: .singletonMultiThreadedEventLoopGroup)
            #expect(try await connection.read().code == 220)
            await connection.close()
            _ = try await connection.send("NOOP")
        })
        #expect(throws: SMTPError.connectionClosed) { try result.get() }
    }

    @Test("A connection that can't be made is reported as the network's error")
    func connectionRefused() async throws {
        let client = SMTPClient(configuration: SMTPConfiguration(host: "127.0.0.1", port: 9, security: .none, timeout: .seconds(2)))
        let error = await #expect(throws: (any Error).self) { try await client.send(Self.message) }
        #expect(!(error is SMTPError))
    }
}

extension FakeSMTPSession {
    /// Accepts MAIL, one RCPT, DATA and the message.
    func acceptMessage() async throws {
        #expect(try await line().hasPrefix("MAIL FROM:"))
        try await reply("250 ok")
        while case let next = try await line(), next.hasPrefix("RCPT TO:") { try await reply("250 ok") }
        try await reply("354 go")
        _ = try await message()
        try await reply("250 queued")
    }
}

@Suite("SMTP configuration")
struct SMTPConfigurationTests {
    @Test("Each kind of security has its usual port, used unless one is given")
    func ports() {
        #expect(SMTPConfiguration.Security.allCases.map(\.defaultPort) == [587, 465, 25])
        #expect(SMTPConfiguration.Security.allCases.map(\.rawValue) == ["starttls", "tls", "none"])
        #expect(SMTPConfiguration(host: "h", security: .tls).port == 465)
        #expect(SMTPConfiguration(host: "h", port: 2525, security: .tls).port == 2525)
        let defaults = SMTPConfiguration(host: "h")
        #expect(defaults.security == .startTLS && defaults.port == 587 && defaults.credentials == nil)
        #expect(defaults.clientName == "localhost" && defaults.timeout == .seconds(30))
    }
}
