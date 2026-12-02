//
//  RequestLoggingMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import Logging

/// Gives every log line of a request its request ID, and writes one access line per request:
/// method, matched route, status and duration.
///
/// The route is the template (`/v1/invites/{code}`), never the path itself, because paths
/// carry invite codes and IDs. Requests that matched no route are logged as `unmatched`.
/// Server errors are logged at `error`, client errors at `info`, the rest at `info` too.
struct RequestLoggingMiddleware<Context: RequestContext>: RouterMiddleware {
    let logger: Logger

    static var unmatchedRoute: String { "unmatched" }

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        try await RequestLogContext.$requestID.withValue(context.id) {
            try await RequestLogContext.$caller.withValue(RequestLogContext.CallerBox()) {
                try await handleLogged(request, context: context, next: next)
            }
        }
    }

    /// Runs the request, then writes its access line, inside the request's log context.
    private func handleLogged(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        let started = ContinuousClock.now
        let response = try await next(request, context)
        let elapsed = ContinuousClock.now - started
        let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        logger.log(
            level: response.status.code >= 500 ? .error : .info,
            LogMessage.request,
            metadata: [
                LogKey.method: .string(request.method.rawValue),
                LogKey.route: .string(context.endpointPath ?? Self.unmatchedRoute),
                LogKey.status: .stringConvertible(response.status.code),
                LogKey.durationMilliseconds: .string(String(format: "%.1f", milliseconds)),
            ]
        )
        return response
    }
}
