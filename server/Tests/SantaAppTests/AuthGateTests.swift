//
//  AuthGateTests.swift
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
import Yams
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Auth gate: bearer tokens and onboarding (spec §3.2, §4.1)")
struct AuthGateTests {
    typealias Expect = SessionTests

    @Test("A protected operation without a usable bearer token is unauthenticated", arguments: [
        nil, "", "Bearer", "Bearer ", "Bearer    ", "Bearer \t", "Basic dXNlcjpwYXNz", "Token abc", "Bearerabc",
    ])
    func missingOrMalformedHeader(authorization: String?) async throws {
        try await withAuthHarness { harness in
            Expect.expectStatus(
                try await harness.send(.get, Endpoint.me, authorization: authorization),
                .unauthorized,
                .unauthenticated
            )
        }
    }

    @Test("The Bearer scheme is case-insensitive", arguments: ["Bearer", "bearer", "BEARER", "bEaReR"])
    func schemeCase(scheme: String) async throws {
        try await withAuthHarness { harness in
            let token = try await harness.signIn(.google()).tokens.accessToken
            Expect.expectStatus(try await harness.send(.get, Endpoint.me, authorization: "\(scheme) \(token)"), .ok)
        }
    }

    @Test("An access token stops working when it expires: token_expired, so the app knows to refresh")
    func expiredAccessToken() async throws {
        try await withAuthHarness { harness in
            let tokens = try await harness.signIn(.google()).tokens
            harness.clock.advance(by: AuthRules.accessTokenLifetime - 1)
            Expect.expectStatus(try await harness.send(.get, Endpoint.me, token: tokens.accessToken), .ok)
            harness.clock.advance(by: 1)
            Expect.expectStatus(try await harness.send(.get, Endpoint.me, token: tokens.accessToken), .unauthorized, .tokenExpired)
        }
    }

    @Test("Open operations ignore the Authorization header entirely")
    func openOperationsIgnoreTokens() async throws {
        try await withAuthHarness { harness in
            Expect.expectStatus(try await harness.send(.get, Endpoint.health, authorization: "Bearer garbage"), .noContent)
            let tokens = try await harness.signIn(.google()).tokens
            Expect.expectStatus(
                try await harness.send(
                    .post, Endpoint.refresh, token: "garbage",
                    json: Components.Schemas.RefreshRequest(refreshToken: tokens.refreshToken)
                ),
                .ok
            )
        }
    }

    /// Display name × accepted terms version: only a name plus the current version passes.
    @Test("The onboarding gate: group endpoints need a display name and the current terms", arguments: [
        (name: nil as String?, terms: nil as Int?, passes: false),
        (name: nil, terms: 1, passes: false),
        (name: "Ann", terms: nil, passes: false),
        (name: "Ann", terms: 0, passes: false),
        (name: "Ann", terms: 2, passes: false),
        (name: "Ann", terms: 1, passes: true),
    ])
    func onboardingGate(name: String?, terms: Int?, passes: Bool) async throws {
        try await withAuthHarness { harness in
            #expect(harness.config.terms.currentVersion == 1, "Cases assume terms version 1")
            let tokens = try await harness.signIn(.google(name: nil)).tokens
            let userID = try await harness.services.tokens.verify(tokens.accessToken).userID
            try await harness.execute(
                "UPDATE users SET display_name = \(name), accepted_terms_version = \(terms) WHERE id = \(userID)"
            )

            let groups = try await harness.send(.get, Endpoint.groups, token: tokens.accessToken)
            if passes {
                // Through the gate: whatever the endpoint answers, the gate didn't stop it.
                #expect(![.unauthorized, .forbidden].contains(groups.status), "\(groups.status)")
            } else {
                Expect.expectStatus(groups, .forbidden, .onboardingRequired)
            }
            // Onboarding itself is never gated.
            let me = try await harness.send(.get, Endpoint.me, token: tokens.accessToken)
            Expect.expectStatus(me, .ok)
            #expect(try me.decode(Components.Schemas.Me.self).needsOnboarding == !passes)
        }
    }

    @Test("Every operation's access policy matches the contract: security: [] is exactly the open set")
    func policiesMatchContract() throws {
        let contractURL = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SantaAPI/openapi.yaml")
        let contract = try #require(try Yams.load(yaml: String(contentsOf: contractURL, encoding: .utf8)) as? [String: Any])
        let paths = try #require(contract["paths"] as? [String: [String: Any]])

        var all: Set<String> = []
        var open: Set<String> = []
        for (_, item) in paths {
            for (method, value) in item where ["get", "put", "post", "patch", "delete"].contains(method) {
                let operation = try #require(value as? [String: Any])
                let id = try #require(operation["operationId"] as? String)
                all.insert(id)
                if let security = operation["security"] as? [Any], security.isEmpty { open.insert(id) }
            }
        }

        #expect(open == AccessPolicy.openOperations)
        #expect(AccessPolicy.signedInOperations.isSubset(of: all))
        #expect(AccessPolicy.signedInOperations.isDisjoint(with: open))
        for id in all.subtracting(open).subtracting(AccessPolicy.signedInOperations) {
            #expect(AccessPolicy.of(operationID: id) == .onboarded, "\(id)")
        }
        #expect(AccessPolicy.of(operationID: "operationAddedLater") == .onboarded)
    }
}
