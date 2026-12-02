//
//  SMTPError.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

/// The parts of sending a message, for saying which one a server refused.
public enum SMTPStep: String, Sendable, CaseIterable {
    case greeting
    case hello
    case startTLS
    case authentication
    case sender
    case recipient
    case data
    case message
}

/// Why a message wasn't sent. Errors from the network and TLS (refused connections, untrusted
/// certificates) are passed on as they are.
public enum SMTPError: Error, Sendable, Equatable {
    /// An address isn't something that can go in a mail command (spaces, line breaks, angle
    /// brackets, non-ASCII, no `@`, longer than 254). The address isn't repeated here.
    case invalidAddress
    case noRecipients
    /// Credentials are configured on an unencrypted connection; they're never sent in the clear.
    case insecureAuthentication
    /// `startTLS` is configured but the server doesn't offer `STARTTLS`.
    case startTLSUnavailable
    /// Credentials are configured but the server offers neither `AUTH PLAIN` nor `AUTH LOGIN`.
    case authenticationUnavailable
    /// The server answered a step with a code that means no.
    case rejected(step: SMTPStep, code: Int, message: String)
    /// A reply that isn't SMTP.
    case malformedResponse
    /// A reply line or reply longer than this client accepts.
    case responseTooLong
    /// The server sent something nobody asked for, for example data after agreeing to start TLS
    /// (which would otherwise be read as if it came over TLS).
    case unexpectedResponse
    /// No reply within the configured timeout.
    case timeout
    /// The server closed the connection before the message was accepted.
    case connectionClosed
}
