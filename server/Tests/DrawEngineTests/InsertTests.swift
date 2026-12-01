//
//  InsertTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

@Suite("Insert a newcomer: X → N → Y, nothing else changes (spec §5.4)")
struct InsertTests {
    static let newcomer: Member = 1

    /// A drawn group plus a newcomer with random exclusions of their own.
    struct Scenario {
        let assignments: Assignments<Member>
        let graph: DrawGraph<Member>
    }

    static func scenario(size: Int, newcomerExclusionRate: Double, using generator: inout SeededGenerator) -> Scenario? {
        let existing = RandomGroup(size: size, exclusionRate: 0.3, using: &generator)
        guard let assignments = try? DrawEngine.draw(existing.graph, using: &generator) else { return nil }
        let newcomerExclusions = existing.members
            .filter { _ in Double.random(in: 0..<1, using: &generator) < newcomerExclusionRate }
            .map { (newcomer, $0) }
        let graph = try! DrawGraph(members: existing.members + [newcomer], exclusions: existing.exclusions + newcomerExclusions)
        return Scenario(assignments: assignments, graph: graph)
    }

    @Test(
        "Either exactly one pair X → Y becomes X → N → Y, or insertion fails because no X fits",
        arguments: Sweep.allSizes
    )
    func onlyOnePairChanges(size: Int) throws {
        var generator = SeededGenerator(seed: 700 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<10 {
                guard let scenario = Self.scenario(size: size, newcomerExclusionRate: rate, using: &generator) else { continue }
                let before = scenario.assignments
                let fits = before.gifteeBySanta.filter { santa, giftee in
                    scenario.graph.isAllowed(giver: santa, receiver: Self.newcomer)
                        && scenario.graph.isAllowed(giver: Self.newcomer, receiver: giftee)
                }
                do {
                    let insertion = try DrawEngine.insert(Self.newcomer, into: before, graph: scenario.graph, using: &generator)
                    let after = insertion.assignments
                    #expect(fits[insertion.santa] == insertion.giftee, "X → Y must have been a pair that fits")
                    #expect(after.giftee(of: insertion.santa) == Self.newcomer)
                    #expect(after.giftee(of: Self.newcomer) == insertion.giftee)
                    for (santa, giftee) in before.gifteeBySanta where santa != insertion.santa {
                        #expect(after.giftee(of: santa) == giftee, "Only X's giftee may change")
                    }
                    #expect(scenario.graph.permits(after))
                } catch {
                    #expect(error == .noValidPosition)
                    #expect(fits.isEmpty)
                }
            }
        }
    }

    @Test("Every member who fits can be chosen as X")
    func anyFittingMemberCanBeChosen() throws {
        var generator = SeededGenerator(seed: 11)
        let members = [10, 20, 30, 40, 50, 60]
        let existing = try DrawGraph(members: members, exclusions: [])
        let assignments = try DrawEngine.draw(existing, using: &generator)
        let graph = try DrawGraph(members: members + [Self.newcomer], exclusions: [])
        var chosen: Set<Member> = []
        for _ in 0..<300 {
            chosen.insert(try DrawEngine.insert(Self.newcomer, into: assignments, graph: graph, using: &generator).santa)
        }
        #expect(chosen == Set(members))
    }

    @Test("A newcomer who may only be paired with one member can't be slotted in")
    func noValidPosition() throws {
        // X → N → Y needs two different partners for N; here N has only 10.
        let members = [10, 20, 30, 40]
        let assignments = try Assignments(gifteeBySanta: [10: 20, 20: 30, 30: 40, 40: 10])
        let graph = try DrawGraph(members: members + [Self.newcomer], exclusions: [(Self.newcomer, 20), (Self.newcomer, 30), (Self.newcomer, 40)])
        #expect(throws: InsertionFailure.noValidPosition) {
            try DrawEngine.insert(Self.newcomer, into: assignments, graph: graph)
        }
    }

    @Test("Inputs that don't describe a drawn group plus one newcomer are rejected")
    func invalidInput() throws {
        let members = [10, 20, 30]
        let assignments = try Assignments(gifteeBySanta: [10: 20, 20: 30, 30: 10])
        let withNewcomer = try DrawGraph(members: members + [Self.newcomer], exclusions: [])

        #expect(throws: InsertionFailure.newcomerNotInGraph) {
            try DrawEngine.insert(Self.newcomer, into: assignments, graph: try DrawGraph(members: members, exclusions: []))
        }
        #expect(throws: InsertionFailure.newcomerAlreadyAssigned) {
            try DrawEngine.insert(10, into: assignments, graph: withNewcomer)
        }
        #expect(throws: InsertionFailure.assignmentsDoNotMatchGraph) {
            let extraMember = try DrawGraph(members: members + [Self.newcomer, 99], exclusions: [])
            return try DrawEngine.insert(Self.newcomer, into: assignments, graph: extraMember)
        }
        #expect(throws: InsertionFailure.assignmentsDoNotMatchGraph) {
            let excludesExistingPair = try DrawGraph(members: members + [Self.newcomer], exclusions: [(10, 20)])
            return try DrawEngine.insert(Self.newcomer, into: assignments, graph: excludesExistingPair)
        }
    }

    @Test("Inserting with the system generator changes only one pair")
    func systemGenerator() throws {
        let members = [10, 20, 30, 40]
        let assignments = try Assignments(gifteeBySanta: [10: 20, 20: 30, 30: 40, 40: 10])
        let graph = try DrawGraph(members: members + [Self.newcomer], exclusions: [])
        let insertion = try DrawEngine.insert(Self.newcomer, into: assignments, graph: graph)
        #expect(insertion.giftee == assignments.giftee(of: insertion.santa))
        #expect(graph.permits(insertion.assignments))
        #expect(insertion.assignments.gifteeBySanta.filter { assignments.giftee(of: $0.key) != $0.value }.count == 2)
    }
}
