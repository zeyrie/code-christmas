//
//  AccountDeletionTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import DrawEngine
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Jobs
import NIOCore
import Logging
import PostgresNIO
import ServiceLifecycle
import SantaAPI
@testable import SantaApp
import Synchronization
import Testing

/// Stands in for Apple's revoke endpoint.
final class FakeAppleRevoker: AppleTokenRevoker {
    enum Mode { case revokes, alreadyInvalid, outage }
    struct Outage: Error {}

    private let state = Mutex<(calls: [(token: String, clientID: String)], mode: Mode)>(([], .revokes))
    var calls: [(token: String, clientID: String)] { state.withLock { $0.calls } }
    func setMode(_ mode: Mode) { state.withLock { $0.mode = mode } }

    func revoke(refreshToken: String, clientID: String) async throws -> AppleRevocation {
        try state.withLock { state in
            state.calls.append((refreshToken, clientID))
            switch state.mode {
            case .revokes: return .revoked
            case .alreadyInvalid: return .alreadyInvalid
            case .outage: throw Outage()
            }
        }
    }
}

/// A harness with Apple configured and faked.
func withAppleHarness(_ body: @escaping @Sendable (AuthHarness, FakeAppleTokens, FakeAppleRevoker) async throws -> Void) async throws {
    let tokens = FakeAppleTokens()
    let revoker = FakeAppleRevoker()
    try await withAuthHarness(
        configure: TestProviders.configure,
        providerClients: ProviderClients(keys: FakeProviderKeys(), appleTokens: tokens, appleRevocations: revoker)
    ) { harness in
        try await body(harness, tokens, revoker)
    }
}

extension AuthHarness {
    /// An onboarded Apple user, with a stored Apple token unless `storedToken` is nil.
    func appleUser(_ name: String, storedToken: String? = "stored-token", clientID: String? = TestProviders.appleBundleID) async throws -> (token: String, id: UUID) {
        let response = try await signIn(.apple(name: name))
        let id = UUID(wire: response.user.id)!
        _ = try await services.users.update(userID: id, with: .init(acceptedTermsVersion: config.terms.currentVersion))
        if let storedToken {
            if let clientID {
                try await services.appleTokenStore.save(userID: id, refreshToken: storedToken, clientID: clientID, at: clock.now, on: postgres)
            } else {
                try await execute("INSERT INTO apple_tokens (user_id, refresh_token, updated_at) VALUES (\(id), \(storedToken), \(clock.now))")
            }
        }
        return (response.tokens.accessToken, id)
    }

    func deleteAccount(_ token: String, appleCode: String? = nil) async throws -> TestResponse {
        guard let appleCode else { return try await send(.delete, Endpoint.me, token: token) }
        return try await send(.delete, Endpoint.me, token: token, json: Components.Schemas.DeleteMeRequest(appleAuthorizationCode: appleCode))
    }

    func userExists(_ id: UUID) async throws -> Bool {
        try await services.userStore.find(id: id, on: postgres) != nil
    }

    func pendingRevocations() async throws -> [(token: String, attempts: Int, next: Date)] {
        try await postgres.query(
            "SELECT refresh_token, attempts, next_attempt_at FROM pending_apple_revocations ORDER BY created_at", logger: TestDatabase.logger
        ).decode((String, Int, Date).self).collect().map { ($0.0, $0.1, $0.2) }
    }
}

