//
//  SecurityHeadersMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import HTTPTypes
import Hummingbird

/// Headers every response carries (spec §8), unless the response sets its own: browsers must
/// use HTTPS for a year, mustn't guess content types, frame the server, or send referrers, and
/// responses load nothing. Pages that need styles set their own policy.
struct SecurityHeadersMiddleware<Context: RequestContext>: RouterMiddleware {
    static var headers: HTTPFields {
        [
            HTTPField.Name("Strict-Transport-Security")!: "max-age=31536000",
            HTTPField.Name("X-Content-Type-Options")!: "nosniff",
            HTTPField.Name("X-Frame-Options")!: "DENY",
            HTTPField.Name("Referrer-Policy")!: "no-referrer",
            HTTPField.Name("Content-Security-Policy")!: "default-src 'none'; frame-ancestors 'none'",
        ]
    }

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        var response = try await next(request, context)
        for field in Self.headers where response.headers[field.name] == nil {
            response.headers.append(field)
        }
        return response
    }
}
