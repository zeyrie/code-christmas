//
//  APIHandler+Providers.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import SantaAPI

extension APIHandler {
    /// `POST /auth/apple` (spec §4.2).
    func signInWithApple(_ input: Operations.SignInWithApple.Input) async throws -> Operations.SignInWithApple.Output {
        switch input.body {
        case .json(let request):
            return .ok(.init(body: .json(try await services.providerSignIn.signInWithApple(request))))
        }
    }

    /// `POST /auth/google` (spec §4.3).
    func signInWithGoogle(_ input: Operations.SignInWithGoogle.Input) async throws -> Operations.SignInWithGoogle.Output {
        switch input.body {
        case .json(let request):
            return .ok(.init(body: .json(try await services.providerSignIn.signInWithGoogle(idToken: request.idToken))))
        }
    }
}
