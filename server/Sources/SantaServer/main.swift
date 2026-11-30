//
//  main.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Configuration
import Hummingbird
import SantaApp

// Configuration comes from the environment (spec §8): HTTP_PORT, POSTGRES_HOST, ...
let reader = ConfigReader(provider: EnvironmentVariablesProvider())
let app = try await buildApplication(config: AppConfig(reader: reader))
try await app.runService()
