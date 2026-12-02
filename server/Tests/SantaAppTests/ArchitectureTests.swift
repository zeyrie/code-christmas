//
//  ArchitectureTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Testing

/// Rules about where code lives, checked by reading the sources, so the layering holds as
/// the server grows.
@Suite("Architecture")
struct ArchitectureTests {
    static let appSources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/SantaApp")

    /// Paths under `Sources/SantaApp` that may touch the database: the stores, the migrations,
    /// and the one adapter that lets stores run queries on a pool or a transaction.
    static let databasePaths = ["Database/Stores/", "Database/Migrations/", "Database/QueryRunner.swift"]

    /// SQL statements, and calls that run queries directly instead of through a store.
    static let forbidden = [
        #"\bSELECT\b"#, #"\bINSERT\s+INTO\b"#, #"\bUPDATE\s+\w+(\s+\w+)?\s+SET\b"#, #"\bDELETE\s+FROM\b"#,
        #"\b(CREATE|DROP|ALTER)\s+(TABLE|INDEX)\b"#, #"\.query\("#, #"\.run\("#, #"unescaped:"#,
    ]

    /// Line numbers (from 1) of code lines in `source` that touch the database. Comment lines
    /// are skipped.
    static func databaseAccess(in source: String) throws -> [Int] {
        let patterns = try forbidden.map { try Regex($0) }
        return source.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, line in
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//"), patterns.contains(where: { code.contains($0) }) else { return nil }
            return index + 1
        }
    }

    /// Every Swift file under `Sources/SantaApp`, as a path relative to it.
    static func sourceFiles() throws -> [String] {
        let enumerator = try #require(FileManager.default.enumerator(atPath: appSources.path()))
        return enumerator.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted()
    }

    @Test("SQL and queries live only in stores, migrations and the query adapter")
    func databaseAccessOnlyInStores() throws {
        let files = try Self.sourceFiles()
        // The scan must actually see the stores, or it proves nothing.
        #expect(files.contains { $0.hasPrefix(Self.databasePaths[0]) })
        for file in files where !Self.databasePaths.contains(where: file.hasPrefix) {
            let source = try String(contentsOf: Self.appSources.appending(path: file), encoding: .utf8)
            for line in try Self.databaseAccess(in: source) {
                Issue.record("\(file):\(line) touches the database outside a store")
            }
        }
    }

    @Test("The scan flags SQL and direct queries, and ignores ordinary code and comments")
    func scannerDetects() throws {
        let flagged = [
            #"let rows = try await postgres.query("SELECT 1", logger: logger)"#,
            #"try await connection.run(query, logger: logger)"#,
            #""INSERT INTO users (id) VALUES (\(id))""#,
            #""UPDATE sessions SET revoked_at = \(now)""#,
            #""UPDATE users u SET display_name = \(name)""#,
            #""DELETE FROM users WHERE id = \(id)""#,
            #""CREATE TABLE things (id uuid)""#,
            #""SELECT \(unescaped: columns) FROM users""#,
        ]
        for line in flagged {
            #expect(try Self.databaseAccess(in: line) == [1], "Not flagged: \(line)")
        }

        let allowed = [
            "// Locks with SELECT … FOR UPDATE so concurrent refreshes queue up.",
            "/// Revokes every open session (UPDATE sessions SET …) of a user.",
            "try await store.revoke(sessionID: id, at: now, on: postgres)",
            "let selected = members.filter { $0.isSelected }",
            "try await postgres.withTransaction(logger: logger) { connection in",
        ]
        for line in allowed {
            #expect(try Self.databaseAccess(in: line).isEmpty, "Flagged: \(line)")
        }
        #expect(try Self.databaseAccess(in: "let a = 1\n\"SELECT 1\"\nlet b = 2") == [2])
    }
}
