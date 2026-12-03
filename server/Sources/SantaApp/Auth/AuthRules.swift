//
//  AuthRules.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation

/// Fixed rules for server tokens (spec §4.1). These are part of the spec, not configuration.
enum AuthRules {
    /// The general limit on a signed-in user's requests (spec §8): this many per window. The
    /// default of `AppConfig.Limits.requestsPerUser`.
    static let requestsPerUser = 600
    static let requestWindow: TimeInterval = 10 * 60

    /// Access tokens expire this long after they're issued.
    static let accessTokenLifetime: TimeInterval = 15 * 60
    /// A refresh token expires this long after it was last used (sliding, no absolute cap).
    static let refreshTokenLifetime: TimeInterval = 30 * 24 * 60 * 60
    /// Random bytes in a refresh token: 256 bits.
    static let refreshTokenByteCount = 32
    /// Bytes in an Ed25519 private key seed.
    static let signingKeySeedByteCount = 32

    /// JWT access-token profile (RFC 9068 §2.1).
    static let accessTokenType = "at+jwt"
    /// JWS algorithm name for Ed25519 (RFC 8037 §3.1).
    static let signingAlgorithm = "EdDSA"
    /// Characters of the key thumbprint used as `kid`.
    static let keyIDLength = 16

    /// `Authorization: Bearer <token>` (RFC 6750 §2.1). The scheme is case-insensitive.
    static let bearerScheme = "bearer"
}
