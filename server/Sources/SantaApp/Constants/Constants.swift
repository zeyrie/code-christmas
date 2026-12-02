//
//  Constants.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
import Logging

/// Values fixed by the API contract (`api/openapi.yaml`, spec §10).
enum APIContract {
    /// Every API route lives under this path.
    static let basePath = "/v1"

    /// `basePath` as the server URL the generated handlers are registered under.
    /// A relative path is always a valid URL, so the force unwrap can't fail.
    static let baseURL = URL(string: basePath)!

    /// Media type of every request and success response body (spec §10: JSON only).
    static let jsonMediaType = "application/json"

    /// RFC 9457 problem responses.
    enum Problem {
        static let mediaType = "application/problem+json"
        /// RFC 9457 §4.2.1: the problem has no extra semantics beyond its HTTP status.
        static let defaultType = "about:blank"
    }
}

/// Values that identify this server process.
enum ServerConstants {
    static let loggerLabel = "santa-server"
}

/// Database names owned by the server.
enum DatabaseConstants {
    /// Table where the migrations runner records which migrations have been applied.
    static let migrationTableName = "schema_migrations"
}

/// Keys used in structured log metadata. Never log tokens, codes, or assignment pairs (spec §8).
enum LogMetadataKey {
    static let error = "error"
}

/// Fixed log messages. Variable details go in metadata, not in the message.
enum LogMessage {
    static let unhandledError: Logger.Message = "Unhandled error"
}

/// Human-readable `detail` text for problem responses.
enum ErrorDetail {
    static let notImplemented = "This endpoint is not built yet."
}

/// Messages for `validation_failed` field errors.
enum FieldErrorMessage {
    static let displayNameLength = "Must be 1 to 100 characters after trimming."
    static let termsVersion = "Must be the current terms version."
}
