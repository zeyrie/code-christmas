//
//  WishlistStore.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import PostgresNIO

/// A row of `wishlist_items`.
struct StoredWishlistItem: Sendable, Equatable {
    let id: UUID
    let title: String
    let url: String?
    let note: String?
    let createdAt: Date
    let updatedAt: Date
}

/// All SQL for the `wishlist_items` table. Every method is scoped to one member's own
/// wishlist (spec §5.3): an item ID from someone else's wishlist matches nothing.
struct WishlistStore: Sendable {
    let logger: Logger

    private static let columns = "id, title, url, note, created_at, updated_at"
    private typealias Row = (UUID, String, String?, String?, Date, Date)

    private static func decode(_ row: Row) -> StoredWishlistItem {
        StoredWishlistItem(id: row.0, title: row.1, url: row.2, note: row.3, createdAt: row.4, updatedAt: row.5)
    }

    /// The member's items in the order they were added.
    func items(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> [StoredWishlistItem] {
        try await db.run(
            """
            SELECT \(unescaped: Self.columns) FROM wishlist_items
            WHERE group_id = \(groupID) AND user_id = \(userID)
            ORDER BY created_at, id
            """,
            logger: logger
        ).decode(Row.self).collect().map(Self.decode)
    }

    func count(groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> Int {
        try await db.run(
            "SELECT count(*) FROM wishlist_items WHERE group_id = \(groupID) AND user_id = \(userID)",
            logger: logger
        ).decode(Int.self).collect()[0]
    }

    func insert(
        groupID: UUID,
        userID: UUID,
        title: String,
        url: String?,
        note: String?,
        at now: Date,
        on db: some QueryRunner
    ) async throws -> StoredWishlistItem {
        try await db.run(
            """
            INSERT INTO wishlist_items (group_id, user_id, title, url, note, created_at, updated_at)
            VALUES (\(groupID), \(userID), \(title), \(url), \(note), \(now), \(now))
            RETURNING \(unescaped: Self.columns)
            """,
            logger: logger
        ).decode(Row.self).collect().map(Self.decode)[0]
    }

    /// Replaces one of the member's items. Nil if they have no such item.
    func replace(
        itemID: UUID,
        groupID: UUID,
        userID: UUID,
        title: String,
        url: String?,
        note: String?,
        at now: Date,
        on db: some QueryRunner
    ) async throws -> StoredWishlistItem? {
        try await db.run(
            """
            UPDATE wishlist_items SET title = \(title), url = \(url), note = \(note), updated_at = \(now)
            WHERE id = \(itemID) AND group_id = \(groupID) AND user_id = \(userID)
            RETURNING \(unescaped: Self.columns)
            """,
            logger: logger
        ).decode(Row.self).collect().first.map(Self.decode)
    }

    /// Deletes one of the member's items. Returns whether there was one.
    func delete(itemID: UUID, groupID: UUID, userID: UUID, on db: some QueryRunner) async throws -> Bool {
        try await db.run(
            """
            DELETE FROM wishlist_items WHERE id = \(itemID) AND group_id = \(groupID) AND user_id = \(userID)
            RETURNING id
            """,
            logger: logger
        ).decode(UUID.self).collect().count == 1
    }
}
