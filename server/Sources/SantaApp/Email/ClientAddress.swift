//
//  ClientAddress.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

/// The address a request came from, for per-client rate limits (spec §4.4).
enum ClientAddress {
    /// Set by `ClientAddressMiddleware` for the whole request. Nil when unknown.
    @TaskLocal static var current: String?

    /// The client's address. `X-Forwarded-For` is believed only when the request came from a
    /// trusted proxy; then the client is the rightmost address in it that isn't itself a
    /// trusted proxy (RFC 7239 §5.2: each proxy appends the address it received from).
    /// Otherwise anyone could pick their own address and escape the limit.
    ///
    /// Trusted proxies are addresses or CIDR ranges (`10.0.0.0/8`); entries that are neither
    /// are ignored.
    static func resolve(peer: String?, forwardedFor: String?, trustedProxies: Set<String>) -> String? {
        let ranges = trustedProxies.compactMap(IPAddressRange.init)
        func isTrusted(_ address: String) -> Bool { ranges.contains { $0.contains(address) } }
        guard let peer, isTrusted(peer), let forwardedFor else { return peer }
        let hops = forwardedFor.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return hops.reversed().first { !$0.isEmpty && !isTrusted($0) } ?? peer
    }
}

/// A request context that knows the connection's remote address.
struct AppRequestContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?

    init(source: Source) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
    }
}

/// Works out the client's address once per request and makes it available as
/// `ClientAddress.current`.
struct ClientAddressMiddleware: RouterMiddleware {
    typealias Context = AppRequestContext

    let trustedProxies: Set<String>

    func handle(
        _ request: Request,
        context: AppRequestContext,
        next: (Request, AppRequestContext) async throws -> Response
    ) async throws -> Response {
        let address = ClientAddress.resolve(
            peer: context.remoteAddress?.ipAddress,
            forwardedFor: request.headers[.xForwardedFor],
            trustedProxies: trustedProxies
        )
        return try await ClientAddress.$current.withValue(address) { try await next(request, context) }
    }
}

extension HTTPField.Name {
    static let xForwardedFor = Self("X-Forwarded-For")!
}
