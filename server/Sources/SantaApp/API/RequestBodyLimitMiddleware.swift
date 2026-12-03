//
//  RequestBodyLimitMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Hummingbird

/// Refuses request bodies over `maximumBytes` with `413`, before anything reads them, so a
/// client can't make the server buffer megabytes it has no use for. Bodies are read up to the
/// limit whether or not they declare a `Content-Length`.
struct RequestBodyLimitMiddleware<Context: RequestContext>: RouterMiddleware {
    /// The largest real request is an exclusions list of 100 pairs, about 8 KB; 64 KiB leaves
    /// plenty of room.
    static var maximumBytes: Int { 64 * 1024 }

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        var request = request
        _ = try await request.collectBody(upTo: Self.maximumBytes)
        return try await next(request, context)
    }
}
