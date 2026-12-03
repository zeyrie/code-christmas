//
//  SecretNameTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import HTTPTypes
import PostgresNIO
import SantaAPI
@testable import SantaApp
import Testing

/// SplitMix64: a seeded generator, so the generator's choices can be repeated.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Secret-name generator")
struct SecretNameGeneratorTests {
    @Test("Every name it can make is a valid secret name, and they're all different ignoring case")
    func allNames() {
        let all = SecretNameGenerator.all
        #expect(all.count == SecretNameGenerator.adjectives.count * SecretNameGenerator.nouns.count)
        // A full group still leaves a whole page of suggestions free (a group holds at most
        // maxMembers names, members and pending requests together).
        #expect(all.count >= AppConfig.Default.Limits.maxMembers + GroupRules.secretNameSuggestionCounts.upperBound)
        for name in all {
            #expect(GroupRules.secretNameLengths.contains(name.count), "\(name)")
            #expect(GroupRules.trimmed(name) == name, "\(name)")
        }
        #expect(Set(all.map { $0.lowercased() }).count == all.count)
    }

    @Test("It gives as many different names as asked, never one that's taken, whatever its case")
    func excludesTaken() {
        var random = SeededRandom(state: 1)
        let all = SecretNameGenerator.all
        let free = Array(all.suffix(3))
        let taken = all.dropLast(3).map { $0.uppercased() }
        #expect(Set(SecretNameGenerator.names(10, excluding: taken, using: &random)) == Set(free))
        #expect(SecretNameGenerator.names(2, excluding: taken, using: &random).allSatisfy(free.contains))
        #expect(free.contains(SecretNameGenerator.name(excluding: taken, using: &random)))

        let five = SecretNameGenerator.names(5, excluding: [], using: &random)
        #expect(Set(five).count == 5)
    }

    @Test("Its choices are random: different generators give different names")
    func random() {
        var first = SeededRandom(state: 1)
        var second = SeededRandom(state: 2)
        #expect(SecretNameGenerator.names(10, excluding: [], using: &first) != SecretNameGenerator.names(10, excluding: [], using: &second))
    }
}

@Suite("Generated secret names and suggestions (spec §5.6)")
struct SecretNameTests {
    @Test("Creating a secret-names group without a name gives the organizer a generated one")
    func generatedOnCreate() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let response = try await harness.send(.post, Endpoint.groups, token: ann, json: Components.Schemas.CreateGroupRequest(
                name: "Secret", exchangeDate: harness.day(30), secretNames: true
            ))
            SessionTests.expectStatus(response, .created)
            #expect(try response.decode(Components.Schemas.Group.self).mySecretName.map(SecretNameGenerator.all.contains) == true)
        }
    }

    @Test("People joining at the same moment without names all get different ones")
    func concurrentJoins() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "Frosty")
            var tokens: [String] = []
            for index in 0..<12 { tokens.append(try await harness.user("Joiner \(index)")) }
            let names = try await withThrowingTaskGroup(of: String?.self) { tasks in
                for token in tokens {
                    tasks.addTask { try await harness.join(group.inviteCode, token: token).decode(Components.Schemas.Group.self).mySecretName }
                }
                return try await tasks.reduce(into: [String?]()) { $0.append($1) }
            }
            let given = names.compactMap { $0 }
            #expect(given.count == tokens.count)
            #expect(Set((given + ["Frosty"]).map { $0.lowercased() }).count == tokens.count + 1)
        }
    }

    @Test("Changing a secret name is for members only")
    func changeNeedsMembership() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, secretNames: true)
            let request = Components.Schemas.SecretNameRequest(secretName: "Comet")
            SessionTests.expectStatus(
                try await harness.send(.put, Endpoint.secretName(group.id), token: try await harness.user("Eve"), json: request),
                .notFound, .notFound
            )
            SessionTests.expectStatus(
                try await harness.send(.put, Endpoint.secretName(UUID().uuidString), token: ann, json: request),
                .notFound, .notFound
            )
        }
    }

    @Test("Suggestions: five by default, up to ten, all different and all valid")
    func suggestions() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            for (query, expected) in [("", 5), ("?count=1", 1), ("?count=10", 10)] {
                let response = try await harness.send(.get, Endpoint.suggestions + query, token: ann)
                SessionTests.expectStatus(response, .ok)
                let names = try response.decode(Components.Schemas.SecretNameSuggestions.self).names
                #expect(names.count == expected, "\(query)")
                #expect(Set(names).count == expected)
                #expect(names.allSatisfy(SecretNameGenerator.all.contains))
            }
            for count in [0, 11, -1] {
                let response = try await harness.send(.get, Endpoint.suggestions + "?count=\(count)", token: ann)
                SessionTests.expectStatus(response, .badRequest, .validationFailed)
                #expect(try MeTests.fieldErrors(response) == ["count"])
            }
        }
    }

    @Test("With an invite code, names taken in that group, in any case, are never suggested")
    func suggestionsForGroup() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "Frosty")
            let other = try await harness.createGroup(ann, name: "Other", secretNames: true, mySecretName: "Frosty")
            // Members holding every generated name but ten, so a suggestion that ignored the group
            // would show at once. The member limit isn't enforced by the database.
            let all = SecretNameGenerator.all
            let free = Set(all.suffix(10))
            let taken = all.dropLast(10).map { $0.uppercased() }
            try await harness.execute("""
                WITH names AS (SELECT name, ordinality FROM unnest(\(taken)::text[]) WITH ORDINALITY AS n (name, ordinality)),
                     fillers AS (
                         INSERT INTO users (display_name, created_at)
                         SELECT 'Filler ' || ordinality, now() FROM names
                         RETURNING id, display_name
                     )
                INSERT INTO memberships (group_id, user_id, role, secret_name, joined_at)
                SELECT \(UUID(wire: group.id)!), fillers.id, 'member', names.name, now()
                FROM fillers JOIN names ON fillers.display_name = 'Filler ' || names.ordinality
                """)

            let bob = try await harness.user("Bob")
            for _ in 0..<3 {
                let response = try await harness.send(.get, Endpoint.suggestions + "?count=10&invite=\(group.inviteCode.lowercased())", token: bob)
                SessionTests.expectStatus(response, .ok)
                #expect(Set(try response.decode(Components.Schemas.SecretNameSuggestions.self).names) == free)
            }
            // Another group's names don't count.
            let elsewhere = try await harness.send(.get, Endpoint.suggestions + "?count=10&invite=\(other.inviteCode)", token: bob)
            #expect(try elsewhere.decode(Components.Schemas.SecretNameSuggestions.self).names.count == 10)
        }
    }

    @Test("An unknown invite code is a failed lookup, counted towards the limit; signing in and onboarding are needed")
    func suggestionsNeedAValidCode() async throws {
        try await withAuthHarness(configure: { $0.limits.failedInviteLookups = 2 }) { harness in
            let ann = try await harness.user("Ann")
            for _ in 0..<2 {
                SessionTests.expectStatus(try await harness.send(.get, Endpoint.suggestions + "?invite=ZZZZZZZZ", token: ann), .notFound, .notFound)
            }
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.suggestions + "?invite=ZZZZZZZZ", token: ann), .tooManyRequests, .rateLimited)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.suggestions), .unauthorized, .unauthenticated)
            let newcomer = try await harness.signIn(.google()).tokens.accessToken
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.suggestions, token: newcomer), .forbidden, .onboardingRequired)
        }
    }
}

extension Endpoint {
    static let suggestions = path("/secret-names/suggestions")
}
