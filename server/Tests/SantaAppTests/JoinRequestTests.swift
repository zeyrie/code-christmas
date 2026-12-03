//
//  JoinRequestTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import DrawEngine
import Foundation
import HTTPTypes
import HummingbirdTesting
import PostgresNIO
import SantaAPI
@testable import SantaApp
import Testing

typealias JoinRequestList = Components.Schemas.JoinRequestList
typealias ApproveRequest = Components.Schemas.ApproveJoinRequest

extension AuthHarness {
    func assignments(_ party: Party) async throws -> [UUID: UUID] {
        try await services.drawStore.assignments(groupID: party.uuid, on: postgres)
    }

    /// A new user asking to join, and their user ID.
    func requester(_ name: String, to party: Party, secretName: String? = nil) async throws -> Party.Person {
        let token = try await user(name)
        let response = try await join(party.group.inviteCode, token: token, secretName: secretName)
        #expect(response.status == .accepted, "\(name) didn't get a join request")
        return .init(name: name, token: token, id: try await userID(token))
    }

    func approve(_ person: Party.Person, in party: Party, mode: ApproveRequest.ModePayload?, excluding: [String]? = nil) async throws -> TestResponse {
        try await send(.post, Endpoint.approve(party.groupID, person.id), token: party.organizer.token, json: ApproveRequest(
            mode: mode, excludedUserIds: excluding
        ))
    }

    func requests(_ party: Party) async throws -> [Components.Schemas.JoinRequest] {
        try await send(.get, Endpoint.joinRequests(party.groupID), token: party.organizer.token).decode(JoinRequestList.self).requests
    }

    func state(_ party: Party) async throws -> Components.Schemas.Group {
        try await send(.get, Endpoint.group(party.groupID), token: party.organizer.token).decode(Components.Schemas.Group.self)
    }

    /// Adds an exclusion directly, for states the API only reaches through other changes.
    func exclude(_ first: String, _ second: String, in party: Party) async throws {
        let pair = StoredExclusion(UUID(wire: first)!, UUID(wire: second)!)!
        try await services.drawStore.addExclusions(groupID: party.uuid, [pair], on: postgres)
    }

    /// A pending request written directly, as a lowered member limit can leave one behind.
    func pendingRequest(_ name: String, in party: Party, secretName: String? = nil) async throws -> Party.Person {
        let token = try await user(name)
        let id = try await userID(token)
        try await services.joinRequestStore.insert(groupID: party.uuid, userID: UUID(wire: id)!, secretName: secretName, at: clock.now, on: postgres)
        return .init(name: name, token: token, id: id)
    }
}

extension Endpoint {
    static func joinRequests(_ id: String) -> String { path("/groups/\(id)/join-requests") }
    static func joinRequest(_ id: String, _ userID: String) -> String { path("/groups/\(id)/join-requests/\(userID)") }
    static func approve(_ id: String, _ userID: String) -> String { path("/groups/\(id)/join-requests/\(userID)/approve") }
}

