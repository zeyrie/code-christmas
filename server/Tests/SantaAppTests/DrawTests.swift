//
//  DrawTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import DrawEngine
import Foundation
import HTTPTypes
import HummingbirdTesting
import NIOCore
import SantaAPI
@testable import SantaApp
import Testing

/// A group and its people, for draw tests.
struct Party: Sendable {
    struct Person: Sendable {
        let name: String
        let token: String
        let id: String
    }

    let group: Components.Schemas.Group
    let people: [Person]

    var organizer: Person { people[0] }
    var groupID: String { group.id }
    var uuid: UUID { UUID(wire: group.id)! }

    func person(_ name: String) -> Person { people.first { $0.name == name }! }
}

extension AuthHarness {
    /// A group organized by the first name, joined by the others. In secret-names groups each
    /// person's secret name is "<name>'s secret".
    func party(_ names: [String], secretNames: Bool = false) async throws -> Party {
        var people: [Party.Person] = []
        for name in names {
            let token = try await user(name)
            people.append(.init(name: name, token: token, id: try await userID(token)))
        }
        let group = try await createGroup(people[0].token, secretNames: secretNames, mySecretName: secretNames ? "\(names[0])'s secret" : nil)
        for person in people.dropFirst() {
            try await joined(group, token: person.token, secretName: secretNames ? "\(person.name)'s secret" : nil)
        }
        let latest = try await send(.get, Endpoint.group(group.id), token: people[0].token).decode(Components.Schemas.Group.self)
        return Party(group: latest, people: people)
    }

    func setExclusions(_ pairs: [(String, String)], in party: Party, token: String? = nil) async throws -> TestResponse {
        try await send(.put, Endpoint.exclusions(party.groupID), token: token ?? party.organizer.token, json: Components.Schemas.ExclusionList(
            exclusions: pairs.map { .init(userA: $0.0, userB: $0.1) }
        ))
    }

    func draw(_ party: Party, token: String? = nil) async throws -> TestResponse {
        try await send(.post, Endpoint.draw(party.groupID), token: token ?? party.organizer.token)
    }
}

extension Endpoint {
    static func exclusions(_ id: String) -> String { path("/groups/\(id)/exclusions") }
    static func draw(_ id: String) -> String { path("/groups/\(id)/draw") }
    static func assignment(_ id: String) -> String { path("/groups/\(id)/assignment") }
}

typealias ExclusionsResponse = Components.Schemas.ExclusionsResponse

@Suite("Exclusions (spec §5.3, §6.7)")
struct ExclusionTests {
    @Test("The organizer sees the pairs and a draw check; fewer than 3 members can't be drawn")
    func checkCountsMembers() async throws {
        try await withAuthHarness { harness in
            let pair = try await harness.party(["Ann", "Bob"])
            let two = try await harness.send(.get, Endpoint.exclusions(pair.groupID), token: pair.organizer.token).decode(ExclusionsResponse.self)
            #expect(two.exclusions.isEmpty)
            #expect(two.drawCheck.drawable == false)
            #expect(two.drawCheck.problems.map(\.code) == [.notEnoughMembers])
            #expect(two.drawCheck.problems[0].memberIds.isEmpty)

            let three = try await harness.party(["Cy", "Dee", "Eve"])
            let check = try await harness.send(.get, Endpoint.exclusions(three.groupID), token: three.organizer.token).decode(ExclusionsResponse.self)
            #expect(check.drawCheck.drawable && check.drawCheck.problems.isEmpty)
        }
    }

    @Test("Pairs are symmetric: repeated and reversed ones are merged, and the list is replaced whole")
    func merged() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            let (ann, bob, cy) = (party.person("Ann").id, party.person("Bob").id, party.person("Cy").id)
            let saved = try await harness.setExclusions([(ann, bob), (bob, ann), (ann, bob), (cy, ann)], in: party).decode(ExclusionsResponse.self)
            let expected = Set([[ann, bob].sorted(), [ann, cy].sorted()])
            #expect(saved.exclusions.count == 2)
            #expect(Set(saved.exclusions.map { [$0.userA, $0.userB] }) == expected)
            #expect(saved.exclusions.allSatisfy { $0.userA < $0.userB })
            #expect(saved.drawCheck.drawable)

