//
//  MeTests.swift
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
@Suite("Profile: GET and PATCH /me (spec §3.2, §10)")
struct MeTests {
    typealias Expect = SessionTests
    typealias Me = Components.Schemas.Me
    typealias Update = Components.Schemas.UpdateMeRequest

    static func patch(_ update: Update, token: String, in harness: AuthHarness) async throws -> TestResponse {
        try await harness.send(.patch, Endpoint.me, token: token, json: update)
    }

    static func fieldErrors(_ response: TestResponse) throws -> Set<String> {
        Set(try response.decode(Components.Schemas.Problem.self).errors?.map(\.field) ?? [])
    }

    @Test("GET /me describes the caller: ID, verified email, sign-in providers, terms and onboarding")
    func describesCaller() async throws {
        try await withAuthHarness { harness in
            let signedIn = try await harness.signIn(.google(email: "ann@example.com", name: "Ann"))
            _ = try await harness.signIn(.apple(email: "ann@example.com"))

            let me = try await harness.send(.get, Endpoint.me, token: signedIn.tokens.accessToken).decode(Me.self)
            #expect(me.id == signedIn.user.id)
            #expect(me.displayName == "Ann")
            #expect(me.email == "ann@example.com")
            #expect(me.providers == [.google, .apple])
            #expect(me.acceptedTermsVersion == nil)
            #expect(me.currentTermsVersion == harness.config.terms.currentVersion)
            #expect(me.needsOnboarding)
        }
    }

    @Test("PATCH changes only the fields sent; accepting the current terms finishes onboarding")
    func partialUpdate() async throws {
        try await withAuthHarness { harness in
            let token = try await harness.signIn(.google(name: "Ann")).tokens.accessToken
            let current = harness.config.terms.currentVersion

            let afterTerms = try await Self.patch(.init(acceptedTermsVersion: current), token: token, in: harness)
            Expect.expectStatus(afterTerms, .ok)
            let me = try afterTerms.decode(Me.self)
            #expect(me.displayName == "Ann")
            #expect(me.acceptedTermsVersion == current)
            #expect(!me.needsOnboarding)

            let afterName = try await Self.patch(.init(displayName: "Annie"), token: token, in: harness).decode(Me.self)
            #expect(afterName.displayName == "Annie")
            #expect(afterName.acceptedTermsVersion == current)

            let afterNothing = try await Self.patch(.init(), token: token, in: harness).decode(Me.self)
            #expect(afterNothing == afterName)
        }
    }

    @Test("Display names are trimmed and must be 1 to 100 characters, counted as people see them", arguments: [
        (sent: "  Ann  ", saved: "Ann" as String?),
        (sent: String(repeating: "a", count: 100), saved: String(repeating: "a", count: 100)),
        (sent: String(repeating: "👨‍👩‍👧", count: 100), saved: String(repeating: "👨‍👩‍👧", count: 100)),
        (sent: String(repeating: "a", count: 101), saved: nil),
        (sent: "", saved: nil),
        (sent: " \n\t ", saved: nil),
    ])
    func displayNameRules(sent: String, saved: String?) async throws {
        try await withAuthHarness { harness in
            let token = try await harness.signIn(.google(name: "Before")).tokens.accessToken
            let response = try await Self.patch(.init(displayName: sent), token: token, in: harness)
            let me = try await harness.send(.get, Endpoint.me, token: token).decode(Me.self)
            if let saved {
                Expect.expectStatus(response, .ok)
                #expect(me.displayName == saved)
            } else {
                Expect.expectStatus(response, .badRequest, .validationFailed)
                #expect(try Self.fieldErrors(response) == [Update.CodingKeys.displayName.rawValue])
                #expect(me.displayName == "Before")
            }
        }
    }

    @Test("Only the current terms version can be accepted", arguments: [-2, -1, 1, 98])
    func onlyCurrentTerms(offset: Int) async throws {
        try await withAuthHarness { harness in
            let token = try await harness.signIn(.google()).tokens.accessToken
            let version = harness.config.terms.currentVersion + offset
            let response = try await Self.patch(.init(acceptedTermsVersion: version), token: token, in: harness)
            Expect.expectStatus(response, .badRequest, .validationFailed)
            #expect(try Self.fieldErrors(response) == [Update.CodingKeys.acceptedTermsVersion.rawValue])
        }
    }

    @Test("All bad fields are reported together, and one bad field means nothing is saved")
    func allOrNothing() async throws {
        try await withAuthHarness { harness in
            let token = try await harness.signIn(.google(name: "Before")).tokens.accessToken
            let current = harness.config.terms.currentVersion

            let bothBad = try await Self.patch(.init(displayName: "", acceptedTermsVersion: current + 1), token: token, in: harness)
            Expect.expectStatus(bothBad, .badRequest, .validationFailed)
            #expect(try Self.fieldErrors(bothBad) == [
                Update.CodingKeys.displayName.rawValue, Update.CodingKeys.acceptedTermsVersion.rawValue,
            ])

