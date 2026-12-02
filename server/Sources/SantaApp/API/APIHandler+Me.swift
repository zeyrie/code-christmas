//
//  APIHandler+Me.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import SantaAPI

extension APIHandler {
    /// `GET /me` (spec §3.2).
    func getMe(_ input: Operations.GetMe.Input) async throws -> Operations.GetMe.Output {
        .ok(.init(body: .json(try await services.users.me(RequestUser.authenticated.user))))
    }

    /// `PATCH /me` (spec §3.2, §10).
    func updateMe(_ input: Operations.UpdateMe.Input) async throws -> Operations.UpdateMe.Output {
        switch input.body {
        case .json(let request):
            let updated = try await services.users.update(userID: RequestUser.authenticated.user.id, with: request)
            return .ok(.init(body: .json(try await services.users.me(updated))))
        }
    }
}