@Suite("Deleting an account (spec §3.3)")
struct AccountDeletionTests {
    @Test("Everything of the user's goes: the account, sessions, devices; the token stops working at once")
    func deletesEverything() async throws {
        try await withAuthHarness { harness in
            let response = try await harness.onboardedUser("Ann")
            let id = UUID(wire: response.user.id)!
            _ = try await harness.send(.put, Endpoint.devices, token: response.tokens.accessToken, json: DeviceRegistration(platform: .ios, token: "ann-phone"))
            SessionTests.expectStatus(try await harness.deleteAccount(response.tokens.accessToken), .noContent)
            #expect(try await !harness.userExists(id))
            #expect(try await harness.services.deviceStore.devices(of: [id], on: harness.postgres).isEmpty)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.me, token: response.tokens.accessToken), .unauthorized, .unauthenticated)
            SessionTests.expectStatus(
                try await harness.send(.post, Endpoint.refresh, json: Components.Schemas.RefreshRequest(refreshToken: response.tokens.refreshToken)),
                .unauthorized, .unauthenticated
            )
            SessionTests.expectStatus(try await harness.deleteAccount(response.tokens.accessToken), .unauthorized)
        }
    }

    @Test("An organizer's group passes to the member who joined first")
    func organizer() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let bob = try await harness.user("Bob")
            let cy = try await harness.user("Cy")
            harness.clock.advance(by: 60)
            try await harness.joined(group, token: cy)
            harness.clock.advance(by: 60)
            try await harness.joined(group, token: bob)

            SessionTests.expectStatus(try await harness.deleteAccount(ann), .noContent)
            let seen = try await harness.send(.get, Endpoint.group(group.id), token: cy).decode(Components.Schemas.Group.self)
            #expect(seen.myRole == .organizer)
            #expect(seen.organizer.userId == (try await harness.userID(cy)))
            #expect(seen.memberCount == 2)
            let members = try await harness.send(.get, Endpoint.members(group.id), token: bob).decode(Components.Schemas.MemberList.self)
            #expect(members.members.filter { $0.role == .organizer }.map(\.displayName) == ["Cy"])
        }
    }

    @Test("A group whose last member is deleted is deleted, with its pending requests")
    func lastMember() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            SessionTests.expectStatus(try await harness.deleteAccount(ann), .noContent)
            let remaining = try await harness.postgres.query(
                "SELECT count(*) FROM groups WHERE id = \(UUID(wire: group.id)!)", logger: TestDatabase.logger
            ).decode(Int.self).collect()
            #expect(remaining == [0])
        }
    }

    @Test("A member of a drawn group is repaired out of the draw, and whoever's assignment changed is told")
    func drawnMember() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve"])
            _ = try await harness.draw(party)
            _ = harness.notifications.take()
            let eve = party.person("Eve")
            let (santa, giftee) = RepairTests.neighbours(of: eve.id, in: try await harness.assignments(party))
            SessionTests.expectStatus(try await harness.deleteAccount(eve.token), .noContent)

            let remaining = party.people.dropLast().map { UUID(wire: $0.id)! }
            #expect(try DrawGraph(members: remaining, exclusions: []).permits(try Assignments(gifteeBySanta: try await harness.assignments(party))))
            #expect(try await harness.state(party).state == .drawn)
            #expect(harness.notifications.take() == [.gifteeChanged(groupID: party.uuid, santaID: santa), .santaChanged(groupID: party.uuid, gifteeID: giftee)])
        }
    }

    @Test("Where fewer than 3 would remain, the group reopens instead, and pending requests become members")
    func belowMinimumReopens() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            _ = try await harness.draw(party)
            let dee = try await harness.requester("Dee", to: party)
            _ = harness.notifications.take()
            SessionTests.expectStatus(try await harness.deleteAccount(party.person("Cy").token), .noContent)
            let group = try await harness.state(party)
            #expect(group.state == .open && group.memberCount == 3)
            #expect(try await harness.assignments(party).isEmpty)
            #expect(harness.notifications.take() == [.drawReset(groupID: party.uuid), .joinApproved(groupID: party.uuid, requesterID: UUID(wire: dee.id)!)])
        }
    }

    @Test("The organizer of a drawn group: ownership moves and the draw is repaired; the user's own join requests go")
    func drawnOrganizer() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            _ = try await harness.draw(party)
            let other = try await harness.party(["Flo", "Gus", "Hal"])
            _ = try await harness.draw(other)
            SessionTests.expectStatus(try await harness.join(other.group.inviteCode, token: party.organizer.token), .accepted)

            SessionTests.expectStatus(try await harness.deleteAccount(party.organizer.token), .noContent)
            let group = try await harness.send(.get, Endpoint.group(party.groupID), token: party.person("Bob").token).decode(Components.Schemas.Group.self)
            #expect(group.myRole == .organizer && group.memberCount == 3 && group.state == .drawn)
            #expect(try await harness.requests(other).isEmpty)
        }
    }

    @Test("The request body is optional: without one, a non-Apple user is deleted")
    func body() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.me, token: ann, json: Components.Schemas.DeleteMeRequest()), .noContent)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.me), .unauthorized, .unauthenticated)
        }
    }
}

