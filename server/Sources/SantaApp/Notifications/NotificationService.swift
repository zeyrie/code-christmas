//
//  NotificationService.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO
import PushClient

/// The rules for notifications (spec §9): who each event goes to, worked out when it's
/// delivered, and the batching of wishlist updates.
struct NotificationService: Sendable {
    let postgres: PostgresClient
    let store: NotificationStore
    let memberships: MembershipStore
    let draws: DrawStore
    let devices: DeviceStore
    let push: any PushSender
    let email: any EmailSender
    let queue: any NotificationEventQueue
    let timeSource: any TimeSource
    let logger: Logger

    /// Who an event goes to, and what it says.
    struct Notice: Sendable, Equatable {
        let recipients: [UUID]
        let key: NotificationKey
        let arguments: [String]
        let groupID: UUID?
        /// Also by email (the draw).
        let byEmail: Bool
    }

    // MARK: Delivery

    /// Delivers `event` to whoever it's for now, or drops it if nobody is. A device APNs or FCM
    /// rejects is forgotten; any other failure to reach one device, or one inbox, is logged and
    /// doesn't stop the others (a retry would repeat the ones already reached).
    func deliver(_ event: NotificationEvent) async throws {
        guard let notice = try await resolve(event) else {
            logger.debug(LogMessage.notificationDropped)
            return
        }
        var data = [NotificationData.event: notice.key.rawValue]
        if let groupID = notice.groupID { data[NotificationData.groupID] = groupID.wire }
        let message = PushMessage(key: notice.key.rawValue, arguments: notice.arguments, data: data)
        for device in try await devices.devices(of: notice.recipients, on: postgres) {
            do {
                if try await push.send(message, to: device) == .invalidToken {
                    try await devices.delete(token: device.token, on: postgres)
                    logger.info(LogMessage.pushTokenForgotten, metadata: [LogKey.platform: .string(device.platform.rawValue)])
                }
            } catch {
                logger.error(LogMessage.pushFailed, metadata: [
                    LogKey.messageKey: .string(notice.key.rawValue), LogKey.error: "\(String(reflecting: error))",
                ])
            }
        }
        if notice.byEmail, let groupName = notice.arguments.first {
            for address in try await store.emails(of: notice.recipients, on: postgres) {
                do {
                    try await email.send(DrawEmail.message(to: address, groupName: groupName))
                } catch {
                    logger.error(LogMessage.emailFailed, metadata: [LogKey.messageKey: .string(notice.key.rawValue)])
                }
            }
        }
        logger.info(LogMessage.notificationDelivered, metadata: [
            LogKey.messageKey: .string(notice.key.rawValue), LogKey.count: "\(notice.recipients.count)",
        ])
    }

    /// Who `event` is for now, and its message (spec §9), or nil if nobody qualifies any more.
    /// Everything about a group that has since been deleted is dropped.
    func resolve(_ event: NotificationEvent) async throws -> Notice? {
        func notice(_ recipients: [UUID], _ key: NotificationKey, _ arguments: [String], _ groupID: UUID?, email: Bool = false) -> Notice? {
            recipients.isEmpty ? nil : Notice(recipients: recipients, key: key, arguments: arguments, groupID: groupID, byEmail: email)
        }
        /// `build` with the group, if it still exists.
        func about(_ groupID: UUID, _ build: (NotifiedGroup) async throws -> Notice?) async throws -> Notice? {
            guard let group = try await store.group(groupID, on: postgres) else { return nil }
            return try await build(group)
        }
        func isMember(_ user: UUID, of groupID: UUID) async throws -> Bool {
            try await memberships.find(groupID: groupID, userID: user, on: postgres) != nil
        }
        func members(of groupID: UUID) async throws -> [UUID] {
            try await memberships.memberIDs(groupID: groupID, on: postgres)
        }

        switch event {
        case .groupDeleted(let name, let recipients):
            return notice(recipients, .groupDeleted, [name], nil)
        case .memberJoined(let id, let member):
            return try await about(id) { group in
                guard let name = try await store.memberName(groupID: id, userID: member, on: postgres) else { return nil }
                return notice([group.organizerID], .memberJoined, [name, group.name], id)
            }
        case .joinRequested(let id, let requester):
            return try await about(id) { group in
                guard let name = try await store.requesterName(groupID: id, userID: requester, on: postgres) else { return nil }
                return notice([group.organizerID], .joinRequested, [name, group.name], id)
            }
        case .wishlistReminder(let id):
            return try await about(id) { group in
                notice(try await memberships.withoutWishlist(groupID: id, on: postgres), .wishlistReminder, [group.name], id)
            }
        case .joinApproved(let id, let requester):
            return try await about(id) { group in
                notice(try await isMember(requester, of: id) ? [requester] : [], .joinApproved, [group.name], id)
            }
        case .joinDeclined(let id, let requester):
            return try await about(id) { group in
                notice(try await isMember(requester, of: id) ? [] : [requester], .joinDeclined, [group.name], id)
            }
        case .drawCompleted(let id):
            return try await about(id) { group in
                notice(group.state == .drawn ? try await members(of: id) : [], .drawCompleted, [group.name], id, email: true)
            }
        case .gifteeChanged(let id, let santa):
            return try await about(id) { group in
                notice(group.state == .drawn ? try await isMember(santa, of: id) ? [santa] : [] : [], .gifteeChanged, [group.name], id)
            }
        case .santaChanged(let id, let giftee):
            return try await about(id) { group in
                notice(group.state == .drawn ? try await isMember(giftee, of: id) ? [giftee] : [] : [], .santaChanged, [group.name], id)
            }
        case .wishlistUpdated(let id, let giftee, let santa):
            return try await about(id) { group in
                let current = group.state == .drawn ? try await draws.santa(groupID: id, receiverID: giftee, on: postgres) == santa : false
                guard try await takeWishlistNotice(groupID: id, gifteeID: giftee, santaID: santa, stillTheirSanta: current) else { return nil }
                return notice([santa], .wishlistUpdated, [group.name], id)
            }
        case .redrawn(let id):
            return try await about(id) { group in
                notice(group.state == .drawn ? try await members(of: id) : [], .redrawn, [group.name], id)
            }
        case .drawReset(let id):
            return try await about(id) { group in
                notice(group.state == .open ? try await members(of: id) : [], .drawReset, [group.name], id)
            }
        case .removed(let id, let member):
            return try await about(id) { group in
                notice(try await isMember(member, of: id) ? [] : [member], .removed, [group.name], id)
            }
        }
    }

