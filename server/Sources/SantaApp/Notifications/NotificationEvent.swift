//
//  NotificationEvent.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Jobs

/// Something people are told about (spec §9). An event names the group and the person it's
/// about, never a list of recipients: who gets it is worked out when it's delivered, from the
/// data at that moment. The exception is a deleted group, whose members can't be looked up
/// any more.
enum NotificationEvent: Codable, Sendable, Equatable {
    /// To the organizer.
    case memberJoined(groupID: UUID, memberID: UUID)
    /// To the organizer, while the request is pending.
    case joinRequested(groupID: UUID, requesterID: UUID)
    /// To every member who still has no wishlist items.
    case wishlistReminder(groupID: UUID)
    /// To the requester, once a member.
    case joinApproved(groupID: UUID, requesterID: UUID)
    /// To the requester.
    case joinDeclined(groupID: UUID, requesterID: UUID)
    /// To every member, by push and email, while the group is drawn.
    case drawCompleted(groupID: UUID)
    /// To the Santa whose giftee changed, while the group is drawn.
    case gifteeChanged(groupID: UUID, santaID: UUID)
    /// To the giftee whose Santa changed, while the group is drawn.
    case santaChanged(groupID: UUID, gifteeID: UUID)
    /// To the giftee's Santa, batched (spec §9), while that person is still their Santa.
    case wishlistUpdated(groupID: UUID, gifteeID: UUID, santaID: UUID)
    /// To every member, while the group is drawn.
    case redrawn(groupID: UUID)
    /// To every member, while the group is open.
    case drawReset(groupID: UUID)
    /// To the person removed, while they're not a member.
    case removed(groupID: UUID, memberID: UUID)
    /// To the members it had, except the organizer who deleted it.
    case groupDeleted(groupName: String, recipientIDs: [UUID])
}

/// The message keys apps turn into text (spec §9). Arguments are listed with each event in the
/// spec; none is ever a giftee's name.
enum NotificationKey: String, Sendable, CaseIterable {
    case memberJoined = "member_joined"
    case joinRequested = "join_requested"
    case wishlistReminder = "wishlist_reminder"
    case joinApproved = "join_approved"
    case joinDeclined = "join_declined"
    case drawCompleted = "draw_completed"
    case gifteeChanged = "giftee_changed"
    case santaChanged = "santa_changed"
    case wishlistUpdated = "wishlist_updated"
    case redrawn
    case drawReset = "draw_reset"
    case removed
    case groupDeleted = "group_deleted"
}

/// Keys of a push's data, for the app.
enum NotificationData {
    static let event = "event"
    static let groupID = "groupId"
}

/// One event, as a background job.
struct NotificationJob: JobParameters {
    static let jobName = "notification"
    let event: NotificationEvent
}

/// Where events go to be delivered in the background (spec §9), so requests never wait on
/// APNs, FCM or email.
protocol NotificationEventQueue: Sendable {
    /// Queues `event` for delivery, at `date` or as soon as possible. Call after the change
    /// has committed. A failure to queue is logged, not thrown: the change itself succeeded.
    func enqueue(_ event: NotificationEvent, at date: Date?) async
}

extension NotificationEventQueue {
    func enqueue(_ events: [NotificationEvent]) async {
        for event in events { await enqueue(event, at: nil) }
    }
}
