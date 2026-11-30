//
//  APIHandler.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import PostgresNIO
import SantaAPI

/// Implements the generated `APIProtocol`.
///
/// Endpoints that aren't built yet live in `APIHandler+NotImplemented.swift` and return
/// `501 not_implemented`. Each segment moves its endpoints out of that file.
struct APIHandler: APIProtocol {
    let config: AppConfig
    let postgres: PostgresClient

    func getHealth(_ input: Operations.GetHealth.Input) async throws -> Operations.GetHealth.Output {
        .noContent
    }
}
