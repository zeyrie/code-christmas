//
//  ServerRun.swift
//  SecretSantaServer
//
//  Created by Abilash S on 04/12/26.
//

import Foundation
public import Logging

/// The process exit status for a server that stopped.
public enum ServerExit {
    public static let stopped: Int32 = EXIT_SUCCESS
    public static let failed: Int32 = EXIT_FAILURE
}

/// Runs the server until it stops, and says how: a clean stop, or a failure logged with its
/// error before the process exits. A background service that fails (the job queue losing its
/// tables during a restore, say) stops the whole server, and the orchestrator starts it again;
/// without this, the error would end the process as a crash with nothing in the log.
///
/// - Returns: The exit status for the process.
public func runServer(logger: Logger, _ run: () async throws -> Void) async -> Int32 {
    do {
        try await run()
        return ServerExit.stopped
    } catch {
        logger.critical(LogMessage.serverStopped, metadata: [LogKey.error: "\(String(reflecting: error))"])
        return ServerExit.failed
    }
}
