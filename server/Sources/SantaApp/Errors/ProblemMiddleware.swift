//
//  ProblemMiddleware.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import OpenAPIRuntime
import PostgresNIO

/// Turns every error into an RFC 9457 `application/problem+json` response with a `code`.
///
/// Handles errors thrown by our handlers (`APIError`, possibly wrapped in the OpenAPI
/// runtime's `ServerError`), request-decoding failures from the generated code, and
/// Hummingbird's own errors (for example an unknown route). Anything else is a 500, with
/// the details logged but never sent to the client.
///
/// Unexpected errors are logged at `error` with everything known about them; expected ones
/// (a client sending a bad token, say) at `debug` with their code.
struct ProblemMiddleware<Context: RequestContext>: RouterMiddleware {
    let logger: Logger

    init(logger: Logger = Logger(label: LogComponent.http.label)) {
        self.logger = logger
    }

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        do {
            return try await next(request, context)
        } catch {
            let apiError = Self.apiError(for: error)
            if apiError.code == .internalError {
                logger.error(LogMessage.unhandledError, metadata: [LogKey.error: "\(String(reflecting: error))"])
            } else {
                logger.debug(LogMessage.requestFailed, metadata: [LogKey.errorCode: .string(apiError.code.rawValue)])
            }
            return ProblemResponse.make(for: apiError)
        }
    }

    static func apiError(for error: any Error) -> APIError {
        switch error {
        case let error as APIError:
            return error
        case let error as ServerError:
            if let underlying = error.underlyingError as? APIError {
                return underlying
            }
            // A rule broken inside a database transaction: the transaction rolled back, and the
            // rule's error is the answer. (Every route that uses the database is an API route.)
            if let transaction = error.underlyingError as? PostgresTransactionError, transaction.closureError is APIError {
                return transaction.closureError as! APIError
            }
            // The generated code failed to parse the request (bad JSON, missing field, wrong type,
            // unsupported content type, ...). These come back as 4xx statuses. The parser's own
            // description names Swift types and decoder internals, so it isn't passed on.
            if (400..<500).contains(error.httpStatus.code) {
                return APIError(.validationFailed, detail: RequestProblem.detail(for: error.httpStatus))
            }
            return APIError(.internalError)
        case let error as any HTTPResponseError:
            let code = code(forStatus: error.status)
            return APIError(code, detail: code == .validationFailed ? RequestProblem.detail(for: error.status) : nil)
        default:
            return APIError(.internalError)
        }
    }

    private static func code(forStatus status: HTTPResponse.Status) -> ErrorCode {
        switch status.code {
        case 400, 413, 415: .validationFailed
        case 401: .unauthenticated
        case 403: .forbidden
        case 404, 405: .notFound
        case 429: .rateLimited
        default: .internalError
        }
    }
}

/// Encodes an `APIError` as an `application/problem+json` response.
enum ProblemResponse {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func make(for error: APIError) -> Response {
        var headers: HTTPFields = [.contentType: APIContract.Problem.mediaType]
        if let retryAfter = error.retryAfter {
            headers[.retryAfter] = String(retryAfter)
        }
        // JSONEncoder only fails on non-finite floating-point numbers, and a problem holds
        // only strings and integers, so this can't throw.
        let data = try! Self.encoder.encode(error.problem)
        return Response(
            status: error.code.status,
            headers: headers,
            body: .init(byteBuffer: ByteBuffer(bytes: data))
        )
    }
}

/// What a client is told about a request the API couldn't read.
enum RequestProblem {
    static let unreadable = "The request couldn't be read: check that its JSON body and parameters match the API."
    static let notJSON = "The request body must be JSON, sent with Content-Type: application/json."
    static let tooLarge = "The request body is larger than this server accepts."

    static func detail(for status: HTTPResponse.Status) -> String {
        switch status {
        case .unsupportedMediaType: notJSON
        case .contentTooLarge: tooLarge
        default: unreadable
        }
    }
}
