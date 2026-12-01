//
//  DrawGraphTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

@Suite("Draw graph: members and exclusions (spec §6.1)")
struct DrawGraphTests {
    @Test(
        "A pair is allowed exactly when the members differ and the pair isn't excluded, in either direction",
        arguments: Sweep.exclusionRates
    )
    func allowedPairs(exclusionRate: Double) {
        var generator = SeededGenerator(seed: 1)
        for _ in 0..<20 {
            let group = RandomGroup(size: 12, exclusionRate: exclusionRate, using: &generator)
            let excluded = Set(group.exclusions.flatMap { [[$0.0, $0.1], [$0.1, $0.0]] })
            for giver in group.members {
                for receiver in group.members {
                    let expected = giver != receiver && !excluded.contains([giver, receiver])
                    #expect(group.graph.isAllowed(giver: giver, receiver: receiver) == expected)
                }
            }
        }
    }

    @Test("Someone who isn't a member is never allowed to give or receive")
    func nonMembersNeverAllowed() {
        let group = RandomGroup(members: [1, 2, 3], exclusions: [])
        let outsider = 99
        #expect(!group.graph.contains(outsider))
        for member in group.members {
            #expect(!group.graph.isAllowed(giver: outsider, receiver: member))
            #expect(!group.graph.isAllowed(giver: member, receiver: outsider))
        }
    }

    @Test("Repeated and reversed exclusions mean the same pair")
    func duplicateExclusionsAreMerged() throws {
        var generator = SeededGenerator(seed: 2)
        for _ in 0..<20 {
            let group = RandomGroup(size: 10, exclusionRate: 0.3, using: &generator)
            let noisy = group.exclusions + group.exclusions.map { ($0.1, $0.0) } + group.exclusions
            let graph = try DrawGraph(members: group.members, exclusions: noisy)
            for giver in group.members {
                for receiver in group.members {
                    #expect(
                        graph.isAllowed(giver: giver, receiver: receiver)
                            == group.graph.isAllowed(giver: giver, receiver: receiver)
                    )
                }
            }
        }
    }

    @Test("A member listed twice is rejected")
    func duplicateMember() {
        #expect(throws: DrawInputError.duplicateMember(2)) {
            try DrawGraph(members: [1, 2, 3, 2], exclusions: [])
        }
    }

    @Test("An exclusion naming a non-member is rejected, on either side")
    func unknownMember() {
        #expect(throws: DrawInputError.unknownMember(9)) {
            try DrawGraph(members: [1, 2, 3], exclusions: [(9, 1)])
        }
        #expect(throws: DrawInputError.unknownMember(9)) {
            try DrawGraph(members: [1, 2, 3], exclusions: [(1, 9)])
        }
    }

    @Test("Excluding a member from themselves is rejected")
    func selfExclusion() {
        #expect(throws: DrawInputError.selfExclusion(2)) {
            try DrawGraph(members: [1, 2, 3], exclusions: [(2, 2)])
        }
    }

    @Test("permits accepts exactly the assignments that cover every member and use only allowed pairs")
    func permits() throws {
        let graph = try DrawGraph(members: [1, 2, 3, 4], exclusions: [(1, 3)])
        let valid = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4, 4: 1])
        let usesExcludedPair = try Assignments(gifteeBySanta: [1: 3, 3: 2, 2: 4, 4: 1])
        let missesMember = try Assignments(gifteeBySanta: [1: 2, 2: 4, 4: 1])
        let hasOutsider = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4, 4: 5, 5: 1])
        let swapsOutsiderIn = try Assignments(gifteeBySanta: [1: 2, 2: 5, 5: 4, 4: 1])

        #expect(graph.permits(valid))
        #expect(!graph.permits(usesExcludedPair))
        #expect(!graph.permits(missesMember))
        #expect(!graph.permits(hasOutsider))
        #expect(!graph.permits(swapsOutsiderIn))
    }
}
