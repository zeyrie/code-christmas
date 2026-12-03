//
//  ProviderSettings.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import JWTKit

/// Fixed facts about the identity providers (spec §4.2, §4.3, §4.3.1).
enum ProviderRules {
    static let appleIssuer = "https://appleid.apple.com"
    static let appleKeysURL = "https://appleid.apple.com/auth/keys"
    static let appleTokenURL = "https://appleid.apple.com/auth/token"
    static let appleRevokeURL = "https://appleid.apple.com/auth/revoke"
    /// Apple's client secret is a JWT for this audience, valid for at most six months.
    static let appleClientSecretAudience = "https://appleid.apple.com"
    static let appleClientSecretLifetime: TimeInterval = 5 * 60

    static let googleIssuers: Set<String> = ["accounts.google.com", "https://accounts.google.com"]
    static let googleKeysURL = "https://www.googleapis.com/oauth2/v3/certs"

    /// How long provider keys are kept when the response doesn't say.
    static let defaultKeyLifetime: TimeInterval = 60 * 60
    /// The soonest an unknown key may trigger another fetch of a provider's keys.
    static let minimumRefetchInterval: TimeInterval = 60
}

/// Google sign-in settings that are complete and valid.
struct GoogleSettings: Sendable {
    let clientIDs: Set<String>

    /// Nil when Google isn't configured.
    init?(_ config: AppConfig.Google) {
        guard !config.clientIDs.isEmpty else { return nil }
        self.clientIDs = Set(config.clientIDs)
    }
}

/// Apple sign-in settings that are complete and valid.
struct AppleSettings: Sendable {
    let bundleIDs: Set<String>
    let teamID: String
    let keyID: String
    let privateKey: ES256PrivateKey

    /// Nil when Apple isn't configured at all.
    ///
    /// - Throws: `ConfigurationError.incompleteAppleConfiguration` naming what's missing when
    ///   only some settings are present, or `.invalidApplePrivateKey` when the key isn't a
    ///   P-256 private key in PEM.
    init?(_ config: AppConfig.Apple) throws(ConfigurationError) {
        let present: [(name: String, isSet: Bool)] = [
            (ProviderSettingName.appleBundleIDs, !config.bundleIDs.isEmpty),
            (ProviderSettingName.appleTeamID, !(config.teamID ?? "").isEmpty),
            (ProviderSettingName.appleKeyID, !(config.keyID ?? "").isEmpty),
            (ProviderSettingName.applePrivateKey, !(config.privateKey ?? "").isEmpty),
        ]
        let missing = present.filter { !$0.isSet }.map(\.name)
        if missing.count == present.count { return nil }
        guard missing.isEmpty else { throw .incompleteAppleConfiguration(missing: missing) }

        // Environment variables often carry a PEM's newlines as "\n".
        let pem = config.privateKey!.replacingOccurrences(of: "\\n", with: "\n")
        guard let key = try? ES256PrivateKey(pem: pem) else { throw .invalidApplePrivateKey }
        self.bundleIDs = Set(config.bundleIDs)
        self.teamID = config.teamID!
        self.keyID = config.keyID!
        self.privateKey = key
    }
}

/// The environment variable names of provider settings, for error messages.
enum ProviderSettingName {
    static let googleClientIDs = "GOOGLE_CLIENT_IDS"
    static let appleBundleIDs = "APPLE_BUNDLE_IDS"
    static let appleTeamID = "APPLE_TEAM_ID"
    static let appleKeyID = "APPLE_KEY_ID"
    static let applePrivateKey = "APPLE_PRIVATE_KEY"
}
