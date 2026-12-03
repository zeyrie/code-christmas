//
//  NotificationTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Configuration
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import PostgresNIO
import PushClient
import SantaAPI
@testable import SantaApp
import Synchronization
import Testing

typealias DeviceRegistration = Components.Schemas.DeviceRegistration

extension Endpoint {
    static let devices = path("/devices")
}

extension AuthHarness {
    /// Gives everyone in the party a device: iOS for the first, then alternating. Tokens are
    /// "<name>-device".
    func registerDevices(_ party: Party) async throws {
        for (index, person) in party.people.enumerated() {
            let response = try await send(.put, Endpoint.devices, token: person.token, json: DeviceRegistration(
                platform: index.isMultiple(of: 2) ? .ios : .android, token: "\(person.name)-device"
            ))
            #expect(response.status == .noContent)
        }
    }

    func device(_ token: String) async throws -> StoredDevice? {
        try await services.deviceStore.devices(of: try await allUserIDs(), on: postgres).first { $0.token == token }
    }

    func allUserIDs() async throws -> [UUID] {
        try await postgres.query("SELECT id FROM users", logger: TestDatabase.logger).decode(UUID.self).collect()
    }
}

extension Party {
    func ids(_ names: String...) -> Set<UUID> { Set(names.map { UUID(wire: person($0).id)! }) }
    var everyone: Set<UUID> { Set(people.map { UUID(wire: $0.id)! }) }
    func uuid(_ name: String) -> UUID { UUID(wire: person(name).id)! }
}

@Suite("Push devices (spec §9)")
struct DeviceTests {
    @Test("A session's push token is stored, replaced by the next, and moves when another session registers it")
    func register() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.onboardedUser("Ann").tokens.accessToken
            let annID = UUID(wire: try await harness.userID(ann))!
            let register = { (token: String, platform: DeviceRegistration.PlatformPayload, access: String) in
                try await harness.send(.put, Endpoint.devices, token: access, json: DeviceRegistration(platform: platform, token: token, appVersion: "1.0"))
            }
            SessionTests.expectStatus(try await register("first", .ios, ann), .noContent)
            #expect(try await harness.device("first") == StoredDevice(userID: annID, platform: .ios, token: "first"))
            SessionTests.expectStatus(try await register("second", .android, ann), .noContent)
            #expect(try await harness.device("first") == nil)
            #expect(try await harness.device("second")?.platform == .android)

            // Someone else signs in on the same phone: the token moves to their session.
            let bob = try await harness.onboardedUser("Bob").tokens.accessToken
            SessionTests.expectStatus(try await register("second", .android, bob), .noContent)
            #expect(try await harness.device("second")?.userID == UUID(wire: try await harness.userID(bob))!)
            #expect(try await harness.services.deviceStore.devices(of: [annID], on: harness.postgres).isEmpty)
        }
    }

    @Test("Tokens and app versions are checked; signing in is required, onboarding isn't")
    func validation() async throws {
        try await withAuthHarness { harness in
            let newcomer = try await harness.signIn(.google()).tokens.accessToken
            let bad = try await harness.send(.put, Endpoint.devices, token: newcomer, json: DeviceRegistration(
                platform: .ios, token: "  ", appVersion: String(repeating: "9", count: 33)
            ))
            SessionTests.expectStatus(bad, .badRequest, .validationFailed)
            #expect(try MeTests.fieldErrors(bad) == ["token", "appVersion"])
            SessionTests.expectStatus(try await harness.send(.put, Endpoint.devices, token: newcomer, json: DeviceRegistration(platform: .ios, token: " t ", appVersion: " ")), .noContent)
            #expect(try await harness.device("t") != nil)
            SessionTests.expectStatus(try await harness.send(.put, Endpoint.devices, json: DeviceRegistration(platform: .ios, token: "x")), .unauthorized, .unauthenticated)
        }
    }

    @Test("A push token goes when its session ends: logout, refresh-token reuse, suspension")
    func endsWithTheSession() async throws {
        try await withAuthHarness { harness in
            let register = { (access: String, token: String) in
                _ = try await harness.send(.put, Endpoint.devices, token: access, json: DeviceRegistration(platform: .ios, token: token))
            }
            let loggedOut = try await harness.onboardedUser("Ann").tokens
            try await register(loggedOut.accessToken, "logout")
            SessionTests.expectStatus(try await harness.send(.post, Endpoint.logout, token: loggedOut.accessToken), .noContent)
            #expect(try await harness.device("logout") == nil)

            let reused = try await harness.onboardedUser("Bob").tokens
            try await register(reused.accessToken, "reuse")
            _ = try await harness.send(.post, Endpoint.refresh, json: Components.Schemas.RefreshRequest(refreshToken: reused.refreshToken))
            _ = try await harness.send(.post, Endpoint.refresh, json: Components.Schemas.RefreshRequest(refreshToken: reused.refreshToken))
            #expect(try await harness.device("reuse") == nil)

            let suspended = try await harness.onboardedUser("Cy").tokens
            try await register(suspended.accessToken, "suspended")
            let id = UUID(wire: try await harness.userID(suspended.accessToken))!
            try await harness.execute("UPDATE users SET suspended_at = \(harness.clock.now) WHERE id = \(id)")
            _ = try await harness.send(.post, Endpoint.refresh, json: Components.Schemas.RefreshRequest(refreshToken: suspended.refreshToken))
            #expect(try await harness.device("suspended") == nil)
        }
    }
}

