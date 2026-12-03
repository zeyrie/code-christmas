//
//  SMTPEmailSender.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Logging
import SMTPClient

/// Sends email through an SMTP server (`EMAIL_SENDER=smtp`): a provider's submission server in
/// production, a test mailbox such as Mailpit in test environments.
struct SMTPEmailSender: EmailSender {
    let from: SMTPAddress
    let replyTo: SMTPAddress?
    let logger: Logger
    let deliver: @Sendable (SMTPMessage) async throws -> Void

    init(client: SMTPClient, from: SMTPAddress, replyTo: SMTPAddress? = nil, logger: Logger) {
        self.init(from: from, replyTo: replyTo, logger: logger) { try await client.send($0) }
    }

    init(
        from: SMTPAddress, replyTo: SMTPAddress? = nil, logger: Logger,
        deliver: @escaping @Sendable (SMTPMessage) async throws -> Void
    ) {
        self.from = from
        self.replyTo = replyTo
        self.logger = logger
        self.deliver = deliver
    }

    func message(for email: EmailMessage) -> SMTPMessage {
        SMTPMessage(from: from, to: [SMTPAddress(email.to)], subject: email.subject, textBody: email.textBody, replyTo: replyTo)
    }

    /// - Throws: `EmailDeliveryError.failed` when the message isn't accepted. What went wrong
    ///   is logged here, without the server's words, which can repeat the address.
    func send(_ email: EmailMessage) async throws {
        do {
            try await deliver(message(for: email))
        } catch {
            logger.error(LogMessage.emailFailed, metadata: Self.metadata(for: error))
            throw EmailDeliveryError.failed
        }
        logger.debug(LogMessage.emailSent)
    }

    /// For a refusal, the step and the code; for anything else, the error, which carries no
    /// address or message content.
    static func metadata(for error: any Error) -> Logger.Metadata {
        guard case SMTPError.rejected(let step, let code, _) = error else {
            return [LogKey.error: "\(String(reflecting: error))"]
        }
        return [EmailLogKey.smtpStep: .string(step.rawValue), EmailLogKey.smtpCode: "\(code)"]
    }

    enum EmailLogKey {
        static let smtpStep = "smtp_step"
        static let smtpCode = "smtp_code"
    }
}

/// An email that couldn't be sent; the details are in the email log.
enum EmailDeliveryError: Error, Equatable {
    case failed
}

extension SMTPConfiguration {
    /// The SMTP settings, checked: a host, a known security, both or neither credential, and
    /// no credentials without encryption.
    init(_ settings: AppConfig.SMTP) throws(ConfigurationError) {
        guard let host = settings.host, !host.isEmpty else { throw .missingSMTPHost }
        guard let security = Security(rawValue: settings.security) else { throw .invalidSMTPSecurity(settings.security) }
        var credentials: Credentials?
        switch (settings.username, settings.password) {
        case (nil, nil): credentials = nil
        case (let username?, let password?): credentials = Credentials(username: username, password: password)
        default: throw .incompleteSMTPCredentials
        }
        guard credentials == nil || security != .none else { throw .insecureSMTPCredentials }
        self.init(host: host, port: settings.port, security: security, credentials: credentials, clientName: settings.clientName)
    }
}
