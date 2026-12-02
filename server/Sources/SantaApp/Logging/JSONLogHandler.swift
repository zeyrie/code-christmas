//
//  JSONLogHandler.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import Logging
import Synchronization

/// Writes each log line as one JSON object: `timestamp`, `level`, `label`, `message`, `source`,
/// and every metadata key at the top level. Suited to log collectors.
struct JSONLogHandler: LogHandler {
    let label: String
    var metadataProvider: Logger.MetadataProvider?
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .info
    /// Where the line goes. Standard output unless a test captures it.
    let write: @Sendable (String) -> Void

    init(
        label: String,
        metadataProvider: Logger.MetadataProvider? = nil,
        write: @escaping @Sendable (String) -> Void = JSONLogHandler.standardOutput
    ) {
        self.label = label
        self.metadataProvider = metadataProvider
        self.write = write
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        var fields: [String: Any] = [:]
        // Lowest precedence first: handler metadata, then request context, then the call's own.
        let merged = metadata
            .merging(metadataProvider?.get() ?? [:]) { _, new in new }
            .merging(event.metadata ?? [:]) { _, new in new }
        for (key, value) in merged { fields[key] = Self.json(value) }
        fields[Field.timestamp] = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        fields[Field.level] = event.level.rawValue
        fields[Field.label] = label
        fields[Field.message] = event.message.description
        fields[Field.source] = event.source

        // Every value is a string, array or dictionary of those, which JSONSerialization always
        // accepts, and its output is UTF-8.
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        write(String(decoding: data, as: UTF8.self))
    }

    enum Field {
        static let timestamp = "timestamp"
        static let level = "level"
        static let label = "label"
        static let message = "message"
        static let source = "source"
    }

    static func json(_ value: Logger.Metadata.Value) -> Any {
        switch value {
        case .string(let string): string
        case .stringConvertible(let convertible): convertible.description
        case .array(let values): values.map(json)
        case .dictionary(let dictionary): dictionary.mapValues(json)
        }
    }

    private static let output = Mutex(())

    static let standardOutput: @Sendable (String) -> Void = { line in
        output.withLock { _ in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }
}
