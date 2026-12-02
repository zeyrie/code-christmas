//
//  Application+build.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
public import Hummingbird
import Logging
import OpenAPIHummingbird
import PostgresMigrations
import PostgresNIO
import SantaAPI

/// Builds the server. Used by the executable and by tests.
///
/// Before the server accepts requests, all pending database migrations are applied.
///
/// - Parameter timeSource: The clock every expiry decision uses. Tests pass one they control.
/// - Throws: `ConfigurationError` if required configuration is missing or invalid, so the
///   server refuses to start.
public func buildApplication(
    config: AppConfig,
    timeSource: any TimeSource = SystemTimeSource()
) async throws -> some ApplicationProtocol {
    var logger = Logger(label: ServerConstants.loggerLabel)
    logger.logLevel = config.logLevel

    let postgres = Database.makeClient(config: config.postgres, logger: logger)
    let migrations = await Database.makeMigrations()

    let router = Router()
    router.add(middleware: ProblemMiddleware())
    // Logs method, path and status with the request ID; never headers or bodies (spec §8).
    router.add(middleware: LogRequestsMiddleware(.info))

    let services = try await AppServices(config: config, postgres: postgres, timeSource: timeSource, logger: logger)
    let auth = AuthMiddleware(
        tokens: services.tokens, sessions: services.sessions, currentTermsVersion: config.terms.currentVersion
    )
    try APIHandler(services: services).registerHandlers(
        on: router,
        serverURL: APIContract.baseURL,
        middlewares: [auth]
    )

    var app = Application(
        router: router,
        configuration: .init(address: .hostname(config.http.host, port: config.http.port)),
        services: [postgres],
        logger: logger
    )
    app.beforeServerStarts { [logger] in
        try await migrations.apply(client: postgres, logger: logger, dryRun: false)
    }
    return app
}
