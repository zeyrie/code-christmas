//
//  CycleSearch.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// Randomized backtracking search for one loop through every member (a Hamiltonian
/// cycle), by member index (spec §6.2 step 2).
enum CycleSearch {
    /// Returns the members in cycle order, each giving to the next and the last to the
    /// first, or nil if no cycle was found within `stepBudget` steps. A step is one
    /// candidate tried. Callers run the draw check first, so there are always at least
    /// `DrawRules.minimumMembers`.
    ///
    /// Candidates are shuffled at every position, so on a group with no exclusions every
    /// cycle is equally likely. A candidate is skipped as soon as it leaves some member
    /// unable to join the loop (see `canStillClose`), which cuts off dead branches early;
    /// on a group with no exclusions nothing is ever skipped.
    static func find(
        partners: [[Int]],
        stepBudget: Int,
        using generator: inout some RandomNumberGenerator
    ) -> [Int]? {
        let n = partners.count
        precondition(n >= DrawRules.minimumMembers, "The draw check runs before the cycle search")

        let start = 0
        var path = [start]
        var onPath = Array(repeating: false, count: n)
        onPath[start] = true
        // For each position on the path: the shuffled candidates for the next member,
        // and how many of them have been tried.
        var candidates = [partners[start].shuffled(using: &generator)]
        var tried = [0]
        var steps = 0

        while let depth = candidates.indices.last {
            guard tried[depth] < candidates[depth].count else {
                // Every candidate from here failed: step back.
                candidates.removeLast()
                tried.removeLast()
                onPath[path.removeLast()] = false
                continue
            }
            guard steps < stepBudget else { return nil }
            steps += 1

            let next = candidates[depth][tried[depth]]
            tried[depth] += 1
            guard !onPath[next] else { continue }

            if path.count == n - 1 {
                // `next` is the last member. `canStillClose` accepted the previous step only
                // because this member could still reach both ends of the path, so it can
                // give to the start and the loop closes.
                assert(partners[next].contains(start))
                return path + [next]
            }
            onPath[next] = true
            guard canStillClose(partners: partners, onPath: onPath, start: start, end: next) else {
                onPath[next] = false
                continue
            }
            path.append(next)
            candidates.append(partners[next].shuffled(using: &generator))
            tried.append(0)
        }
        return nil
    }

    /// A necessary condition for the path from `start` to `end` to still become a loop:
    /// every member not yet on it must have two possible neighbours in the loop (other
    /// members not on the path, or one of the path's two ends), and `start` must have a
    /// member not on the path to receive from at the end.
    private static func canStillClose(partners: [[Int]], onPath: [Bool], start: Int, end: Int) -> Bool {
        guard partners[start].contains(where: { !onPath[$0] }) else { return false }
        for member in partners.indices where !onPath[member] {
            var neighbours = 0
            for partner in partners[member] where !onPath[partner] || partner == start || partner == end {
                neighbours += 1
                if neighbours == 2 { break }
            }
            if neighbours < 2 { return false }
        }
        return true
    }
}
