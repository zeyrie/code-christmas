//
//  SMTPConnection.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import NIOCore
import NIOPosix
import NIOSSL

/// Collects the server's replies on the event loop and hands them, one at a time, to whoever
/// is waiting. Fails the wait when no reply comes in time, the connection breaks, or the
/// server sends something that isn't SMTP.
final class SMTPResponseHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private let timeout: TimeAmount
    private var lines = SMTPLineBuffer()
    private var parser = SMTPResponseParser()
    private var received = CircularBuffer<SMTPResponse>()
    private var waiter: (promise: EventLoopPromise<SMTPResponse>, deadline: Scheduled<Void>)?
    /// The first thing that ended the connection; every later wait fails with it.
    private var failure: (any Error)?
    private var context: ChannelHandlerContext?

    init(timeout: TimeAmount) {
        self.timeout = timeout
    }

    /// Whether anything has arrived that hasn't been read: replies, or the start of one.
    var hasUnreadInput: Bool { !received.isEmpty || !lines.isEmpty || parser.isMidResponse }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    /// The next reply. One wait at a time: the conversation is strictly request, then reply.
    func nextResponse() -> EventLoopFuture<SMTPResponse> {
        let eventLoop = context!.eventLoop
        if let response = received.popFirst() { return eventLoop.makeSucceededFuture(response) }
        if let failure { return eventLoop.makeFailedFuture(failure) }
        let promise = eventLoop.makePromise(of: SMTPResponse.self)
        let deadline = eventLoop.assumeIsolated().scheduleTask(in: timeout) {
            self.fail(SMTPError.timeout)
            self.context?.close(promise: nil)
        }
        waiter = (promise, deadline)
        return promise.futureResult
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        lines.append(&bytes)
        do {
            while let line = try lines.nextLine() {
                if let response = try parser.parse(line) { deliver(response) }
            }
        } catch {
            fail(error)
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        fail(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(SMTPError.connectionClosed)
        context.fireChannelInactive()
    }

    private func deliver(_ response: SMTPResponse) {
        guard let waiter else { return received.append(response) }
        self.waiter = nil
        waiter.deadline.cancel()
        waiter.promise.succeed(response)
    }

    private func fail(_ error: any Error) {
        guard failure == nil else { return }
        failure = error
        guard let waiter else { return }
        self.waiter = nil
        waiter.deadline.cancel()
        waiter.promise.fail(error)
    }
}

/// One connection to an SMTP server: send a line, read the reply.
struct SMTPConnection: Sendable {
    static let lineEnd = "\r\n"

    let channel: any Channel
    let handler: NIOLoopBound<SMTPResponseHandler>
    let configuration: SMTPConfiguration

    /// Connects, starting TLS at once for `.tls`.
    static func open(_ configuration: SMTPConfiguration, on group: any EventLoopGroup) async throws -> SMTPConnection {
        let tlsContext = configuration.security == .tls ? try NIOSSLContext(configuration: configuration.tlsConfiguration) : nil
        let host = configuration.host
        let timeout = configuration.timeout
        // The handler is captured as it's added: a server quick to send something broken can
        // close the connection, and empty the pipeline, before connecting returns.
        return try await ClientBootstrap(group: group)
            .connectTimeout(timeout)
            .connect(host: host, port: configuration.port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    if let tlsContext {
                        try pipeline.addHandler(NIOSSLClientHandler(context: tlsContext, serverHostname: host))
                    }
                    let handler = SMTPResponseHandler(timeout: timeout)
                    try pipeline.addHandler(handler)
                    return SMTPConnection(
                        channel: channel,
                        handler: NIOLoopBound(handler, eventLoop: channel.eventLoop),
                        configuration: configuration
                    )
                }
            }
    }

    /// The next reply, such as the greeting.
    func read() async throws -> SMTPResponse {
        try await channel.eventLoop.flatSubmit { [handler] in handler.value.nextResponse() }.get()
    }

    /// Sends `text` and a line ending, and returns the reply. Fails if the server had already
    /// sent something unasked for. A write that fails closes the connection, so the wait fails
    /// with why it closed.
    func send(_ text: String) async throws -> SMTPResponse {
        let bytes = ByteBuffer(string: text + Self.lineEnd)
        return try await channel.eventLoop.flatSubmit { [handler, channel] in
            guard !handler.value.hasUnreadInput else { return channel.eventLoop.makeFailedFuture(SMTPError.unexpectedResponse) }
            let response = handler.value.nextResponse()
            channel.writeAndFlush(bytes).whenFailure { _ in channel.close(promise: nil) }
            return response
        }.get()
    }

    /// Puts TLS under the conversation after the server agreed to `STARTTLS`. Anything the
    /// server sent after agreeing arrived in plain text, so it fails the connection instead.
    func startTLS() async throws {
        let context = try NIOSSLContext(configuration: configuration.tlsConfiguration)
        let host = configuration.host
        try await channel.eventLoop.flatSubmit { [handler, channel] () -> EventLoopFuture<Void> in
            guard !handler.value.hasUnreadInput else { return channel.eventLoop.makeFailedFuture(SMTPError.unexpectedResponse) }
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(
                    NIOSSLClientHandler(context: context, serverHostname: host), position: .first
                )
            }
        }.get()
    }

    func close() async {
        try? await channel.close()
    }
}
