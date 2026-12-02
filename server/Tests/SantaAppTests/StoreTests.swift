//
//  StoreTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// Contracts of the stores: what each one reads and writes, what it leaves alone, and what
/// the schema guarantees underneath it. Services rely on these; a change that breaks one
/// shows up here before it shows up as a confusing failure higher up.
///
/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Stores against Postgres")
struct StoreTests {
    static let users = UserStore(logger: TestDatabase.logger)
    static let identities = IdentityStore(logger: TestDatabase.logger)
    static let sessions = SessionStore(logger: TestDatabase.logger)
    static let now = TestClock.start

    /// Runs `body` with a client on a fresh, migrated database.
    static func withStores(_ body: @escaping @Sendable (PostgresClient) async throws -> Void) async throws {
        try await withAuthHarness { harness in try await body(harness.postgres) }
    }

    static func expectUniqueViolation(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            Issue.record("No unique violation", sourceLocation: sourceLocation)
        } catch let error as PSQLError {
            #expect(error.serverInfo?[.sqlState] == PostgresError.Code.uniqueViolation.raw, sourceLocation: sourceLocation)
        } catch {
            Issue.record("Unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Users

    @Test("A created user reads back exactly as written, not suspended, with no terms accepted")
    func userRoundTrip() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: "Ann", email: "ann@example.com", createdAt: Self.now, on: db)
            let user = try #require(try await Self.users.find(id: id, on: db))
            #expect(user.profile == UserProfile(id: id, displayName: "Ann", email: "ann@example.com", acceptedTermsVersion: nil))
            #expect(!user.isSuspended)
            #expect(try await Self.users.find(id: UUID(), on: db) == nil)
        }
    }

    @Test("A user's email is unique, and found only by exact match")
    func userEmail() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: nil, email: "ann@example.com", createdAt: Self.now, on: db)
            #expect(try await Self.users.id(forEmail: "ann@example.com", on: db) == id)
            #expect(try await Self.users.id(forEmail: "Ann@example.com", on: db) == nil)
            await Self.expectUniqueViolation {
                _ = try await Self.users.create(displayName: nil, email: "ann@example.com", createdAt: Self.now, on: db)
            }
            // Users without an email don't collide.
            _ = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            _ = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
        }
    }

    @Test("A profile update writes the fields given and keeps the others; an unknown user gives nil")
    func userUpdate() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: "Ann", email: nil, createdAt: Self.now, on: db)

            let terms = try #require(try await Self.users.updateProfile(userID: id, displayName: nil, acceptedTermsVersion: 3, on: db))
            #expect(terms.profile.displayName == "Ann")
            #expect(terms.profile.acceptedTermsVersion == 3)

            let name = try #require(try await Self.users.updateProfile(userID: id, displayName: "Annie", acceptedTermsVersion: nil, on: db))
            #expect(name.profile.displayName == "Annie")
            #expect(name.profile.acceptedTermsVersion == 3)
            #expect(try await Self.users.find(id: id, on: db) == name)

            #expect(try await Self.users.updateProfile(userID: UUID(), displayName: "X", acceptedTermsVersion: 1, on: db) == nil)
        }
    }

    @Test("Filling a missing display name sets it once and never replaces it")
    func fillMissingDisplayName() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            try await Self.users.fillMissingDisplayName(userID: id, with: nil, on: db)
            #expect(try await Self.users.find(id: id, on: db)?.profile.displayName == nil)
            try await Self.users.fillMissingDisplayName(userID: id, with: "Ann", on: db)
            try await Self.users.fillMissingDisplayName(userID: id, with: "Other", on: db)
            #expect(try await Self.users.find(id: id, on: db)?.profile.displayName == "Ann")
        }
    }

    // MARK: Identities

    @Test("An identity belongs to one user: provider and subject together are unique")
    func identityUnique() async throws {
        try await Self.withStores { db in
            let ann = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            let bob = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            try await Self.identities.insert(userID: ann, provider: .google, subject: "s", email: nil, emailVerified: false, createdAt: Self.now, on: db)
            #expect(try await Self.identities.userID(provider: .google, subject: "s", on: db) == ann)
            #expect(try await Self.identities.userID(provider: .apple, subject: "s", on: db) == nil)

            await Self.expectUniqueViolation {
                try await Self.identities.insert(userID: bob, provider: .google, subject: "s", email: nil, emailVerified: false, createdAt: Self.now, on: db)
            }
            // The same subject at another provider is a different identity.
            try await Self.identities.insert(userID: bob, provider: .apple, subject: "s", email: nil, emailVerified: false, createdAt: Self.now, on: db)
        }
    }

    @Test("Providers are listed in the order they were added")
    func providerOrder() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            for (offset, provider) in [Components.Schemas.AuthProvider.email, .apple, .google].enumerated() {
                try await Self.identities.insert(
                    userID: id, provider: provider, subject: "s", email: nil, emailVerified: false,
                    createdAt: Self.now.addingTimeInterval(Double(offset)), on: db
                )
            }
            #expect(try await Self.identities.providers(userID: id, on: db) == [.email, .apple, .google])
            #expect(try await Self.identities.providers(userID: UUID(), on: db) == [])
        }
    }

    @Test("The schema only accepts known providers")
    func providerCheck() async throws {
        try await Self.withStores { db in
            let id = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            do {
                _ = try await db.query(
                    """
                    INSERT INTO auth_identities (user_id, provider, subject, email_verified, created_at)
                    VALUES (\(id), 'facebook', 's', false, \(Self.now))
                    """,
                    logger: TestDatabase.logger
                )
                Issue.record("An unknown provider was accepted")
            } catch let error as PSQLError {
                #expect(error.serverInfo?[.sqlState] == PostgresError.Code.checkViolation.raw)
            }
        }
    }

    // MARK: Sessions

    @Test("A session is found with its user by ID, and locked by its current token hash only")
    func sessionLookup() async throws {
        try await withAuthHarness { harness in
            let db = harness.postgres
            let userID = try await Self.users.create(displayName: "Ann", email: nil, createdAt: Self.now, on: db)
            let hash = RefreshToken.generate().hash
            let expiry = Self.now.addingTimeInterval(60)
            let id = try await Self.sessions.insert(userID: userID, refreshTokenHash: hash, createdAt: Self.now, expiresAt: expiry, on: db)

            let found = try #require(try await Self.sessions.findWithUser(sessionID: id, userID: userID, on: db))
            #expect(found.session == StoredSession(id: id, userID: userID, expiresAt: expiry, revokedAt: nil))
            #expect(found.user.profile.displayName == "Ann")
            #expect(try await Self.sessions.findWithUser(sessionID: id, userID: UUID(), on: db) == nil)

            let (current, unknown) = try await db.withTransaction(logger: TestDatabase.logger) { connection in
                (
                    try await Self.sessions.lockByCurrentToken(hash: hash, on: connection)?.session.id,
                    try await Self.sessions.lockByCurrentToken(hash: RefreshToken.generate().hash, on: connection)?.session.id
                )
            }
            #expect(current == id)
            #expect(unknown == nil)
        }
    }

    @Test("Rotating replaces the current hash, retires the old one, and moves last use and expiry")
    func sessionRotation() async throws {
        try await Self.withStores { db in
            let userID = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            let old = RefreshToken.generate().hash
            let new = RefreshToken.generate().hash
            let id = try await Self.sessions.insert(userID: userID, refreshTokenHash: old, createdAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)
            let later = Self.now.addingTimeInterval(30)
            let newExpiry = later.addingTimeInterval(60)

            try await Self.sessions.rotateToken(sessionID: id, from: old, to: new, usedAt: later, expiresAt: newExpiry, on: db)

            let (byOld, byNew) = try await db.withTransaction(logger: TestDatabase.logger) { connection in
                (
                    try await Self.sessions.lockByCurrentToken(hash: old, on: connection)?.session,
                    try await Self.sessions.lockByCurrentToken(hash: new, on: connection)?.session
                )
            }
            #expect(byOld == nil)
            #expect(byNew?.expiresAt == newExpiry)
            let (lastUsed, retired) = try await db.query(
                """
                SELECT s.last_used_at, (SELECT count(*) FROM retired_refresh_tokens r WHERE r.token_hash = \(old) AND r.session_id = \(id))
                FROM sessions s WHERE s.id = \(id)
                """,
                logger: TestDatabase.logger
            ).decode((Date, Int).self).collect()[0]
            #expect(lastUsed == later)
            #expect(retired == 1)
        }
    }

    @Test("Revoking keeps the first revocation time; revoking all touches only that user's open sessions")
    func sessionRevocation() async throws {
        try await Self.withStores { db in
            let ann = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            let bob = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            func open(_ user: UUID) async throws -> UUID {
                try await Self.sessions.insert(userID: user, refreshTokenHash: RefreshToken.generate().hash, createdAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)
            }
            let annFirst = try await open(ann)
            let annSecond = try await open(ann)
            let bobs = try await open(bob)
            func revokedAt(_ id: UUID, _ user: UUID) async throws -> Date? {
                try await Self.sessions.findWithUser(sessionID: id, userID: user, on: db)?.session.revokedAt
            }

            try await Self.sessions.revoke(sessionID: annFirst, at: Self.now, on: db)
            try await Self.sessions.revoke(sessionID: annFirst, at: Self.now.addingTimeInterval(10), on: db)
            #expect(try await revokedAt(annFirst, ann) == Self.now)

            try await Self.sessions.revokeAll(userID: ann, at: Self.now.addingTimeInterval(20), on: db)
            #expect(try await revokedAt(annFirst, ann) == Self.now)
            #expect(try await revokedAt(annSecond, ann) == Self.now.addingTimeInterval(20))
            #expect(try await revokedAt(bobs, bob) == nil)
        }
    }

    @Test("A retired token leads back to its session, which is revoked once; unknown tokens change nothing")
    func revokeByRetiredToken() async throws {
        try await Self.withStores { db in
            let userID = try await Self.users.create(displayName: nil, email: nil, createdAt: Self.now, on: db)
            let old = RefreshToken.generate().hash
            let id = try await Self.sessions.insert(userID: userID, refreshTokenHash: old, createdAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)
            try await Self.sessions.rotateToken(sessionID: id, from: old, to: RefreshToken.generate().hash, usedAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)

            try await Self.sessions.revokeSession(withRetiredToken: RefreshToken.generate().hash, at: Self.now, on: db)
            #expect(try await Self.sessions.findWithUser(sessionID: id, userID: userID, on: db)?.session.revokedAt == nil)

            try await Self.sessions.revokeSession(withRetiredToken: old, at: Self.now, on: db)
            try await Self.sessions.revokeSession(withRetiredToken: old, at: Self.now.addingTimeInterval(5), on: db)
            #expect(try await Self.sessions.findWithUser(sessionID: id, userID: userID, on: db)?.session.revokedAt == Self.now)
        }
    }

    @Test("A session is usable only while not revoked and before its expiry")
    func sessionUsability() {
        let session = StoredSession(id: UUID(), userID: UUID(), expiresAt: Self.now, revokedAt: nil)
        #expect(session.isUsable(at: Self.now.addingTimeInterval(-1)))
        #expect(!session.isUsable(at: Self.now))
        let revoked = StoredSession(id: UUID(), userID: UUID(), expiresAt: Self.now, revokedAt: Self.now.addingTimeInterval(-10))
        #expect(!revoked.isUsable(at: Self.now.addingTimeInterval(-5)))
    }

    // MARK: Schema-wide

    @Test("Deleting a user removes their identities, sessions and retired tokens, and nobody else's")
    func deleteCascades() async throws {
        try await Self.withStores { db in
            func seed(_ email: String) async throws -> UUID {
                let id = try await Self.users.create(displayName: nil, email: email, createdAt: Self.now, on: db)
                try await Self.identities.insert(userID: id, provider: .email, subject: email, email: email, emailVerified: true, createdAt: Self.now, on: db)
                let old = RefreshToken.generate().hash
                let session = try await Self.sessions.insert(userID: id, refreshTokenHash: old, createdAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)
                try await Self.sessions.rotateToken(sessionID: session, from: old, to: RefreshToken.generate().hash, usedAt: Self.now, expiresAt: Self.now.addingTimeInterval(60), on: db)
                return id
            }
            func counts(_ id: UUID) async throws -> [Int] {
                try await db.query(
                    """
                    SELECT (SELECT count(*) FROM auth_identities WHERE user_id = \(id)),
                           (SELECT count(*) FROM sessions WHERE user_id = \(id)),
                           (SELECT count(*) FROM retired_refresh_tokens r JOIN sessions s ON s.id = r.session_id WHERE s.user_id = \(id)),
                           (SELECT count(*) FROM retired_refresh_tokens)
                    """,
                    logger: TestDatabase.logger
                ).decode((Int, Int, Int, Int).self).collect().map { [$0.0, $0.1, $0.2, $0.3] }[0]
            }
            let ann = try await seed("ann@example.com")
            let bob = try await seed("bob@example.com")

            _ = try await db.query("DELETE FROM users WHERE id = \(ann)", logger: TestDatabase.logger)
            #expect(try await counts(ann) == [0, 0, 0, 1])
            #expect(try await counts(bob) == [1, 1, 1, 1])
        }
    }

    @Test("Writes made through stores inside a transaction that fails are all rolled back")
    func transactionRollback() async throws {
        struct Abort: Error {}
        try await Self.withStores { db in
            await #expect(throws: PostgresTransactionError.self) {
                try await db.withTransaction(logger: TestDatabase.logger) { connection in
                    let id = try await Self.users.create(displayName: nil, email: "rolled@example.com", createdAt: Self.now, on: connection)
                    try await Self.identities.insert(userID: id, provider: .email, subject: "rolled", email: nil, emailVerified: true, createdAt: Self.now, on: connection)
                    throw Abort()
                }
            }
            let user = try await Self.users.id(forEmail: "rolled@example.com", on: db)
            let identity = try await Self.identities.userID(provider: .email, subject: "rolled", on: db)
            #expect(user == nil)
            #expect(identity == nil)
        }
    }
}
