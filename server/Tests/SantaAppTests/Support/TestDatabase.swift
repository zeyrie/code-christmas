//
//  TestDatabase.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Configuration
import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import PostgresNIO
@testable import SantaApp

/// Gives each test its own empty database on the local Postgres (`scripts/db.sh start`),
/// and drops it afterwards.
///
/// Connection settings come from the same environment variables as the server
/// (`POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`). Databases are
/// created and dropped through Postgres's maintenance database.
enum TestDatabase {
    /// Postgres's built-in maintenance database, always present.
    static let maintenanceDatabase = "postgres"
    /// Prefix of every database created by tests, so leftovers are easy to find.
    static let namePrefix = "santa_test_"
    static let logger = Logger(label: "santa-tests")

    static func baseConfig() -> AppConfig {
        var config = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider()))
        // The server refuses to start without a signing key; tests use one made per run.
        config.auth.signingKey = TestKeys.signingKey
        config.auth.emailCodeKey = TestKeys.emailCodeKey
        return config
    }

    /// Runs `body` with a config pointing at a freshly created database.
    static func withFreshDatabase<T: Sendable>(
        _ body: (AppConfig) async throws -> T
    ) async throws -> T {
        var config = baseConfig()
        let name = makeName()
        try await maintenance(config.postgres) { client in
            try await client.query("CREATE DATABASE \(unescaped: name)", logger: logger)
        }
        config.postgres.database = name
        do {
            let result = try await body(config)
            try await drop(name, using: config.postgres)
            return result
        } catch {
            try? await drop(name, using: config.postgres)
            throw error
        }
    }

    /// Runs `body` with a client connected to the database in `postgres`.
    @discardableResult
    static func withClient<T: Sendable>(
        _ postgres: AppConfig.Postgres,
        _ body: (PostgresClient) async throws -> T
    ) async throws -> T {
        let client = SantaApp.Database.makeClient(config: postgres, logger: logger)
        return try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await client.run() }
            defer { group.cancelAll() }
            return try await body(client)
        }
    }

    /// A unique, valid Postgres identifier: the prefix plus a UUID without dashes.
    private static func makeName() -> String {
        namePrefix + UUID().uuidString.lowercased().filter { $0 != "-" }
    }

    @discardableResult
    private static func maintenance<T: Sendable>(
        _ postgres: AppConfig.Postgres,
        _ body: (PostgresClient) async throws -> T
    ) async throws -> T {
        var maintenanceConfig = postgres
        maintenanceConfig.database = maintenanceDatabase
        return try await withClient(maintenanceConfig, body)
    }

    private static func drop(_ name: String, using postgres: AppConfig.Postgres) async throws {
        try await maintenance(postgres) { client in
            try await client.query("DROP DATABASE IF EXISTS \(unescaped: name) WITH (FORCE)", logger: logger)
        }
    }
}

/// Builds the app against a fresh database and runs `test` against its router.
/// Migrations have been applied by the time `test` runs.
func withTestApp<T: Sendable>(
    _ test: @escaping @Sendable (any TestClientProtocol, AppConfig) async throws -> T
) async throws -> T {
    try await TestDatabase.withFreshDatabase { config in
        let app = try await buildApplication(config: config)
        return try await app.test(.router) { client in
            try await test(client, config)
        }
    }
}
