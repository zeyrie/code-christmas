//
//  FakeProviders.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import JWTKit
import SantaApp
import Synchronization

/// Stands in for Apple's and Google's key endpoints: signs ID tokens with its own keys and
/// serves them as JWKS. Keys can be rotated, fetches counted, and outages simulated.
final class FakeProviderKeys: KeysFetcher {
    struct State {
        var keys: [(kid: String, key: ES256PrivateKey)] = []
        var fetches: [String] = []
        var failing = false
        var maxAge: TimeInterval? = 3600
    }

    private let state = Mutex(State())

    init() {
        addKey(kid: "key-1")
    }

    /// Adds a key that will be served from the next fetch on.
    func addKey(kid: String) {
        let key = ES256PrivateKey()
        state.withLock { $0.keys.append((kid, key)) }
    }

    /// Stops serving every key but the newest.
    func dropAllButNewestKey() {
        state.withLock { $0.keys = [$0.keys.last!] }
    }

    func setFailing(_ failing: Bool) { state.withLock { $0.failing = failing } }
    func setMaxAge(_ maxAge: TimeInterval?) { state.withLock { $0.maxAge = maxAge } }
    var fetchCount: Int { state.withLock { $0.fetches.count } }
    var fetchedURLs: [String] { state.withLock { $0.fetches } }
    var newestKeyID: String { state.withLock { $0.keys.last!.kid } }

    func fetchKeys(from url: String) async throws -> FetchedKeys {
        try state.withLock { state in
            state.fetches.append(url)
            if state.failing { throw Outage() }
            let jwks = state.keys.map { kid, key in
                let (x, y) = key.publicKey.parameters!
                return #"{"kty":"EC","crv":"P-256","alg":"ES256","use":"sig","kid":"\#(kid)","x":"\#(x)","y":"\#(y)"}"#
            }
            return FetchedKeys(json: #"{"keys":[\#(jwks.joined(separator: ","))]}"#, maxAge: state.maxAge)
        }
    }

    struct Outage: Error {}

    /// A token with `claims`, signed with the key `kid` (the newest by default). A key that
    /// isn't served at all can be used by passing `unservedKey`.
    func token(_ claims: [String: Any], kid: String? = nil, unservedKey: ES256PrivateKey? = nil) async throws -> String {
        let (keyID, key) = state.withLock { state in
            let chosen = kid.flatMap { kid in state.keys.first { $0.kid == kid } } ?? state.keys.last!
            return (chosen.kid, unservedKey ?? chosen.key)
        }
        let keys = await JWTKeyCollection().add(ecdsa: key, kid: JWKIdentifier(string: keyID))
        return try await keys.sign(try RawClaims(claims), kid: JWKIdentifier(string: keyID))
    }

    /// Any JSON object as a JWT payload.
    struct RawClaims: JWTPayload {
        let json: AnyJSON

        init(_ object: [String: Any]) throws {
            json = try JSONDecoder().decode(AnyJSON.self, from: JSONSerialization.data(withJSONObject: object))
        }

        init(from decoder: any Decoder) throws { json = try AnyJSON(from: decoder) }

        func encode(to encoder: any Encoder) throws { try json.encode(to: encoder) }

        func verify(using algorithm: some JWTAlgorithm) async throws {}
    }
}

/// A JSON value that round-trips through Codable.
enum AnyJSON: Codable, Sendable {
    case string(String), number(Double), bool(Bool), array([AnyJSON]), object([String: AnyJSON]), null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AnyJSON].self) { self = .array(value) }
        else { self = .object(try container.decode([String: AnyJSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// Stands in for Apple's token endpoint.
final class FakeAppleTokens: AppleTokenExchanger {
    private let state = Mutex<(calls: [(code: String, clientID: String)], failing: Bool, issued: Int)>(([], false, 0))

    func setFailing(_ failing: Bool) { state.withLock { $0.failing = failing } }
    var calls: [(code: String, clientID: String)] { state.withLock { $0.calls } }

    func exchange(code: String, clientID: String) async throws -> String {
        try state.withLock { state in
            state.calls.append((code, clientID))
            if state.failing { throw FakeProviderKeys.Outage() }
            state.issued += 1
            return "apple-refresh-\(state.issued)-for-\(code)"
        }
    }
}

/// Settings and fakes for tests that sign in with Apple and Google.
enum TestProviders {
    static let googleClientIDs = ["ios-client.apps.googleusercontent.com", "server-client.apps.googleusercontent.com"]
    static let appleBundleID = "com.example.santa"
    static let appleTeamID = "TEAM123456"
    static let appleKeyID = "KEY1234567"
    static let applePrivateKey = ES256PrivateKey().pemRepresentation

    /// Turns both providers on.
    static func configure(_ config: inout AppConfig) {
        config.google.clientIDs = googleClientIDs
        config.apple.bundleIDs = [appleBundleID]
        config.apple.teamID = appleTeamID
        config.apple.keyID = appleKeyID
        config.apple.privateKey = applePrivateKey
    }
}
