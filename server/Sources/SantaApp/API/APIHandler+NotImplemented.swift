//
//  APIHandler+NotImplemented.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import SantaAPI

// Endpoints not built yet. Each returns `501 not_implemented` (plan S0).
// Move a function into its own file when its segment implements it.
extension APIHandler {
    func deleteMe(_ input: Operations.DeleteMe.Input) async throws -> Operations.DeleteMe.Output {
        throw APIError.notImplemented
    }

    func registerDevice(_ input: Operations.RegisterDevice.Input) async throws -> Operations.RegisterDevice.Output {
        throw APIError.notImplemented
    }

    func listJoinRequests(_ input: Operations.ListJoinRequests.Input) async throws -> Operations.ListJoinRequests.Output {
        throw APIError.notImplemented
    }

    func declineJoinRequest(_ input: Operations.DeclineJoinRequest.Input) async throws -> Operations.DeclineJoinRequest.Output {
        throw APIError.notImplemented
    }

    func approveJoinRequest(_ input: Operations.ApproveJoinRequest.Input) async throws -> Operations.ApproveJoinRequest.Output {
        throw APIError.notImplemented
    }
}
