//
//  RefreshToken.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Crypto
import Foundation

/// An opaque refresh token: 256 random bits, base64url (spec §4.1). Only its SHA-256 is stored.
struct RefreshToken: Sendable {
    let value: String

    /// A new token from the system CSPRNG.
    static func generate() -> RefreshToken {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<AuthRules.refreshTokenByteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return RefreshToken(value: Data(bytes).base64URLEncoded())
    }

    /// What the database stores and looks up.
    var hash: Data { Self.hash(value) }

    static func hash(_ value: String) -> Data {
        Data(SHA256.hash(data: Data(value.utf8)))
    }
}
