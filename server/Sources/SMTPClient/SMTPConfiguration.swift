//
//  SMTPConfiguration.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

public import NIOCore
public import NIOSSL

/// Where and how to submit mail.
public struct SMTPConfiguration: Sendable {
    /// How the connection is protected.
    public enum Security: String, Sendable, CaseIterable {
        /// Connect in plain text, then upgrade with `STARTTLS` before anything else is sent. The
        /// upgrade is required: a server that doesn't offer it is refused. Submission port 587.
        case startTLS = "starttls"
        /// TLS from the first byte ("implicit TLS", RFC 8314). Port 465.
        case tls
        /// No encryption. For local test mailboxes only; credentials are never sent this way.
        case none

        /// The usual port for this kind of connection.
        public var defaultPort: Int {
            switch self {
            case .startTLS: 587
            case .tls: 465
            case .none: 25
            }
        }
    }

    /// The account to log in with (`AUTH PLAIN`, or `AUTH LOGIN` when that's all the server offers).
    public struct Credentials: Sendable, Equatable {
        public var username: String
        public var password: String

        public init(username: String, password: String) {
            self.username = username
            self.password = password
        }
    }

    public var host: String
    public var port: Int
    public var security: Security
    public var credentials: Credentials?
    /// The name this client gives in `EHLO`.
    public var clientName: String
    /// The longest wait for connecting, and for each reply.
    public var timeout: TimeAmount
    /// The TLS settings, for `startTLS` and `tls`. The server's certificate is checked against
    /// `host`; by default against the system's trusted roots.
    public var tlsConfiguration: TLSConfiguration

    public static let defaultClientName = "localhost"
    public static let defaultTimeout: TimeAmount = .seconds(30)

    /// - Parameter port: Defaults to `security.defaultPort`.
    public init(
        host: String,
        port: Int? = nil,
        security: Security = .startTLS,
        credentials: Credentials? = nil,
        clientName: String = Self.defaultClientName,
        timeout: TimeAmount = Self.defaultTimeout,
        tlsConfiguration: TLSConfiguration = .makeClientConfiguration()
    ) {
        self.host = host
        self.port = port ?? security.defaultPort
        self.security = security
        self.credentials = credentials
        self.clientName = clientName
        self.timeout = timeout
        self.tlsConfiguration = tlsConfiguration
    }
}
