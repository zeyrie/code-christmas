//
//  WishlistTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Wishlists and reminders (spec §5.3)")
struct WishlistTests {
    typealias Expect = SessionTests
    typealias Item = Components.Schemas.WishlistItem
    typealias Input = Components.Schemas.WishlistItemInput

    @Test("A member's items come back in the order added, trimmed, with blank links and notes left out")
    func addAndList() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let first = try await harness.addItem("  Socks ", to: group.id, token: ann, url: " https://example.com/socks ", note: "  ")
            Expect.expectStatus(first, .created)
            let socks = try first.decode(Item.self)
            #expect(socks.title == "Socks")
            #expect(socks.url == "https://example.com/socks")
            #expect(socks.note == nil)
            #expect(socks.createdAt == harness.clock.now && socks.updatedAt == harness.clock.now)
            let book = try await harness.addItem("Book", to: group.id, token: ann, url: "   ").decode(Item.self)
            #expect(book.url == nil, "A blank link means none")
            _ = try await harness.addItem("Mug", to: group.id, token: ann)

            let wishlist = try await harness.send(.get, Endpoint.wishlist(group.id), token: ann).decode(Components.Schemas.Wishlist.self)
            #expect(wishlist.userId == (try await harness.userID(ann)))
            #expect(wishlist.items.map(\.title) == ["Socks", "Book", "Mug"])
        }
    }

    @Test("Item fields are checked", arguments: [
        (Input(title: " "), ["title"]),
        (Input(title: String(repeating: "x", count: 201)), ["title"]),
        (Input(title: "x", url: "ftp://example.com/file"), ["url"]),
        (Input(title: "x", url: "javascript:alert(1)"), ["url"]),
        (Input(title: "x", url: "https://"), ["url"]),
        (Input(title: "x", url: "https://example.com/" + String(repeating: "a", count: 2000)), ["url"]),
        (Input(title: "x", note: String(repeating: "x", count: 501)), ["note"]),
        (Input(title: "", url: "nope", note: String(repeating: "x", count: 501)), ["title", "url", "note"]),
    ])
    func invalidItems(input: Input, fields: [String]) async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let response = try await harness.send(.post, Endpoint.wishlistItems(group.id), token: ann, json: input)
            Expect.expectStatus(response, .badRequest, .validationFailed)
            #expect(try response.decode(Components.Schemas.Problem.self).errors?.map(\.field) == fields)
        }
    }

    @Test("Links may be http or https, in any case, up to 2000 characters", arguments: [
        "http://example.com", "HTTPS://Example.com/a?b=c#d", "https://example.com/" + String(repeating: "a", count: 1980),
    ])
    func acceptedLinks(url: String) {
        #expect(GroupRules.isAcceptableWishlistURL(url))
    }

    @Test("A wishlist holds at most 50 items, even when the last places are taken at once")
    func limit() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            for index in 0..<(GroupRules.maximumWishlistItems - 2) {
                _ = try await harness.addItem("Item \(index)", to: group.id, token: ann)
            }
            let statuses = try await withThrowingTaskGroup(of: HTTPResponse.Status.self) { tasks in
                for index in 0..<6 { tasks.addTask { try await harness.addItem("Race \(index)", to: group.id, token: ann).status } }
                return try await tasks.collect()
            }
            #expect(statuses.filter { $0 == .created }.count == 2)
            #expect(statuses.filter { $0 == .conflict }.count == 4)
            Expect.expectStatus(try await harness.addItem("One more", to: group.id, token: ann), .conflict, .wishlistFull)
            let wishlist = try await harness.send(.get, Endpoint.wishlist(group.id), token: ann).decode(Components.Schemas.Wishlist.self)
            #expect(wishlist.items.count == GroupRules.maximumWishlistItems)
        }
    }

    @Test("Replacing an item replaces it whole: a link or note left out is removed")
    func replace() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let item = try await harness.addItem("Socks", to: group.id, token: ann, url: "https://example.com", note: "Wool").decode(Item.self)
            harness.clock.advance(by: 5)
            let replaced = try await harness.send(.put, Endpoint.wishlistItem(group.id, item.id), token: ann, json: Input(title: "Gloves"))
                .decode(Item.self)
            #expect(replaced.id == item.id)
            #expect(replaced.title == "Gloves")
            #expect(replaced.url == nil && replaced.note == nil)
            #expect(replaced.createdAt == item.createdAt)
            #expect(replaced.updatedAt == harness.clock.now)
        }
    }

    @Test("Members can only read and change their own wishlist: someone else's item is not found")
    func ownOnly() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            let annItem = try await harness.addItem("Ann's secret wish", to: group.id, token: ann).decode(Item.self)

            let bobsView = try await harness.send(.get, Endpoint.wishlist(group.id), token: bob)
            #expect(try bobsView.decode(Components.Schemas.Wishlist.self).items.isEmpty)
            #expect(!String(buffer: bobsView.body).contains("Ann's secret wish"))
            Expect.expectStatus(
                try await harness.send(.put, Endpoint.wishlistItem(group.id, annItem.id), token: bob, json: Input(title: "Hacked")),
                .notFound, .notFound
            )
            Expect.expectStatus(try await harness.send(.delete, Endpoint.wishlistItem(group.id, annItem.id), token: bob), .notFound)

            // The same item under another group of Ann's isn't reachable either.
            let other = try await harness.createGroup(ann, name: "Other")
            Expect.expectStatus(try await harness.send(.delete, Endpoint.wishlistItem(other.id, annItem.id), token: ann), .notFound)

            let annsView = try await harness.send(.get, Endpoint.wishlist(group.id), token: ann).decode(Components.Schemas.Wishlist.self)
            #expect(annsView.items.map(\.title) == ["Ann's secret wish"])
        }
    }

    @Test("Deleting an item removes it; deleting it again is not found")
    func delete() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let item = try await harness.addItem("Socks", to: group.id, token: ann).decode(Item.self)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.wishlistItem(group.id, item.id), token: ann), .noContent)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.wishlistItem(group.id, item.id), token: ann), .notFound)
            let wishlist = try await harness.send(.get, Endpoint.wishlist(group.id), token: ann).decode(Components.Schemas.Wishlist.self)
            #expect(wishlist.items.isEmpty)
        }
    }

    @Test("The organizer can remind once a day, learning nothing about who or how many")
    func reminders() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: try await harness.user("Bob"))

            let sent = try await harness.send(.post, Endpoint.reminders(group.id), token: ann)
            Expect.expectStatus(sent, .accepted)
            #expect(sent.body.readableBytes == 0)

            harness.clock.advance(by: 60 * 60)
            var organizer = try await harness.renew(ann)
            let again = try await harness.send(.post, Endpoint.reminders(group.id), token: organizer)
            Expect.expectStatus(again, .tooManyRequests, .rateLimited)
            #expect(again.headers[.retryAfter] == "\(Int(GroupRules.reminderInterval) - 3600)")

            harness.clock.advance(by: GroupRules.reminderInterval - 3600)
            organizer = try await harness.renew(ann)
            Expect.expectStatus(try await harness.send(.post, Endpoint.reminders(group.id), token: organizer), .accepted)
            let logged = harness.logs.entries(LogMessage.wishlistReminderSent, from: .groups)
            #expect(logged.map { $0.metadata[LogKey.count]?.description } == ["2", "2"])
        }
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Group logging")
struct GroupLoggingTests {
    @Test("Group activity logs no group name, secret name, invite code or wishlist content")
    func noUserContent() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann, name: "Secret Group Name", secretNames: true, mySecretName: "FrostySecret",
                                                       description: "Private description")
            try await harness.joined(group, token: bob, secretName: "SnowySecret")
            _ = try await harness.addItem("Private wish", to: group.id, token: bob, url: "https://private.example/wish", note: "Private note")
            _ = try await harness.send(.put, Endpoint.secretName(group.id), token: bob, json: Components.Schemas.SecretNameRequest(secretName: "NewSecret"))
            _ = try await harness.send(.get, Endpoint.invite("ZZZZZZZZ"), token: bob)
            let rotated = try await harness.send(.post, Endpoint.inviteCode(group.id), token: ann).decode(Components.Schemas.Group.self)

            let secrets = [
                "Secret Group Name", "FrostySecret", "SnowySecret", "NewSecret", "Private description", "Private wish",
                "private.example", "Private note", group.inviteCode, rotated.inviteCode, "ZZZZZZZZ",
            ]
            for entry in harness.logs.entries {
                for secret in secrets where entry.text.contains(secret) {
                    Issue.record("A log line contains user content: \(entry.label) \(entry.message)")
                }
            }
            #expect(!harness.logs.entries(LogMessage.memberJoined, from: .groups).isEmpty)
        }
    }
}