@Suite("What each change notifies (spec §9)")
struct NotificationEventTests {
    @Test("Joining tells the organizer; asking to join tells them once; deciding tells the requester")
    func joining() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            #expect(harness.notifications.take() == [
                .memberJoined(groupID: party.uuid, memberID: party.uuid("Bob")), .memberJoined(groupID: party.uuid, memberID: party.uuid("Cy")),
            ])
            _ = try await harness.draw(party)
            #expect(harness.notifications.take() == [.drawCompleted(groupID: party.uuid)])

            let dee = try await harness.requester("Dee", to: party)
            _ = try await harness.join(party.group.inviteCode, token: dee.token)
            let deeID = UUID(wire: dee.id)!
            #expect(harness.notifications.take() == [.joinRequested(groupID: party.uuid, requesterID: deeID)])
            _ = try await harness.send(.delete, Endpoint.joinRequest(party.groupID, dee.id), token: party.organizer.token)
            #expect(harness.notifications.take() == [.joinDeclined(groupID: party.uuid, requesterID: deeID)])

            _ = try await harness.join(party.group.inviteCode, token: dee.token)
            _ = harness.notifications.take()
            let before = try await harness.assignments(party)
            SessionTests.expectStatus(try await harness.approve(dee, in: party, mode: .insert), .ok)
            let after = try await harness.assignments(party)
            let santa = after.first { $0.value == deeID }!.key
            #expect(harness.notifications.take() == [
                .joinApproved(groupID: party.uuid, requesterID: deeID),
                .gifteeChanged(groupID: party.uuid, santaID: santa),
                .santaChanged(groupID: party.uuid, gifteeID: before[santa]!),
            ])

            let eve = try await harness.requester("Eve", to: party)
            _ = harness.notifications.take()
            SessionTests.expectStatus(try await harness.approve(eve, in: party, mode: .redraw), .ok)
            #expect(harness.notifications.take() == [.joinApproved(groupID: party.uuid, requesterID: UUID(wire: eve.id)!), .redrawn(groupID: party.uuid)])
        }
    }

    @Test("A leftover request approved in an open group only tells the requester")
    func openApproval() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            let dee = try await harness.pendingRequest("Dee", in: party)
            _ = harness.notifications.take()
            SessionTests.expectStatus(try await harness.approve(dee, in: party, mode: nil), .ok)
            #expect(harness.notifications.take() == [.joinApproved(groupID: party.uuid, requesterID: UUID(wire: dee.id)!)])
        }
    }

    @Test("Reset tells everyone, and each requester who became a member")
    func reset() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            _ = try await harness.draw(party)
            let dee = try await harness.requester("Dee", to: party)
            _ = harness.notifications.take()
            _ = try await harness.send(.delete, Endpoint.draw(party.groupID), token: party.organizer.token)
            #expect(harness.notifications.take() == [.drawReset(groupID: party.uuid), .joinApproved(groupID: party.uuid, requesterID: UUID(wire: dee.id)!)])
        }
    }

    @Test("Leaving after the draw tells whoever's assignment changed; removal also tells the person removed")
    func leaving() async throws {
        try await withAuthHarness { harness in
            // Closing the gap: X and Y. Six, so four are left to redraw below.
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve", "Flo"])
            _ = try await harness.draw(party)
            let eve = party.person("Eve")
            let (santa, giftee) = RepairTests.neighbours(of: eve.id, in: try await harness.assignments(party))
            _ = harness.notifications.take()
            _ = try await harness.send(.delete, Endpoint.member(party.groupID, eve.id), token: party.organizer.token)
            #expect(harness.notifications.take() == [
                .gifteeChanged(groupID: party.uuid, santaID: santa), .santaChanged(groupID: party.uuid, gifteeID: giftee),
                .removed(groupID: party.uuid, memberID: UUID(wire: eve.id)!),
            ])

            // A redraw: everyone. Leaving yourself tells nobody you left.
            let dee = party.person("Dee")
            let next = RepairTests.neighbours(of: dee.id, in: try await harness.assignments(party))
            try await harness.exclude(next.santa.wire, next.giftee.wire, in: party)
            _ = try await harness.send(.delete, Endpoint.member(party.groupID, dee.id), token: dee.token)
            #expect(harness.notifications.take() == [.redrawn(groupID: party.uuid)])
        }
    }

    @Test("A repair that reopens the group tells everyone, and each requester who became a member")
    func reopening() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            _ = try await harness.draw(party)
            let dee = party.person("Dee")
            let (santa, giftee) = RepairTests.neighbours(of: dee.id, in: try await harness.assignments(party))
            try await harness.exclude(santa.wire, giftee.wire, in: party)
            let eve = try await harness.requester("Eve", to: party)
            _ = harness.notifications.take()
            _ = try await harness.send(.delete, Endpoint.member(party.groupID, dee.id), token: dee.token)
            #expect(harness.notifications.take() == [.drawReset(groupID: party.uuid), .joinApproved(groupID: party.uuid, requesterID: UUID(wire: eve.id)!)])
        }
    }

    @Test("Reminders and deleting a group notify; a deleted group's members are remembered with the event")
    func remindersAndDeletion() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            _ = harness.notifications.take()
            _ = try await harness.send(.post, Endpoint.reminders(party.groupID), token: party.organizer.token)
            #expect(harness.notifications.take() == [.wishlistReminder(groupID: party.uuid)])
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.group(party.groupID), token: party.organizer.token), .noContent)
            let events = harness.notifications.take()
            guard case .groupDeleted(let name, let recipients) = try #require(events.first) else { Issue.record("\(events)"); return }
            #expect(name == party.group.name)
            #expect(Set(recipients) == party.ids("Bob", "Cy"))
        }
    }
}