@Suite("Revoking the Apple link (spec §3.3)")
struct AppleRevocationTests {
    @Test("With a fresh code, it's exchanged and the new token revoked, after the deletion")
    func freshCode() async throws {
        try await withAppleHarness { harness, tokens, revoker in
            let ann = try await harness.appleUser("Ann")
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token, appleCode: "fresh-code"), .noContent)
            #expect(try await !harness.userExists(ann.id))
            #expect(tokens.calls.map(\.code) == ["fresh-code"])
            #expect(tokens.calls.map(\.clientID) == [TestProviders.appleBundleID])
            #expect(revoker.calls.map(\.token) == ["apple-refresh-1-for-fresh-code"])
            #expect(revoker.calls.map(\.clientID) == [TestProviders.appleBundleID])
            #expect(try await harness.pendingRevocations().isEmpty)
            #expect(harness.logs.entries(LogMessage.appleRevoked, from: .accounts).count == 1)
        }
    }

    @Test("Without a code, or if exchanging it fails, the stored token is revoked")
    func storedToken() async throws {
        try await withAppleHarness { harness, tokens, revoker in
            let ann = try await harness.appleUser("Ann", storedToken: "ann-stored")
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token), .noContent)
            #expect(tokens.calls.isEmpty)
            let bob = try await harness.appleUser("Bob", storedToken: "bob-stored")
            tokens.setFailing(true)
            SessionTests.expectStatus(try await harness.deleteAccount(bob.token, appleCode: "expired-code"), .noContent)
            #expect(revoker.calls.map(\.token) == ["ann-stored", "bob-stored"])
            #expect(harness.logs.entries(LogMessage.appleExchangeFailed, from: .accounts).count == 1)
        }
    }

    @Test("With neither a usable code nor a stored token: 409, and nothing is deleted")
    func reauthorizationRequired() async throws {
        try await withAppleHarness { harness, tokens, revoker in
            let ann = try await harness.appleUser("Ann", storedToken: nil)
            let group = try await harness.createGroup(ann.token)
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token), .conflict, .appleReauthorizationRequired)
            tokens.setFailing(true)
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token, appleCode: "expired"), .conflict, .appleReauthorizationRequired)
            #expect(try await harness.userExists(ann.id))
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.group(group.id), token: ann.token), .ok)
            #expect(revoker.calls.isEmpty)
        }
    }

    @Test("During an Apple outage the data is deleted anyway and the revocation retried: 1 minute, doubling, until it works")
    func outage() async throws {
        try await withAppleHarness { harness, _, revoker in
            let ann = try await harness.appleUser("Ann")
            revoker.setMode(.outage)
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token), .noContent)
            #expect(try await !harness.userExists(ann.id))
            let start = harness.clock.now
            #expect(try await harness.pendingRevocations().map { [$0.attempts] } == [[1]])
            #expect(try await harness.pendingRevocations().first?.next == start.addingTimeInterval(60))

            // Not due yet: nothing happens.
            try await harness.services.appleRevocations.retryDue()
            #expect(revoker.calls.count == 1)
            harness.clock.advance(by: 60)
            try await harness.services.appleRevocations.retryDue()
            let pending = try #require(try await harness.pendingRevocations().first)
            #expect(pending.attempts == 2)
            #expect(pending.next == harness.clock.now.addingTimeInterval(120))
            #expect(harness.logs.entries(LogMessage.appleRevocationFailed, from: .accounts).map(\.level) == [.warning, .warning])

            revoker.setMode(.revokes)
            harness.clock.advance(by: 120)
            try await harness.services.appleRevocations.retryDue()
            #expect(try await harness.pendingRevocations().isEmpty)
            #expect(revoker.calls.count == 3)
        }
    }

    @Test("A token Apple says is already invalid is dropped; one still failing after 7 days is logged as an error")
    func invalidAndOverdue() async throws {
        try await withAppleHarness { harness, _, revoker in
            revoker.setMode(.alreadyInvalid)
            SessionTests.expectStatus(try await harness.deleteAccount((try await harness.appleUser("Ann")).token), .noContent)
            #expect(try await harness.pendingRevocations().isEmpty)
            #expect(harness.logs.entries(LogMessage.appleTokenAlreadyInvalid, from: .accounts).count == 1)

            revoker.setMode(.outage)
            SessionTests.expectStatus(try await harness.deleteAccount((try await harness.appleUser("Bob")).token), .noContent)
            harness.clock.advance(by: 7 * 24 * 60 * 60 + 1)
            try await harness.services.appleRevocations.retryDue()
            #expect(harness.logs.entries(LogMessage.appleRevocationOverdue, from: .accounts).map(\.level) == [.error])
        }
    }

    @Test("The wait between attempts doubles from a minute, up to 6 hours")
    func backoff() {
        #expect([1, 2, 3, 4].map(AppleRevocations.delay(afterFailures:)) == [60, 120, 240, 480])
        #expect(AppleRevocations.delay(afterFailures: 9) == 60 * 256)
        #expect(AppleRevocations.delay(afterFailures: 10) == 6 * 60 * 60)
        #expect(AppleRevocations.delay(afterFailures: 40) == 6 * 60 * 60)
    }

    @Test("A token stored before client IDs were uses the configured bundle ID; without either it keeps waiting")
    func clientIDs() async throws {
        try await withAppleHarness { harness, _, revoker in
            let ann = try await harness.appleUser("Ann", storedToken: "legacy", clientID: nil)
            SessionTests.expectStatus(try await harness.deleteAccount(ann.token), .noContent)
            #expect(revoker.calls.map(\.clientID) == [TestProviders.appleBundleID])

            let service = harness.services.appleRevocations
            let id = try await harness.services.appleTokenStore.addPending(StoredAppleToken(refreshToken: "orphan", clientID: nil), at: harness.clock.now, on: harness.postgres)
            let unnamed = AppleRevocations(postgres: service.postgres, store: service.store, revoker: revoker, fallbackClientID: nil, timeSource: service.timeSource, logger: service.logger)
            try await unnamed.attempt(id)
            #expect(try await harness.pendingRevocations().map(\.attempts) == [1])

            // Apple not configured: revocations wait untouched.
            let unconfigured = AppleRevocations(postgres: service.postgres, store: service.store, revoker: nil, fallbackClientID: nil, timeSource: service.timeSource, logger: service.logger)
            harness.clock.advance(by: 3600)
            try await unconfigured.retryDue()
            #expect(try await harness.pendingRevocations().map(\.attempts) == [1])
            // A revocation that's gone is nothing to do.
            try await service.attempt(UUID())
        }
    }
}

