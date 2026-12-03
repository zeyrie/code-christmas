//
//  RequestRateLimiter.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Synchronization

/// The general limit on each signed-in user's requests (spec §8): `limit` in every window of
/// `AuthRules.requestWindow`, counted from the user's first request in it. Counted in memory,
/// per server instance: it's a backstop against runaway clients, not an accounting record.
final class RequestRateLimiter: Sendable {
    struct Window {
        var start: Date
        var count: Int
    }

    let limit: Int
    let window: TimeInterval
    let timeSource: any TimeSource
    private let state = Mutex<(windows: [UUID: Window], lastPruned: Date)>(([:], .distantPast))

    init(limit: Int, window: TimeInterval = AuthRules.requestWindow, timeSource: any TimeSource) {
        self.limit = limit
        self.window = window
        self.timeSource = timeSource
    }

    /// Counts a request by `userID`.
    ///
    /// - Returns: Nil if it's within the limit, otherwise the seconds until the window ends.
    func admit(_ userID: UUID) -> Int? {
        let now = timeSource.now
        return state.withLock { state in
            // Windows that have ended are dropped once per window, so the map stays small.
            if now.timeIntervalSince(state.lastPruned) >= window {
                state.windows = state.windows.filter { now.timeIntervalSince($0.value.start) < window }
                state.lastPruned = now
            }
            var current = state.windows[userID].flatMap { now.timeIntervalSince($0.start) < window ? $0 : nil } ?? Window(start: now, count: 0)
            guard current.count < limit else {
                return max(1, Int(current.start.addingTimeInterval(window).timeIntervalSince(now).rounded(.up)))
            }
            current.count += 1
            state.windows[userID] = current
            return nil
        }
    }

    /// How many users have a window open, for tests.
    var trackedUsers: Int { state.withLock { $0.windows.count } }
}
