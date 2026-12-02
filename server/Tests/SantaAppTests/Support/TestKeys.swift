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

    static func newSigningKey() -> String {
        Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString()
    }
}
