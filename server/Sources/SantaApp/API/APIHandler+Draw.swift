//
//  APIHandler+Draw.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import SantaAPI

// Exclusions, the draw and assignments (plan S6).
extension APIHandler {
    func listExclusions(_ input: Operations.ListExclusions.Input) async throws -> Operations.ListExclusions.Output {
        .ok(.init(body: .json(try await services.draws.exclusions(try Self.id(input.path.groupId), for: caller))))
    }

    func replaceExclusions(_ input: Operations.ReplaceExclusions.Input) async throws -> Operations.ReplaceExclusions.Output {
        switch input.body {
        case .json(let list):
            .ok(.init(body: .json(try await services.draws.replaceExclusions(try Self.id(input.path.groupId), with: list, by: caller))))
        }
    }

    func drawGroup(_ input: Operations.DrawGroup.Input) async throws -> Operations.DrawGroup.Output {
        .ok(.init(body: .json(try await services.draws.draw(try Self.id(input.path.groupId), by: caller))))
    }

    func resetDraw(_ input: Operations.ResetDraw.Input) async throws -> Operations.ResetDraw.Output {
        .ok(.init(body: .json(try await services.draws.reset(try Self.id(input.path.groupId), by: caller))))
    }

    func getMyAssignment(_ input: Operations.GetMyAssignment.Input) async throws -> Operations.GetMyAssignment.Output {
        .ok(.init(body: .json(try await services.draws.assignment(try Self.id(input.path.groupId), for: caller))))
    }
}
