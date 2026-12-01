//
//  ConfigTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Configuration
import Logging
import Testing
@testable import SantaApp

@Suite("Configuration")
struct ConfigTests {
    /// The variable names are written out on purpose: they are the interface operators use
    /// (README, systemd units), and this test pins them to the keys in `AppConfig.Key`.
    @Test("Environment variable names map to config keys")
    func environmentNames() {
        let env = [
            "HTTP_HOST": "0.0.0.0", "HTTP_PORT": "9000",
            "POSTGRES_HOST": "db", "POSTGRES_PORT": "6543", "POSTGRES_USER": "u",
            "POSTGRES_PASSWORD": "p", "POSTGRES_DATABASE": "d",
            "LIMITS_MAX_MEMBERS": "12", "LIMITS_MAX_EXCLUSIONS": "7", "LOG_LEVEL": "debug",
        ]
        let config = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: env)))
        #expect(config.http.host == "0.0.0.0")
        #expect(config.http.port == 9000)
        #expect(config.postgres.host == "db")
        #expect(config.postgres.port == 6543)
        #expect(config.postgres.username == "u")
        #expect(config.postgres.password == "p")
        #expect(config.postgres.database == "d")
        #expect(config.limits.maxMembers == 12)
        #expect(config.limits.maxExclusions == 7)
        #expect(config.logLevel == .debug)
    }
}
