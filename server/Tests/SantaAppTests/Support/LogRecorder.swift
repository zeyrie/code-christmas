//
//  LogRecorder.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Logging
import SantaApp
import Synchronization

/// Captures every log line the server writes, so tests can check what was logged and that
/// nothing secret was.
final class LogRecorder: Sendable {
    struct Entry: Sendable {
        let label: String
        let level: Logger.Level
        let message: String
        /// Handler, request-context and call metadata merged, as a handler would write them.
        let metadata: Logger.Metadata

        /// Everything about the line as text, for searching for secrets.
        var text: String { "\(label) \(level) \(message) \(metadata)" }
    }

    private let storage = Mutex<[Entry]>([])

    var entries: [Entry] { storage.withLock { $0 } }

    var factory: Logs.HandlerFactory {
        { [self] label, provider in Handler(label: label, metadataProvider: provider, recorder: self) }
    }

    func record(_ entry: Entry) {
        storage.withLock { $0.append(entry) }
    }

    /// Lines with `message`, optionally only from `component`.
    func entries(_ message: Logger.Message, from component: LogComponent? = nil) -> [Entry] {
        entries.filter { $0.message == message.description && (component == nil || $0.label == "santa.\(component!.rawValue)") }
    }

    struct Handler: LogHandler {
        let label: String
        var metadataProvider: Logger.MetadataProvider?
        var metadata: Logger.Metadata = [:]
        var logLevel: Logger.Level = .trace
        let recorder: LogRecorder

        init(label: String, metadataProvider: Logger.MetadataProvider?, recorder: LogRecorder) {
            self.label = label
            self.metadataProvider = metadataProvider
            self.recorder = recorder
        }

        subscript(metadataKey key: String) -> Logger.Metadata.Value? {
            get { metadata[key] }
            set { metadata[key] = newValue }
        }

        func log(event: LogEvent) {
            let merged = metadata
                .merging(metadataProvider?.get() ?? [:]) { _, new in new }
                .merging(event.metadata ?? [:]) { _, new in new }
            recorder.record(Entry(label: label, level: event.level, message: event.message.description, metadata: merged))
        }
    }
}
