//
//  GroupTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import SantaAPI
import Synchronization
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Groups: create, read, edit, delete (spec §5.1–5.3)")
struct GroupTests {
    typealias Expect = SessionTests
    typealias Group = Components.Schemas.Group
    typealias Create = Components.Schemas.CreateGroupRequest
    typealias Update = Components.Schemas.GroupUpdate

    @Test("Creating a group makes the caller its organizer and only member, with a fresh invite code")
    func create() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(
                ann, name: "  Family 2027 ", budget: .init(amountMinor: 2500, currency: "EUR"), description: " Gifts! "
            )
            #expect(group.name == "Family 2027")
            #expect(group.description == "Gifts!")
            #expect(group.budget == .init(amountMinor: 2500, currency: "EUR"))
            #expect(group.exchangeDate == harness.day(30))
            #expect(group.state == .open)
            #expect(group.myRole == .organizer)
            #expect(group.organizer.userId == (try await harness.userID(ann)))
            #expect(group.organizer.displayName == "Ann")
            #expect(group.organizer.hasWishlist == false)
            #expect(group.memberCount == 1)
            #expect(group.drawnAt == nil)
            #expect(group.createdAt == harness.clock.now)
            #expect(InviteCode.normalize(group.inviteCode) == group.inviteCode)

            let detail = try await harness.send(.get, Endpoint.group(group.id), token: ann).decode(Group.self)
            #expect(detail == group)
        }
    }

    @Test("Invite codes are 8 characters of Crockford base32, all different")
    func inviteCodes() {
        let codes = (0..<2_000).map { _ in InviteCode.generate() }
        #expect(Set(codes).count == codes.count)
        #expect(codes.allSatisfy { $0.count == InviteCode.length && $0.allSatisfy(InviteCode.alphabet.contains) })
        // Every one of the 32 symbols turns up.
        #expect(Set(codes.joined()).count == InviteCode.alphabet.count)
        #expect(!InviteCode.alphabet.contains { "ILOU".contains($0) })
    }

    static let invalidCreates: [(Create, [String])] = [
        (Create(name: " ", exchangeDate: "2099-01-01", secretNames: false), ["name"]),
        (Create(name: String(repeating: "x", count: 81), exchangeDate: "2099-01-01", secretNames: false), ["name"]),
        (Create(name: "G", description: String(repeating: "x", count: 1001), exchangeDate: "2099-01-01", secretNames: false), ["description"]),
        (Create(name: "G", budget: .init(amountMinor: -1, currency: "EUR"), exchangeDate: "2099-01-01", secretNames: false), ["budget.amountMinor"]),
        (Create(name: "G", budget: .init(amountMinor: 1, currency: "XYZ"), exchangeDate: "2099-01-01", secretNames: false), ["budget.currency"]),
        (Create(name: "G", budget: .init(amountMinor: 1, currency: "eur"), exchangeDate: "2099-01-01", secretNames: false), ["budget.currency"]),
        (Create(name: "G", exchangeDate: "2099-02-30", secretNames: false), ["exchangeDate"]),
        (Create(name: "G", exchangeDate: "99-01-01", secretNames: false), ["exchangeDate"]),
        (Create(name: "G", exchangeDate: "2099-1-1", secretNames: false), ["exchangeDate"]),
        (Create(name: "G", exchangeDate: "2099-01-01", secretNames: true), ["mySecretName"]),
        (Create(name: "G", exchangeDate: "2099-01-01", secretNames: false, mySecretName: "Frosty"), ["mySecretName"]),
        (Create(name: "G", exchangeDate: "2099-01-01", secretNames: true, mySecretName: String(repeating: "x", count: 31)), ["mySecretName"]),
        (Create(name: "", budget: .init(amountMinor: -5, currency: "ZZZ"), exchangeDate: "nope", secretNames: true),
         ["name", "budget.amountMinor", "budget.currency", "exchangeDate", "mySecretName"]),
        ]

    @Test("Every bad field is reported at once, and nothing is created", arguments: invalidCreates)
    func invalidCreate(request: Create, fields: [String]) async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let response = try await harness.send(.post, Endpoint.groups, token: ann, json: request)
            Expect.expectStatus(response, .badRequest, .validationFailed)
            #expect(try response.decode(Components.Schemas.Problem.self).errors?.map(\.field) == fields)
            let list = try await harness.send(.get, Endpoint.groups, token: ann).decode(Components.Schemas.GroupList.self)
            #expect(list.groups.isEmpty)
        }
    }

    @Test("The exchange date can be yesterday in UTC, but not the day before")
    func exchangeDateBoundary() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            for (days, status) in [(-1, HTTPResponse.Status.created), (0, .created), (-2, .badRequest)] {
                let response = try await harness.send(.post, Endpoint.groups, token: ann, json: Create(
                    name: "G", exchangeDate: harness.day(days), secretNames: false
                ))
                #expect(response.status == status, "\(days) days")
            }
        }
    }

    @Test("Groups are listed newest first, and only the caller's own")
    func list() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let first = try await harness.createGroup(ann, name: "First")
            harness.clock.advance(by: 1)
            let second = try await harness.createGroup(ann, name: "Second")
            _ = try await harness.createGroup(bob, name: "Bob's")
            let joined = try await harness.createGroup(bob, name: "Bob's, Ann joins")
            harness.clock.advance(by: 1)
            try await harness.joined(joined, token: ann)

            let list = try await harness.send(.get, Endpoint.groups, token: ann).decode(Components.Schemas.GroupList.self)
            // Newest first; the two created in the same second are ordered by ID, later first.
            #expect(list.groups.map(\.id) == [joined.id, second.id, first.id])
            #expect(list.groups.first { $0.id == joined.id }?.myRole == .member)
        }
    }

    @Test("Someone outside a group gets not_found for everything about it; a member gets forbidden for organizer actions")
    func access() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let eve = try await harness.user("Eve")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)

            let outsiderRequests: [(HTTPRequest.Method, String)] = [
                (.get, Endpoint.group(group.id)), (.delete, Endpoint.group(group.id)),
                (.post, Endpoint.inviteCode(group.id)), (.get, Endpoint.members(group.id)),
                (.get, Endpoint.wishlist(group.id)), (.post, Endpoint.reminders(group.id)),
                (.delete, Endpoint.member(group.id, try await harness.userID(bob))),
            ]
            for (method, path) in outsiderRequests {
                Expect.expectStatus(try await harness.send(method, path, token: eve), .notFound, .notFound)
            }
            Expect.expectStatus(
                try await harness.send(.patch, Endpoint.group(group.id), token: eve, json: Update(name: "X")), .notFound, .notFound
            )
            // An ID that isn't a UUID names nothing.
            Expect.expectStatus(try await harness.send(.get, Endpoint.group("not-a-uuid"), token: ann), .notFound, .notFound)

            let organizerOnly: [(HTTPRequest.Method, String)] = [
                (.delete, Endpoint.group(group.id)), (.post, Endpoint.inviteCode(group.id)), (.post, Endpoint.reminders(group.id)),
                (.delete, Endpoint.member(group.id, try await harness.userID(ann))),
            ]
            for (method, path) in organizerOnly {
                Expect.expectStatus(try await harness.send(method, path, token: bob), .forbidden, .forbidden)
            }
            Expect.expectStatus(
                try await harness.send(.patch, Endpoint.group(group.id), token: bob, json: Update(name: "X")), .forbidden, .forbidden
            )
        }
    }

    @Test("PATCH changes only the fields sent, and clears description and budget on request")
    func partialUpdate() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, budget: .init(amountMinor: 1000, currency: "GBP"), description: "Old")

            let renamed = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(name: " New ")).decode(Group.self)
            #expect(renamed.name == "New")
            #expect(renamed.description == "Old")
            #expect(renamed.budget == group.budget)
            #expect(renamed.exchangeDate == group.exchangeDate)

            let cleared = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(clear: [.description, .budget]))
                .decode(Group.self)
            #expect(cleared.description == nil)
            #expect(cleared.budget == nil)
            #expect(cleared.name == "New")

            let moved = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(
                description: "Again", budget: .init(amountMinor: 0, currency: "USD"), exchangeDate: harness.day(5)
            )).decode(Group.self)
            #expect(moved.description == "Again")
            #expect(moved.budget == .init(amountMinor: 0, currency: "USD"))
            #expect(moved.exchangeDate == harness.day(5))

            // A blank description removes it.
            let blank = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(description: "  ")).decode(Group.self)
            #expect(blank.description == nil)
        }
    }

    static let invalidUpdates: [(Update, [String])] = [
        (Update(name: "", exchangeDate: "2000-01-01"), ["name", "exchangeDate"]),
        (Update(description: "x", clear: [.description]), ["description"]),
        (Update(budget: .init(amountMinor: 1, currency: "EUR"), clear: [.budget]), ["budget.currency"]),
        (Update(name: "Fine", budget: .init(amountMinor: 1, currency: "QQQ")), ["budget.currency"]),
        ]

    @Test("A bad PATCH is refused whole: every bad field reported, nothing saved", arguments: invalidUpdates)
    func invalidUpdate(request: Update, fields: [String]) async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let response = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: request)
            Expect.expectStatus(response, .badRequest, .validationFailed)
            #expect(try response.decode(Components.Schemas.Problem.self).errors?.map(\.field) == fields)
            let after = try await harness.send(.get, Endpoint.group(group.id), token: ann).decode(Group.self)
            #expect(after == group)
        }
    }

    @Test("After the exchange date has passed, other details can still be edited")
    func editAfterDatePassed() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            harness.clock.advance(by: 60 * 24 * 60 * 60)
            let organizer = try await harness.renew(ann)
            let response = try await harness.send(.patch, Endpoint.group(group.id), token: organizer, json: Update(name: "Still editable"))
            Expect.expectStatus(response, .ok)
            Expect.expectStatus(
                try await harness.send(.patch, Endpoint.group(group.id), token: organizer, json: Update(exchangeDate: group.exchangeDate)),
                .badRequest, .validationFailed
            )
        }
    }

    @Test("Secret names can be switched while the organizer is alone; switching off removes their name; then it locks")
    func secretNamesSetting() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "Frosty")
            #expect(group.mySecretName == "Frosty")

            let off = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(secretNames: false)).decode(Group.self)
            #expect(off.secretNames == false)
            #expect(off.mySecretName == nil)
            let on = try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(secretNames: true)).decode(Group.self)
            #expect(on.secretNames == true)
            #expect(on.mySecretName == nil, "The organizer chooses a new one with PUT /secret-name")

            try await harness.joined(on, token: try await harness.user("Bob"), secretName: "Snowy")
            Expect.expectStatus(
                try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(secretNames: false)),
                .conflict, .settingLocked
            )
            // Sending the value it already has is fine.
            Expect.expectStatus(try await harness.send(.patch, Endpoint.group(group.id), token: ann, json: Update(secretNames: true)), .ok)
        }
    }

    @Test("A new invite code works at once and the old one stops working")
    func rotateInviteCode() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let rotated = try await harness.send(.post, Endpoint.inviteCode(group.id), token: ann).decode(Group.self)
            #expect(rotated.inviteCode != group.inviteCode)
            let bob = try await harness.user("Bob")
            Expect.expectStatus(try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob), .notFound, .notFound)
            Expect.expectStatus(try await harness.send(.get, Endpoint.invite(rotated.inviteCode), token: bob), .ok)
        }
    }

    @Test("A taken invite code is replaced by a fresh one; only repeated collisions fail")
    func inviteCodeCollision() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let annID = try #require(UUID(wire: try await harness.userID(ann)))
            let existing = try await harness.createGroup(ann)
            let request = Create(name: "G", exchangeDate: harness.day(1), secretNames: false)

            let codes = TestCodes([existing.inviteCode, "NEWCODE1"])
            var service = harness.services.groups
            service.makeInviteCode = { codes.next() }
            let created = try await service.create(request, by: annID)
            #expect(created.inviteCode == "NEWCODE1")

            let alwaysTaken = TestCodes(Array(repeating: existing.inviteCode, count: GroupService.inviteCodeAttempts))
            service.makeInviteCode = { alwaysTaken.next() }
            await #expect(throws: (any Error).self) { _ = try await service.create(request, by: annID) }
        }
    }

    @Test("Deleting a group removes it, its members' access, wishlists and invite code, for everyone")
    func delete() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            _ = try await harness.addItem("Socks", to: group.id, token: bob)

            Expect.expectStatus(try await harness.send(.delete, Endpoint.group(group.id), token: ann), .noContent)
            for token in [ann, bob] {
                Expect.expectStatus(try await harness.send(.get, Endpoint.group(group.id), token: token), .notFound)
            }
            Expect.expectStatus(try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob), .notFound)
            let leftovers = try await harness.postgres.query(
                "SELECT (SELECT count(*) FROM memberships) + (SELECT count(*) FROM wishlist_items)", logger: TestDatabase.logger
            ).decode(Int.self).collect()
            #expect(leftovers == [0])
        }
    }
}

/// Hands out preset invite codes in order.
final class TestCodes: Sendable {
    private let codes: Mutex<[String]>
    init(_ codes: [String]) { self.codes = Mutex(codes) }
    func next() -> String { codes.withLock { $0.removeFirst() } }
}

