//
//  EmailRules.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Crypto
import Foundation

/// Fixed rules of magic-link sign-in (spec §4.4).
enum EmailRules {
    /// A challenge can be redeemed for this long after it's created.
    static let challengeLifetime: TimeInterval = 15 * 60
    /// Wrong codes before a challenge is burned.
    static let maximumCodeAttempts = 5
    /// Digits in the code.
    static let codeDigits = 6
    /// Random bytes in the link token: 256 bits.
    static let linkTokenByteCount = 32
    /// Bytes in the code HMAC key.
    static let codeKeyByteCount = 32

    /// Rate limits on starting sign-ins, counted over `rateLimitWindow`: the spec's values
    /// (§4.4), and the defaults of `AppConfig.Limits`, which a test environment can raise.
    static let startsPerEmail = 5
    static let startsPerClient = 20
    static let rateLimitWindow: TimeInterval = 60 * 60

    /// Longest email address accepted (RFC 5321 §4.5.3.1.3 path limit, less the brackets).
    static let maximumEmailLength = 254

    /// The landing page the link opens in a browser (spec §4.4).
    static let landingPath = "/auth/email"
    /// The query item that carries the link token.
    static let tokenQueryItem = "t"

    /// A plausible email address: one `@`, something on both sides, a dot in the domain, no
    /// whitespace. Deliverability is the email's job, not this check's.
    static func isPlausibleEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return email.count <= maximumEmailLength
            && parts.count == 2
            && !parts[0].isEmpty
            && parts[1].contains(".")
            && !parts[1].hasPrefix(".")
            && !parts[1].hasSuffix(".")
            && !email.contains(where: \.isWhitespace)
    }

    /// Exactly `codeDigits` ASCII digits.
    static func isWellFormedCode(_ code: String) -> Bool {
        code.count == codeDigits && code.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// The key for magic-link code HMACs (spec §4.4).
struct EmailCodeKey: Sendable {
    let key: SymmetricKey

    /// Reads the key from configuration: base64 of 32 bytes.
    init(configured value: String?) throws(ConfigurationError) {
        guard let value, !value.isEmpty else { throw .missingEmailCodeKey }
        guard let bytes = Data(base64Encoded: value), bytes.count == EmailRules.codeKeyByteCount else {
            throw .invalidEmailCodeKey
        }
        self.key = SymmetricKey(data: bytes)
    }

    /// What the database stores for `code`.
    func authenticationCode(for code: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(code.utf8), using: key))
    }

    /// Whether `code` matches `stored`, compared in constant time.
    func matches(_ code: String, stored: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(stored, authenticating: Data(code.utf8), using: key)
    }
}
