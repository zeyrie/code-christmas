//
//  APIHandler+Email.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import SantaAPI

extension APIHandler {
    /// `POST /auth/email/start` (spec §4.4).
    func startEmailSignIn(_ input: Operations.StartEmailSignIn.Input) async throws -> Operations.StartEmailSignIn.Output {
        switch input.body {
        case .json(let request):
            try await services.emailSignIn.start(email: request.email, clientAddress: ClientAddress.current)
            return .accepted(.init())
        }
    }

    /// `POST /auth/email/verify` (spec §4.4).
    func verifyEmailSignIn(_ input: Operations.VerifyEmailSignIn.Input) async throws -> Operations.VerifyEmailSignIn.Output {
        switch input.body {
        case .json(let request):
            let response = try await services.emailSignIn.verify(try EmailSignIn.redemption(from: request))
            return .ok(.init(body: .json(response)))
        }
    }
}
