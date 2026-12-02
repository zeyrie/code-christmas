//
//  FakeSMTPServer.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import SMTPClient
import Testing

/// The fixture certificate for `localhost` (see Fixtures/README.md).
enum TestTLS {
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")

    static func certificate() throws -> NIOSSLCertificate {
        try #require(try NIOSSLCertificate.fromPEMFile(fixtures.appending(path: "test-cert.pem").path()).first)
    }

    static func serverContext() throws -> NIOSSLContext {
        let key = try NIOSSLPrivateKey(file: fixtures.appending(path: "test-key.pem").path(), format: .pem)
        return try NIOSSLContext(configuration: .makeServerConfiguration(
            certificateChain: [.certificate(try certificate())], privateKey: .privateKey(key)
        ))
    }

    /// A client configuration that trusts only the fixture certificate.
    static func trustingFixture() throws -> TLSConfiguration {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.trustRoots = .certificates([try certificate()])
        return configuration
    }
}

/// The server's side of one SMTP connection, driven line by line by a test script.
final class FakeSMTPSession {
    let channel: any Channel
    private var input: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator
    private let output: NIOAsyncChannelOutboundWriter<ByteBuffer>
    private var pending: [UInt8] = []

    init(channel: any Channel, input: NIOAsyncChannelInboundStream<ByteBuffer>, output: NIOAsyncChannelOutboundWriter<ByteBuffer>) {
        self.channel = channel
        self.input = input.makeAsyncIterator()
        self.output = output
    }

    /// Sends `text` as it is, line endings included.
    func raw(_ text: String) async throws {
        try await output.write(ByteBuffer(string: text))
    }

    /// Sends one reply line.
    func reply(_ line: String) async throws {
        try await raw(line + "\r\n")
    }

    /// Greets and answers `EHLO` with `extensions`.
    func greetAndHello(_ extensions: [String]) async throws {
        try await reply("220 fake.test ESMTP ready")
        #expect(try await line() == "EHLO localhost")
        try await hello(extensions)
    }

    /// A multi-line `EHLO` reply listing `extensions`.
    func hello(_ extensions: [String]) async throws {
        let lines = ["fake.test greets localhost"] + extensions
        let text = lines.enumerated().map { index, line in
            "250" + (index == lines.count - 1 ? " " : "-") + line + "\r\n"
        }.joined()
        try await raw(text)
    }

    /// The next line the client sent, without its CRLF.
    func line() async throws -> String {
        while true {
            if let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = pending[..<end]
                pending.removeSubrange(...end)
                #expect(line.last == UInt8(ascii: "\r"), "Lines must end in CRLF")
                return String(decoding: line.dropLast(), as: UTF8.self)
            }
            guard let bytes = try await input.next() else { throw SessionEnded() }
            pending += Array(buffer: bytes)
        }
    }

    /// The message after `DATA`, up to the line with a single dot, with CRLF line endings.
    func message() async throws -> String {
        var lines: [String] = []
        while case let next = try await line(), next != "." { lines.append(next) }
        return lines.map { $0 + "\r\n" }.joined()
    }

    /// Sends `reply` (agreeing to `STARTTLS`) and starts TLS in the same event-loop step, as
    /// a real server must: the client's TLS hello can follow the reply at once, and has to
    /// meet TLS rather than be read as plain text.
    func startTLS(after reply: String) async throws {
        let context = try TestTLS.serverContext()
        let bytes = ByteBuffer(string: reply + "\r\n")
        try await channel.eventLoop.flatSubmit { [channel] () -> EventLoopFuture<Void> in
            let written = channel.writeAndFlush(bytes)
            do {
                try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context), position: .first)
            } catch {
                return channel.eventLoop.makeFailedFuture(error)
            }
            return written
        }.get()
    }

    /// Waits until the client hangs up, and returns any lines it sent first.
    @discardableResult
    func waitForClose() async throws -> [String] {
        var lines: [String] = []
        do {
            while true { lines.append(try await line()) }
        } catch is SessionEnded {
            return lines
        }
    }

    func close() async throws {
        try await channel.close()
    }

    struct SessionEnded: Error {}
}

/// A one-connection SMTP server on localhost whose side of the conversation is a test script.
enum FakeSMTPServer {
    /// Runs `script` for the first connection while `client` talks to the server, and returns
    /// what the client did. Errors in the script fail the test. With `implicitTLS`, TLS starts
    /// as the connection is accepted, before the client's first byte can arrive.
    static func run(
        implicitTLS: Bool = false,
        script: @escaping @Sendable (FakeSMTPSession) async throws -> Void,
        client: @Sendable (Int) async throws -> Void
    ) async throws -> Result<Void, any Error> {
        let tls = implicitTLS ? try TestTLS.serverContext() : nil
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .bind(host: "127.0.0.1", port: 0) { channel in
                channel.eventLoop.makeCompletedFuture {
                    if let tls { try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls)) }
                    return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }
        let port = try #require(server.channel.localAddress?.port)
        return try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await server.executeThenClose { connections in
                    for try await connection in connections {
                        try await connection.executeThenClose { input, output in
                            try await script(FakeSMTPSession(channel: connection.channel, input: input, output: output))
                        }
                        return
                    }
                }
            }
            let result: Result<Void, any Error>
            do {
                try await client(port)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            try await group.waitForAll()
            return result
        }
    }

    /// A client configuration for the fake server: localhost, a short timeout, and trust in the
    /// fixture certificate.
    static func configuration(
        port: Int,
        security: SMTPConfiguration.Security,
        credentials: SMTPConfiguration.Credentials? = nil,
        timeout: TimeAmount = .seconds(5)
    ) throws -> SMTPConfiguration {
        SMTPConfiguration(
            host: "localhost", port: port, security: security, credentials: credentials,
            timeout: timeout, tlsConfiguration: try TestTLS.trustingFixture()
        )
    }
}