@Suite("Who a notification reaches when it's delivered (spec §9)")
struct NotificationDeliveryTests {
    @Test("Each event reaches its people's devices with its key, arguments and group, and nobody else")
    func recipients() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            try await harness.registerDevices(party)
            let organizer = party.ids("Ann")
            try await harness.deliver()
            #expect(harness.pushes.keys(to: organizer) == ["member_joined", "member_joined"])
            let first = try #require(harness.pushes.messages.first)
            #expect(first.message.arguments == ["Bob", party.group.name])
            #expect(first.message.data == ["event": "member_joined", "groupId": party.groupID])
            #expect(first.device == StoredDevice(userID: party.uuid("Ann"), platform: .ios, token: "Ann-device"))
            #expect(harness.pushes.keys(to: party.ids("Bob", "Cy")).isEmpty)

            _ = try await harness.addItem("Socks", to: party.groupID, token: party.person("Bob").token)
            _ = try await harness.send(.post, Endpoint.reminders(party.groupID), token: party.organizer.token)
            try await harness.deliver()
            #expect(harness.pushes.keys(to: party.ids("Ann", "Cy")).filter { $0 == "wishlist_reminder" }.count == 2)
            #expect(!harness.pushes.keys(to: party.ids("Bob")).contains("wishlist_reminder"))

