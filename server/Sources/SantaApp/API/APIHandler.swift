//
//  APIHandler.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import SantaAPI

/// Implements the generated `APIProtocol`.
///
/// Endpoints that aren't built yet live in `APIHandler+NotImplemented.swift` and return
/// `501 not_implemented`. Each segment moves its endpoints out of that file.
struct APIHandler: APIProtocol {
    let services: AppServices

    func getHealth(_ input: Operations.GetHealth.Input) async throws -> Operations.GetHealth.Output {
        .noContent(.init(headers: .init(santaVersion: services.config.build.version)))
    }
}
