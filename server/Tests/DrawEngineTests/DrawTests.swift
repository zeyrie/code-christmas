//
//  DrawTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

@Suite("Draw: valid, single cycle when possible, random (spec §6.2)")
struct DrawTests {
    @Test(
        "Every draw is valid when the check passes, and fails with the check's problems otherwise",
        .timeLimit(.minutes(2)),
        arguments: Sweep.allSizes
    )
    func validOrInfeasible(size: Int) {
        var generator = SeededGenerator(seed: 200 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<10 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                let check = DrawEngine.check(group.graph)
                do {
                    let assignments = try DrawEngine.draw(group.graph, using: &generator)
                    #expect(check.isDrawable)
                    #expect(group.graph.permits(assignments))
                } catch {
                    #expect(error == .infeasible(check.problems))
                    #expect(!check.isDrawable)
                }
            }
        }
    }

    @Test(
        "The draw is a single loop exactly when one exists",
        arguments: Sweep.smallSizes
    )
    func singleCycleWhenPossible(size: Int) {
        var generator = SeededGenerator(seed: 300 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<25 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                let draws = BruteForce.validDraws(group.graph)
                guard !draws.isEmpty else { continue }
                let singleLoopExists = draws.contains { (try? Assignments(gifteeBySanta: $0))?.cycleCount == 1 }
                let assignments = try? DrawEngine.draw(group.graph, using: &generator)
                #expect((assignments?.cycleCount == 1) == singleLoopExists)
                #expect(assignments.map(group.graph.permits) == true)
            }
        }
    }

    @Test("With no exclusions, every group size gets a single loop", arguments: Sweep.allSizes)
    func singleCycleWithoutExclusions(size: Int) throws {
        var generator = SeededGenerator(seed: 400 + UInt64(size))
        let group = RandomGroup(size: size, exclusionRate: 0, using: &generator)
        for _ in 0..<20 {
            let assignments = try DrawEngine.draw(group.graph, using: &generator)
            #expect(assignments.cycleCount == 1)
            #expect(group.graph.permits(assignments))
        }
    }

    @Test(
        "When a loop through everyone exists among many exclusions, the draw finds one",
        .timeLimit(.minutes(2)),
        arguments: Sweep.allSizes
    )
    func findsPlantedCycle(size: Int) throws {
        var generator = SeededGenerator(seed: 500 + UInt64(size))
        for _ in 0..<10 {
            // Keep one random loop allowed, and exclude 70% of every other pair.
            let members = (0..<size).map { 1000 + 7 * $0 }.shuffled(using: &generator)
            var loopPairs: Set<[Member]> = []
            for (position, member) in members.enumerated() {
                let next = members[(position + 1) % size]
                loopPairs.formUnion([[member, next], [next, member]])
            }
            var exclusions: [(Member, Member)] = []
            for a in 0..<size {
                for b in (a + 1)..<size
                where !loopPairs.contains([members[a], members[b]]) && Double.random(in: 0..<1, using: &generator) < 0.7 {
                    exclusions.append((members[a], members[b]))
                }
            }
            let group = RandomGroup(members: members, exclusions: exclusions)
            let assignments = try DrawEngine.draw(group.graph, using: &generator)
            #expect(assignments.cycleCount == 1)
            #expect(group.graph.permits(assignments))
        }
    }

    @Test("With no single loop possible, the draw falls back to smaller loops")
    func fallbackWithoutSingleCycle() throws {
        // Two groups of three that may only give within their own group.
        let first = [1, 2, 3]
        let second = [4, 5, 6]
        let group = RandomGroup(members: first + second, exclusions: first.flatMap { a in second.map { (a, $0) } })
        var generator = SeededGenerator(seed: 6)
        for _ in 0..<50 {
            let assignments = try DrawEngine.draw(group.graph, using: &generator)
            #expect(assignments.cycleCount == 2)
            #expect(group.graph.permits(assignments))
        }
    }

    @Test(
        "With the search budget used up, the fallback still gives a valid draw",
        arguments: Sweep.allSizes
    )
    func fallbackIsValid(size: Int) {
        var generator = SeededGenerator(seed: 600 + UInt64(size))
        for rate in Sweep.exclusionRates {
            for _ in 0..<10 {
                let group = RandomGroup(size: size, exclusionRate: rate, using: &generator)
                guard DrawEngine.check(group.graph).isDrawable else { continue }
                let assignments = try? DrawEngine.draw(group.graph, stepBudget: 0, using: &generator)
                #expect(assignments.map(group.graph.permits) == true)
            }
        }
    }

    @Test("The fallback is random: every possible draw comes up")
    func fallbackIsRandom() throws {
        // Two groups of three: each loops one of two ways, so four draws are possible.
        let first = [1, 2, 3]
        let second = [4, 5, 6]
        let group = RandomGroup(members: first + second, exclusions: first.flatMap { a in second.map { (a, $0) } })
        var generator = SeededGenerator(seed: 7)
        var seen: Set<[Member: Member]> = []
        for _ in 0..<400 {
            seen.insert(try DrawEngine.draw(group.graph, stepBudget: 0, using: &generator).gifteeBySanta)
        }
        #expect(seen == Set(BruteForce.validDraws(group.graph)))
        #expect(seen.count == 4)
    }

    @Test("With no exclusions, every single loop is about equally likely")
    func cyclesAreUniform() throws {
        // Four members have (4 − 1)! = 6 single loops.
        let group = RandomGroup(members: [1, 2, 3, 4], exclusions: [])
        let draws = 6_000
        var counts: [[Member: Member]: Int] = [:]
        var generator = SeededGenerator(seed: 8)
        for _ in 0..<draws {
            counts[try DrawEngine.draw(group.graph, using: &generator).gifteeBySanta, default: 0] += 1
        }
        #expect(counts.count == 6)
        // Expected 1,000 each (standard deviation ≈ 29); allow ±15%.
        for count in counts.values {
            #expect((850...1_150).contains(count), "\(counts)")
        }
    }

    @Test("The same seed gives the same draw")
    func reproducible() throws {
        var setup = SeededGenerator(seed: 9)
        for size in Sweep.allSizes {
            let group = RandomGroup(size: size, exclusionRate: 0.3, using: &setup)
            var first = SeededGenerator(seed: UInt64(size))
            var second = SeededGenerator(seed: UInt64(size))
            #expect(
                (try? DrawEngine.draw(group.graph, using: &first))
                    == (try? DrawEngine.draw(group.graph, using: &second))
            )
        }
    }

    @Test("Drawing with the system generator gives a valid single loop")
    func systemGenerator() throws {
        // No exclusions, so the search never backtracks and always finds a loop.
        var generator = SeededGenerator(seed: 10)
        let group = RandomGroup(size: 30, exclusionRate: 0, using: &generator)
        let assignments = try DrawEngine.draw(group.graph)
        #expect(group.graph.permits(assignments))
        #expect(assignments.cycleCount == 1)
    }
}
