//
//  DrawRules.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// Fixed rules of the draw (spec §6). The maximum group size is server configuration,
/// not a draw rule, so it isn't here.
public enum DrawRules {
    /// The fewest members a group can be drawn with (spec §5.3).
    public static let minimumMembers = 3

    /// How many candidate steps the single-cycle search may take before the draw falls
    /// back to any valid derangement (spec §6.2 step 2).
    public static let cycleSearchStepBudget = 1_000_000
}
