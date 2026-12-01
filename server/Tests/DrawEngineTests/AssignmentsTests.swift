//
//  AssignmentsTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine
import Testing

@Suite("Assignments: everyone gives once and receives once (spec §6.1)")
struct AssignmentsTests {
    @Test("Giving to yourself is rejected")
    func givesToSelf() {
        #expect(throws: AssignmentsError.givesToSelf(2)) {
            try Assignments(gifteeBySanta: [1: 3, 2: 2, 3: 1])
        }
    }

    @Test("Giving to someone who doesn't give is rejected")
    func receiverDoesNotGive() {
        #expect(throws: AssignmentsError.receiverDoesNotGive(4)) {
            try Assignments(gifteeBySanta: [1: 2, 2: 3, 3: 4])
        }
    }

    @Test("Two Santas for one giftee is rejected")
    func receivesMoreThanOnce() {
        #expect(throws: AssignmentsError.receivesMoreThanOnce(3)) {
            try Assignments(gifteeBySanta: [1: 3, 2: 3, 3: 1])
        }
    }

    @Test("santa(of:) and giftee(of:) are inverses, and nobody outside is assigned")
    func santaIsInverseOfGiftee() throws {
        var generator = SeededGenerator(seed: 3)
        for size in Sweep.allSizes {
            let group = RandomGroup(size: size, exclusionRate: 0.2, using: &generator)
            guard let assignments = try? DrawEngine.draw(group.graph, using: &generator) else { continue }
            #expect(assignments.members == Set(group.members))
            for member in group.members {
                let giftee = try #require(assignments.giftee(of: member))
                #expect(assignments.santa(of: giftee) == member)
            }
            #expect(assignments.giftee(of: -1) == nil)
            #expect(assignments.santa(of: -1) == nil)
        }
    }

    @Test("cycleCount is the number of separate loops")
    func cycleCount() throws {
        var generator = SeededGenerator(seed: 4)
        for _ in 0..<200 {
            // Split shuffled members into loops of at least two, then join each loop.
            let loopLengths = (0..<Int.random(in: 1...6, using: &generator)).map { _ in
                Int.random(in: 2...6, using: &generator)
            }
            var members = Array(0..<loopLengths.reduce(0, +)).shuffled(using: &generator)
            var giftees: [Member: Member] = [:]
            for length in loopLengths {
                let loop = Array(members.prefix(length))
                members.removeFirst(length)
                for (position, santa) in loop.enumerated() {
                    giftees[santa] = loop[(position + 1) % length]
                }
            }
            #expect(try Assignments(gifteeBySanta: giftees).cycleCount == loopLengths.count)
        }
    }
}
