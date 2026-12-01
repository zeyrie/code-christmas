//
//  Fixtures.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import DrawEngine

/// Member IDs in tests. Deliberately not 0..<n, and given in shuffled order, so any
/// mix-up between member IDs and internal indices shows up as a failure.
typealias Member = Int

/// A random group: members, exclusions, and the graph built from them.
struct RandomGroup {
    let members: [Member]
    let exclusions: [(Member, Member)]
    let graph: DrawGraph<Member>

    /// `size` members, each pair excluded with probability `exclusionRate`.
    init(size: Int, exclusionRate: Double, using generator: inout SeededGenerator) {
        let members = (0..<size).map { 1000 + 7 * $0 }.shuffled(using: &generator)
        var exclusions: [(Member, Member)] = []
        for a in 0..<size {
            for b in (a + 1)..<size where Double.random(in: 0..<1, using: &generator) < exclusionRate {
                exclusions.append((members[a], members[b]))
            }
        }
        self.init(members: members, exclusions: exclusions)
    }

    init(members: [Member], exclusions: [(Member, Member)]) {
        self.members = members
        self.exclusions = exclusions
        self.graph = try! DrawGraph(members: members, exclusions: exclusions)
    }
}

/// Group sizes and exclusion rates that the property tests sweep. Rates span groups that
/// are almost always drawable to groups that almost never are.
enum Sweep {
    static let smallSizes = 3...7
    static let allSizes = 3...30
    static let exclusionRates = [0.0, 0.1, 0.3, 0.5, 0.7, 0.9]
}

/// Ground truth by trying every permutation. Only for small groups (n ≤ 7: 5,040 permutations).
enum BruteForce {
    /// Every valid draw: each member gives once, receives once, never to themselves or
    /// across an exclusion.
    static func validDraws(_ graph: DrawGraph<Member>) -> [[Member: Member]] {
        permutations(of: graph.members).compactMap { receivers in
            let pairs = Dictionary(uniqueKeysWithValues: zip(graph.members, receivers))
            let valid = pairs.allSatisfy { graph.isAllowed(giver: $0.key, receiver: $0.value) }
            return valid ? pairs : nil
        }
    }

    static func permutations(of elements: [Member]) -> [[Member]] {
        guard let first = elements.first else { return [[]] }
        return permutations(of: Array(elements.dropFirst())).flatMap { rest in
            (0...rest.count).map { position in
                var permutation = rest
                permutation.insert(first, at: position)
                return permutation
            }
        }
    }
}

extension DrawGraph<Member> {
    /// Everyone the given members may give to, together: N(S) in Hall's theorem.
    func receivers(of givers: [Member]) -> Set<Member> {
        Set(givers.flatMap { giver in members.filter { isAllowed(giver: giver, receiver: $0) } })
    }
}
