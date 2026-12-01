//
//  DrawCheckTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

/// Asserts that every problem `check` reported is real, which proves the group can't be
/// drawn, and that the problems follow the reporting rules of spec §6.7.
func expectGenuineProblems(_ check: DrawCheck<Member>, in graph: DrawGraph<Member>) {
    if graph.count < DrawRules.minimumMembers {
        #expect(check.problems == [.notEnoughMembers])
        return
    }
    let fullyExcluded = graph.members.filter { graph.receivers(of: [$0]).isEmpty }
    if !fullyExcluded.isEmpty {
        // One per member, in member order, and nothing else.
        #expect(check.problems == fullyExcluded.map { .memberFullyExcluded($0) })
        return
    }
    var named: Set<Member> = []
    for problem in check.problems {
        guard case .noValidDraw(let group) = problem else {
            Issue.record("Unexpected \(problem)")
            continue
        }
        // Hall's theorem: these givers can only give to fewer people than there are of them.
        #expect(graph.receivers(of: group).count < group.count, "Not boxed in: \(group)")
        #expect(group == graph.members.filter(group.contains), "Not in member order: \(group)")
        #expect(problem.memberIDs == group)
        #expect(named.isDisjoint(with: group), "Groups overlap: \(group)")
        named.formUnion(group)
    }
}

@Suite("Draw check: exact, with the right members named (spec §6.7)")
struct DrawCheckTests {
    @Test(
        "The check says drawable exactly when some valid draw exists",
        arguments: Sweep.smallSizes
    )
    func agreesWithBruteForce(size: Int) {
        var generator = SeededGenerator(seed: UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<25 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                let check = DrawEngine.check(group.graph)
                #expect(check.isDrawable == !BruteForce.validDraws(group.graph).isEmpty)
                expectGenuineProblems(check, in: group.graph)
            }
        }
    }

    @Test(
        "Every reported problem is genuine, for every group size",
        arguments: Sweep.allSizes
    )
    func problemsAreGenuine(size: Int) {
        var generator = SeededGenerator(seed: 100 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<10 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                expectGenuineProblems(DrawEngine.check(group.graph), in: group.graph)
            }
        }
    }

    @Test(
        "Fewer than three members reports only not_enough_members, naming nobody, even with nobody excluded",
        arguments: 0..<3
    )
    func notEnoughMembers(size: Int) {
        let group = RandomGroup(members: (0..<size).map { 1000 + $0 }, exclusions: [])
        let problems = DrawEngine.check(group.graph).problems
        #expect(problems == [.notEnoughMembers])
        // spec §6.7: memberIds is empty for not_enough_members.
        #expect(problems.allSatisfy { $0.memberIDs.isEmpty })
    }

    @Test("Spec example: Anna, Ben and Chris can each only give to Dana, and nobody else is named")
    func specExample() {
        // Anna, Ben and Chris are excluded from everyone except Dana. Eve and Finn are
        // free to give to each other and to Dana, so they aren't part of the problem.
        let (anna, ben, chris, dana, eve, finn) = (1, 2, 3, 4, 5, 6)
        let boxedIn = [anna, ben, chris]
        let exclusions = [(anna, ben), (anna, chris), (ben, chris)]
            + boxedIn.flatMap { [($0, eve), ($0, finn)] }
        let group = RandomGroup(members: [anna, ben, chris, dana, eve, finn], exclusions: exclusions)
        #expect(DrawEngine.check(group.graph).problems == [.noValidDraw(boxedIn)])
    }

    @Test("Each fully excluded member is its own problem, and hides any boxed-in group")
    func fullyExcludedMembers() {
        // 1 and 6 are excluded from everyone. 2, 3 and 4 can only give to 5.
        let members = [1, 2, 3, 4, 5, 6, 7]
        var exclusions = members.filter { $0 != 1 }.map { (1, $0) } + members.filter { $0 != 6 && $0 != 1 }.map { (6, $0) }
        exclusions += [(2, 3), (2, 4), (3, 4), (2, 7), (3, 7), (4, 7)]
        let group = RandomGroup(members: members, exclusions: exclusions)
        #expect(DrawEngine.check(group.graph).problems == [.memberFullyExcluded(1), .memberFullyExcluded(6)])
    }

    @Test("Separate boxed-in groups are reported separately")
    func separateGroups() {
        // 1, 2, 3 can only give to 4. 5, 6, 7 can only give to 8.
        let first = [1, 2, 3]
        let second = [5, 6, 7]
        let members = first + [4] + second + [8]
        var exclusions: [(Member, Member)] = []
        for (index, a) in members.enumerated() {
            for b in members[(index + 1)...] {
                let firstBoxed = first.contains(a) || first.contains(b)
                let secondBoxed = second.contains(a) || second.contains(b)
                let allowedForFirst = (first.contains(a) && b == 4) || (first.contains(b) && a == 4)
                let allowedForSecond = (second.contains(a) && b == 8) || (second.contains(b) && a == 8)
                if (firstBoxed && !allowedForFirst) || (secondBoxed && !allowedForSecond) {
                    exclusions.append((a, b))
                }
            }
        }
        let group = RandomGroup(members: members, exclusions: exclusions)
        #expect(DrawEngine.check(group.graph).problems == [.noValidDraw(first), .noValidDraw(second)])
    }

    @Test("The same group in a different member order names the same members", arguments: Sweep.exclusionRates)
    func independentOfMemberOrder(exclusionRate: Double) {
        var generator = SeededGenerator(seed: 5)
        for size in Sweep.allSizes {
            let group = RandomGroup(size: size, exclusionRate: exclusionRate, using: &generator)
            let reordered = RandomGroup(members: group.members.shuffled(using: &generator), exclusions: group.exclusions)
            let original = DrawEngine.check(group.graph).problems.map { Set($0.memberIDs) }
            let shuffled = DrawEngine.check(reordered.graph).problems.map { Set($0.memberIDs) }
            #expect(Set(original) == Set(shuffled))
            #expect(original.count == shuffled.count)
        }
    }
}
