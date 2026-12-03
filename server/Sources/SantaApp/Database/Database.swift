//
//  Database.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Logging
import PostgresMigrations
import PostgresNIO

enum Database {
    /// Postgres runs on localhost or a private network (spec §8), so TLS is not used.
    static func makeClient(config: AppConfig.Postgres, logger: Logger) -> PostgresClient {
        PostgresClient(
            configuration: .init(
                host: config.host,
                port: config.port,
                username: config.username,
                password: config.password,
                database: config.database,
                tls: .disable
            ),
            backgroundLogger: logger
        )
    }

    /// All migrations, in order. Append new ones; never reorder or edit applied ones.
    ///
    /// These seven are the baseline from 0.1.0-beta.2, when every database was recreated: the
    /// betas before it had an eighth that patched earlier tables, folded in here.
    static let migrations: [any DatabaseMigration] = [
        CreateAccounts(),
        CreateEmailChallenges(),
        CreateAppleTokens(),
        CreateGroups(),
        CreateDraws(),
        CreateJoinRequests(),
        CreateNotifications(),
    ]

    static func makeMigrations() async -> DatabaseMigrations {
        let registry = DatabaseMigrations(migrationTableName: DatabaseConstants.migrationTableName)
        await registry.add(contentsOf: migrations)
        return registry
    }
}
