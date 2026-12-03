//
//  SigningKey.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Crypto
import Foundation
import Logging
import PushClient
import SMTPClient

/// The Ed25519 key that signs access tokens, and its key ID.
struct SigningKey: Sendable {
    let privateKey: Curve25519.Signing.PrivateKey
    /// `kid`: the start of the base64url SHA-256 of the public key, so a key always has the
    /// same ID and a new key gets a new one.
    let keyID: String

    init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
        let digest = SHA256.hash(data: privateKey.publicKey.rawRepresentation)
        self.keyID = String(Data(digest).base64URLEncoded().prefix(AuthRules.keyIDLength))
    }

    /// Reads the key from configuration: base64 of a 32-byte seed.
    ///
    /// - Throws: `ConfigurationError` if it's missing or isn't a valid seed.
    init(configured value: String?) throws(ConfigurationError) {
        guard let value, !value.isEmpty else { throw .missingSigningKey }
        guard let seed = Data(base64Encoded: value), seed.count == AuthRules.signingKeySeedByteCount,
            let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        else { throw .invalidSigningKey }
        self.init(privateKey: key)
    }
}

/// Configuration the server can't start without.
public enum ConfigurationError: Error, Equatable, CustomStringConvertible {
    case missingSigningKey
    case invalidSigningKey
    case missingEmailCodeKey
    case invalidEmailCodeKey
    /// Some Apple settings are set and these aren't.
    case incompleteAppleConfiguration(missing: [String])
    case invalidApplePrivateKey
    /// The `EMAIL_SENDER` value that isn't a known sender.
    case unknownEmailSender(String)
    /// Some APNs settings are set and these aren't.
    case incompleteAPNsConfiguration(missing: [String])
    case invalidAPNsPrivateKey
    /// The `PUSH_APNS_ENVIRONMENT` value that isn't one.
    case invalidAPNsEnvironment(String)
    case invalidFCMServiceAccount
    /// Only one of `LINKS_ANDROID_PACKAGE` and `LINKS_ANDROID_CERT_FINGERPRINTS` is set.
    case incompleteAndroidLinks
    case missingSMTPHost
    /// The `SMTP_SECURITY` value that isn't one.
    case invalidSMTPSecurity(String)
    case incompleteSMTPCredentials
    case insecureSMTPCredentials
    case missingOpenShipAPIKey
    /// The entry of `LOG_COMPONENT_LEVELS` that isn't `component=level`.
    case invalidLogComponentLevels(String)

    public var description: String {
        switch self {
        case .missingSigningKey:
            "AUTH_SIGNING_KEY is not set. Generate one with `openssl rand -base64 32`."
        case .invalidSigningKey:
            "AUTH_SIGNING_KEY must be base64 of exactly 32 bytes. Generate one with `openssl rand -base64 32`."
        case .missingEmailCodeKey:
            "AUTH_EMAIL_CODE_KEY is not set. Generate one with `openssl rand -base64 32`."
        case .invalidEmailCodeKey:
            "AUTH_EMAIL_CODE_KEY must be base64 of exactly 32 bytes. Generate one with `openssl rand -base64 32`."
        case .incompleteAppleConfiguration(let missing):
            "Sign in with Apple is partly configured: set " + missing.joined(separator: ", ")
                + ", or none of the APPLE_ settings to leave it off."
        case .invalidApplePrivateKey:
            "APPLE_PRIVATE_KEY must be the .p8 key's PEM (a P-256 private key). Newlines may be written as \\n."
        case .unknownEmailSender(let value):
            "EMAIL_SENDER '\(value)' is not a known sender. Senders: "
                + EmailSenderKind.allCases.map(\.rawValue).joined(separator: ", ") + "."
        case .incompleteAPNsConfiguration(let missing):
            "APNs is partly configured: set " + missing.joined(separator: ", ") + ", or none of the PUSH_APNS_ settings to leave it off."
        case .invalidAPNsPrivateKey:
            "PUSH_APNS_PRIVATE_KEY must be the .p8 key's PEM (a P-256 private key). Newlines may be written as \\n."
        case .invalidAPNsEnvironment(let value):
            "PUSH_APNS_ENVIRONMENT '\(value)' is not one of: "
                + APNsConfiguration.Environment.allCases.map(\.rawValue).joined(separator: ", ") + "."
        case .incompleteAndroidLinks:
            "Set both LINKS_ANDROID_PACKAGE and LINKS_ANDROID_CERT_FINGERPRINTS for App Links, or neither."
        case .invalidFCMServiceAccount:
            "PUSH_FCM_SERVICE_ACCOUNT must be the JSON of a Firebase service account key file."
        case .missingSMTPHost:
            "EMAIL_SENDER is smtp but SMTP_HOST is not set."
        case .invalidSMTPSecurity(let value):
            "SMTP_SECURITY '\(value)' is not one of: "
                + SMTPConfiguration.Security.allCases.map(\.rawValue).joined(separator: ", ") + "."
        case .incompleteSMTPCredentials:
            "Set both SMTP_USERNAME and SMTP_PASSWORD, or neither to send without logging in."
        case .insecureSMTPCredentials:
            "SMTP_SECURITY is none, so SMTP_USERNAME and SMTP_PASSWORD would travel unencrypted. Use starttls or tls."
        case .missingOpenShipAPIKey:
            "EMAIL_SENDER is openship but OPENSHIP_MAIL_API_KEY is not set."
        case .invalidLogComponentLevels(let entry):
            "LOG_COMPONENT_LEVELS entry '\(entry)' must be component=level. Components: "
                + LogComponent.allCases.map(\.rawValue).joined(separator: ", ")
                + ". Levels: " + Logger.Level.allCases.map(\.rawValue).joined(separator: ", ") + "."
        }
    }
}

extension Data {
    /// Base64url without padding (RFC 4648 §5), as used in JWTs and refresh tokens.
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes base64url, with or without padding.
    init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
