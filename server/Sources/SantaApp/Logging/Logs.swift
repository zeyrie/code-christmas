//
//  Logs.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
public import Logging

/// The parts of the server that log, each with its own logger (`santa.<component>`) and its
/// own level.
public enum LogComponent: String, Sendable, CaseIterable {
    /// Startup, configuration, and the HTTP server itself.
    case server
    /// One access line per request, and responses that are errors.
    case http
    /// Access tokens and the auth gate.
    case auth
    /// Sessions: creation, rotation, reuse, revocation.
    case sessions
    /// Sign-in and account resolution.
    case accounts
    /// Profile changes.
    case users
    /// Magic-link challenges and the emails they send.
    case email
    /// Groups, members, invites and wishlists.
    case groups
    /// Devices, notifications and the background jobs that deliver them.
    case notifications
    /// Migrations and the Postgres driver.
    case database

    static let labelPrefix = "santa."

    var label: String { Self.labelPrefix + rawValue }
}

/// How log lines are written.
public enum LogFormat: String, Sendable, CaseIterable {
    /// Human-readable lines, for local work.
    case text
    /// One JSON object per line, for log collectors in production.
    case json
}

/// Makes the logger for each component, at its configured level, with request context
/// (request, user and session IDs) added to every line.
public struct Logs: Sendable {
    public typealias HandlerFactory = @Sendable (_ label: String, _ metadataProvider: Logger.MetadataProvider) -> any LogHandler

    let defaultLevel: Logger.Level
    let componentLevels: [LogComponent: Logger.Level]
    let factory: HandlerFactory

    /// - Parameters:
    ///   - factory: Where lines go. Defaults to standard output in `format`.
    /// - Throws: `ConfigurationError.invalidLogComponentLevels` if `componentLevels` names an
    ///   unknown component or level.
    public init(
        defaultLevel: Logger.Level,
        componentLevels: String?,
        format: LogFormat,
        factory: HandlerFactory? = nil
    ) throws(ConfigurationError) {
        self.defaultLevel = defaultLevel
        self.componentLevels = try Self.parse(componentLevels)
        self.factory = factory ?? Self.standardOutput(format)
    }

    /// The logger for `component`.
    public func logger(_ component: LogComponent) -> Logger {
        var logger = Logger(label: component.label) { label in factory(label, RequestLogContext.metadataProvider) }
        logger.logLevel = level(for: component)
        return logger
    }

    func level(for component: LogComponent) -> Logger.Level {
        componentLevels[component] ?? defaultLevel
    }

    /// Parses `component=level` pairs separated by commas, such as `auth=debug,database=warning`.
    static func parse(_ value: String?) throws(ConfigurationError) -> [LogComponent: Logger.Level] {
        var levels: [LogComponent: Logger.Level] = [:]
        for entry in (value ?? "").split(separator: ",") {
            let parts = entry.split(separator: "=", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let component = LogComponent(rawValue: parts[0]),
                let level = Logger.Level(rawValue: parts[1])
            else { throw .invalidLogComponentLevels(String(entry)) }
            levels[component] = level
        }
        return levels
    }

    static func standardOutput(_ format: LogFormat) -> HandlerFactory {
        switch format {
        case .text: { label, provider in StreamLogHandler.standardOutput(label: label, metadataProvider: provider) }
        case .json: { label, provider in JSONLogHandler(label: label, metadataProvider: provider) }
        }
    }
}
