//
//  SMTPClient.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

public import Foundation
public import NIOCore
public import NIOPosix

/// Submits plain-text email to an SMTP server (RFC 5321), one connection per message:
/// greeting, `EHLO`, `STARTTLS` and `EHLO` again when configured, `AUTH` when there are
/// credentials, then `MAIL FROM`, `RCPT TO`, `DATA` and `QUIT`.
///
/// Built on SwiftNIO and NIOSSL only, with no knowledge of the app using it.
public struct SMTPClient: Sendable {
    public let configuration: SMTPConfiguration
    let eventLoopGroup: any EventLoopGroup

    enum Command {
        static let hello = "EHLO "
        static let startTLS = "STARTTLS"
        static let authenticate = "AUTH"
        static let plain = "PLAIN"
        static let login = "LOGIN"
        static let mailFrom = "MAIL FROM:"
        static let recipient = "RCPT TO:"
        static let data = "DATA"
        static let endOfData = "."
        static let quit = "QUIT"
        static let space = " "
        static let nul = "\u{0}"
    }

    public init(configuration: SMTPConfiguration, eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.configuration = configuration
        self.eventLoopGroup = eventLoopGroup
    }

    /// Sends `message`. Returns once the server has accepted it.
    ///
    /// - Throws: `SMTPError` for invalid addresses, unsafe settings, and refusals; network and
    ///   TLS errors as they are.
    public func send(_ message: SMTPMessage, date: Date = Date()) async throws {
        guard configuration.credentials == nil || configuration.security != .none else {
            throw SMTPError.insecureAuthentication
        }
        try SMTPMessageEncoder.validate(message)
        let messageID = UUID().uuidString.lowercased() + String(SMTPMessageEncoder.at)
            + SMTPMessageEncoder.domain(of: message.from.address)
        let content = SMTPMessageEncoder.encode(message, date: date, messageID: messageID)

        let connection = try await SMTPConnection.open(configuration, on: eventLoopGroup)
        do {
            try await deliver(message, content: content, over: connection)
        } catch {
            await connection.close()
            throw error
        }
        // The message is accepted; how the goodbye goes doesn't change that.
        _ = try? await connection.send(Command.quit)
        await connection.close()
    }

    func deliver(_ message: SMTPMessage, content: String, over connection: SMTPConnection) async throws {
        try Self.expect(await connection.read(), [SMTPReplyCode.serviceReady], .greeting)
        var hello = try Self.expect(await connection.send(Command.hello + configuration.clientName), [SMTPReplyCode.ok], .hello)
        if configuration.security == .startTLS {
            guard SMTPExtensions(hello).supports(Command.startTLS) else { throw SMTPError.startTLSUnavailable }
            try Self.expect(await connection.send(Command.startTLS), [SMTPReplyCode.serviceReady], .startTLS)
            try await connection.startTLS()
            // The extensions offered before TLS can't be trusted (RFC 3207 §4.2), so ask again.
            hello = try Self.expect(await connection.send(Command.hello + configuration.clientName), [SMTPReplyCode.ok], .hello)
        }
        if let credentials = configuration.credentials {
            try await authenticate(credentials, offered: SMTPExtensions(hello), over: connection)
        }
        try Self.expect(await connection.send(Command.mailFrom + "<\(message.from.address)>"), [SMTPReplyCode.ok], .sender)
        for recipient in message.to {
            try Self.expect(
                await connection.send(Command.recipient + "<\(recipient.address)>"),
                [SMTPReplyCode.ok, SMTPReplyCode.willForward],
                .recipient
            )
        }
        try Self.expect(await connection.send(Command.data), [SMTPReplyCode.startMailInput], .data)
        try Self.expect(await connection.send(content + Command.endOfData), [SMTPReplyCode.ok], .message)
    }

    /// `AUTH PLAIN` (RFC 4616) when offered, else `AUTH LOGIN`.
    func authenticate(
        _ credentials: SMTPConfiguration.Credentials,
        offered extensions: SMTPExtensions,
        over connection: SMTPConnection
    ) async throws {
        let mechanisms = extensions.parameters(of: Command.authenticate)
        if mechanisms.contains(Command.plain) {
            let token = Self.base64(Command.nul + credentials.username + Command.nul + credentials.password)
            try Self.expect(
                await connection.send(Command.authenticate + Command.space + Command.plain + Command.space + token),
                [SMTPReplyCode.authenticated],
                .authentication
            )
        } else if mechanisms.contains(Command.login) {
            let more: Set = [SMTPReplyCode.continueAuthentication]
            try Self.expect(await connection.send(Command.authenticate + Command.space + Command.login), more, .authentication)
            try Self.expect(await connection.send(Self.base64(credentials.username)), more, .authentication)
            try Self.expect(await connection.send(Self.base64(credentials.password)), [SMTPReplyCode.authenticated], .authentication)
        } else {
            throw SMTPError.authenticationUnavailable
        }
    }

    @discardableResult
    static func expect(_ response: SMTPResponse, _ codes: Set<Int>, _ step: SMTPStep) throws(SMTPError) -> SMTPResponse {
        guard codes.contains(response.code) else {
            throw .rejected(step: step, code: response.code, message: response.lines.joined(separator: " "))
        }
        return response
    }

    static func base64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }
}
