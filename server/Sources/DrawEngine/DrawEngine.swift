//
//  DrawEngine.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// The draw: checking feasibility, drawing, slotting in a newcomer, and repairing after
/// a member leaves (spec §5.4, §6).
///
/// Every function that makes a random choice takes the generator as a parameter. The
/// server passes `SystemRandomNumberGenerator` (a CSPRNG, spec §6.2 step 4); tests pass a
/// seeded one.
public enum DrawEngine {
    // MARK: Check

    /// Whether any valid draw exists, and if not, why (spec §6.7). Exact, and free of side
    /// effects. The result depends only on the graph.
    ///
    /// - Fewer than `DrawRules.minimumMembers`: only `.notEnoughMembers`.
    /// - Otherwise, one `.memberFullyExcluded` per member with nobody to give to, in member
    ///   order. When there are any, nothing else is reported.
    /// - Otherwise, one `.noValidDraw` per boxed-in group, if there is no perfect matching.
    public static func check<ID>(_ graph: DrawGraph<ID>) -> DrawCheck<ID> {
        DrawCheck(problems: problems(in: graph, matching: Matching(partners: graph.partners, giverOrder: Array(graph.members.indices))))
    }

    private static func problems<ID>(in graph: DrawGraph<ID>, matching: Matching) -> [DrawProblem<ID>] {
        guard graph.count >= DrawRules.minimumMembers else { return [.notEnoughMembers] }

        let fullyExcluded = graph.members.indices.filter { graph.partners[$0].isEmpty }
        guard fullyExcluded.isEmpty else {
            return fullyExcluded.map { .memberFullyExcluded(graph.members[$0]) }
        }

        return matching.hallViolators(partners: graph.partners).map { group in
            .noValidDraw(group.map { graph.members[$0] })
        }
    }

    // MARK: Draw

    /// Draws assignments for every member (spec §6.2): a single loop through everyone if
    /// one is found within `stepBudget` steps, otherwise any valid draw.
    ///
    /// - Throws: `DrawFailure.infeasible` with the same problems as `check(_:)` when no
    ///   valid draw exists.
    public static func draw<ID>(
        _ graph: DrawGraph<ID>,
        stepBudget: Int = DrawRules.cycleSearchStepBudget,
        using generator: inout some RandomNumberGenerator
    ) throws(DrawFailure<ID>) -> Assignments<ID> {
        // The check runs first, so the cycle search is never spent on an impossible group.
        let checked = check(graph)
        guard checked.isDrawable else { throw .infeasible(checked.problems) }

        if let cycle = CycleSearch.find(partners: graph.partners, stepBudget: stepBudget, using: &generator) {
            var giftees: [ID: ID] = [:]
            for (position, giver) in cycle.enumerated() {
                giftees[graph.members[giver]] = graph.members[cycle[(position + 1) % cycle.count]]
            }
            return Assignments(validated: giftees)
        }

        // Fallback: a random perfect matching. The check passed, so one exists.
        let shuffledPartners = graph.partners.map { $0.shuffled(using: &generator) }
        let giverOrder = Array(graph.members.indices).shuffled(using: &generator)
        let matching = Matching(partners: shuffledPartners, giverOrder: giverOrder)
        var giftees: [ID: ID] = [:]
        for giver in graph.members.indices {
            giftees[graph.members[giver]] = graph.members[matching.receiverOf[giver]!]
        }
        return Assignments(validated: giftees)
    }

    /// `draw(_:stepBudget:using:)` with the system CSPRNG.
    public static func draw<ID>(_ graph: DrawGraph<ID>) throws(DrawFailure<ID>) -> Assignments<ID> {
        var generator = SystemRandomNumberGenerator()
        return try draw(graph, using: &generator)
    }

    // MARK: Insert

