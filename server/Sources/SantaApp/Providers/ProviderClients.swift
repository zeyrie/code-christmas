//
//  ProviderClients.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

/// The network clients sign-in providers use. The server calls Apple and Google; tests pass
/// their own, so no test needs the network or real credentials (plan S4).
public struct ProviderClients: Sendable {
    public let keys: any KeysFetcher
    public let appleTokens: (any AppleTokenExchanger)?
    /// Revokes Apple tokens on account deletion (spec §3.3).
    public let appleRevocations: (any AppleTokenRevoker)?

    public init(keys: any KeysFetcher, appleTokens: (any AppleTokenExchanger)?, appleRevocations: (any AppleTokenRevoker)? = nil) {
        self.keys = keys
        self.appleTokens = appleTokens
        self.appleRevocations = appleRevocations
    }
}
