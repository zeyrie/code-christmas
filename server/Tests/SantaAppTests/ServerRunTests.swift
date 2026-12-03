//
//  ServerRunTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 04/12/26.
//

import Logging
@testable import SantaApp
import Testing

@Suite("Running the server until it stops")
struct ServerRunTests {
    struct QueueTablesGone: Error {}

    static func logger(_ recorder: LogRecorder) throws -> Logger {
        try Logs(defaultLevel: .info, componentLevels: nil, format: .text, factory: recorder.factory).logger(.server)
    }

    @Test("A clean stop exits with success and logs nothing more")
    func cleanStop() async throws {
        let recorder = LogRecorder()
        #expect(await runServer(logger: try Self.logger(recorder)) {} == ServerExit.stopped)
        #expect(recorder.entries(LogMessage.serverStopped).isEmpty)
    }

    @Test("A failure is logged as critical, with the error, and exits with failure instead of crashing")
    func failure() async throws {
        let recorder = LogRecorder()
        let status = await runServer(logger: try Self.logger(recorder)) { throw QueueTablesGone() }
        #expect(status == ServerExit.failed && status != ServerExit.stopped)
        let logged = try #require(recorder.entries(LogMessage.serverStopped, from: .server).first)
        #expect(logged.level == .critical)
        #expect(logged.metadata[LogKey.error] == "\(String(reflecting: QueueTablesGone()))")
    }
}
