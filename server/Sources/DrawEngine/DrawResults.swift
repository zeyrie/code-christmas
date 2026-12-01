//
//  DrawResults.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// Why a group can't be drawn (spec §6.7). The server maps each case to its wire `code`.
public enum DrawProblem<ID: Hashable & Sendable>: Sendable, Equatable {
    /// Fewer than `DrawRules.minimumMembers` members.
    case notEnoughMembers
    /// This member is excluded from everyone else, so can neither give nor receive.
    case memberFullyExcluded(ID)
    /// These members, together, can only give to fewer people than there are of them.
    /// Listed in member order.
    case noValidDraw([ID])

    /// The members the problem names, in member order (`memberIds` on the wire).
    public var memberIDs: [ID] {
        switch self {
        case .notEnoughMembers: []
        case .memberFullyExcluded(let member): [member]
        case .noValidDraw(let members): members
        }
    }
}

/// The result of `DrawEngine.check(_:)`.
public struct DrawCheck<ID: Hashable & Sendable>: Sendable, Equatable {
    /// Empty exactly when a valid draw exists.
    public let problems: [DrawProblem<ID>]

    public var isDrawable: Bool { problems.isEmpty }
}

public enum DrawFailure<ID: Hashable & Sendable>: Error, Equatable {
    case infeasible([DrawProblem<ID>])
}

/// A newcomer slotted in as X → newcomer → Y (spec §5.4).
public struct Insertion<ID: Hashable & Sendable>: Sendable, Equatable {
    public let assignments: Assignments<ID>
    /// X, whose giftee is now the newcomer ("Your giftee has changed").
    public let santa: ID
    /// Y, whose Santa is now the newcomer ("Your Santa has changed").
    public let giftee: ID
}

public enum InsertionFailure: Error, Equatable {
    /// No member X has X → newcomer and newcomer → (X's giftee) both allowed
    /// (`insertion_infeasible`).
    case noValidPosition
    case newcomerNotInGraph
    case newcomerAlreadyAssigned
    /// The assignments don't cover exactly the other members, or use an excluded pair.
    case assignmentsDoNotMatchGraph
}

/// What happened to the assignments when a member left (spec §6.4).
public enum RepairOutcome<ID: Hashable & Sendable>: Sendable, Equatable {
    /// Fewer than `DrawRules.minimumMembers` would remain. Nothing was changed.
    case belowMinimum
    /// X → leaver → Y became X → Y. Only X's giftee and Y's Santa changed.
    case closedGap(Assignments<ID>, santa: ID, giftee: ID)
    /// X → Y wasn't allowed, so everyone was redrawn.
    case redrawn(Assignments<ID>)
    /// X → Y wasn't allowed and no valid draw exists for the remaining members.
    case infeasible([DrawProblem<ID>])
}

public enum RepairFailure: Error, Equatable {
    case leaverStillInGraph
    case leaverNotAssigned
    /// The assignments don't cover exactly the remaining members plus the leaver, or use
    /// an excluded pair.
    case assignmentsDoNotMatchGraph
}
