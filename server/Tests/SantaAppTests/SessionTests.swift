//
//  SessionTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Sessions: rotation, reuse, sliding expiry, logout (spec §4.1)")
struct SessionTests {
    typealias TokenPair = Components.Schemas.TokenPair

    static func refresh(_ token: String, in harness: AuthHarness) async throws -> TestResponse {
        try await harness.send(.post, Endpoint.refresh, json: Components.Schemas.RefreshRequest(refreshToken: token))
    }

    static func expectStatus(
        _ response: TestResponse,
        _ status: HTTPResponse.Status,
        _ code: ErrorCode? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(response.status == status, sourceLocation: sourceLocation)
        if let code { #expect(response.problemCode == code.rawValue, sourceLocation: sourceLocation) }
    }

    @Test("A refresh returns a new pair; the new tokens work and the old refresh token doesn't")
    func rotation() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google()).tokens
            let response = try await Self.refresh(first.refreshToken, in: harness)
            Self.expectStatus(response, .ok)
            let second = try response.decode(TokenPair.self)

            #expect(second.refreshToken != first.refreshToken)
            #expect(second.accessTokenExpiresIn == Int(AuthRules.accessTokenLifetime))
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: second.accessToken), .ok)
            Self.expectStatus(try await Self.refresh(second.refreshToken, in: harness), .ok)
        }
    }

    @Test("Reusing a rotated refresh token revokes the whole session at once, and only that session")
    func reuseRevokesSession() async throws {
        try await withAuthHarness { harness in
            // Two sign-ins of the same user: two sessions.
            let otherDevice = try await harness.signIn(.google(subject: "reuse")).tokens
            let thisDevice = try await harness.signIn(.google(subject: "reuse")).tokens
            let rotated = try await Self.refresh(thisDevice.refreshToken, in: harness).decode(TokenPair.self)

            // The old token comes back: reuse.
            Self.expectStatus(try await Self.refresh(thisDevice.refreshToken, in: harness), .unauthorized, .unauthenticated)
            // Everything from that session stops working immediately.
            Self.expectStatus(try await Self.refresh(rotated.refreshToken, in: harness), .unauthorized, .unauthenticated)
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: rotated.accessToken), .unauthorized, .unauthenticated)
            // The other session is untouched.
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: otherDevice.accessToken), .ok)
            Self.expectStatus(try await Self.refresh(otherDevice.refreshToken, in: harness), .ok)
        }
    }

    @Test("Two uses of one refresh token at once: exactly one succeeds, and the session is then revoked as reuse")
    func concurrentRefresh() async throws {
        try await withAuthHarness { harness in
            let tokens = try await harness.signIn(.google()).tokens
            let responses = try await withThrowingTaskGroup(of: TestResponse.self) { group in
                for _ in 0..<2 { group.addTask { try await Self.refresh(tokens.refreshToken, in: harness) } }
                return try await group.collect()
            }
            let winners = try responses.filter { $0.status == .ok }.map { try $0.decode(TokenPair.self) }
            #expect(winners.count == 1)
            #expect(responses.filter { $0.status == .unauthorized }.count == 1)
            let winner = try #require(winners.first)
            Self.expectStatus(try await Self.refresh(winner.refreshToken, in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("A refresh token expires 30 days after its last use: valid a second before, rejected at the moment")
    func slidingExpiry() async throws {
        try await withAuthHarness { harness in
            var tokens = try await harness.signIn(.google()).tokens
            // Used just before expiry, it slides another 30 days.
            harness.clock.advance(by: AuthRules.refreshTokenLifetime - 1)
            tokens = try await Self.refresh(tokens.refreshToken, in: harness).decode(TokenPair.self)
            harness.clock.advance(by: AuthRules.refreshTokenLifetime - 1)
            tokens = try await Self.refresh(tokens.refreshToken, in: harness).decode(TokenPair.self)
            // Unused for exactly 30 days, it's gone.
            harness.clock.advance(by: AuthRules.refreshTokenLifetime)
            Self.expectStatus(try await Self.refresh(tokens.refreshToken, in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("Tokens the server never issued are rejected", arguments: ["", "x", String(repeating: "A", count: 43)])
    func unknownToken(token: String) async throws {
        try await withAuthHarness { harness in
            Self.expectStatus(try await Self.refresh(token, in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("Only the SHA-256 of a refresh token is stored, never the token")
    func onlyHashesStored() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google()).tokens
            let second = try await Self.refresh(first.refreshToken, in: harness).decode(TokenPair.self)
            for token in [first.refreshToken, second.refreshToken] {
                let raw = Data(token.utf8)
                let rows = try await harness.postgres.query(
                    """
                    SELECT
                      (SELECT count(*) FROM sessions WHERE refresh_token_hash = \(raw)) +
                      (SELECT count(*) FROM retired_refresh_tokens WHERE token_hash = \(raw)),
                      (SELECT count(*) FROM sessions WHERE refresh_token_hash = \(RefreshToken.hash(token))) +
                      (SELECT count(*) FROM retired_refresh_tokens WHERE token_hash = \(RefreshToken.hash(token)))
                    """,
                    logger: TestDatabase.logger
                ).decode((Int, Int).self).collect()
                #expect(rows.first?.0 == 0, "The raw token is stored")
                #expect(rows.first?.1 == 1, "The hash isn't stored exactly once")
            }
        }
    }

    @Test("Refresh tokens are 256 random bits in base64url")
    func refreshTokenFormat() {
        let tokens = (0..<200).map { _ in RefreshToken.generate().value }
        #expect(Set(tokens).count == tokens.count)
        for token in tokens {
            #expect(Data(base64URLEncoded: token)?.count == AuthRules.refreshTokenByteCount)
            #expect(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        }
    }

    @Test("Logout ends that session at once; the user's other sessions carry on")
    func logout() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google(subject: "same")).tokens
            let second = try await harness.signIn(.google(subject: "same")).tokens

            Self.expectStatus(try await harness.send(.post, Endpoint.logout, token: first.accessToken), .noContent)
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: first.accessToken), .unauthorized, .unauthenticated)
            Self.expectStatus(try await Self.refresh(first.refreshToken, in: harness), .unauthorized, .unauthenticated)

            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: second.accessToken), .ok)
            Self.expectStatus(try await Self.refresh(second.refreshToken, in: harness), .ok)
        }
    }

    @Test("Logout needs a valid access token")
    func logoutNeedsToken() async throws {
        try await withAuthHarness { harness in
            Self.expectStatus(try await harness.send(.post, Endpoint.logout), .unauthorized, .unauthenticated)
            let tokens = try await harness.signIn(.google()).tokens
            harness.clock.advance(by: AuthRules.accessTokenLifetime)
            Self.expectStatus(try await harness.send(.post, Endpoint.logout, token: tokens.accessToken), .unauthorized, .tokenExpired)
        }
    }

    @Test("Suspension takes effect at once: requests and refreshes return account_suspended, and every session is revoked")
    func suspension() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google(subject: "suspended")).tokens
            let second = try await harness.signIn(.google(subject: "suspended")).tokens
            let userID = try await harness.services.tokens.verify(first.accessToken).userID
            try await harness.execute("UPDATE users SET suspended_at = \(harness.clock.now) WHERE id = \(userID)")

            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: first.accessToken), .forbidden, .accountSuspended)
            Self.expectStatus(try await Self.refresh(first.refreshToken, in: harness), .forbidden, .accountSuspended)
            let open = try await harness.postgres.query(
                "SELECT count(*) FROM sessions WHERE user_id = \(userID) AND revoked_at IS NULL",
                logger: TestDatabase.logger
            ).decode(Int.self).collect()
            #expect(open == [0])

            // Lifting the suspension doesn't bring the revoked sessions back.
            try await harness.execute("UPDATE users SET suspended_at = NULL WHERE id = \(userID)")
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: second.accessToken), .unauthorized, .unauthenticated)
            Self.expectStatus(try await Self.refresh(second.refreshToken, in: harness), .unauthorized, .unauthenticated)
        }
    }

    @Test("A suspended user can't sign in, and no session is opened")
    func suspendedSignIn() async throws {
        try await withAuthHarness { harness in
            let tokens = try await harness.signIn(.google(subject: "blocked")).tokens
            let userID = try await harness.services.tokens.verify(tokens.accessToken).userID
            try await harness.execute("UPDATE users SET suspended_at = \(harness.clock.now) WHERE id = \(userID)")

            do {
                _ = try await harness.signIn(.google(subject: "blocked"))
                Issue.record("A suspended user signed in")
            } catch let error as APIError {
                #expect(error.code == .accountSuspended)
            }
            let sessions = try await harness.postgres.query(
                "SELECT count(*) FROM sessions WHERE user_id = \(userID)", logger: TestDatabase.logger
            ).decode(Int.self).collect()
            #expect(sessions == [1])
        }
    }

    @Test("Deleting a user ends their access at once")
    func deletedUser() async throws {
        try await withAuthHarness { harness in
            let tokens = try await harness.signIn(.google()).tokens
            let userID = try await harness.services.tokens.verify(tokens.accessToken).userID
            try await harness.execute("DELETE FROM users WHERE id = \(userID)")
            Self.expectStatus(try await harness.send(.get, Endpoint.me, token: tokens.accessToken), .unauthorized, .unauthenticated)
            Self.expectStatus(try await Self.refresh(tokens.refreshToken, in: harness), .unauthorized, .unauthenticated)
        }
    }
}