            _ = try await harness.draw(party)
            try await harness.deliver()
            #expect(party.people.allSatisfy { harness.pushes.keys(to: party.ids($0.name)).contains("draw_completed") })
        }
    }

    @Test("Events nobody qualifies for any more are dropped")
    func dropped() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            try await harness.registerDevices(party)
            let (groupID, bob, cy) = (party.uuid, party.uuid("Bob"), party.uuid("Cy"))
            let events: [NotificationEvent] = [
                .memberJoined(groupID: groupID, memberID: UUID()),
                .joinRequested(groupID: groupID, requesterID: bob),
                .joinApproved(groupID: groupID, requesterID: UUID()),
                .joinDeclined(groupID: groupID, requesterID: bob),
                .removed(groupID: groupID, memberID: cy),
                .drawCompleted(groupID: groupID),
                .gifteeChanged(groupID: groupID, santaID: bob),
                .santaChanged(groupID: groupID, gifteeID: bob),
                .redrawn(groupID: groupID),
                .wishlistUpdated(groupID: groupID, gifteeID: bob, santaID: cy),
                .groupDeleted(groupName: "Gone", recipientIDs: []),
                .wishlistReminder(groupID: UUID()),
            ]
            for event in events {
                #expect(try await harness.services.notifications.resolve(event) == nil, "\(event)")
            }
            _ = try await harness.draw(party)
            #expect(try await harness.services.notifications.resolve(.drawReset(groupID: groupID)) == nil)
            #expect(try await harness.services.notifications.resolve(.gifteeChanged(groupID: groupID, santaID: UUID())) == nil)
            #expect(try await harness.services.notifications.resolve(.santaChanged(groupID: groupID, gifteeID: UUID())) == nil)
        }
    }

    @Test("An event nobody qualifies for is delivered to nobody; a pending request reaches the organizer")
    func deliverDropped() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            try await harness.registerDevices(party)
            _ = try await harness.draw(party)
            _ = harness.notifications.take()
            try await harness.services.notifications.deliver(.drawReset(groupID: party.uuid))
            #expect(harness.pushes.messages.isEmpty)
            #expect(harness.logs.entries(LogMessage.notificationDropped, from: .notifications).count == 1)

            let dee = try await harness.requester("Dee", to: party)
            try await harness.deliver()
            #expect(harness.pushes.keys(to: party.ids("Ann")) == ["join_requested"])
            #expect(harness.pushes.messages.first?.message.arguments == ["Dee", party.group.name])
            _ = dee
        }
    }

    @Test("Each event has its message", arguments: [false, true])
    func messages(drawn: Bool) async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            if drawn { _ = try await harness.draw(party) }
            let (groupID, bob) = (party.uuid, party.uuid("Bob"))
            let name = party.group.name
            let resolve = { (event: NotificationEvent) in try await harness.services.notifications.resolve(event) }
            let removed = try await harness.userID(try await harness.user("Out"))
            if drawn {
                for (event, key) in [(NotificationEvent.gifteeChanged(groupID: groupID, santaID: bob), NotificationKey.gifteeChanged),
                                     (.santaChanged(groupID: groupID, gifteeID: bob), .santaChanged), (.redrawn(groupID: groupID), .redrawn)] {
                    let notice = try #require(try await resolve(event))
                    #expect(notice.key == key && notice.arguments == [name] && notice.groupID == groupID)
                }
                #expect(try await resolve(.drawCompleted(groupID: groupID))?.byEmail == true)
            } else {
                #expect(try await resolve(.drawReset(groupID: groupID))?.recipients.count == 3)
                #expect(try await resolve(.joinApproved(groupID: groupID, requesterID: bob))?.key == .joinApproved)
                #expect(try await resolve(.joinDeclined(groupID: groupID, requesterID: UUID(wire: removed)!))?.key == .joinDeclined)
                #expect(try await resolve(.removed(groupID: groupID, memberID: UUID(wire: removed)!))?.recipients == [UUID(wire: removed)!])
                let deleted = try #require(try await resolve(.groupDeleted(groupName: "Old", recipientIDs: [bob])))
                #expect(deleted.key == .groupDeleted && deleted.arguments == ["Old"] && deleted.groupID == nil)
            }
        }
    }

    @Test("The draw is also emailed, to members with an address, never naming anyone's giftee")
    func drawEmail() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            try await harness.execute("UPDATE users SET email = 'ann@example.com' WHERE id = \(party.uuid("Ann"))")
            try await harness.execute("UPDATE users SET email = 'bob@example.com' WHERE id = \(party.uuid("Bob"))")
            _ = try await harness.draw(party)
            _ = harness.notifications.take()
            try await harness.services.notifications.deliver(.drawCompleted(groupID: party.uuid))
            let emails = harness.outbox.messages.filter { $0.subject.contains(party.group.name) }
            #expect(Set(emails.map(\.to)) == ["ann@example.com", "bob@example.com"])
            for email in emails {
                for person in party.people { #expect(!email.textBody.contains(person.name)) }
            }
        }
    }

    @Test("A dead device is forgotten; a failure to reach one device or inbox doesn't stop the others")
    func failures() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            try await harness.registerDevices(party)
            try await harness.execute("UPDATE users SET email = 'ann@example.com' WHERE id = \(party.uuid("Ann"))")
            harness.pushes.markDead("Bob-device")
            harness.pushes.markBroken("Ann-device")
            _ = try await harness.draw(party)
            _ = harness.notifications.take()

            struct Undeliverable: EmailSender {
                struct Failed: Error {}
                func send(_ message: EmailMessage) async throws { throw Failed() }
            }
            let service = harness.services.notifications
            let failing = NotificationService(
                postgres: service.postgres, store: service.store, memberships: service.memberships, draws: service.draws,
                devices: service.devices, push: service.push, email: Undeliverable(), queue: service.queue,
                timeSource: service.timeSource, logger: service.logger
            )
            try await failing.deliver(.drawCompleted(groupID: party.uuid))
            #expect(try await harness.device("Bob-device") == nil)
            #expect(try await harness.device("Ann-device") != nil)
            #expect(harness.pushes.keys(to: party.ids("Cy")) == ["draw_completed"])
            #expect(harness.logs.entries(LogMessage.pushFailed, from: .notifications).count == 1)
            #expect(harness.logs.entries(LogMessage.emailFailed, from: .notifications).count == 1)
            #expect(harness.logs.entries(LogMessage.pushTokenForgotten, from: .notifications).count == 1)
            // Nothing about the device or the email address is logged.
            for entry in harness.logs.entries where entry.label.hasSuffix("notifications") {
                #expect(!entry.text.contains("-device") && !entry.text.contains("ann@example.com"))
            }
        }
    }
}

