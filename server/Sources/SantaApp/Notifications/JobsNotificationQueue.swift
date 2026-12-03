//
//  JobsNotificationQueue.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Jobs
import JobsPostgres
import Logging

/// Notification events as jobs in the Postgres job queue.
struct JobsNotificationQueue: NotificationEventQueue {
    /// Pushes one job, to run at the date.
    let push: @Sendable (NotificationJob, Date) async throws -> Void
    let logger: Logger

    init(queue: JobQueue<PostgresJobQueue>, logger: Logger) {
        self.init(logger: logger) { job, date in
            try await queue.push(job, options: .init(delayUntil: date))
        }
    }

    init(logger: Logger, push: @escaping @Sendable (NotificationJob, Date) async throws -> Void) {
        self.push = push
        self.logger = logger
    }

    func enqueue(_ event: NotificationEvent, at date: Date?) async {
        do {
            try await push(NotificationJob(event: event), date ?? Date())
        } catch {
            logger.error(LogMessage.notificationNotQueued, metadata: [LogKey.error: "\(String(reflecting: error))"])
        }
    }
}
