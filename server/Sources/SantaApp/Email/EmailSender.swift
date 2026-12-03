//
//  EmailSender.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

public import Logging

/// One email to send.
public struct EmailMessage: Sendable, Equatable {
    public let to: String
    public let subject: String
    public let textBody: String
}

/// Delivers email: over SMTP or OpenShip's API, or to the log for local work; tests capture them.
public protocol EmailSender: Sendable {
    func send(_ message: EmailMessage) async throws
}

/// The senders `EMAIL_SENDER` can name.
public enum EmailSenderKind: String, Sendable, CaseIterable {
    /// Writes emails to the log instead of sending them. Local work only.
    case log
    /// Submits to an SMTP server (`SMTP_*`).
    case smtp
    /// Sends through OpenShip's sending API (`OPENSHIP_MAIL_API_KEY`).
    case openship
}

/// Writes each email to the log, at `notice`, instead of sending it (spec §12). Its lines
/// contain the address, the link and the code: the one deliberate exception to "never log
/// secrets", which is why the server warns at startup whenever it's in use.
struct LogEmailSender: EmailSender {
    let logger: Logger

    func send(_ message: EmailMessage) async throws {
        logger.notice(
            LogMessage.emailLogged,
            metadata: [
                EmailLogKey.to: .string(message.to),
                EmailLogKey.subject: .string(message.subject),
                EmailLogKey.body: .string(message.textBody),
            ]
        )
    }

    enum EmailLogKey {
        static let to = "email_to"
        static let subject = "email_subject"
        static let body = "email_body"
    }
}

/// The magic-link email (spec §4.4). English only in v1 (spec §9).
enum MagicLinkEmail {
    static let subject = "Your Secret Santa sign-in link"

    static func message(to email: String, link: String, code: String) -> EmailMessage {
        let minutes = Int(EmailRules.challengeLifetime / 60)
        return EmailMessage(
            to: email,
            subject: subject,
            textBody: """
                Tap this link on your phone to sign in to Secret Santa:

                \(link)

                Reading this on another device? Enter this code in the app instead:

                \(code)

                The link and code work once, for \(minutes) minutes. If you didn't ask to sign in, \
                you can ignore this email.
                """
        )
    }
}
