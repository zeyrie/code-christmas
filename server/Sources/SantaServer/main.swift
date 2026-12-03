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
let app: any ApplicationProtocol
do {
    app = try await buildApplication(config: AppConfig(reader: reader))
} catch let error as ConfigurationError {
    // Missing or invalid configuration: say what to fix, and exit without a crash report.
    FileHandle.standardError.write(Data("santa-server: \(error)\n".utf8))
    exit(EXIT_FAILURE)
} catch {
    // Anything else that keeps it from starting, said plainly rather than as a crash.
    FileHandle.standardError.write(Data("santa-server: could not start: \(String(reflecting: error))\n".utf8))
    exit(EXIT_FAILURE)
}
// Anything that stops the running server is logged, then the process exits for the
// orchestrator to restart it, rather than crashing on an uncaught error.
exit(await runServer(logger: app.logger) { try await app.runService() })