@Suite("Wishlist updates are batched for the Santa (spec §9)")
struct WishlistBatchingTests {
    /// A drawn group, with Bob's Santa.
    static func drawn(_ harness: AuthHarness, _ names: [String] = ["Ann", "Bob", "Cy"]) async throws -> (party: Party, santa: UUID) {
        let party = try await harness.party(names)
        _ = try await harness.draw(party)
        _ = harness.notifications.take()
        let santa = try await harness.services.drawStore.santa(groupID: party.uuid, receiverID: party.uuid("Bob"), on: harness.postgres)!
        return (party, santa)
    }

    @Test("The first change schedules one notification 15 minutes later; changes until then fold into it")
    func batches() async throws {
        try await withAuthHarness { harness in
            let (party, santa) = try await Self.drawn(harness)
            let bob = party.person("Bob")
            _ = try await harness.addItem("Socks", to: party.groupID, token: bob.token)
            harness.clock.advance(by: 60)
            _ = try await harness.addItem("Book", to: party.groupID, token: bob.token)
            let entries = harness.notifications.entries
            #expect(entries == [.init(
                event: .wishlistUpdated(groupID: party.uuid, gifteeID: party.uuid("Bob"), santaID: santa),
                at: harness.clock.now.addingTimeInterval(15 * 60 - 60)
            )])
            try await harness.registerDevices(party)
            try await harness.deliver()
            #expect(harness.pushes.keys(to: [santa]) == ["wishlist_updated"])
            #expect(harness.pushes.messages.count == 1)
        }
    }

    @Test("After one goes out, the next waits until an hour has passed")
    func quietHour() async throws {
        try await withAuthHarness { harness in
            let (party, santa) = try await Self.drawn(harness)
            let bob = party.person("Bob")
            _ = try await harness.addItem("Socks", to: party.groupID, token: bob.token)
            try await harness.deliver()
            let sentAt = harness.clock.now
            harness.clock.advance(by: 10 * 60)
            let item = try await harness.addItem("Book", to: party.groupID, token: bob.token).decode(Components.Schemas.WishlistItem.self)
            #expect(harness.notifications.entries.map(\.at) == [sentAt.addingTimeInterval(60 * 60)])
            // Still folded while it waits.
            _ = try await harness.send(.delete, Endpoint.wishlistItem(party.groupID, item.id), token: bob.token)
            #expect(harness.notifications.entries.count == 1)
            try await harness.deliver()
            #expect(try await harness.services.notifications.resolve(.wishlistUpdated(groupID: party.uuid, gifteeID: party.uuid("Bob"), santaID: santa)) == nil)
        }
    }

    @Test("A Santa who isn't any more gets nothing; the new Santa starts fresh; open groups don't notify")
    func newSanta() async throws {
        try await withAuthHarness { harness in
            // Four, so the group can still be drawn with Bob's old Santa excluded from him.
            let (party, santa) = try await Self.drawn(harness, ["Ann", "Bob", "Cy", "Dee"])
            let bob = party.person("Bob")
            _ = try await harness.addItem("Socks", to: party.groupID, token: bob.token)
            let pending = harness.notifications.take()
            _ = try await harness.send(.delete, Endpoint.draw(party.groupID), token: party.organizer.token)
            _ = harness.notifications.take()
            for event in pending { #expect(try await harness.services.notifications.resolve(event) == nil) }

            _ = try await harness.addItem("Book", to: party.groupID, token: bob.token)
            #expect(harness.notifications.take().isEmpty, "Open groups have no Santas to tell")

            try await harness.exclude(santa.wire, bob.id, in: party)
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            _ = harness.notifications.take()
            _ = try await harness.addItem("Scarf", to: party.groupID, token: bob.token)
            let newSanta = try await harness.services.drawStore.santa(groupID: party.uuid, receiverID: party.uuid("Bob"), on: harness.postgres)!
            #expect(newSanta != santa)
            #expect(harness.notifications.entries.map(\.at) == [harness.clock.now.addingTimeInterval(15 * 60)])
        }
    }
}