            let read = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(read.exclusions.map { [$0.userA, $0.userB] } == saved.exclusions.map { [$0.userA, $0.userB] })

            let cleared = try await harness.setExclusions([], in: party).decode(ExclusionsResponse.self)
            #expect(cleared.exclusions.isEmpty)
        }
    }

    @Test("Bad pairs are each named by position, too many pairs are refused, and nothing is saved")
    func invalid() async throws {
        try await withAuthHarness(configure: { $0.limits.maxExclusions = 2 }) { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            let outsider = try await harness.userID(try await harness.user("Eve"))
            let (ann, bob, cy, dee) = (party.person("Ann").id, party.person("Bob").id, party.person("Cy").id, party.person("Dee").id)
            _ = try await harness.setExclusions([(ann, bob)], in: party)

            let response = try await harness.setExclusions([(ann, ann), (ann, outsider), (cy, "not-a-uuid"), (bob, cy)], in: party)
            SessionTests.expectStatus(response, .badRequest, .validationFailed)
            #expect(try MeTests.fieldErrors(response) == ["exclusions[0]", "exclusions[1]", "exclusions[2]"])

            let tooMany = try await harness.setExclusions([(ann, cy), (ann, dee), (bob, dee)], in: party)
            SessionTests.expectStatus(tooMany, .badRequest, .validationFailed)
            #expect(try MeTests.fieldErrors(tooMany) == ["exclusions"])
            // Two pairs, merged from three entries, are within the limit.
            SessionTests.expectStatus(try await harness.setExclusions([(ann, cy), (cy, ann), (bob, dee)], in: party), .ok)

            let read = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(read.exclusions.count == 2)
        }
    }

    @Test("Impossible exclusions are saved anyway, with the draw check saying why")
    func savedWhenImpossible() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            let (ann, bob, cy, dee) = (party.person("Ann").id, party.person("Bob").id, party.person("Cy").id, party.person("Dee").id)

            // Ann is excluded from everyone.
            let alone = try await harness.setExclusions([(ann, bob), (ann, cy), (ann, dee)], in: party).decode(ExclusionsResponse.self)
            #expect(alone.exclusions.count == 3)
            #expect(alone.drawCheck.drawable == false)
            #expect(alone.drawCheck.problems.map(\.code) == [.memberFullyExcluded])
            #expect(alone.drawCheck.problems[0].memberIds == [ann])

            // Ann, Bob and Cy can only give to Dee: three people boxed in with one.
            let boxed = try await harness.setExclusions([(ann, bob), (ann, cy), (bob, cy)], in: party).decode(ExclusionsResponse.self)
            #expect(boxed.drawCheck.problems.map(\.code) == [.noValidDraw])
            #expect(Set(boxed.drawCheck.problems[0].memberIds) == [ann, bob, cy])
        }
    }

    @Test("A member's exclusions go when they leave")
    func goWithTheMember() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            let (ann, bob, cy) = (party.person("Ann").id, party.person("Bob").id, party.person("Cy").id)
            _ = try await harness.setExclusions([(ann, bob), (bob, cy), (ann, cy)], in: party)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, bob), token: party.person("Bob").token), .noContent)
            let read = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(read.exclusions.map { [$0.userA, $0.userB] } == [[ann, cy].sorted()])
        }
    }
}