            let oneBad = try await Self.patch(.init(displayName: "", acceptedTermsVersion: current), token: token, in: harness)
            Expect.expectStatus(oneBad, .badRequest, .validationFailed)
            let me = try await harness.send(.get, Endpoint.me, token: token).decode(Me.self)
            #expect(me.displayName == "Before")
            #expect(me.acceptedTermsVersion == nil)
        }
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Account resolution and linking (spec §4.5)")
struct AccountTests {
    static func userCount(_ harness: AuthHarness) async throws -> Int {
        try await harness.postgres.query("SELECT count(*) FROM users", logger: TestDatabase.logger)
            .decode(Int.self).collect()[0]
    }

    @Test("The same identity always signs in the same user, with a new session each time")
    func sameIdentitySameUser() async throws {
        try await withAuthHarness { harness in
            let first = try await harness.signIn(.google(subject: "g-1"))
            let second = try await harness.signIn(.google(subject: "g-1"))
            #expect(first.user.id == second.user.id)
            #expect(first.tokens.refreshToken != second.tokens.refreshToken)
            #expect(try await Self.userCount(harness) == 1)
        }
    }

    @Test("A verified email that matches a user links the new identity to them, ignoring case and spaces")
    func verifiedEmailLinks() async throws {
        try await withAuthHarness { harness in
            let google = try await harness.signIn(.google(email: "ann@example.com"))
            let apple = try await harness.signIn(.apple(email: "  Ann@Example.COM "))
            #expect(apple.user.id == google.user.id)
            #expect(apple.user.providers == [.google, .apple])
            #expect(try await Self.userCount(harness) == 1)
        }
    }

    @Test("An unverified email never links, and isn't stored on the user")
    func unverifiedEmailDoesNotLink() async throws {
        try await withAuthHarness { harness in
            let verified = try await harness.signIn(.google(email: "ann@example.com"))
            let unverified = try await harness.signIn(.apple(email: "ann@example.com", verified: false))
            #expect(unverified.user.id != verified.user.id)
            #expect(unverified.user.email == nil)

            let onlyUnverified = try await harness.signIn(.google(email: "bob@example.com", verified: false))
            #expect(onlyUnverified.user.email == nil)
            #expect(try await Self.userCount(harness) == 3)
        }
    }

    @Test("A provider's display name is trimmed and cut to 100 characters; blank means none", arguments: [
        (given: "  Ann Lee ", saved: "Ann Lee" as String?),
        (given: String(repeating: "b", count: 150), saved: String(repeating: "b", count: 100)),
        (given: "   ", saved: nil),
    ])
    func providerDisplayName(given: String, saved: String?) async throws {
        try await withAuthHarness { harness in
            let user = try await harness.signIn(.google(name: given)).user
            #expect(user.displayName == saved)
        }
    }

    @Test("Linking fills in a missing display name but never replaces one")
    func linkingKeepsName() async throws {
        try await withAuthHarness { harness in
            let nameless = try await harness.signIn(.apple(email: "a@example.com", name: nil))
            #expect(nameless.user.displayName == nil)
            #expect(try await harness.signIn(.google(email: "a@example.com", name: "Ann")).user.displayName == "Ann")
            #expect(try await harness.signIn(.google(email: "a@example.com", name: "Other")).user.displayName == "Ann")
        }
    }

    @Test("Concurrent first sign-ins of one identity create one user")
    func concurrentSameIdentity() async throws {
        try await withAuthHarness { harness in
            let ids = try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<10 { group.addTask { try await harness.signIn(.google(subject: "race")).user.id } }
                return try await group.collect()
            }
            #expect(Set(ids).count == 1)
            #expect(try await Self.userCount(harness) == 1)
        }
    }

    @Test("Concurrent first sign-ins with one verified email, from different providers, create one user")
    func concurrentSameEmail() async throws {
        try await withAuthHarness { harness in
            let ids = try await withThrowingTaskGroup(of: String.self) { group in
                for index in 0..<10 {
                    let identity: VerifiedIdentity =
                        index.isMultiple(of: 2) ? .google(email: "race@example.com") : .apple(email: "race@example.com")
                    group.addTask { try await harness.signIn(identity).user.id }
                }
                return try await group.collect()
            }
            #expect(Set(ids).count == 1)
            #expect(try await Self.userCount(harness) == 1)
        }
    }
}
