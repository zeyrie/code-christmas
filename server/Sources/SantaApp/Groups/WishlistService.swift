//
//  WishlistService.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The rules for a member's own wishlist, and the organizer's reminders (spec §5.3). Nobody
/// reads another member's wishlist here; a Santa sees their giftee's with the assignment (S6).
struct WishlistService: Sendable {
    let postgres: PostgresClient
    let groupService: GroupService
    let groups: GroupStore
    let memberships: MembershipStore
    let wishlists: WishlistStore
    let notifications: any NotificationEventQueue
    let notices: NotificationService
    let timeSource: any TimeSource
    let logger: Logger

    /// `GET /groups/{id}/wishlist`: the caller's items, in the order they were added.
    func wishlist(in groupID: UUID, for userID: UUID) async throws -> Components.Schemas.Wishlist {
        _ = try await groupService.member(of: groupID, userID: userID)
        let items = try await wishlists.items(groupID: groupID, userID: userID, on: postgres)
        return Components.Schemas.Wishlist(userId: userID.wire, items: items.map(GroupResponses.item))
    }

    /// `POST /groups/{id}/wishlist/items`.
    ///
    /// - Throws: `APIError(.validationFailed)`, or `.wishlistFull` at
    ///   `GroupRules.maximumWishlistItems` items.
    func add(_ input: Components.Schemas.WishlistItemInput, in groupID: UUID, for userID: UUID) async throws
        -> Components.Schemas.WishlistItem
    {
        let now = timeSource.now
        let item = try await postgres.withTransaction(logger: logger) { connection in
            // The membership is locked, so two adds at 49 items can't both get in. Checked first,
            // so a non-member is told only that there's nothing here.
            guard try await memberships.lock(groupID: groupID, userID: userID, on: connection) != nil else {
                throw APIError(.notFound)
            }
            let fields = try GroupValidation.wishlistItem(input)
            guard try await wishlists.count(groupID: groupID, userID: userID, on: connection) < GroupRules.maximumWishlistItems else {
                throw APIError(.wishlistFull)
            }
            return try await wishlists.insert(
                groupID: groupID, userID: userID, title: fields.title, url: fields.url, note: fields.note, at: now,
                on: connection
            )
        }
        logger.info(LogMessage.wishlistItemAdded, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.itemID: .string(item.id.wire),
        ])
        try await notices.wishlistChanged(groupID: groupID, gifteeID: userID)
        return GroupResponses.item(item)
    }

    /// `PUT /groups/{id}/wishlist/items/{itemId}`: full replacement; a missing URL or note clears it.
    ///
    /// - Throws: `APIError(.notFound)` unless the item is the caller's own.
    func replace(
        _ itemID: UUID,
        with input: Components.Schemas.WishlistItemInput,
        in groupID: UUID,
        for userID: UUID
    ) async throws -> Components.Schemas.WishlistItem {
        _ = try await groupService.member(of: groupID, userID: userID)
        let fields = try GroupValidation.wishlistItem(input)
        guard let item = try await wishlists.replace(
            itemID: itemID, groupID: groupID, userID: userID, title: fields.title, url: fields.url, note: fields.note,
            at: timeSource.now, on: postgres
        ) else { throw APIError(.notFound) }
        logger.info(LogMessage.wishlistItemReplaced, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.itemID: .string(itemID.wire),
        ])
        try await notices.wishlistChanged(groupID: groupID, gifteeID: userID)
        return GroupResponses.item(item)
    }

    /// `DELETE /groups/{id}/wishlist/items/{itemId}`.
    ///
    /// - Throws: `APIError(.notFound)` unless the item is the caller's own.
    func delete(_ itemID: UUID, in groupID: UUID, for userID: UUID) async throws {
        _ = try await groupService.member(of: groupID, userID: userID)
        guard try await wishlists.delete(itemID: itemID, groupID: groupID, userID: userID, on: postgres) else {
            throw APIError(.notFound)
        }
        logger.info(LogMessage.wishlistItemDeleted, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.itemID: .string(itemID.wire),
        ])
        try await notices.wishlistChanged(groupID: groupID, gifteeID: userID)
    }

    /// `POST /groups/{id}/wishlist-reminders` (spec §5.3): reminds every member without a
    /// wishlist, without telling the organizer who or how many. At most once a day per group.
    ///
    /// - Throws: `APIError(.rateLimited)` with `Retry-After` within a day of the last reminder.
    func remind(_ groupID: UUID, by userID: UUID) async throws {
        let now = timeSource.now
        let recipients: Int = try await postgres.withTransaction(logger: logger) { connection in
            let group = try await groupService.lockForOrganizer(groupID, userID: userID, on: connection)
            if let last = group.lastReminderAt, now < last.addingTimeInterval(GroupRules.reminderInterval) {
                throw APIError(
                    .rateLimited,
                    retryAfter: EmailSignIn.retryAfter(last, window: GroupRules.reminderInterval, now: now)
                )
            }
            try await groups.recordReminder(groupID: groupID, at: now, on: connection)
            return try await memberships.withoutWishlist(groupID: groupID, on: connection).count
        }
        logger.info(LogMessage.wishlistReminderSent, metadata: [
            LogKey.groupID: .string(groupID.wire), LogKey.count: "\(recipients)",
        ])
        await notifications.enqueue(.wishlistReminder(groupID: groupID), at: nil)
    }
}