@Suite("The draw, reset and assignments (spec §6)")
struct DrawTests {
    /// Every member gives once and receives once, never to themselves or an excluded person.
    static func expectValidDraw(_ party: Party, excluding pairs: [(String, String)] = [], in harness: AuthHarness) async throws {
        let giftees = try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres)
        let members = party.people.map { UUID(wire: $0.id)! }
        let graph = try DrawGraph(members: members, exclusions: pairs.map { (UUID(wire: $0.0)!, UUID(wire: $0.1)!) })
        #expect(graph.permits(try Assignments(gifteeBySanta: giftees)))
    }

    @Test("A full flow: create, join, exclude, draw, and each member sees their own giftee and wishlist")
    func fullFlow() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve"])
            let (ann, bob) = (party.person("Ann").id, party.person("Bob").id)
            _ = try await harness.setExclusions([(ann, bob)], in: party)
            for person in party.people {
                SessionTests.expectStatus(try await harness.addItem("\(person.name)'s wish", to: party.groupID, token: person.token, url: "https://example.com/\(person.name)", note: "size M"), .created)
            }

            let drawn = try await harness.draw(party)
            SessionTests.expectStatus(drawn, .ok)
            let group = try drawn.decode(Components.Schemas.Group.self)
            #expect(group.state == .drawn)
            #expect(group.drawnAt != nil)
            #expect(group.memberCount == 5)
            try await Self.expectValidDraw(party, excluding: [(ann, bob)], in: harness)

            let giftees = try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres)
            for person in party.people {
                let response = try await harness.send(.get, Endpoint.assignment(party.groupID), token: person.token)
                SessionTests.expectStatus(response, .ok)
                let assignment = try response.decode(Components.Schemas.Assignment.self)
                let giftee = party.people.first { UUID(wire: $0.id)! == giftees[UUID(wire: person.id)!] }!
                #expect(assignment.gifteeName == giftee.name)
                #expect(assignment.isSecretName == false)
                #expect(assignment.wishlist.map(\.title) == ["\(giftee.name)'s wish"])
                #expect(assignment.wishlist[0].url == "https://example.com/\(giftee.name)")
                #expect(assignment.wishlist[0].note == "size M")
                // Nothing that could identify the giftee or their items.
                let json = try #require(try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])
                #expect(Set(json.keys) == ["gifteeName", "isSecretName", "wishlist"])
                let item = try #require((json["wishlist"] as? [[String: Any]])?.first)
                #expect(Set(item.keys) == ["title", "url", "note"])
            }
        }
    }

    @Test("An impossible draw is refused with the problems, and nothing changes", arguments: [2, 4])
    func infeasible(size: Int) async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(Array(["Ann", "Bob", "Cy", "Dee"].prefix(size)))
            if size == 4 {
                let ids = party.people.map(\.id)
                _ = try await harness.setExclusions([(ids[0], ids[1]), (ids[0], ids[2]), (ids[0], ids[3])], in: party)
            }
            let response = try await harness.draw(party)
            SessionTests.expectStatus(response, .unprocessableContent, .drawInfeasible)
            let problems = try #require(try response.decode(Components.Schemas.Problem.self).drawProblems)
            #expect(problems.map(\.code) == [size == 2 ? .notEnoughMembers : .memberFullyExcluded])
            #expect(problems[0].memberIds == (size == 2 ? [] : [party.organizer.id]))

            let group = try await harness.send(.get, Endpoint.group(party.groupID), token: party.organizer.token).decode(Components.Schemas.Group.self)
            #expect(group.state == .open && group.drawnAt == nil)
            #expect(try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres).isEmpty)
        }
    }

    @Test("Two draws at the same moment give exactly one result")
    func concurrentDraws() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve", "Flo"])
            let statuses = try await withThrowingTaskGroup(of: HTTPResponse.Status.self) { tasks in
                for _ in 0..<8 { tasks.addTask { try await harness.draw(party).status } }
                return try await tasks.reduce(into: [HTTPResponse.Status]()) { $0.append($1) }
            }
            #expect(statuses.filter { $0 == .ok }.count == 1)
            #expect(statuses.filter { $0 == .conflict }.count == 7)
            #expect(try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres).count == 6)
            try await Self.expectValidDraw(party, in: harness)
        }
    }

    @Test("A drawn group can't be drawn again until it's reset; reset reopens it with no assignments")
    func resetAndRedraw() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            let reset = { try await harness.send(.delete, Endpoint.draw(party.groupID), token: party.organizer.token) }
            SessionTests.expectStatus(try await reset(), .conflict, .groupNotDrawn)
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            SessionTests.expectStatus(try await harness.draw(party), .conflict, .groupNotOpen)

            let reopened = try await reset()
            SessionTests.expectStatus(reopened, .ok)
            let group = try reopened.decode(Components.Schemas.Group.self)
            #expect(group.state == .open && group.drawnAt == nil)
            #expect(try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres).isEmpty)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.assignment(party.groupID), token: party.organizer.token), .conflict, .groupNotDrawn)

            SessionTests.expectStatus(try await harness.draw(party), .ok)
            try await Self.expectValidDraw(party, in: harness)
        }
    }

    @Test("Only the organizer draws, resets and manages exclusions; non-members can't tell the group exists")
    func access() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            let bob = party.person("Bob").token
            let eve = try await harness.user("Eve")
            let unknown = UUID().wire
            let calls: [(HTTPRequest.Method, (String) -> String)] = [
                (.get, Endpoint.exclusions), (.post, Endpoint.draw), (.delete, Endpoint.draw),
            ]
            for (method, path) in calls {
                SessionTests.expectStatus(try await harness.send(method, path(party.groupID), token: bob), .forbidden, .forbidden)
                SessionTests.expectStatus(try await harness.send(method, path(party.groupID), token: eve), .notFound, .notFound)
                SessionTests.expectStatus(try await harness.send(method, path(unknown), token: party.organizer.token), .notFound, .notFound)
            }
            SessionTests.expectStatus(try await harness.setExclusions([], in: party, token: bob), .forbidden, .forbidden)
            SessionTests.expectStatus(try await harness.setExclusions([], in: party, token: eve), .notFound, .notFound)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.assignment(party.groupID), token: eve), .notFound, .notFound)
        }
    }

    @Test("After the draw: exclusions and secret names are fixed; joining and leaving wait for plan S7; details stay editable")
    func drawnGroup() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"], secretNames: true)
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let bob = party.person("Bob")

            SessionTests.expectStatus(try await harness.setExclusions([], in: party), .conflict, .groupNotOpen)
            SessionTests.expectStatus(
                try await harness.send(.put, Endpoint.secretName(party.groupID), token: bob.token, json: Components.Schemas.SecretNameRequest(secretName: "Comet")),
                .conflict, .groupNotOpen
            )
            SessionTests.expectStatus(try await harness.join(party.group.inviteCode, token: try await harness.user("Dee"), secretName: "Dee"), .notImplemented, .notImplemented)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, bob.id), token: bob.token), .notImplemented, .notImplemented)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, bob.id), token: party.organizer.token), .notImplemented, .notImplemented)

            SessionTests.expectStatus(try await harness.send(.patch, Endpoint.group(party.groupID), token: party.organizer.token, json: Components.Schemas.GroupUpdate(name: "Renamed")), .ok)
            SessionTests.expectStatus(try await harness.addItem("Socks", to: party.groupID, token: bob.token), .created)
            let preview = try await harness.send(.get, Endpoint.invite(party.group.inviteCode), token: try await harness.user("Flo")).decode(Components.Schemas.InvitePreview.self)
            #expect(preview.state == .drawn)
        }
    }
}

