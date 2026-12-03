//
//  APIHandler+Groups.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import SantaAPI

extension APIHandler {
    /// An ID from the path. One that isn't a UUID can't name anything, so it's `not_found`.
    static func id(_ text: String) throws(APIError) -> UUID {
        guard let id = UUID(wire: text) else { throw APIError(.notFound) }
        return id
    }

    var caller: UUID { RequestUser.authenticated.user.id }

    // MARK: Groups

    func listGroups(_ input: Operations.ListGroups.Input) async throws -> Operations.ListGroups.Output {
        .ok(.init(body: .json(try await services.groups.list(for: caller))))
    }

    func createGroup(_ input: Operations.CreateGroup.Input) async throws -> Operations.CreateGroup.Output {
        switch input.body {
        case .json(let request): .created(.init(body: .json(try await services.groups.create(request, by: caller))))
        }
    }

    func getGroup(_ input: Operations.GetGroup.Input) async throws -> Operations.GetGroup.Output {
        let view = try await services.groups.member(of: try Self.id(input.path.groupId), userID: caller)
        return .ok(.init(body: .json(GroupResponses.group(view))))
    }

    func updateGroup(_ input: Operations.UpdateGroup.Input) async throws -> Operations.UpdateGroup.Output {
        switch input.body {
        case .json(let request):
            .ok(.init(body: .json(try await services.groups.update(try Self.id(input.path.groupId), with: request, by: caller))))
        }
    }

    func deleteGroup(_ input: Operations.DeleteGroup.Input) async throws -> Operations.DeleteGroup.Output {
        try await services.groups.delete(try Self.id(input.path.groupId), by: caller)
        return .noContent(.init())
    }

    func rotateInviteCode(_ input: Operations.RotateInviteCode.Input) async throws -> Operations.RotateInviteCode.Output {
        .ok(.init(body: .json(try await services.groups.rotateInviteCode(try Self.id(input.path.groupId), by: caller))))
    }

    // MARK: Invites and members

    func previewInvite(_ input: Operations.PreviewInvite.Input) async throws -> Operations.PreviewInvite.Output {
        .ok(.init(body: .json(try await services.members.preview(code: input.path.code, for: caller))))
    }

    func joinGroup(_ input: Operations.JoinGroup.Input) async throws -> Operations.JoinGroup.Output {
        let secretName: String?
        switch input.body {
        case .json(let request): secretName = request.secretName
        case nil: secretName = nil
        }
        switch try await services.members.join(code: input.path.code, secretName: secretName, userID: caller) {
        case .joined(let group): return .ok(.init(body: .json(group)))
        case .pending: return .accepted(.init(body: .json(.init(status: .pending))))
        }
    }

    func listMembers(_ input: Operations.ListMembers.Input) async throws -> Operations.ListMembers.Output {
        .ok(.init(body: .json(try await services.members.list(try Self.id(input.path.groupId), for: caller))))
    }

    func removeMember(_ input: Operations.RemoveMember.Input) async throws -> Operations.RemoveMember.Output {
        try await services.members.remove(try Self.id(input.path.userId), from: try Self.id(input.path.groupId), by: caller)
        return .noContent(.init())
    }

    func changeMySecretName(_ input: Operations.ChangeMySecretName.Input) async throws -> Operations.ChangeMySecretName.Output {
        switch input.body {
        case .json(let request):
            .ok(.init(body: .json(try await services.members.setSecretName(
                request.secretName, in: try Self.id(input.path.groupId), for: caller
            ))))
        }
    }

    func suggestSecretNames(_ input: Operations.SuggestSecretNames.Input) async throws -> Operations.SuggestSecretNames.Output {
        let names = try await services.members.suggestSecretNames(invite: input.query.invite, count: input.query.count, for: caller)
        return .ok(.init(body: .json(.init(names: names))))
    }

    // MARK: Wishlists

    func sendWishlistReminders(_ input: Operations.SendWishlistReminders.Input) async throws -> Operations.SendWishlistReminders.Output {
        try await services.wishlists.remind(try Self.id(input.path.groupId), by: caller)
        return .accepted(.init())
    }

    func getMyWishlist(_ input: Operations.GetMyWishlist.Input) async throws -> Operations.GetMyWishlist.Output {
        .ok(.init(body: .json(try await services.wishlists.wishlist(in: try Self.id(input.path.groupId), for: caller))))
    }

    func addWishlistItem(_ input: Operations.AddWishlistItem.Input) async throws -> Operations.AddWishlistItem.Output {
        switch input.body {
        case .json(let item):
            .created(.init(body: .json(try await services.wishlists.add(item, in: try Self.id(input.path.groupId), for: caller))))
        }
    }

    func replaceWishlistItem(_ input: Operations.ReplaceWishlistItem.Input) async throws -> Operations.ReplaceWishlistItem.Output {
        switch input.body {
        case .json(let item):
            .ok(.init(body: .json(try await services.wishlists.replace(
                try Self.id(input.path.itemId), with: item, in: try Self.id(input.path.groupId), for: caller
            ))))
        }
    }

    func deleteWishlistItem(_ input: Operations.DeleteWishlistItem.Input) async throws -> Operations.DeleteWishlistItem.Output {
        try await services.wishlists.delete(try Self.id(input.path.itemId), in: try Self.id(input.path.groupId), for: caller)
        return .noContent(.init())
    }
}
