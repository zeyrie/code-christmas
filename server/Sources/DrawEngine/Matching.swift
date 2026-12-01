//
//  Matching.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// Maximum bipartite matching between givers and receivers (Hopcroft–Karp), by member index.
///
/// Both sides are the same members. Giver `g` may be matched to receiver `r` when `r` is in
/// `partners[g]`. A perfect matching is exactly a valid draw (spec §6.2 step 3, §6.7).
struct Matching {
    /// Receiver matched to each giver, or nil.
    private(set) var receiverOf: [Int?]
    /// Giver matched to each receiver, or nil.
    private(set) var giverOf: [Int?]

    /// Finds a maximum matching. Givers are tried in `giverOrder`, and each giver's
    /// receivers in the order given by `partners`, so shuffling both randomizes which
    /// maximum matching is found.
    init(partners: [[Int]], giverOrder: [Int]) {
        let n = partners.count
        receiverOf = Array(repeating: nil, count: n)
        giverOf = Array(repeating: nil, count: n)
        var layer = Array(repeating: 0, count: n)

        while buildLayers(partners: partners, giverOrder: giverOrder, layer: &layer) {
            for giver in giverOrder where receiverOf[giver] == nil {
                _ = augment(from: giver, partners: partners, layer: &layer)
            }
        }
    }

    /// Breadth-first search from all free givers, layering givers by alternating-path
    /// distance. Returns whether some free receiver is reachable, i.e. whether an
    /// augmenting path exists.
    private func buildLayers(partners: [[Int]], giverOrder: [Int], layer: inout [Int]) -> Bool {
        let unreached = Int.max
        var queue: [Int] = []
        for giver in giverOrder {
            if receiverOf[giver] == nil {
                layer[giver] = 0
                queue.append(giver)
            } else {
                layer[giver] = unreached
            }
        }
        var foundFreeReceiver = false
        var head = 0
        while head < queue.count {
            let giver = queue[head]
            head += 1
            for receiver in partners[giver] {
                if let next = giverOf[receiver] {
                    if layer[next] == unreached {
                        layer[next] = layer[giver] + 1
                        queue.append(next)
                    }
                } else {
                    foundFreeReceiver = true
                }
            }
        }
        return foundFreeReceiver
    }

    /// Depth-first search along the layers for an augmenting path from `giver`.
    private mutating func augment(from giver: Int, partners: [[Int]], layer: inout [Int]) -> Bool {
        for receiver in partners[giver] {
            let next = giverOf[receiver]
            if let next {
                guard layer[next] == layer[giver] + 1,
                    augment(from: next, partners: partners, layer: &layer)
                else { continue }
            }
            receiverOf[giver] = receiver
            giverOf[receiver] = giver
            return true
        }
        // Dead end: don't visit this giver again in this phase.
        layer[giver] = Int.max
        return false
    }

    /// Groups of givers who together can give to fewer receivers than there are of them
    /// (Hall's theorem), found from this maximum matching. Empty when the matching is perfect.
    ///
    /// Starting from every unmatched giver, follow alternating paths: any allowed edge
    /// from a giver to a receiver, then the matched edge back to that receiver's giver.
    /// The givers reached, S, can only give to the receivers reached, N(S), and
    /// |N(S)| = |S| − (unmatched givers in S). This set is the same for every maximum
    /// matching. It is split into connected pieces, each a violator on its own, so that
    /// separate boxed-in groups are reported separately. Each group is sorted by index,
    /// and groups are ordered by their first index.
    func hallViolators(partners: [[Int]]) -> [[Int]] {
        let n = partners.count
        var reached = Array(repeating: false, count: n)
        var queue = (0..<n).filter { receiverOf[$0] == nil }
        for giver in queue { reached[giver] = true }

        var components = UnionFind(count: n)
        var head = 0
        while head < queue.count {
            let giver = queue[head]
            head += 1
            for receiver in partners[giver] {
                // Every receiver reached is matched: a free one reachable from a free giver
                // would be an augmenting path, and this matching is maximum.
                let next = giverOf[receiver]!
                components.union(giver, next)
                if !reached[next] {
                    reached[next] = true
                    queue.append(next)
                }
            }
        }

        var groups: [Int: [Int]] = [:]
        var order: [Int] = []
        for giver in 0..<n where reached[giver] {
            let root = components.find(giver)
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(giver)
        }
        return order.map { groups[$0]! }
    }
}

/// Disjoint sets over `0..<count`, with path compression.
struct UnionFind {
    private var parent: [Int]

    init(count: Int) {
        parent = Array(0..<count)
    }

    mutating func find(_ element: Int) -> Int {
        var root = element
        while parent[root] != root { root = parent[root] }
        var current = element
        while parent[current] != root {
            let next = parent[current]
            parent[current] = root
            current = next
        }
        return root
    }

    mutating func union(_ a: Int, _ b: Int) {
        let rootA = find(a)
        let rootB = find(b)
        if rootA != rootB { parent[rootB] = rootA }
    }
}
