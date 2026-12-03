//
//  VersionTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 04/12/26.
//

import Configuration
import HTTPTypes
import HummingbirdTesting
@testable import SantaApp
import Testing

@Suite("The server's version")
struct VersionTests {
    @Test("/v1/health names the version; a build that isn't a release image says dev")
    func health() async throws {
        try await withAuthHarness { harness in
            let response = try await harness.send(.get, Endpoint.health)
            #expect(response.status == .noContent && response.header("Santa-Version") == "dev")
        }
        try await withAuthHarness(configure: { $0.build.version = "0.1.0-beta.1" }) { harness in
            let response = try await harness.send(.get, Endpoint.health)
            #expect(response.header("Santa-Version") == "0.1.0-beta.1")
        }
    }

    @Test("The startup line names the version and commit")
    func startupSummary() async throws {
        var config = TestDatabase.baseConfig()
        config.build = AppConfig.Build(version: "0.1.0-beta.1", revision: "4e3f2961")
        let recorder = LogRecorder()
        _ = try await buildApplication(config: config, logHandlers: recorder.factory)
        let summary = "\(try #require(recorder.entries(LogMessage.configured, from: .server).first).metadata)"
        #expect(summary.contains("0.1.0-beta.1") && summary.contains("4e3f2961"))
    }

    /// The variable names are written out on purpose: the image sets them.
    @Test("SANTA_VERSION and SANTA_REVISION, set by the image, default to dev and unknown")
    func environmentNames() {
        let set = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "SANTA_VERSION": "0.1.0-beta.1", "SANTA_REVISION": "abc",
        ])))
        #expect(set.build.version == "0.1.0-beta.1" && set.build.revision == "abc")
        let unset = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [:])))
        #expect(unset.build.version == "dev" && unset.build.revision == "unknown")
    }
}
