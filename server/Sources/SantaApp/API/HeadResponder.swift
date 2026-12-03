//
//  HeadResponder.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Hummingbird

/// Answers `HEAD` for every `GET` route (RFC 9110 §9.3.2): the same status and headers as
/// `GET`, without the body. Uptime monitors commonly use it. It wraps the router's responder,
/// because the router matches routes by method before any middleware runs; the access log
/// therefore shows these requests as `GET`.
struct HeadResponder<Inner: HTTPResponder>: HTTPResponder {
    let inner: Inner

    init(_ inner: Inner) {
        self.inner = inner
    }

    func respond(to request: Request, context: Inner.Context) async throws -> Response {
        guard request.method == .head else { return try await inner.respond(to: request, context: context) }
        var head = request.head
        head.method = .get
        var response = try await inner.respond(to: Request(head: head, body: request.body), context: context)
        response.body = ResponseBody()
        return response
    }
}
