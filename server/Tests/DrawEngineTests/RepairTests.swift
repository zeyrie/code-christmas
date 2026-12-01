//
//  RepairTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

@Suite("Repair after a member leaves (spec §6.4)")
struct RepairTests {
    @Test(
        "X → L → Y closes to X → Y when allowed, changing nothing else; otherwise everyone is redrawn",
        arguments: Sweep.allSizes.filter { $0 > DrawRules.minimumMembers }
    )
    func closesGapOrRedraws(size: Int) throws {
        var generator = SeededGenerator(seed: 800 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<10 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                guard let before = try? DrawEngine.draw(group.graph, using: &generator) else { continue }
                let leaver = group.members.randomElement(using: &generator)!
                let remaining = try DrawGraph(
                    members: group.members.filter { $0 != leaver },
                    exclusions: group.exclusions.filter { $0.0 != leaver && $0.1 != leaver }
                )
                let x = try #require(before.santa(of: leaver))
                let y = try #require(before.giftee(of: leaver))

                let outcome = try DrawEngine.repair(removing: leaver, from: before, graph: remaining, using: &generator)
                switch outcome {
                case .closedGap(let after, let santa, let giftee):
                    #expect(santa == x)
                    #expect(giftee == y)
                    #expect(remaining.isAllowed(giver: x, receiver: y))
                    #expect(after.giftee(of: x) == y)
                    for (giver, receiver) in before.gifteeBySanta where giver != x && giver != leaver {
                        #expect(after.giftee(of: giver) == receiver, "Only X's giftee may change")
                    }
                    #expect(remaining.permits(after))
                case .redrawn(let after):
                    #expect(!remaining.isAllowed(giver: x, receiver: y), "Redrew although X → Y was allowed")
                    #expect(remaining.permits(after))
                case .infeasible(let problems):
                    #expect(!remaining.isAllowed(giver: x, receiver: y))
                    #expect(problems == DrawEngine.check(remaining).problems)
                    #expect(!problems.isEmpty)
                case .belowMinimum:
                    Issue.record("\(size) members can lose one")
                }
            }
        }
    }

    @Test("When X → Y is excluded, everyone is redrawn without the leaver")
    func redrawsWhenGapIsExcluded() throws {
        let before = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4, 4: 5, 5: 1])
        // 3 leaves: X = 2, Y = 4, and 2 → 4 is excluded.
        let remaining = try DrawGraph(members: [1, 2, 4, 5], exclusions: [(2, 4)])
        var generator = SeededGenerator(seed: 12)
        let outcome = try DrawEngine.repair(removing: 3, from: before, graph: remaining, using: &generator)
        guard case .redrawn(let after) = outcome else {
            Issue.record("Expected a redraw, got \(outcome)")
            return
        }
        #expect(remaining.permits(after))
    }

    @Test("When the leaver and X give to each other, X can't give to themselves, so everyone is redrawn")
    func redrawsWhenSantaIsGiftee() throws {
        let before = try Assignments(gifteeBySanta: [1: 2, 2: 1, 3: 4, 4: 5, 5: 3])
        let remaining = try DrawGraph(members: [2, 3, 4, 5], exclusions: [])
        var generator = SeededGenerator(seed: 13)
        let outcome = try DrawEngine.repair(removing: 1, from: before, graph: remaining, using: &generator)
        guard case .redrawn(let after) = outcome else {
            Issue.record("Expected a redraw, got \(outcome)")
            return
        }
        #expect(remaining.permits(after))
    }

    @Test("A redraw that is impossible reports the remaining group's problems")
    func infeasibleRedraw() throws {
        // 1 → 3 → 2 → 4 → 1, and 1 and 2 may not be paired. When 4 leaves, X = 2 and
        // Y = 1 is excluded, and three members with one excluded pair can't be drawn.
        let before = try Assignments(gifteeBySanta: [1: 3, 3: 2, 2: 4, 4: 1])
        let remaining = try DrawGraph(members: [1, 2, 3], exclusions: [(1, 2)])
        var generator = SeededGenerator(seed: 14)
        let outcome = try DrawEngine.repair(removing: 4, from: before, graph: remaining, using: &generator)
        #expect(outcome == .infeasible([.noValidDraw([1, 2])]))
    }

    @Test("Leaving a group of three is refused, whatever the exclusions")
    func belowMinimum() throws {
        let before = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 1])
        for leaver in [1, 2, 3] {
            let remaining = try DrawGraph(members: [1, 2, 3].filter { $0 != leaver }, exclusions: [])
            #expect(try DrawEngine.repair(removing: leaver, from: before, graph: remaining) == .belowMinimum)
        }
    }

    @Test("Inputs that don't describe a drawn group minus the leaver are rejected")
    func invalidInput() throws {
        let before = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4, 4: 1])
        let remaining = try DrawGraph(members: [1, 2, 4], exclusions: [])

        #expect(throws: RepairFailure.leaverStillInGraph) {
            try DrawEngine.repair(removing: 3, from: before, graph: try DrawGraph(members: [1, 2, 3, 4], exclusions: []))
        }
        #expect(throws: RepairFailure.leaverNotAssigned) {
            try DrawEngine.repair(removing: 9, from: before, graph: remaining)
        }
        #expect(throws: RepairFailure.assignmentsDoNotMatchGraph) {
            try DrawEngine.repair(removing: 3, from: before, graph: try DrawGraph(members: [1, 2, 4, 5], exclusions: []))
        }
        #expect(throws: RepairFailure.assignmentsDoNotMatchGraph) {
            try DrawEngine.repair(removing: 3, from: before, graph: try DrawGraph(members: [1, 2, 4], exclusions: [(1, 2)]))
        }
    }

    @Test("Repairing with the system generator closes the gap")
    func systemGenerator() throws {
        let before = try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4, 4: 1])
        let remaining = try DrawGraph(members: [1, 2, 4], exclusions: [])
        let expected = try Assignments(gifteeBySanta: [1: 2, 2: 4, 4: 1])
        #expect(try DrawEngine.repair(removing: 3, from: before, graph: remaining) == .closedGap(expected, santa: 2, giftee: 4))
    }
}
