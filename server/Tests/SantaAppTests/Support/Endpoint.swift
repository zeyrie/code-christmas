//
//  Endpoint.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

@testable import SantaApp

/// Request paths used by tests, built from the contract's base path.
/// Paths match `api/openapi.yaml`; add one here when a test needs it.
enum Endpoint {
    static let health = path("/health")
    static let me = path("/me")
    static let googleSignIn = path("/auth/google")
    /// A path that no route matches.
    static let unknown = path("/does-not-exist")

    static func path(_ relative: String) -> String {
        APIContract.basePath + relative
    }
}
