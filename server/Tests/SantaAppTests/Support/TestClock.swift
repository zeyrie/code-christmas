//
//  TestClock.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import SantaApp
import Synchronization

/// A clock tests move by hand, so expiry is tested exactly at its boundaries.
final class TestClock: TimeSource {
    /// A fixed, whole-second start, so token times (whole seconds) line up exactly.
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private let current = Mutex(TestClock.start)

    var now: Date { current.withLock { $0 } }

    func advance(by interval: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}