@Suite("Join requests (spec §5.4)")
struct JoinRequestTests {
    @Test("Joining a drawn group asks the organizer; repeating it changes nothing; the requester isn't a member yet")
    func request() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party)
            let again = try await harness.join(party.group.inviteCode, token: dee.token)
            SessionTests.expectStatus(again, .accepted)
            #expect(try again.decode(Components.Schemas.JoinRequestStatus.self).status == .pending)

            SessionTests.expectStatus(try await harness.send(.get, Endpoint.group(party.groupID), token: dee.token), .notFound, .notFound)
            #expect(try await harness.send(.get, Endpoint.groups, token: dee.token).decode(Components.Schemas.GroupList.self).groups.isEmpty)
            let preview = try await harness.send(.get, Endpoint.invite(party.group.inviteCode), token: dee.token).decode(Components.Schemas.InvitePreview.self)
            #expect(preview.myStatus == .pending)
            #expect(try await harness.state(party).memberCount == 3)
        }
    }

    @Test("The organizer sees pending requests oldest first, by real name only; members can't")
    func list() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"], secretNames: true)
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party, secretName: "Dee's secret")
            harness.clock.advance(by: 60)
            let eve = try await harness.requester("Eve", to: party)

            let response = try await harness.send(.get, Endpoint.joinRequests(party.groupID), token: party.organizer.token)
            let requests = try response.decode(JoinRequestList.self).requests
            #expect(requests.map(\.userId) == [dee.id, eve.id])
            #expect(requests.map(\.displayName) == ["Dee", "Eve"])
            #expect(requests[0].requestedAt < requests[1].requestedAt)
            #expect(!String(buffer: response.body).contains("Dee's secret"))
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.joinRequests(party.groupID), token: party.person("Bob").token), .forbidden, .forbidden)
        }
    }

    @Test("Pending requests count towards the member limit, in drawn and open groups alike")
    func capacity() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 4 }) { harness in
            let drawn = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(drawn), .ok)
            _ = try await harness.requester("Dee", to: drawn)
            SessionTests.expectStatus(try await harness.join(drawn.group.inviteCode, token: try await harness.user("Eve")), .conflict, .groupFull)

            let open = try await harness.party(["Flo", "Gus", "Hal"])
            _ = try await harness.pendingRequest("Ida", in: open)
            SessionTests.expectStatus(try await harness.join(open.group.inviteCode, token: try await harness.user("Jo")), .conflict, .groupFull)
        }
    }

    @Test("Secret names are unique across members and pending requests together, ignoring case")
    func secretNamesAcrossRequests() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"], secretNames: true)
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            SessionTests.expectStatus(try await harness.join(party.group.inviteCode, token: try await harness.user("Dee"), secretName: "BOB'S SECRET"), .conflict, .secretNameTaken)
            _ = try await harness.requester("Dee", to: party, secretName: "Comet")
            SessionTests.expectStatus(try await harness.join(party.group.inviteCode, token: try await harness.user("Eve"), secretName: "comet"), .conflict, .secretNameTaken)
            // Left out, it's generated, and free.
            let eve = try await harness.requester("Eve", to: party)
            let stored = try await harness.services.joinRequestStore.list(groupID: party.uuid, on: harness.postgres)
            let generated = try #require(stored.first { $0.userID == UUID(wire: eve.id)! }?.secretName)
            #expect(SecretNameGenerator.all.contains(generated))

            // In an open group with a leftover request, a member can't take its name either.
            let open = try await harness.party(["Flo", "Gus", "Hal"], secretNames: true)
            _ = try await harness.pendingRequest("Ida", in: open, secretName: "Blitzen")
            SessionTests.expectStatus(
                try await harness.send(.put, Endpoint.secretName(open.groupID), token: open.person("Gus").token, json: Components.Schemas.SecretNameRequest(secretName: "BLITZEN")),
                .conflict, .secretNameTaken
            )
            let suggestions = try await harness.send(.get, Endpoint.suggestions + "?count=10&invite=\(open.group.inviteCode)", token: open.person("Gus").token)
            SessionTests.expectStatus(suggestions, .ok)
        }
    }

    @Test("Declining removes the request; the person can ask again; members can't decline")
    func decline() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.joinRequest(party.groupID, dee.id), token: party.person("Bob").token), .forbidden, .forbidden)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.joinRequest(party.groupID, dee.id), token: party.organizer.token), .noContent)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.joinRequest(party.groupID, dee.id), token: party.organizer.token), .notFound, .notFound)
            #expect(try await harness.requests(party).isEmpty)
            let preview = try await harness.send(.get, Endpoint.invite(party.group.inviteCode), token: dee.token).decode(Components.Schemas.InvitePreview.self)
            #expect(preview.myStatus == Components.Schemas.InvitePreview.MyStatusPayload.none)
            SessionTests.expectStatus(try await harness.join(party.group.inviteCode, token: dee.token), .accepted)
        }
    }
}

