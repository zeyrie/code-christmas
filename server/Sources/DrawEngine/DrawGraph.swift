//
//  DrawGraph.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// The members of a group and the pairs that may not be matched, validated once.
///
/// A giver may give to a receiver when they are different members and the pair isn't
/// excluded (spec §6.1). Exclusions are symmetric, so `isAllowed(giver: a, receiver: b)`
/// always equals `isAllowed(giver: b, receiver: a)`.
///
/// Everything the engine computes depends only on member order and the random number
/// generator, never on dictionary or set iteration order, so a seeded generator gives a
/// reproducible result.
public struct DrawGraph<ID: Hashable & Sendable>: Sendable {
    /// Members in the order they were given. Problems and candidates follow this order.
    public let members: [ID]

    let indexByMember: [ID: Int]
    /// `allowed[giver][receiver]`, by member index.
    let allowed: [[Bool]]
    /// Allowed partners of each member, by index, in member order.
    let partners: [[Int]]

    /// - Throws: `DrawInputError` if a member is listed twice, an exclusion names someone
    ///   who isn't a member, or a member is excluded from themselves. Repeated and
    ///   reversed exclusions are accepted and mean the same pair.
    public init(members: [ID], exclusions: [(ID, ID)]) throws(DrawInputError<ID>) {
        var indexByMember: [ID: Int] = [:]
        for (index, member) in members.enumerated() {
            guard indexByMember.updateValue(index, forKey: member) == nil else {
                throw .duplicateMember(member)
            }
        }

        var allowed = (0..<members.count).map { giver in
            (0..<members.count).map { receiver in giver != receiver }
        }
        for (first, second) in exclusions {
            guard let a = indexByMember[first] else { throw .unknownMember(first) }
            guard let b = indexByMember[second] else { throw .unknownMember(second) }
            guard a != b else { throw .selfExclusion(first) }
            allowed[a][b] = false
            allowed[b][a] = false
        }

        self.members = members
        self.indexByMember = indexByMember
        self.allowed = allowed
        self.partners = allowed.map { row in row.indices.filter { row[$0] } }
    }

    public var count: Int { members.count }

    public func contains(_ member: ID) -> Bool {
        indexByMember[member] != nil
    }

    /// Whether `giver` may give to `receiver`. False if either isn't a member.
    public func isAllowed(giver: ID, receiver: ID) -> Bool {
        guard let g = indexByMember[giver], let r = indexByMember[receiver] else { return false }
        return allowed[g][r]
    }

    /// Whether `assignments` covers exactly this graph's members and uses only allowed pairs.
    ///
    /// Every pair must be allowed, which also means both people are members. With as many
    /// givers as members, that covers every member exactly once.
    public func permits(_ assignments: Assignments<ID>) -> Bool {
        assignments.count == count
            && assignments.gifteeBySanta.allSatisfy { isAllowed(giver: $0.key, receiver: $0.value) }
    }
}

public enum DrawInputError<ID: Hashable & Sendable>: Error, Equatable {
    case duplicateMember(ID)
    case unknownMember(ID)
    case selfExclusion(ID)
}
