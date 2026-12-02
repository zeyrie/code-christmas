//
//  TestKeys.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Crypto
import Foundation

/// Keys made fresh for each test run, never checked in.
enum TestKeys {
    /// Base64 of a random 32-byte Ed25519 seed, the format `AUTH_SIGNING_KEY` takes.
    static let signingKey = newSigningKey()
    /// Base64 of 32 random bytes, the format `AUTH_EMAIL_CODE_KEY` takes.
    static let emailCodeKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()

    static func newSigningKey() -> String {
        Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString()
    }
}
