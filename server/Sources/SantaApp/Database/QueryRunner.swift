//
//  QueryRunner.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import PostgresNIO

/// Something that runs queries: the connection pool, or the single connection of a
/// transaction. Store methods take one, so a service can run several of them in one
/// transaction, or each on its own.
protocol QueryRunner: Sendable {
    func run(_ query: PostgresQuery, logger: Logger) async throws -> PostgresRowSequence
}

extension PostgresClient: QueryRunner {
    func run(_ query: PostgresQuery, logger: Logger) async throws -> PostgresRowSequence {
        try await self.query(query, logger: logger)
    }
}

extension PostgresConnection: QueryRunner {
    func run(_ query: PostgresQuery, logger: Logger) async throws -> PostgresRowSequence {
        try await self.query(query, logger: logger)
    }
}