@Suite("Apple's revoke endpoint and the background jobs")
struct AppleRevokeClientTests {
    /// A local stand-in for Apple's revoke endpoint, answering `status` with `body`.
    static func withRevokeEndpoint(
        status: HTTPResponse.Status, body: String,
        _ run: @escaping @Sendable (AppleTokenClient, ProviderNetworkTests.Received) async throws -> Void
    ) async throws {
        let received = ProviderNetworkTests.Received()
        let router = Router()
        router.post("/revoke") { request, _ -> Response in
            var request = request
            received.append(String(buffer: try await request.collectBody(upTo: 64 * 1024)))
            return Response(status: status, body: .init(byteBuffer: ByteBuffer(string: body)))
        }
        try await Application(router: router).test(.live) { client in
            var apple = AppleTokenClient(settings: AppleTokenClientTests.settings, timeSource: TestClock())
            apple.revokeURL = "http://localhost:\(client.port!)/revoke"
            try await run(apple, received)
        }
    }

    @Test("Revoking sends the token with the client's signed secret; Apple's verdict comes back", arguments: [
        (HTTPResponse.Status.ok, "", Result<AppleRevocation, AppleTokenError>.success(.revoked)),
        (.badRequest, #"{"error":"invalid_grant"}"#, .success(.alreadyInvalid)),
        (.badRequest, #"{"error":"invalid_client"}"#, .failure(.rejected(status: 400))),
        (.serviceUnavailable, "", .failure(.rejected(status: 503))),
    ])
    func revoke(status: HTTPResponse.Status, body: String, expected: Result<AppleRevocation, AppleTokenError>) async throws {
        try await Self.withRevokeEndpoint(status: status, body: body) { apple, received in
            switch expected {
            case .success(let verdict):
                #expect(try await apple.revoke(refreshToken: "r.token", clientID: TestProviders.appleBundleID) == verdict)
            case .failure(let error):
                await #expect(throws: error) { try await apple.revoke(refreshToken: "r.token", clientID: TestProviders.appleBundleID) }
            }
            let form = Dictionary(uniqueKeysWithValues: try #require(received.forms.first).split(separator: "&").map {
                let parts = $0.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
                return (parts[0], parts[1])
            })
            #expect(form["client_id"] == TestProviders.appleBundleID)
            #expect(form["token"] == "r.token")
            #expect(form["token_type_hint"] == "refresh_token")
            #expect(form["client_secret"]?.split(separator: ".").count == 3)
        }
    }

    @Test("The background jobs deliver notifications and retry due Apple revocations")
    func jobs() async throws {
        try await withAppleHarness { harness, _, revoker in
            let party = try await harness.party(["Ann", "Bob"])
            try await harness.registerDevices(party)
            revoker.setMode(.outage)
            SessionTests.expectStatus(try await harness.deleteAccount((try await harness.appleUser("Cy")).token), .noContent)
            revoker.setMode(.revokes)
            harness.clock.advance(by: 60)

            let queue = JobQueue(MemoryQueue(), logger: Logger(label: "jobs-test"))
            harness.services.registerJobs(on: queue)
            try await queue.push(NotificationJob(event: .memberJoined(groupID: party.uuid, memberID: party.uuid("Bob"))))
            try await queue.push(AppleRevocationJob())
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask { try await queue.processor().run() }
                for _ in 0..<100 {
                    let revoked = try await harness.pendingRevocations().isEmpty
                    if !harness.pushes.messages.isEmpty && revoked { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                tasks.cancelAll()
            }
            #expect(harness.pushes.keys(to: party.ids("Ann")) == ["member_joined"])
            #expect(try await harness.pendingRevocations().isEmpty)
        }
    }
}

@Suite("Wishlists for non-members")
struct WishlistAccessTests {
    @Test("Adding to a wishlist in a group you're not in, or one that doesn't exist, is not found")
    func addOutside() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob"])
            let eve = try await harness.user("Eve")
            SessionTests.expectStatus(try await harness.addItem("Socks", to: party.groupID, token: eve), .notFound, .notFound)
            SessionTests.expectStatus(try await harness.addItem("Socks", to: UUID().wire, token: eve), .notFound, .notFound)
            // Not found comes first, before the item is even checked.
            SessionTests.expectStatus(try await harness.addItem("", to: party.groupID, token: eve), .notFound, .notFound)
        }
    }
}
