//
//  APIHandler+Account.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import SantaAPI

// Account deletion (plan S9).
extension APIHandler {
    func deleteMe(_ input: Operations.DeleteMe.Input) async throws -> Operations.DeleteMe.Output {
        let code: String?
        switch input.body {
        case .json(let request): code = request.appleAuthorizationCode
        case nil: code = nil
        }
        try await services.accountDeletion.delete(RequestUser.authenticated.user.id, appleAuthorizationCode: code)
        return .noContent(.init())
    }
}
