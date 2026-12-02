//
//  EmptyBodyMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import HTTPTypes
import OpenAPIRuntime

/// Passes a request that carries no body on as having none.
///
/// The HTTP transport always hands the generated code a body object, even for a request with
/// no body, and the generated code then tries to decode an optional JSON body from nothing and
/// fails. So an operation whose body is optional (`POST /invites/{code}/join`, `DELETE /me`)
/// could never be called without one. A body is absent when it's known to be empty, or when
/// the request has neither `Content-Length` nor `Transfer-Encoding` (RFC 9112 §6.3).
struct EmptyBodyMiddleware: ServerMiddleware {
    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        metadata: ServerRequestMetadata,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, ServerRequestMetadata) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try await next(request, Self.hasBody(request, body) ? body : nil, metadata)
    }

    static func hasBody(_ request: HTTPRequest, _ body: HTTPBody?) -> Bool {
        guard let body else { return false }
        if body.length == .known(0) { return false }
        let framed = request.headerFields[.contentLength] != nil || request.headerFields[.transferEncoding] != nil
        return framed
    }
}
