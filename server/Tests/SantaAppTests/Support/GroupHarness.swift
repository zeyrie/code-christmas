//
//  GroupHarness.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import SantaAPI
import Testing
@testable import SantaApp

/// Helpers for tests about groups, on top of `AuthHarness`.
extension AuthHarness {
    typealias Group = Components.Schemas.Group

    /// The date the test clock is on, in UTC, plus `days`.
    func day(_ days: Int) -> String {
        CalendarDate(clock.now, in: .utc).adding(days: days).description
    }

    /// A new onboarded user's access token.
    func user(_ name: String) async throws -> String {
        try await onboardedUser(name).tokens.accessToken
    }

    /// A fresh access token for the same user, in a new session: after moving the clock past
    /// a token's or session's expiry. Reads the user from the token without checking it.
    func renew(_ token: String) async throws -> String {
        let segment = String(token.split(separator: ".")[1])
        let claims = try JSONSerialization.jsonObject(with: Data(base64URLEncoded: segment)!) as! [String: Any]
        return try await services.sessions.create(userID: UUID(wire: claims["sub"] as! String)!).accessToken
    }

    func userID(_ token: String) async throws -> String {
        try await services.tokens.verify(token).userID.wire
    }

    /// Creates a group and returns it. Fails the test unless it's created.
    func createGroup(
        _ token: String,
        name: String = "Family 2027",
        secretNames: Bool = false,
        mySecretName: String? = nil,
        budget: Components.Schemas.Budget? = nil,
        description: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Group {
        let response = try await send(.post, Endpoint.groups, token: token, json: Components.Schemas.CreateGroupRequest(
            name: name, description: description, budget: budget, exchangeDate: day(30),
            secretNames: secretNames, mySecretName: mySecretName ?? (secretNames ? "Frosty" : nil)
        ))
        #expect(response.status == .created, sourceLocation: sourceLocation)
        return try response.decode(Group.self)
    }

    func join(_ code: String, token: String, secretName: String? = nil) async throws -> TestResponse {
        try await send(.post, Endpoint.join(code), token: token, json: Components.Schemas.JoinGroupRequest(secretName: secretName))
    }

    /// Joins and fails the test unless it worked.
    @discardableResult
    func joined(
        _ group: Group,
        token: String,
        secretName: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Group {
        let response = try await join(group.inviteCode, token: token, secretName: secretName ?? (group.secretNames ? UUID().uuidString.prefix(8).description : nil))
        #expect(response.status == .ok, sourceLocation: sourceLocation)
        return try response.decode(Group.self)
    }

    func addItem(_ title: String, to groupID: String, token: String, url: String? = nil, note: String? = nil) async throws -> TestResponse {
        try await send(.post, Endpoint.wishlistItems(groupID), token: token, json: Components.Schemas.WishlistItemInput(
            title: title, url: url, note: note
        ))
    }
}

extension Endpoint {
    static func group(_ id: String) -> String { path("/groups/\(id)") }
    static func members(_ id: String) -> String { path("/groups/\(id)/members") }
    static func member(_ id: String, _ userID: String) -> String { path("/groups/\(id)/members/\(userID)") }
    static func inviteCode(_ id: String) -> String { path("/groups/\(id)/invite-code") }
    static func secretName(_ id: String) -> String { path("/groups/\(id)/secret-name") }
    static func wishlist(_ id: String) -> String { path("/groups/\(id)/wishlist") }
    static func wishlistItems(_ id: String) -> String { path("/groups/\(id)/wishlist/items") }
    static func wishlistItem(_ id: String, _ itemID: String) -> String { path("/groups/\(id)/wishlist/items/\(itemID)") }
    static func reminders(_ id: String) -> String { path("/groups/\(id)/wishlist-reminders") }
    static func invite(_ code: String) -> String { path("/invites/\(code)") }
    static func join(_ code: String) -> String { path("/invites/\(code)/join") }
}