    // MARK: Wishlist batching

    /// A giftee changed their wishlist (spec §9). In a drawn group, their Santa is told once,
    /// 15 minutes after the first change; changes until then are folded in. After a
    /// notification, the next one waits until an hour has passed. The timers belong to the
    /// Santa→giftee pair, so a new Santa starts fresh. Call after the change has committed.
    func wishlistChanged(groupID: UUID, gifteeID: UUID) async throws {
        guard let group = try await store.group(groupID, on: postgres), group.state == .drawn,
              let santa = try await draws.santa(groupID: groupID, receiverID: gifteeID, on: postgres)
        else { return }
        let now = timeSource.now
        let due: Date? = try await postgres.withTransaction(logger: logger) { connection in
            let notice = try await store.lockNotice(groupID: groupID, gifteeID: gifteeID, santaID: santa, on: connection)
            // One is already waiting: this change is folded into it.
            guard notice.dueAt == nil else { return nil }
            let soonest = now.addingTimeInterval(NotificationRules.wishlistBatchDelay)
            let due = max(soonest, notice.lastSentAt?.addingTimeInterval(NotificationRules.wishlistQuietPeriod) ?? soonest)
            try await store.setNotice(groupID: groupID, gifteeID: gifteeID, santaID: santa, dueAt: due, lastSentAt: notice.lastSentAt, on: connection)
            return due
        }
        if let due { await queue.enqueue(.wishlistUpdated(groupID: groupID, gifteeID: gifteeID, santaID: santa), at: due) }
    }

    /// Claims the waiting wishlist notification for the pair: true if it should go out now.
    /// A pair whose Santa has changed, or whose group isn't drawn any more, loses it.
    private func takeWishlistNotice(groupID: UUID, gifteeID: UUID, santaID: UUID, stillTheirSanta: Bool) async throws -> Bool {
        let now = timeSource.now
        return try await postgres.withTransaction(logger: logger) { connection in
            let notice = try await store.lockNotice(groupID: groupID, gifteeID: gifteeID, santaID: santaID, on: connection)
            guard notice.dueAt != nil else { return false }
            try await store.setNotice(
                groupID: groupID, gifteeID: gifteeID, santaID: santaID, dueAt: nil,
                lastSentAt: stillTheirSanta ? now : notice.lastSentAt, on: connection
            )
            return stillTheirSanta
        }
    }
}

/// Timing of batched wishlist notifications (spec §9).
enum NotificationRules {
    static let wishlistBatchDelay: TimeInterval = 15 * 60
    static let wishlistQuietPeriod: TimeInterval = 60 * 60
}

/// The draw email (spec §9). English only in v1. It never names the giftee.
enum DrawEmail {
    static func message(to address: String, groupName: String) -> EmailMessage {
        EmailMessage(
            to: address,
            subject: "The names are drawn: \(groupName)",
            textBody: """
                The names for \(groupName) have been drawn.

                Open Secret Santa to see who you're buying for, and what's on their wishlist.
                """
        )
    }
}