    /// Slots `newcomer` into existing assignments (spec §5.4, `mode = insert`): picks a
    /// random member X, with giftee Y, such that X → newcomer and newcomer → Y are both
    /// allowed, and replaces X → Y with X → newcomer → Y. No other pair changes.
    ///
    /// - Parameters:
    ///   - graph: All members including `newcomer`, with every exclusion, including the
    ///     newcomer's.
    ///   - assignments: The current assignments, covering every member except `newcomer`.
    /// - Throws: `InsertionFailure.noValidPosition` if no such X exists, or an input error
    ///   if the assignments don't fit the graph.
    public static func insert<ID>(
        _ newcomer: ID,
        into assignments: Assignments<ID>,
        graph: DrawGraph<ID>,
        using generator: inout some RandomNumberGenerator
    ) throws(InsertionFailure) -> Insertion<ID> {
        guard graph.contains(newcomer) else { throw .newcomerNotInGraph }
        guard assignments.giftee(of: newcomer) == nil else { throw .newcomerAlreadyAssigned }
        guard assignments.count == graph.count - 1,
            assignments.gifteeBySanta.allSatisfy({ graph.isAllowed(giver: $0.key, receiver: $0.value) })
        else { throw .assignmentsDoNotMatchGraph }

        let candidates = graph.members.filter { santa in
            guard let giftee = assignments.giftee(of: santa) else { return false }
            return graph.isAllowed(giver: santa, receiver: newcomer)
                && graph.isAllowed(giver: newcomer, receiver: giftee)
        }
        guard let santa = candidates.randomElement(using: &generator) else { throw .noValidPosition }
        let giftee = assignments.giftee(of: santa)!

        var giftees = assignments.gifteeBySanta
        giftees[santa] = newcomer
        giftees[newcomer] = giftee
        return Insertion(assignments: Assignments(validated: giftees), santa: santa, giftee: giftee)
    }

    /// `insert(_:into:graph:using:)` with the system CSPRNG.
    public static func insert<ID>(
        _ newcomer: ID,
        into assignments: Assignments<ID>,
        graph: DrawGraph<ID>
    ) throws(InsertionFailure) -> Insertion<ID> {
        var generator = SystemRandomNumberGenerator()
        return try insert(newcomer, into: assignments, graph: graph, using: &generator)
    }

    // MARK: Repair

    /// Keeps a drawn group valid after `leaver` leaves (spec §6.4). With X → leaver → Y:
    ///
    /// 1. Fewer than `DrawRules.minimumMembers` remain: `.belowMinimum`, nothing drawn.
    /// 2. X → Y is allowed (and X isn't Y): `.closedGap`. Only X's giftee and Y's Santa change.
    /// 3. Otherwise a full redraw over the remaining members: `.redrawn`, or
    ///    `.infeasible` with the check's problems.
    ///
    /// - Parameters:
    ///   - graph: The remaining members (without `leaver`) and their exclusions.
    ///   - assignments: The current assignments, covering the remaining members and `leaver`.
    /// - Throws: An input error if the assignments don't fit the graph.
    public static func repair<ID>(
        removing leaver: ID,
        from assignments: Assignments<ID>,
        graph: DrawGraph<ID>,
        stepBudget: Int = DrawRules.cycleSearchStepBudget,
        using generator: inout some RandomNumberGenerator
    ) throws(RepairFailure) -> RepairOutcome<ID> {
        guard !graph.contains(leaver) else { throw .leaverStillInGraph }
        guard let santa = assignments.santa(of: leaver), let giftee = assignments.giftee(of: leaver) else {
            throw .leaverNotAssigned
        }
        guard assignments.count == graph.count + 1,
            assignments.gifteeBySanta.allSatisfy({ pair in
                pair.key == leaver || pair.value == leaver
                    || graph.isAllowed(giver: pair.key, receiver: pair.value)
            })
        else { throw .assignmentsDoNotMatchGraph }

        guard graph.count >= DrawRules.minimumMembers else { return .belowMinimum }

        if graph.isAllowed(giver: santa, receiver: giftee) {
            var giftees = assignments.gifteeBySanta
            giftees[leaver] = nil
            giftees[santa] = giftee
            return .closedGap(Assignments(validated: giftees), santa: santa, giftee: giftee)
        }

        do {
            return .redrawn(try draw(graph, stepBudget: stepBudget, using: &generator))
        } catch {
            switch error {
            case .infeasible(let problems): return .infeasible(problems)
            }
        }
    }

    /// `repair(removing:from:graph:stepBudget:using:)` with the system CSPRNG.
    public static func repair<ID>(
        removing leaver: ID,
        from assignments: Assignments<ID>,
        graph: DrawGraph<ID>
    ) throws(RepairFailure) -> RepairOutcome<ID> {
        var generator = SystemRandomNumberGenerator()
        return try repair(removing: leaver, from: assignments, graph: graph, using: &generator)
    }
}
