//
//  NotificationRecorder.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import PushClient
@testable import SantaApp
import Synchronization

/// Records queued notification events, with when they were asked for, instead of queueing them.
final class NotificationRecorder: NotificationEventQueue {
    struct Entry: Sendable, Equatable {
        let event: NotificationEvent
        let at: Date?
    }

    private let storage = Mutex<[Entry]>([])

    var entries: [Entry] { storage.withLock { $0 } }
    var events: [NotificationEvent] { entries.map(\.event) }

    func enqueue(_ event: NotificationEvent, at date: Date?) async {
        storage.withLock { $0.append(Entry(event: event, at: date)) }
    }

    /// The events recorded since `clear()`, and forgets them.
    func take() -> [NotificationEvent] {
        storage.withLock { entries in
            defer { entries = [] }
            return entries.map(\.event)
        }
    }
}

/// Captures pushes, and answers for each token as told: delivered unless marked dead or broken.
final class PushOutbox: PushSender {
    struct Sent: Sendable, Equatable {
        let message: PushMessage
        let device: StoredDevice
    }

    struct Broken: Error {}

    private let sent = Mutex<[Sent]>([])
    private let dead = Mutex<Set<String>>([])
    private let broken = Mutex<Set<String>>([])

    var messages: [Sent] { sent.withLock { $0 } }

    func markDead(_ token: String) { _ = dead.withLock { $0.insert(token) } }
    func markBroken(_ token: String) { _ = broken.withLock { $0.insert(token) } }

    func send(_ message: PushMessage, to device: StoredDevice) async throws -> PushResult {
        if broken.withLock({ $0.contains(device.token) }) { throw Broken() }
        sent.withLock { $0.append(Sent(message: message, device: device)) }
        return dead.withLock { $0.contains(device.token) } ? .invalidToken : .delivered
    }

    /// The pushes to these users' devices, by message key.
    func keys(to userIDs: Set<UUID>) -> [String] {
        messages.filter { userIDs.contains($0.device.userID) }.map(\.message.key)
    }
}
