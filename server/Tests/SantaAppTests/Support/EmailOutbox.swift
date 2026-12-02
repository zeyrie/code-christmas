//
//  EmailOutbox.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import SantaApp
import Synchronization

/// Captures sent emails, and reads the magic link's token and code out of them the way a
/// person would.
final class EmailOutbox: EmailSender {
    private let storage = Mutex<[EmailMessage]>([])

    var messages: [EmailMessage] { storage.withLock { $0 } }

    func send(_ message: EmailMessage) async throws {
        storage.withLock { $0.append(message) }
    }

    /// The newest email to `address`.
    func latest(to address: String) -> EmailMessage? {
        messages.last { $0.to == address }
    }

    /// The link token in a magic-link email: the `t` query item of the link.
    static func token(in message: EmailMessage) -> String? {
        message.textBody.split(whereSeparator: \.isWhitespace)
            .compactMap { URLComponents(string: String($0)) }
            .first { ["http", "https"].contains($0.scheme) }?
            .queryItems?.first { $0.name == "t" }?.value
    }

    /// The code in a magic-link email: the line that is exactly six digits.
    static func code(in message: EmailMessage) -> String? {
        message.textBody.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.count == 6 && $0.allSatisfy(\.isNumber) }
    }
}