@Suite("Push services and the job queue")
struct PushSettingsTests {
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "PushClientTests/Fixtures")
    static func fixture(_ name: String) throws -> String { try String(contentsOf: fixtures.appending(path: name), encoding: .utf8) }

    static func push(team: String? = "TEAM", key: String? = "KEY", pem: String? = nil, topic: String? = "com.example.santa", environment: String = "production", fcm: String? = nil) throws -> AppConfig.Push {
        AppConfig.Push(
            apnsTeamID: team, apnsKeyID: key, apnsPrivateKey: try pem ?? fixture("apns-test-key.p8").replacingOccurrences(of: "\n", with: "\\n"),
            apnsTopic: topic, apnsEnvironment: environment, fcmServiceAccount: fcm
        )
    }

    @Test("APNs is on only with all its settings, FCM with a service account; anything else stops the server")
    func settings() throws {
        let none = try PushSettings(AppConfig.Push(apnsTeamID: nil, apnsKeyID: nil, apnsPrivateKey: nil, apnsTopic: nil, apnsEnvironment: "production", fcmServiceAccount: nil))
        #expect(!none.isConfigured)
        let both = try PushSettings(try Self.push(environment: "sandbox", fcm: try Self.fixture("fcm-service-account.json")))
        #expect(both.apns?.baseURL == "https://api.sandbox.push.apple.com")
        #expect(both.apns?.topic == "com.example.santa")
        #expect(both.fcm?.projectID == "santa-test")
        #expect(both.isConfigured)

        #expect(throws: ConfigurationError.incompleteAPNsConfiguration(missing: ["PUSH_APNS_KEY_ID", "PUSH_APNS_TOPIC"])) {
            try PushSettings(try Self.push(key: nil, topic: ""))
        }
        #expect(throws: ConfigurationError.invalidAPNsEnvironment("staging")) { try PushSettings(try Self.push(environment: "staging")) }
        #expect(throws: ConfigurationError.invalidAPNsPrivateKey) { try PushSettings(try Self.push(pem: "nope")) }
        #expect(throws: ConfigurationError.invalidFCMServiceAccount) {
            try PushSettings(AppConfig.Push(apnsTeamID: nil, apnsKeyID: nil, apnsPrivateKey: nil, apnsTopic: nil, apnsEnvironment: "production", fcmServiceAccount: "{}"))
        }
        for error in [ConfigurationError.incompleteAPNsConfiguration(missing: ["X"]), .invalidAPNsPrivateKey, .invalidAPNsEnvironment("x"), .invalidFCMServiceAccount] {
            #expect(!error.description.isEmpty)
        }
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the push settings, production by default")
    func environmentNames() {
        let set = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "PUSH_APNS_TEAM_ID": "T", "PUSH_APNS_KEY_ID": "K", "PUSH_APNS_PRIVATE_KEY": "P", "PUSH_APNS_TOPIC": "B",
            "PUSH_APNS_ENVIRONMENT": "sandbox", "PUSH_FCM_SERVICE_ACCOUNT": "{}",
        ])))
        #expect(set.push.apnsTeamID == "T" && set.push.apnsKeyID == "K" && set.push.apnsPrivateKey == "P" && set.push.apnsTopic == "B")
        #expect(set.push.apnsEnvironment == "sandbox" && set.push.fcmServiceAccount == "{}")
        #expect(AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [:]))).push.apnsEnvironment == "production")
    }

    @Test("Without push services, notifications go to the log, key and platform only, and the server warns at startup")
    func logSender() async throws {
        let recorder = LogRecorder()
        _ = try await buildApplication(config: TestDatabase.baseConfig(), logHandlers: recorder.factory)
        #expect(recorder.entries(LogMessage.pushNotConfigured, from: .server).map(\.level) == [.warning])

        let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
        let sender = AppServices.pushSender(try PushSettings(AppConfig.Push(apnsTeamID: nil, apnsKeyID: nil, apnsPrivateKey: nil, apnsTopic: nil, apnsEnvironment: "production", fcmServiceAccount: nil)), logger: logs.logger(.notifications))
        #expect(sender is LogPushSender)
        let result = try await sender.send(PushMessage(key: "draw_completed", arguments: ["Secret group name"]), to: StoredDevice(userID: UUID(), platform: .android, token: "secret-token"))
        #expect(result == .delivered)
        let line = try #require(recorder.entries(LogMessage.pushLogged, from: .notifications).first)
        #expect(line.text.contains("draw_completed") && line.text.contains("android"))
        #expect(!line.text.contains("secret-token") && !line.text.contains("Secret group name"))
    }

    @Test("With push services, iOS goes to APNs and Android to FCM; a platform without its service is skipped")
    func liveSender() async throws {
        let received = Mutex<[String]>([])
        let router = Router()
        router.post("/3/device/:token") { request, _ -> HTTPResponse.Status in
            received.withLock { $0.append(request.uri.path) }
            return .gone
        }
        router.post("/token") { _, _ -> Response in
            Response(status: .ok, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(string: #"{"access_token":"a","expires_in":3600}"#)))
        }
        router.post("/v1/projects/santa-test/messages:send") { request, _ -> HTTPResponse.Status in
            received.withLock { $0.append(request.uri.path) }
            return .ok
        }
        try await Application(router: router).test(.live) { client in
            let base = "http://localhost:\(client.port!)"
            let settings = try PushSettings(try Self.push(fcm: try Self.fixture("fcm-service-account.json")))
            var apns = try #require(settings.apns)
            apns.baseURL = base
            var fcm = try #require(settings.fcm)
            fcm.baseURL = base
            fcm.tokenURL = base + "/token"
            let recorder = LogRecorder()
            let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
            let live = LivePushSender(apns: APNsClient(configuration: apns), fcm: FCMClient(configuration: fcm), logger: logs.logger(.notifications))
            let message = PushMessage(key: "draw_completed")
            #expect(try await live.send(message, to: StoredDevice(userID: UUID(), platform: .ios, token: "ios-token")) == .invalidToken)
            #expect(try await live.send(message, to: StoredDevice(userID: UUID(), platform: .android, token: "android-token")) == .delivered)
            #expect(received.withLock { $0 } == ["/3/device/ios-token", "/v1/projects/santa-test/messages:send"])

            let appleOnly = LivePushSender(apns: APNsClient(configuration: apns), fcm: nil, logger: logs.logger(.notifications))
            #expect(try await appleOnly.send(message, to: StoredDevice(userID: UUID(), platform: .android, token: "t")) == .delivered)
            #expect(recorder.entries(LogMessage.pushPlatformUnconfigured, from: .notifications).map(\.level) == [.warning])
            #expect(AppServices.pushSender(settings, logger: logs.logger(.notifications)) is LivePushSender)
        }
    }

    @Test("A notification that can't be queued is logged; the change it's about stands")
    func queueFailure() async throws {
        struct Unavailable: Error {}
        let recorder = LogRecorder()
        let logs = try Logs(defaultLevel: .debug, componentLevels: nil, format: .text, factory: recorder.factory)
        let queue = JobsNotificationQueue(logger: logs.logger(.notifications)) { _, _ in throw Unavailable() }
        await queue.enqueue(.drawCompleted(groupID: UUID()), at: nil)
        #expect(recorder.entries(LogMessage.notificationNotQueued, from: .notifications).map(\.level) == [.error])
    }

    @Test("End to end: the server queues the event in Postgres, and its worker delivers the push")
    func jobQueue() async throws {
        try await TestDatabase.withFreshDatabase { config in
            let pushes = PushOutbox()
            let app = try await buildApplication(config: config, emailSender: EmailOutbox(), notificationQueue: nil, pushSender: pushes)
            try await app.test(.live) { client in
                try await TestDatabase.withClient(config.postgres) { postgres in
                    let logs = try Logs(defaultLevel: .critical, componentLevels: nil, format: .text)
                    let services = try await AppServices(config: config, postgres: postgres, timeSource: SystemTimeSource(), logs: logs, notificationQueue: NotificationRecorder())
                    let ann = try await services.accounts.signIn(.google(name: "Ann"))
                    _ = try await services.users.update(userID: UUID(wire: ann.user.id)!, with: .init(acceptedTermsVersion: config.terms.currentVersion))
                    let bob = try await services.accounts.signIn(.google(name: "Bob"))
                    _ = try await services.users.update(userID: UUID(wire: bob.user.id)!, with: .init(acceptedTermsVersion: config.terms.currentVersion))
                    let bearer = { (token: String) in HTTPFields([HTTPField(name: .authorization, value: "Bearer \(token)"), HTTPField(name: .contentType, value: "application/json")]) }
                    let send = { (method: HTTPRequest.Method, path: String, token: String, body: String) in
                        try await client.execute(uri: path, method: method, headers: bearer(token), body: ByteBuffer(string: body)) { $0 }
                    }
                    _ = try await send(.put, Endpoint.devices, ann.tokens.accessToken, #"{"platform":"ios","token":"ann-phone"}"#)
                    let created = try await send(.post, Endpoint.groups, ann.tokens.accessToken, #"{"name":"Live","exchangeDate":"2099-01-01","secretNames":false}"#)
                    let code = try created.decode(Components.Schemas.Group.self).inviteCode
                    #expect(try await send(.post, Endpoint.join(code), bob.tokens.accessToken, "{}").status == .ok)

                    for _ in 0..<100 where pushes.messages.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
                    #expect(pushes.messages.map(\.message.key) == ["member_joined"])
                    #expect(pushes.messages.first?.device.token == "ann-phone")
                }
            }
        }
    }
}
