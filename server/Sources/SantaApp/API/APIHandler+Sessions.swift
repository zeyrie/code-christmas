//
//  APIHandler+Sessions.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import SantaAPI

extension APIHandler {
    /// `POST /auth/refresh` (spec §4.1).
    func refreshTokens(_ input: Operations.RefreshTokens.Input) async throws -> Operations.RefreshTokens.Output {
        switch input.body {
        case .json(let request):
            return .ok(.init(body: .json(try await services.sessions.refresh(request.refreshToken))))
        }
    }

    /// `POST /auth/logout` (spec §4.1.1): revokes the caller's session only.
    func logout(_ input: Operations.Logout.Input) async throws -> Operations.Logout.Output {
        try await services.sessions.revoke(sessionID: RequestUser.authenticated.sessionID)
        return .noContent(.init())
    }
}
