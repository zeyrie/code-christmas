//
//  MembershipTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import OpenAPIRuntime
import SantaAPI
import Testing
@testable import SantaApp

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Invites and joining (spec §5.3)")
struct InviteTests {
    typealias Expect = SessionTests
    typealias Group = Components.Schemas.Group
    typealias Preview = Components.Schemas.InvitePreview

    @Test("The preview tells someone holding the code what the group is, and whether they're in it")
    func preview() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann, name: "Family", secretNames: true)

            let before = try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob).decode(Preview.self)
            #expect(before == Preview(
                groupName: "Family", organizerName: "Ann", memberCount: 1, exchangeDate: group.exchangeDate,
                state: .open, secretNames: true, myStatus: .none
            ))
            try await harness.joined(group, token: bob, secretName: "Snowy")
            let after = try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob).decode(Preview.self)
            #expect(after.myStatus == .member)
            #expect(after.memberCount == 2)
        }
    }

    @Test("Codes are read as people type them: any case, hyphens and spaces ignored, I and L as 1, O as 0")
    func typedCodes() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            var service = harness.services.groups
            service.makeInviteCode = { "1A0B1C0D" }
            _ = try await service.create(
                .init(name: "G", exchangeDate: harness.day(1), secretNames: false), by: UUID(wire: try await harness.userID(ann))!
            )
            let bob = try await harness.user("Bob")
            for typed in ["1A0B1C0D", "1a0b1c0d", "1A0B-1C0D", "IAOB1COD", "lA0Bl CoD"] {
                Expect.expectStatus(try await harness.send(.get, Endpoint.invite(typed), token: bob), .ok)
            }
        }
        #expect(InviteCode.normalize("1A0B1C0") == nil)
        #expect(InviteCode.normalize("1A0B1C0DE") == nil)
        #expect(InviteCode.normalize("1A0B1C0U") == nil, "U isn't in the alphabet")
    }

    @Test("Joining an open group makes the caller a member at once")
    func join() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            let joined = try await harness.joined(group, token: bob)
            #expect(joined.id == group.id)
            #expect(joined.myRole == .member)
            #expect(joined.memberCount == 2)
            #expect(joined.organizer.userId == group.organizer.userId)
            Expect.expectStatus(try await harness.send(.get, Endpoint.group(group.id), token: bob), .ok)
            // A plain group needs no body at all, however the client says so.
            for headers: HTTPFields in [[.contentLength: "0"], [:]] {
                let token = try await harness.user("No body \(headers.count)")
                var all = headers
                all[.authorization] = "Bearer \(token)"
                let response = try await harness.client.execute(
                    uri: Endpoint.join(group.inviteCode), method: .post, headers: all, body: nil
                ) { $0 }
                Expect.expectStatus(response, .ok)
            }
        }
    }

    @Test("Members can't join again, and the organizer can't join their own group")
    func alreadyMember() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            Expect.expectStatus(try await harness.join(group.inviteCode, token: bob), .conflict, .alreadyMember)
            Expect.expectStatus(try await harness.join(group.inviteCode, token: ann), .conflict, .alreadyMember)
        }
    }

    @Test("A group is full at the configured member limit")
    func groupFull() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 3 }) { harness in
            let group = try await harness.createGroup(try await harness.user("Ann"))
            try await harness.joined(group, token: try await harness.user("Bob"))
            try await harness.joined(group, token: try await harness.user("Cat"))
            Expect.expectStatus(try await harness.join(group.inviteCode, token: try await harness.user("Dan")), .conflict, .groupFull)
        }
    }

    @Test("Many joining at once can't overfill a group: exactly the free places are taken")
    func concurrentJoins() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 3 }) { harness in
            let group = try await harness.createGroup(try await harness.user("Ann"))
            var tokens: [String] = []
            for index in 0..<8 { tokens.append(try await harness.user("User \(index)")) }
            let statuses = try await withThrowingTaskGroup(of: HTTPResponse.Status.self) { tasks in
                for token in tokens { tasks.addTask { try await harness.join(group.inviteCode, token: token).status } }
                return try await tasks.collect()
            }
            #expect(statuses.filter { $0 == .ok }.count == 2)
            #expect(statuses.filter { $0 == .conflict }.count == 6)
            #expect(try await harness.services.membershipStore.count(groupID: UUID(wire: group.id)!, on: harness.postgres) == 3)
        }
    }

    @Test("Joining a secret-names group without a secret name gives a generated one; a bad one is refused, and a plain group refuses any")
    func secretNameOnJoin() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let secret = try await harness.createGroup(ann, name: "Secret", secretNames: true)
            let plain = try await harness.createGroup(ann, name: "Plain")

            for name in ["  ", String(repeating: "x", count: 31)] {
                let response = try await harness.join(secret.inviteCode, token: bob, secretName: name)
                Expect.expectStatus(response, .badRequest, .validationFailed)
                #expect(try MeTests.fieldErrors(response) == ["secretName"])
            }
            Expect.expectStatus(try await harness.join(plain.inviteCode, token: bob, secretName: "Snowy"), .badRequest, .validationFailed)
            let joined = try await harness.join(secret.inviteCode, token: bob, secretName: "  Snowy ")
            #expect(try joined.decode(Group.self).mySecretName == "Snowy")
            let generated = try await harness.join(secret.inviteCode, token: try await harness.user("Cy"), secretName: nil)
            #expect(try generated.decode(Group.self).mySecretName.map(SecretNameGenerator.all.contains) == true)
        }
    }

    @Test("A secret name is unique in its group, ignoring case; other groups don't count")
    func secretNameUnique() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "Frosty")
            let other = try await harness.createGroup(ann, name: "Other", secretNames: true, mySecretName: "Snowy")
            let bob = try await harness.user("Bob")
            Expect.expectStatus(try await harness.join(group.inviteCode, token: bob, secretName: "FROSTY"), .conflict, .secretNameTaken)
            Expect.expectStatus(try await harness.join(other.inviteCode, token: bob, secretName: "Frosty"), .ok)
        }
    }

    @Test("Ten unknown codes in an hour block further lookups, even of real codes, until the first is an hour old")
    func lookupRateLimit() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann)
            let bob = try await harness.user("Bob")
            // Real codes don't count.
            for _ in 0..<3 { Expect.expectStatus(try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob), .ok) }
            for index in 0..<GroupRules.failedInviteLookups {
                // Malformed and unknown codes both count, through preview and join alike.
                let code = index.isMultiple(of: 3) ? "short" : "ZZZZZZZ\(index % 10)"
                let response = index.isMultiple(of: 2)
                    ? try await harness.send(.get, Endpoint.invite(code), token: bob)
                    : try await harness.join(code, token: bob)
                Expect.expectStatus(response, .notFound, .notFound)
                harness.clock.advance(by: 60)
            }
            let renewedBob = try await harness.renew(bob)
            let blocked = try await harness.send(.get, Endpoint.invite(group.inviteCode), token: renewedBob)
            Expect.expectStatus(blocked, .tooManyRequests, .rateLimited)
            let elapsed = 60 * GroupRules.failedInviteLookups
            #expect(blocked.headers[.retryAfter] == "\(Int(GroupRules.inviteLookupWindow) - elapsed)")
            // Another user isn't affected.
            Expect.expectStatus(try await harness.send(.get, Endpoint.invite(group.inviteCode), token: try await harness.renew(ann)), .ok)

            harness.clock.advance(by: GroupRules.inviteLookupWindow - TimeInterval(elapsed))
            Expect.expectStatus(try await harness.send(.get, Endpoint.invite(group.inviteCode), token: try await harness.renew(bob)), .ok)
        }
    }

    @Test("Someone who left can join again with the code (no blocking in v1)")
    func rejoin() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, try await harness.userID(bob)), token: bob), .noContent)
            Expect.expectStatus(try await harness.join(group.inviteCode, token: bob), .ok)
        }
    }
}