@Suite("Approving join requests (spec §5.4)")
struct ApprovalTests {
    @Test("Insert: the newcomer takes one Santa's place, so only that Santa's giftee changes, avoiding excluded members")
    func insert() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let before = try await harness.assignments(party)
            let flo = try await harness.requester("Flo", to: party)
            let bob = party.person("Bob").id

            let response = try await harness.approve(flo, in: party, mode: .insert, excluding: [bob])
            SessionTests.expectStatus(response, .ok)
            #expect(try response.decode(Components.Schemas.Group.self).memberCount == 6)

            let after = try await harness.assignments(party)
            let newcomer = UUID(wire: flo.id)!
            let santa = try #require(after.first { $0.value == newcomer }?.key)
            #expect(after.count == 6)
            #expect(after[newcomer] == before[santa], "The newcomer gives to the Santa's old giftee")
            for (giver, giftee) in before where giver != santa { #expect(after[giver] == giftee) }
            #expect(santa != UUID(wire: bob)! && after[newcomer] != UUID(wire: bob)!)

            let exclusions = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(exclusions.exclusions.map { [$0.userA, $0.userB] } == [[bob, flo.id].sorted()])
            #expect(try await harness.requests(party).isEmpty)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.assignment(party.groupID), token: flo.token), .ok)
        }
    }

    @Test("Redraw: everyone is drawn again, the newcomer included")
    func redraw() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party)
            SessionTests.expectStatus(try await harness.approve(dee, in: party, mode: .redraw, excluding: [party.organizer.id]), .ok)
            let members = party.people.map { UUID(wire: $0.id)! } + [UUID(wire: dee.id)!]
            let graph = try DrawGraph(members: members, exclusions: [(members[0], members[3])])
            #expect(graph.permits(try Assignments(gifteeBySanta: try await harness.assignments(party))))
        }
    }

    /// The newcomer is excluded from everyone, so nobody can take them in (insert), and no
    /// draw is possible either (redraw).
    @Test("When the newcomer can't be placed, nothing changes and the request stays pending", arguments: [ApproveRequest.ModePayload.insert, .redraw])
    func infeasible(mode: ApproveRequest.ModePayload) async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let before = try await harness.assignments(party)
            let eve = try await harness.requester("Eve", to: party)
            let response = try await harness.approve(eve, in: party, mode: mode, excluding: party.people.map(\.id))
            if mode == .insert {
                SessionTests.expectStatus(response, .unprocessableContent, .insertionInfeasible)
            } else {
                SessionTests.expectStatus(response, .unprocessableContent, .drawInfeasible)
                #expect(try response.decode(Components.Schemas.Problem.self).drawProblems?.isEmpty == false)
            }
            #expect(try await harness.assignments(party) == before)
            #expect(try await harness.requests(party).map(\.userId) == [eve.id])
            #expect(try await harness.state(party).memberCount == 4)
            let exclusions = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(exclusions.exclusions.isEmpty)
        }
    }

    @Test("Bad approvals are refused, naming each problem, and nothing changes")
    func invalid() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 5; $0.limits.maxExclusions = 1 }) { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party)
            let outsider = try await harness.userID(try await harness.user("Out"))
            let (ann, bob, cy) = (party.person("Ann").id, party.person("Bob").id, party.person("Cy").id)

            let noMode = try await harness.approve(dee, in: party, mode: nil)
            SessionTests.expectStatus(noMode, .badRequest, .validationFailed)
            #expect(try MeTests.fieldErrors(noMode) == ["mode"])

            let badIDs = try await harness.approve(dee, in: party, mode: .redraw, excluding: [outsider, dee.id, "nope"])
            #expect(try MeTests.fieldErrors(badIDs) == ["excludedUserIds[0]", "excludedUserIds[1]", "excludedUserIds[2]"])

            let tooMany = try await harness.approve(dee, in: party, mode: .redraw, excluding: [ann, bob, cy, ann, bob])
            #expect(try MeTests.fieldErrors(tooMany) == ["excludedUserIds"])

            let overLimit = try await harness.approve(dee, in: party, mode: .redraw, excluding: [ann, bob])
            #expect(try MeTests.fieldErrors(overLimit) == ["excludedUserIds"])

            #expect(try await harness.requests(party).count == 1)
            SessionTests.expectStatus(try await harness.send(.post, Endpoint.approve(party.groupID, outsider), token: party.organizer.token, json: ApproveRequest(mode: .insert)), .notFound, .notFound)
            SessionTests.expectStatus(try await harness.send(.post, Endpoint.approve(party.groupID, dee.id), token: party.person("Bob").token, json: ApproveRequest(mode: .insert)), .forbidden, .forbidden)
        }
    }

    @Test("In an open group, a leftover request is approved without a mode, while there's room")
    func openGroup() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 4 }) { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            let dee = try await harness.pendingRequest("Dee", in: party)
            let eve = try await harness.pendingRequest("Eve", in: party)

            let withMode = try await harness.approve(dee, in: party, mode: .insert)
            #expect(try MeTests.fieldErrors(withMode) == ["mode"])
            SessionTests.expectStatus(try await harness.approve(dee, in: party, mode: nil, excluding: [party.organizer.id]), .ok)
            #expect(try await harness.state(party).memberCount == 4)
            let exclusions = try await harness.send(.get, Endpoint.exclusions(party.groupID), token: party.organizer.token).decode(ExclusionsResponse.self)
            #expect(exclusions.exclusions.count == 1)

            SessionTests.expectStatus(try await harness.approve(eve, in: party, mode: nil), .conflict, .groupFull)
            #expect(try await harness.requests(party).map(\.userId) == [eve.id])
        }
    }
}

