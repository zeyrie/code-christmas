//
//  IdentityTokenClaims.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import JWTKit

/// The claims of a Sign in with Apple identity token that we use (spec §4.2). Checked by
/// `ProviderSignIn` against the server's clock, not here.
struct AppleIDTokenClaims: JWTPayload {
    let iss: IssuerClaim
    let aud: AudienceClaim
    let exp: ExpirationClaim
    let sub: SubjectClaim
    let nonce: String?
    let email: String?
    /// Apple sends this as a boolean or as the string "true".
    let emailVerified: BoolClaim?

    enum CodingKeys: String, CodingKey {
        case iss, aud, exp, sub, nonce, email
        case emailVerified = "email_verified"
    }

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}

/// The claims of a Google ID token that we use (spec §4.3).
struct GoogleIDTokenClaims: JWTPayload {
    let iss: IssuerClaim
    let aud: AudienceClaim
    let exp: ExpirationClaim
    let sub: SubjectClaim
    let email: String?
    let emailVerified: BoolClaim?
    let name: String?

    enum CodingKeys: String, CodingKey {
        case iss, aud, exp, sub, email, name
        case emailVerified = "email_verified"
    }

    func verify(using algorithm: some JWTAlgorithm) async throws {}
}