/// Tests need the local Postgres running: `scripts/db.sh start`.
@Suite("Members: the list, leaving, removal, secret names (spec §5.3, §5.5, §5.6)")
struct MemberTests {
    typealias Expect = SessionTests
    typealias Group = Components.Schemas.Group
    typealias Members = Components.Schemas.MemberList

    @Test("The member list is sorted by name ignoring case, then user ID, never by join order")
    func order() async throws {
        try await withAuthHarness { harness in
            let zoe = try await harness.user("zoe")
            let group = try await harness.createGroup(zoe)
            var ids: [String: String] = [try await harness.userID(zoe): "zoe"]
            for name in ["Bob", "alice", "Carl", "bob"] {
                let token = try await harness.user(name)
                try await harness.joined(group, token: token)
                ids[try await harness.userID(token)] = name
            }
            let members = try await harness.send(.get, Endpoint.members(group.id), token: zoe).decode(Members.self).members
            let expected = ids.sorted { ($0.value.lowercased(), $0.key) < ($1.value.lowercased(), $1.key) }.map(\.key)
            #expect(members.map(\.userId) == expected)
            #expect(members.first { $0.role == .organizer }?.displayName == "zoe")
        }
    }

    @Test("Each member shows only an ID, a real name, a role, and in plain groups whether they have a wishlist")
    func memberFields() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            for secretNames in [false, true] {
                let group = try await harness.createGroup(ann, name: "G\(secretNames)", secretNames: secretNames)
                try await harness.joined(group, token: bob, secretName: secretNames ? "Snowy" : nil)
                _ = try await harness.addItem("Socks", to: group.id, token: bob)

                let raw = try await harness.send(.get, Endpoint.members(group.id), token: ann)
                let object = try #require(try JSONSerialization.jsonObject(with: Data(raw.body.readableBytesView)) as? [String: Any])
                let members = try #require(object["members"] as? [[String: Any]])
                let keys: Set<String> = secretNames ? ["userId", "displayName", "role"] : ["userId", "displayName", "role", "hasWishlist"]
                #expect(members.allSatisfy { Set($0.keys) == keys }, "secretNames: \(secretNames)")
                if !secretNames {
                    let bobEntry = members.first { $0["displayName"] as? String == "Bob" }
                    #expect(bobEntry?["hasWishlist"] as? Bool == true)
                    #expect(members.first { $0["displayName"] as? String == "Ann" }?["hasWishlist"] as? Bool == false)
                }
            }
        }
    }

    @Test("A member can leave, and their wishlist goes with them; the organizer can't leave")
    func leave() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            _ = try await harness.addItem("Socks", to: group.id, token: bob)
            let bobID = try await harness.userID(bob)

            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, bobID), token: bob), .noContent)
            Expect.expectStatus(try await harness.send(.get, Endpoint.group(group.id), token: bob), .notFound)
            let items = try await harness.services.wishlistStore.items(groupID: UUID(wire: group.id)!, userID: UUID(wire: bobID)!, on: harness.postgres)
            #expect(items.isEmpty)

            Expect.expectStatus(
                try await harness.send(.delete, Endpoint.member(group.id, try await harness.userID(ann)), token: ann),
                .conflict, .organizerCannotLeave
            )
        }
    }

    @Test("The organizer can remove a member; a member can't remove anyone else; a non-member can't be removed")
    func removal() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let cat = try await harness.user("Cat")
            let group = try await harness.createGroup(ann)
            try await harness.joined(group, token: bob)
            try await harness.joined(group, token: cat)

            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, try await harness.userID(cat)), token: bob), .forbidden, .forbidden)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, try await harness.userID(cat)), token: ann), .noContent)
            Expect.expectStatus(try await harness.send(.get, Endpoint.group(group.id), token: cat), .notFound)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, try await harness.userID(cat)), token: ann), .notFound, .notFound)
            Expect.expectStatus(try await harness.send(.delete, Endpoint.member(group.id, UUID().wire), token: ann), .notFound)
        }
    }

    @Test("A secret name can be changed until the draw, stays unique, and is refused in plain groups")
    func changeSecretName() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "Frosty")
            try await harness.joined(group, token: bob, secretName: "Snowy")

            let changed = try await harness.send(.put, Endpoint.secretName(group.id), token: bob, json: Components.Schemas.SecretNameRequest(secretName: " Blizzard "))
            #expect(try changed.decode(Group.self).mySecretName == "Blizzard")
            Expect.expectStatus(
                try await harness.send(.put, Endpoint.secretName(group.id), token: bob, json: Components.Schemas.SecretNameRequest(secretName: "frosty")),
                .conflict, .secretNameTaken
            )
            // Their own current name, in another case, is fine.
            Expect.expectStatus(
                try await harness.send(.put, Endpoint.secretName(group.id), token: bob, json: Components.Schemas.SecretNameRequest(secretName: "BLIZZARD")),
                .ok
            )
            let plain = try await harness.createGroup(ann, name: "Plain")
            Expect.expectStatus(
                try await harness.send(.put, Endpoint.secretName(plain.id), token: ann, json: Components.Schemas.SecretNameRequest(secretName: "X")),
                .badRequest, .validationFailed
            )
        }
    }

    @Test("Nobody sees anyone else's secret name: not in the member list, the group, or the invite preview")
    func secretNamesStaySecret() async throws {
        try await withAuthHarness { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            let group = try await harness.createGroup(ann, secretNames: true, mySecretName: "AnnSecretXYZ")
            try await harness.joined(group, token: bob, secretName: "BobSecretXYZ")

            let views = [
                try await harness.send(.get, Endpoint.members(group.id), token: ann),
                try await harness.send(.get, Endpoint.members(group.id), token: bob),
                try await harness.send(.get, Endpoint.group(group.id), token: ann),
                try await harness.send(.get, Endpoint.group(group.id), token: bob),
                try await harness.send(.get, Endpoint.groups, token: ann),
                try await harness.send(.get, Endpoint.invite(group.inviteCode), token: bob),
                try await harness.send(.get, Endpoint.invite(group.inviteCode), token: try await harness.user("Eve")),
            ]
            let bodies = views.map { String(buffer: $0.body) }
            #expect(!bodies[0].contains("SecretXYZ") && !bodies[1].contains("SecretXYZ"))
            #expect(bodies[2].contains("AnnSecretXYZ") && !bodies[2].contains("BobSecretXYZ"))
            #expect(bodies[3].contains("BobSecretXYZ") && !bodies[3].contains("AnnSecretXYZ"))
            #expect(!bodies[4].contains("BobSecretXYZ"))
            #expect(!bodies[5].contains("SecretXYZ") && !bodies[6].contains("SecretXYZ"))
        }
    }
}

@Suite("Requests without a body")
struct EmptyBodyTests {
    static func request(_ headers: HTTPFields) -> HTTPRequest {
        HTTPRequest(method: .post, scheme: "http", authority: "x", path: "/", headerFields: headers)
    }

    @Test("A body counts only when there is one: framed by Content-Length or Transfer-Encoding, and not known empty")
    func hasBody() {
        let content = OpenAPIRuntime.HTTPBody("{}")
        let unknownLength = OpenAPIRuntime.HTTPBody("{}", length: .unknown)
        #expect(EmptyBodyMiddleware.hasBody(Self.request([.contentLength: "2"]), content))
        #expect(EmptyBodyMiddleware.hasBody(Self.request([.transferEncoding: "chunked"]), unknownLength))
        #expect(!EmptyBodyMiddleware.hasBody(Self.request([.contentLength: "0"]), OpenAPIRuntime.HTTPBody()))
        #expect(!EmptyBodyMiddleware.hasBody(Self.request([:]), unknownLength))
        #expect(!EmptyBodyMiddleware.hasBody(Self.request([.contentLength: "2"]), nil))
    }
}
