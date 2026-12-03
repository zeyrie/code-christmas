//
//  SkeletonTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import OpenAPIRuntime
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("S0 skeleton")
struct SkeletonTests {
    @Test("GET /v1/health returns 204")
    func health() async throws {
        try await withTestApp { client, _ in
            try await client.execute(uri: Endpoint.health, method: .get) { response in
                #expect(response.status == .noContent)
            }
        }
    }

    @Test("Migrations run on an empty database and create the migrations table")
    func migrationsRunOnEmptyDatabase() async throws {
        try await withTestApp { _, config in
            let table = DatabaseConstants.migrationTableName
            let exists = try await TestDatabase.withClient(config.postgres) { client in
                let rows = try await client.query(
                    "SELECT to_regclass(\(table)) IS NOT NULL",
                    logger: TestDatabase.logger
                )
                for try await value in rows.decode(Bool.self) { return value }
                return false
            }
            #expect(exists)
        }
    }

    @Test("Migrations can be applied again without changes")
    func migrationsAreIdempotent() async throws {
        try await TestDatabase.withFreshDatabase { config in
            for _ in 0..<2 {
                let app = try await buildApplication(config: config)
                try await app.test(.router) { client in
                    try await client.execute(uri: Endpoint.health, method: .get) { response in
                        #expect(response.status == .noContent)
                    }
                }
            }
        }
    }

    /// The stubs in `APIHandler+NotImplemented.swift` throw `APIError.notImplemented`. Which
    /// endpoints are still stubs changes every segment, so this checks the mechanism: thrown
    /// directly, or wrapped by the OpenAPI runtime as handler stubs are, it becomes a 501.
    @Test(
        "A stub's not_implemented becomes 501 problem+json, also when wrapped by the OpenAPI runtime",
        arguments: [false, true]
    )
    func notImplemented(wrappedByOpenAPI: Bool) async throws {
        let path = "/stub"
        let router = Router()
        router.add(middleware: ProblemMiddleware())
        router.get(.init(path)) { request, _ -> Response in
            guard wrappedByOpenAPI else { throw APIError.notImplemented }
            throw ServerError(
                operationID: "stub",
                request: request.head,
                requestBody: nil,
                requestMetadata: .init(),
                causeDescription: "stub",
                underlyingError: APIError.notImplemented
            )
        }
        try await Application(router: router).test(.router) { client in
            try await client.execute(uri: path, method: .get) { response in
                #expect(response.status == .notImplemented)
                #expect(response.headers[.contentType] == APIContract.Problem.mediaType)
                let problem = try decodeProblem(response.body)
                #expect(problem.code == ErrorCode.notImplemented.rawValue)
                #expect(problem.status == HTTPResponse.Status.notImplemented.code)
                #expect(problem._type == APIContract.Problem.defaultType)
            }
        }
    }

    @Test("An unknown route returns 404 not_found as problem+json")
    func unknownRoute() async throws {
        try await withTestApp { client, _ in
            try await client.execute(uri: Endpoint.unknown, method: .get) { response in
                #expect(response.status == .notFound)
                #expect(response.headers[.contentType] == APIContract.Problem.mediaType)
                let problem = try decodeProblem(response.body)
                #expect(problem.code == ErrorCode.notFound.rawValue)
            }
        }
    }

    @Test("A malformed request body returns 400 validation_failed")
    func malformedBody() async throws {
        // Valid JSON, but without the required `idToken`.
        let body = #"{"notIdToken": 1}"#
        try await withTestApp { client, _ in
            try await client.execute(
                uri: Endpoint.googleSignIn,
                method: .post,
                headers: [.contentType: APIContract.jsonMediaType],
                body: ByteBuffer(string: body)
            ) { response in
                #expect(response.status == .badRequest)
                let problem = try decodeProblem(response.body)
                #expect(problem.code == ErrorCode.validationFailed.rawValue)
            }
        }
    }

    @Test("Every error code maps to its documented HTTP status")
    func errorCodeStatuses() {
        // spec §10 error table.
        let expected: [HTTPResponse.Status: Set<ErrorCode>] = [
            .badRequest: [.validationFailed],
            .unauthorized: [.unauthenticated, .tokenExpired],
            .forbidden: [.forbidden, .onboardingRequired, .accountSuspended],
            .notFound: [.notFound],
            .conflict: [
                .groupNotOpen, .groupNotDrawn, .groupFull, .wishlistFull, .secretNameTaken,
                .settingLocked, .alreadyMember, .organizerCannotLeave, .wouldDropBelowMinimum,
                .appleReauthorizationRequired,
            ],
            .unprocessableContent: [.drawInfeasible, .insertionInfeasible],
            .tooManyRequests: [.rateLimited],
            .internalServerError: [.internalError],
            .notImplemented: [.notImplemented],
        ]
        #expect(expected.values.reduce(0) { $0 + $1.count } == ErrorCode.allCases.count)
        for (status, codes) in expected {
            for code in codes { #expect(code.status == status, "\(code)") }
        }
    }

    @Test("rate_limited sets Retry-After")
    func retryAfter() {
        let seconds = 30
        let response = ProblemResponse.make(for: APIError(.rateLimited, retryAfter: seconds))
        #expect(response.status == .tooManyRequests)
        #expect(response.headers[.retryAfter] == String(seconds))
    }
}

func decodeProblem(_ body: ByteBuffer) throws -> Components.Schemas.Problem {
    try JSONDecoder().decode(Components.Schemas.Problem.self, from: Data(body.readableBytesView))
}