@Suite("Returning to open turns pending requests into members (spec §5.4 step 4, §6.5)")
struct ReopenTests {
    @Test("Reset converts pending requests, oldest first, while there's room; the rest stay pending")
    func reset() async throws {
        try await withAuthHarness(configure: { $0.limits.maxMembers = 5 }) { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let dee = try await harness.requester("Dee", to: party)
            harness.clock.advance(by: 60)
            let eve = try await harness.requester("Eve", to: party)
            harness.clock.advance(by: 60)
            // Only possible when the member limit was lowered after the requests were made.
            let flo = try await harness.pendingRequest("Flo", in: party)

            let reopened = try await harness.send(.delete, Endpoint.draw(party.groupID), token: party.organizer.token)
            SessionTests.expectStatus(reopened, .ok)
            #expect(try reopened.decode(Components.Schemas.Group.self).memberCount == 5)
            let members = try await harness.send(.get, Endpoint.members(party.groupID), token: party.organizer.token).decode(Components.Schemas.MemberList.self)
            #expect(Set(members.members.map(\.userId)) == Set(party.people.map(\.id) + [dee.id, eve.id]))
            #expect(try await harness.requests(party).map(\.userId) == [flo.id])
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.group(party.groupID), token: dee.token), .ok)
        }
    }
}

@Suite("Leaving a drawn group repairs the draw (spec §6.4)")
struct RepairTests {
    /// The member who gives to `person`, and the one `person` gives to.
    static func neighbours(of person: String, in giftees: [UUID: UUID]) -> (santa: UUID, giftee: UUID) {
        let id = UUID(wire: person)!
        return (giftees.first { $0.value == id }!.key, giftees[id]!)
    }

