//
//  ProviderKeys.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

public import Foundation
import JWTKit
import Logging

/// A provider's published signing keys (JWKS), as fetched.
public struct FetchedKeys: Sendable {
    public let json: String
    /// `Cache-Control: max-age`, if the response had one.
    public let maxAge: TimeInterval?

    public init(json: String, maxAge: TimeInterval?) {
        self.json = json
        self.maxAge = maxAge
    }
}

/// Fetches a JWKS document. The server uses `HTTPKeysFetcher`; tests serve their own keys.
public protocol KeysFetcher: Sendable {
    func fetchKeys(from url: String) async throws -> FetchedKeys
}

/// One provider's signing keys, cached (spec §4.3.1): kept for the response's `max-age` (an
/// hour without one), and fetched again early when a token names a key we don't have, but
/// at most once a minute, so made-up key IDs can't make us hammer the provider. If a refresh
/// fails while keys are cached, the cached keys stay in use.
actor ProviderKeys {
    let url: String
    let fetcher: any KeysFetcher
    let timeSource: any TimeSource
    let logger: Logger

    private var keys: JWTKeyCollection?
    /// The `kid`s of the keys in `keys`. Checked before verifying, because a key collection
    /// falls back to a default key for an unknown `kid`, which would hide that the provider
    /// has published a new key.
    private var keyIDs: Set<String> = []
    private var expiresAt: Date = .distantPast
    private var lastFetchAt: Date = .distantPast

    init(url: String, fetcher: any KeysFetcher, timeSource: any TimeSource, logger: Logger) {
        self.url = url
        self.fetcher = fetcher
        self.timeSource = timeSource
        self.logger = logger
    }

    /// Verifies `token`'s signature against the provider's keys and decodes its claims.
    /// Claims are checked by the caller.
    ///
    /// - Throws: `ProviderKeysError.unknownKey` if no key matches even after a refetch,
    ///   `.invalidSignature` if the signature is wrong or the token malformed, or
    ///   `.unavailable` if the keys can't be fetched.
    func verify<Claims: JWTPayload>(_ token: String, as _: Claims.Type) async throws(ProviderKeysError) -> Claims {
        let now = timeSource.now
        if keys == nil || now >= expiresAt {
            do {
                try await refresh(at: now)
            } catch where keys != nil {
                // The provider is briefly unreachable: keep using the keys we have, which it
                // rotates slowly, rather than refuse every sign-in.
                logger.warning(LogMessage.providerKeysStale, metadata: [LogKey.url: .string(url)])
            }
        }
        guard let keyID = AccessTokens.header(of: token)?.kid else { throw .unknownKey }
        if !keyIDs.contains(keyID) {
            guard now.timeIntervalSince(lastFetchAt) >= ProviderRules.minimumRefetchInterval else {
                throw .unknownKey
            }
            try await refresh(at: now)
            guard keyIDs.contains(keyID) else { throw .unknownKey }
        }
        do {
            return try await keys!.verify(token, as: Claims.self)
        } catch {
            throw .invalidSignature
        }
    }

    private func refresh(at now: Date) async throws(ProviderKeysError) {
        lastFetchAt = now
        do {
            let fetched = try await fetcher.fetchKeys(from: url)
            keys = try await JWTKeyCollection().add(jwksJSON: fetched.json)
            keyIDs = try Self.keyIDs(in: fetched.json)
            expiresAt = now.addingTimeInterval(fetched.maxAge ?? ProviderRules.defaultKeyLifetime)
            logger.debug(LogMessage.providerKeysFetched, metadata: [LogKey.url: .string(url)])
        } catch {
            logger.error(LogMessage.providerKeysUnavailable, metadata: [
                LogKey.url: .string(url), LogKey.error: "\(String(reflecting: error))",
            ])
            throw .unavailable
        }
    }
}

extension ProviderKeys {
    /// The `kid` of every key in a JWKS document.
    static func keyIDs(in json: String) throws -> Set<String> {
        struct Document: Decodable {
            struct Key: Decodable { let kid: String? }
            let keys: [Key]
        }
        return Set(try JSONDecoder().decode(Document.self, from: Data(json.utf8)).keys.compactMap(\.kid))
    }
}

enum ProviderKeysError: Error, Equatable {
    case unknownKey
    case invalidSignature
    case unavailable
}