@Suite("What a draw keeps secret (spec §5.6)")
struct DrawSecrecyTests {
    /// Everything each person can read about the group after the draw.
    static func everythingVisible(to person: Party.Person, in party: Party, harness: AuthHarness) async throws -> [String: String] {
        var bodies: [String: String] = [:]
        let reads = [
            "group": Endpoint.group(party.groupID), "groups": Endpoint.groups, "members": Endpoint.members(party.groupID),
            "wishlist": Endpoint.wishlist(party.groupID), "assignment": Endpoint.assignment(party.groupID),
            "invite": Endpoint.invite(party.group.inviteCode), "exclusions": Endpoint.exclusions(party.groupID),
        ]
        for (name, path) in reads {
            let response = try await harness.send(.get, path, token: person.token)
            if response.status == .ok { bodies[name] = String(buffer: response.body) }
        }
        return bodies
    }

    @Test(
        "Nobody, the organizer included, can read anyone's Santa or anyone else's giftee or wishlist; in secret-names groups no response links a secret name to a person",
        arguments: [false, true]
    )
    func secrets(secretNames: Bool) async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve"], secretNames: secretNames)
            for person in party.people {
                _ = try await harness.addItem("Wish of \(person.name)", to: party.groupID, token: person.token)
            }
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let giftees = try await harness.services.drawStore.assignments(groupID: party.uuid, on: harness.postgres)
            let byID = Dictionary(uniqueKeysWithValues: party.people.map { (UUID(wire: $0.id)!, $0) })