    @Test("When the leaver's Santa may give to the leaver's giftee, only that Santa's giftee changes")
    func closesTheGap() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let before = try await harness.assignments(party)
            let leaver = party.person("Dee")
            let (santa, giftee) = Self.neighbours(of: leaver.id, in: before)
            _ = try await harness.addItem("Dee's wish", to: party.groupID, token: leaver.token)

            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, leaver.id), token: leaver.token), .noContent)
            let after = try await harness.assignments(party)
            #expect(after.count == 3)
            #expect(after[santa] == giftee)
            for (giver, receiver) in before where giver != santa && giver != UUID(wire: leaver.id)! { #expect(after[giver] == receiver) }
            #expect(try await harness.state(party).state == .drawn)
            let santaToken = party.people.first { UUID(wire: $0.id)! == santa }!.token
            let assignment = try await harness.send(.get, Endpoint.assignment(party.groupID), token: santaToken).decode(Components.Schemas.Assignment.self)
            #expect(!assignment.wishlist.map(\.title).contains("Dee's wish"))
        }
    }

    @Test("When they may not, everyone left is redrawn")
    func redraws() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let leaver = party.person("Eve")
            let (santa, giftee) = Self.neighbours(of: leaver.id, in: try await harness.assignments(party))
            try await harness.exclude(santa.wire, giftee.wire, in: party)

            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, leaver.id), token: party.organizer.token), .noContent)
            let remaining = party.people.dropLast().map { UUID(wire: $0.id)! }
            let graph = try DrawGraph(members: remaining, exclusions: [(santa, giftee)])
            #expect(graph.permits(try Assignments(gifteeBySanta: try await harness.assignments(party))))
            #expect(try await harness.state(party).state == .drawn)
        }
    }

    @Test("When no valid draw is left, the group reopens and pending requests become members")
    func reopens() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let leaver = party.person("Dee")
            let (santa, giftee) = Self.neighbours(of: leaver.id, in: try await harness.assignments(party))
            // With three left, excluding any pair rules out every draw.
            try await harness.exclude(santa.wire, giftee.wire, in: party)
            let eve = try await harness.requester("Eve", to: party)

            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, leaver.id), token: leaver.token), .noContent)
            let group = try await harness.state(party)
            #expect(group.state == .open && group.drawnAt == nil)
            #expect(group.memberCount == 4)
            #expect(try await harness.assignments(party).isEmpty)
            #expect(try await harness.requests(party).isEmpty)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.group(party.groupID), token: eve.token), .ok)
        }
    }

    @Test("A drawn group never drops below 3 members: leaving and removal are refused, and nothing changes")
    func minimum() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let before = try await harness.assignments(party)
            let bob = party.person("Bob")
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, bob.id), token: bob.token), .conflict, .wouldDropBelowMinimum)
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.member(party.groupID, bob.id), token: party.organizer.token), .conflict, .wouldDropBelowMinimum)
            #expect(try await harness.assignments(party) == before)
            #expect(try await harness.state(party).memberCount == 3)
        }
    }

    @Test("Members leaving at the same moment queue up, and the draw stays valid")
    func concurrentLeaves() async throws {
        try await withAuthHarness { harness in
            let party = try await harness.party(["Ann", "Bob", "Cy", "Dee", "Eve", "Flo"])
            SessionTests.expectStatus(try await harness.draw(party), .ok)
            let leavers = party.people.suffix(3)
            let statuses = try await withThrowingTaskGroup(of: HTTPResponse.Status.self) { tasks in
                for leaver in leavers {
                    tasks.addTask { try await harness.send(.delete, Endpoint.member(party.groupID, leaver.id), token: leaver.token).status }
                }
                return try await tasks.reduce(into: [HTTPResponse.Status]()) { $0.append($1) }
            }
            #expect(statuses.allSatisfy { $0 == .noContent })
            let remaining = party.people.prefix(3).map { UUID(wire: $0.id)! }
            let graph = try DrawGraph(members: remaining, exclusions: [])
            #expect(graph.permits(try Assignments(gifteeBySanta: try await harness.assignments(party))))
        }
    }
}
