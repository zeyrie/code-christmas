//
//  Users.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// The profile fields of a user (spec §3.1).
struct UserProfile: Sendable, Equatable {
    let id: UUID
    let displayName: String?
    let email: String?
    let acceptedTermsVersion: Int?

    /// Onboarding is done once the user has a display name and has accepted the current
    /// terms (spec §3.2).
    func needsOnboarding(currentTermsVersion: Int) -> Bool {
        displayName == nil || acceptedTermsVersion != currentTermsVersion
    }
}

/// Rules for profile fields (spec §3.2).
enum ProfileRules {
    static let displayNameLengths = 1...100

    /// Trims whitespace. Returns nil if nothing is left.
    static func trimmedDisplayName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A name from Apple or Google: trimmed, and cut to the maximum length.
    static func providerDisplayName(_ name: String?) -> String? {
        name.flatMap(trimmedDisplayName).map { String($0.prefix(displayNameLengths.upperBound)) }
    }

    /// Emails are compared trimmed and lowercased; no provider-specific rewriting (spec §4.4).
    static func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// The rules for reading and changing a user's own profile. Storage is `UserStore` and
/// `IdentityStore`.
struct Users: Sendable {
    let postgres: PostgresClient
    let userStore: UserStore
    let identityStore: IdentityStore
    let currentTermsVersion: Int
    let logger: Logger

    /// `PATCH /me` (spec §3.2, §10): only the fields sent change, and nothing is saved unless
    /// every field sent is valid. `acceptedTermsVersion` must be the current version.
    ///
    /// - Throws: `APIError(.validationFailed)` listing each bad field, or
    ///   `APIError(.unauthenticated)` if the user was deleted meanwhile.
    func update(userID: UUID, with request: Components.Schemas.UpdateMeRequest) async throws -> UserProfile {
        typealias Field = Components.Schemas.UpdateMeRequest.CodingKeys
        var errors: [Components.Schemas.FieldError] = []

        var displayName: String?
        if let sent = request.displayName {
            displayName = ProfileRules.trimmedDisplayName(sent)
            if !ProfileRules.displayNameLengths.contains(displayName?.count ?? 0) {
                errors.append(.init(field: Field.displayName.rawValue, message: FieldErrorMessage.displayNameLength))
            }
        }
        if let sent = request.acceptedTermsVersion, sent != currentTermsVersion {
            errors.append(.init(field: Field.acceptedTermsVersion.rawValue, message: FieldErrorMessage.termsVersion))
        }
        guard errors.isEmpty else {
            logger.debug(LogMessage.profileUpdateRejected, metadata: [
                LogKey.userID: .string(userID.wire), LogKey.fields: .array(errors.map { .string($0.field) }),
            ])
            throw APIError(.validationFailed, fieldErrors: errors)
        }

        guard let updated = try await userStore.updateProfile(
            userID: userID,
            displayName: displayName,
            acceptedTermsVersion: request.acceptedTermsVersion,
            on: postgres
        ) else { throw APIError(.unauthenticated) }
        // Which fields changed, never their values.
        let changed = [
            request.displayName.map { _ in Field.displayName.rawValue },
            request.acceptedTermsVersion.map { _ in Field.acceptedTermsVersion.rawValue },
        ].compactMap { $0 }
        logger.info(LogMessage.profileUpdated, metadata: [
            LogKey.userID: .string(userID.wire), LogKey.fields: .array(changed.map { .string($0) }),
        ])
        return updated.profile
    }

    /// The `Me` representation of a profile.
    func me(_ profile: UserProfile) async throws -> Components.Schemas.Me {
        Components.Schemas.Me(
            id: profile.id.wire,
            displayName: profile.displayName,
            email: profile.email,
            acceptedTermsVersion: profile.acceptedTermsVersion,
            currentTermsVersion: currentTermsVersion,
            needsOnboarding: profile.needsOnboarding(currentTermsVersion: currentTermsVersion),
            providers: try await identityStore.providers(userID: profile.id, on: postgres)
        )
    }
}
