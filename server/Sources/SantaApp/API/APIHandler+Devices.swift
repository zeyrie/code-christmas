//
//  APIHandler+Devices.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import SantaAPI

// Push devices (plan S8).
extension APIHandler {
    func registerDevice(_ input: Operations.RegisterDevice.Input) async throws -> Operations.RegisterDevice.Output {
        switch input.body {
        case .json(let registration):
            let caller = RequestUser.authenticated
            try await services.devices.register(registration, userID: caller.user.id, sessionID: caller.sessionID)
            return .noContent(.init())
        }
    }
}
