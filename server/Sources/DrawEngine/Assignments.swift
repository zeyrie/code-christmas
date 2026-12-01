//
//  Assignments.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// Who gives to whom: every member gives exactly once and receives exactly once, and
/// nobody gives to themselves (spec §6.1). Whether the pairs respect a group's exclusions
/// is a separate question, answered by `DrawGraph.permits(_:)`.
public struct Assignments<ID: Hashable & Sendable>: Sendable, Equatable {
    /// Santa → giftee.
    public let gifteeBySanta: [ID: ID]
    private let santaByGiftee: [ID: ID]

    /// - Throws: `AssignmentsError` if the pairs aren't a derangement of their givers.
    ///   When several pairs are wrong, which one is reported is unspecified.
    public init(gifteeBySanta: [ID: ID]) throws(AssignmentsError<ID>) {
        var santaByGiftee: [ID: ID] = [:]
        for (santa, giftee) in gifteeBySanta {
            guard santa != giftee else { throw .givesToSelf(santa) }
            guard gifteeBySanta[giftee] != nil else { throw .receiverDoesNotGive(giftee) }
            guard santaByGiftee.updateValue(santa, forKey: giftee) == nil else {
                throw .receivesMoreThanOnce(giftee)
            }
        }
        self.gifteeBySanta = gifteeBySanta
        self.santaByGiftee = santaByGiftee
    }

    /// For pairs the engine has built itself, which are valid by construction.
    init(validated gifteeBySanta: [ID: ID]) {
        self.gifteeBySanta = gifteeBySanta
        self.santaByGiftee = Dictionary(uniqueKeysWithValues: gifteeBySanta.map { ($1, $0) })
    }

    public var count: Int { gifteeBySanta.count }

    public var members: Set<ID> { Set(gifteeBySanta.keys) }

    public func giftee(of santa: ID) -> ID? { gifteeBySanta[santa] }

    public func santa(of giftee: ID) -> ID? { santaByGiftee[giftee] }

    /// How many separate loops the pairs form. A single-cycle draw (spec §6.2) has one.
    public var cycleCount: Int {
        var unvisited = members
        var cycles = 0
        while let start = unvisited.popFirst() {
            cycles += 1
            var current = gifteeBySanta[start]!
            while current != start {
                unvisited.remove(current)
                current = gifteeBySanta[current]!
            }
        }
        return cycles
    }
}

public enum AssignmentsError<ID: Hashable & Sendable>: Error, Equatable {
    case givesToSelf(ID)
    case receiverDoesNotGive(ID)
    case receivesMoreThanOnce(ID)
}
