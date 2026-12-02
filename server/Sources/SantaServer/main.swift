//
//  main.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Configuration
import Foundation
import Hummingbird
import SantaApp

// Configuration comes from the environment (spec §8): HTTP_PORT, POSTGRES_HOST, ...
let reader = ConfigReader(provider: EnvironmentVariablesProvider())
do {
    let app = try await buildApplication(config: AppConfig(reader: reader))
    try await app.runService()
} catch let error as ConfigurationError {
    // Missing or invalid configuration: say what to fix, and exit without a crash report.
    FileHandle.standardError.write(Data("santa-server: \(error)\n".utf8))
    exit(EXIT_FAILURE)
}
