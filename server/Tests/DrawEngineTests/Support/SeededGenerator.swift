//
//  SeededGenerator.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

/// SplitMix64: a small, fast, deterministic generator, so every test run sees the same
/// random groups and draws, and a failure can be reproduced from its seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