            for person in party.people {
                let giftee = byID[giftees[UUID(wire: person.id)!]!]!
                let santa = byID[giftees.first { $0.value == UUID(wire: person.id)! }!.key]!
                let bodies = try await Self.everythingVisible(to: person, in: party, harness: harness)
                #expect((bodies["exclusions"] != nil) == (person.id == party.organizer.id))

                for (endpoint, body) in bodies {
                    for other in party.people where other.id != person.id {
                        // Another person's wishlist shows only in their Santa's assignment.
                        let seesWishlist = body.contains("Wish of \(other.name)")
                        #expect(seesWishlist == (endpoint == "assignment" && other.id == giftee.id), "\(person.name) sees \(other.name)'s wishlist in \(endpoint)")
                        // Another person's secret name too.
                        if secretNames {
                            let seesSecretName = body.contains("\(other.name)'s secret")
                            #expect(seesSecretName == (endpoint == "assignment" && other.id == giftee.id), "\(person.name) sees \(other.name)'s secret name in \(endpoint)")
                        }
                    }
                    // Nothing names my Santa, unless it's someone listed anyway, by display name.
                    if endpoint == "assignment" {
                        if secretNames {
                            // The assignment names nobody by display name or ID.
                            for other in party.people {
                                #expect(!body.contains(other.id), "\(person.name)'s assignment contains an ID")
                                #expect(!body.contains("\"\(other.name)\""), "\(person.name)'s assignment contains a display name")
                            }
                        }
                        #expect(!body.contains(santa.id))
                    }
                }
            }
        }
    }
}

@Suite("Changes to a group take its lock first")
struct GroupLockTests {
    @Test("Every change answers 404 for an unknown group or a non-member, and 403 for members where it's the organizer's")
    func notFound() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob"], secretNames: true)
            let eve = try await harness.user("Eve")
            let bob = party.person("Bob")
            let unknown = UUID().wire
            let secretName = Components.Schemas.SecretNameRequest(secretName: "Comet")
            let update = Components.Schemas.GroupUpdate(name: "x")
            for (group, token) in [(unknown, party.organizer.token), (party.groupID, eve)] {
                for response in [
                    try await harness.send(.patch, Endpoint.group(group), token: token, json: update),
                    try await harness.send(.put, Endpoint.secretName(group), token: token, json: secretName),
                    try await harness.send(.post, Endpoint.reminders(group), token: token),
                    try await harness.send(.delete, Endpoint.member(group, bob.id), token: token),
                    try await harness.send(.post, Endpoint.draw(group), token: token),
                ] {
                    SessionTests.expectStatus(response, .notFound, .notFound)
                }
            }
            SessionTests.expectStatus(try await harness.send(.patch, Endpoint.group(party.groupID), token: bob.token, json: update), .forbidden, .forbidden)
            SessionTests.expectStatus(try await harness.send(.post, Endpoint.reminders(party.groupID), token: bob.token), .forbidden, .forbidden)
            // A code that can't be one is a failed lookup, like an unknown one.
            SessionTests.expectStatus(try await harness.join("!!!!!!!!", token: eve), .notFound, .notFound)
        }
    }
}
