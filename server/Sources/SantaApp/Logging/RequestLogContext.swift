//
//  RequestLogContext.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import Synchronization

/// Who and what the current request is, added to every log line written while handling it,
/// whichever component writes it.
enum RequestLogContext {
    /// Set by `RequestLoggingMiddleware` for the whole request.
    @TaskLocal static var requestID: String?

    /// The caller, once `AuthMiddleware` knows it. Unlike `RequestUser.current`, which only
    /// exists while the handler runs, this lasts for the whole request, so the access line
    /// written at the end can name the user too.
    @TaskLocal static var caller: CallerBox?

    final class CallerBox: Sendable {
        private let value = Mutex<AuthenticatedUser?>(nil)

        var current: AuthenticatedUser? { value.withLock { $0 } }

        func set(_ caller: AuthenticatedUser) {
            value.withLock { $0 = caller }
        }
    }

    /// Adds `request_id`, and once authenticated `user_id` and `session_id`.
    static let metadataProvider = Logger.MetadataProvider {
        var metadata: Logger.Metadata = [:]
        if let requestID { metadata[LogKey.requestID] = .string(requestID) }
        if let caller = caller?.current {
            metadata[LogKey.userID] = .string(caller.user.id.wire)
            metadata[LogKey.sessionID] = .string(caller.sessionID.wire)
        }
        return metadata
    }
}

/// Metadata keys used across the server. Values are IDs, counts, codes and durations, never
/// tokens, codes, emails or names (spec §8).
enum LogKey {
    static let requestID = "request_id"
    static let userID = "user_id"
    static let sessionID = "session_id"
    static let challengeID = "challenge_id"
    static let method = "method"
    static let redemption = "redemption"
    static let route = "route"
    static let status = "status"
    static let durationMilliseconds = "duration_ms"
    static let errorCode = "error_code"
    static let error = "error"
    static let reason = "reason"
    static let provider = "provider"
    static let outcome = "outcome"
    static let fields = "fields"
    static let attempt = "attempt"
    static let scope = "scope"
    static let retryAfter = "retry_after_s"
    static let configuration = "configuration"
    static let url = "url"
    static let groupID = "group_id"
    static let targetUserID = "target_user_id"
    static let itemID = "item_id"
    static let count = "count"
    static let mode = "mode"
    static let messageKey = "message_key"
    static let platform = "platform"
    static let providers = "providers"
}
