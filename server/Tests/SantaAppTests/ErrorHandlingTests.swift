//
//  ErrorHandlingTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Configuration
import Crypto
import Foundation
import Logging
import PostgresMigrations
import PostgresNIO
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import OpenAPIRuntime
import SantaAPI
import Testing
@testable import SantaApp

@Suite("Error responses (spec §10)")
struct ErrorHandlingTests {
    struct SecretFailure: Error, CustomStringConvertible {
        static let secret = "db password is hunter2"
        var description: String { Self.secret }
    }

    /// A router with the real error middleware and one route that throws `error`.
    static func respond(throwing error: any Error & Sendable) async throws -> (HTTPResponse.Status, String) {
        let path = "/fails"
        let router = Router()
        router.add(middleware: ProblemMiddleware())
        router.get(.init(path)) { _, _ -> Response in throw error }
        return try await Application(router: router).test(.router) { client in
            try await client.execute(uri: path, method: .get) { response in
                (response.status, String(buffer: response.body))
            }
        }
    }

    static func wrapped(_ error: any Error) -> ServerError {
        ServerError(
            operationID: "fails",
            request: HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/fails"),
            requestBody: nil,
            requestMetadata: .init(),
            causeDescription: "fails",
            underlyingError: error
        )
    }

    @Test(
        "An unexpected error is a 500 internal_error that reveals nothing about it, also when wrapped by OpenAPI",
        arguments: [false, true]
    )
    func unexpectedErrors(wrappedByOpenAPI: Bool) async throws {
        let error: any Error & Sendable = wrappedByOpenAPI ? Self.wrapped(SecretFailure()) : SecretFailure()
        let (status, body) = try await Self.respond(throwing: error)
        #expect(status == .internalServerError)
        let problem = try JSONDecoder().decode(Components.Schemas.Problem.self, from: Data(body.utf8))
        #expect(problem.code == ErrorCode.internalError.rawValue)
        #expect(problem.detail == nil)
        #expect(!body.contains(SecretFailure.secret))
    }

    @Test("Draw problems and field errors appear when there are some, and are left out, not null, when there are none")
    func optionalProblemFields() async throws {
        func json(_ error: APIError) async throws -> [String: Any] {
            let (_, body) = try await Self.respond(throwing: error)
            return try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        }

        let draw = try await json(APIError(.drawInfeasible, drawProblems: [.init(code: .noValidDraw, memberIds: ["a", "b"])]))
        #expect((draw["drawProblems"] as? [[String: Any]])?.first?["memberIds"] as? [String] == ["a", "b"])
        #expect(draw["errors"] == nil)

        let fields = try await json(APIError(.validationFailed, fieldErrors: [.init(field: "name", message: "Too long.")]))
        #expect((fields["errors"] as? [[String: Any]])?.first?["field"] as? String == "name")
        #expect(fields["drawProblems"] == nil)

        let neither = try await json(APIError(.validationFailed))
        #expect(neither["errors"] == nil)
        #expect(neither["drawProblems"] == nil)
        #expect(neither["detail"] == nil)
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Edges of the account and session code")
struct AccountEdgeTests {
    @Test("Every migration can be reverted and applied again")
    func migrationsRevert() async throws {
        try await TestDatabase.withFreshDatabase { config in
            try await TestDatabase.withClient(config.postgres) { postgres in
                let migrations = await SantaApp.Database.makeMigrations()
                func tables() async throws -> Set<String> {
                    Set(try await postgres.query(
                        "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename <> \(DatabaseConstants.migrationTableName)",
                        logger: TestDatabase.logger
                    ).decode(String.self).collect())
                }
                try await migrations.apply(client: postgres, logger: TestDatabase.logger, dryRun: false)
                let created = try await tables()
                #expect(!created.isEmpty)
                try await migrations.revert(client: postgres, logger: TestDatabase.logger, dryRun: false)
                #expect(try await tables().isEmpty)
                try await migrations.apply(client: postgres, logger: TestDatabase.logger, dryRun: false)
                #expect(try await tables() == created)
            }
        }
    }

    @Test("Tokens work with the real clock")
    func systemClock() async throws {
        let tokens = await AccessTokens(
            key: SigningKey(privateKey: .init()), issuer: "i", audience: "a", timeSource: SystemTimeSource()
        )
        let user = UUID()
        #expect(try await tokens.verify(try await tokens.issue(userID: user, sessionID: UUID())).userID == user)
    }

    @Test("Updating a user who was deleted meanwhile fails as unauthenticated, without saving anything")
    func updateDeletedUser() async throws {
        try await withAuthHarness { harness in
            do {
                _ = try await harness.services.users.update(userID: UUID(), with: .init(displayName: "Ghost"))
                Issue.record("Updated a user who doesn't exist")
            } catch let error as APIError {
                #expect(error.code == .unauthenticated)
            }
        }
    }

    @Test("An unknown log level falls back to info; known ones are used", arguments: [
        ("loud", Logger.Level.info), ("debug", .debug), ("error", .error), ("trace", .trace),
    ])
    func logLevel(value: String, expected: Logger.Level) {
        let config = AppConfig(
            reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: ["LOG_LEVEL": value]))
        )
        #expect(config.logLevel == expected)
    }
}

@Suite("Framework errors keep the spec's codes")
struct FrameworkErrorTests {
    @Test("Hummingbird's own HTTP errors become problems with the matching spec code", arguments: [
        (HTTPResponse.Status.badRequest, ErrorCode.validationFailed),
        (.contentTooLarge, .validationFailed),
        (.unsupportedMediaType, .validationFailed),
        (.unauthorized, .unauthenticated),
        (.forbidden, .forbidden),
        (.notFound, .notFound),
        (.methodNotAllowed, .notFound),
        (.tooManyRequests, .rateLimited),
        (.serviceUnavailable, .internalError),
    ])
    func hummingbirdErrors(status: HTTPResponse.Status, code: ErrorCode) async throws {
        let (responseStatus, body) = try await ErrorHandlingTests.respond(throwing: HTTPError(status))
        let problem = try JSONDecoder().decode(Components.Schemas.Problem.self, from: Data(body.utf8))
        #expect(problem.code == code.rawValue)
        #expect(responseStatus == code.status)
    }
}
