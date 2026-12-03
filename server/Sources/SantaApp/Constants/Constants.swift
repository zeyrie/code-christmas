//
//  Constants.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
import Logging

/// Values fixed by the API contract (`api/openapi.yaml`, spec §10).
enum APIContract {
    /// Every API route lives under this path.
    static let basePath = "/v1"

    /// `basePath` as the server URL the generated handlers are registered under.
    /// A relative path is always a valid URL, so the force unwrap can't fail.
    static let baseURL = URL(string: basePath)!

    /// Media type of every request and success response body (spec §10: JSON only).
    static let jsonMediaType = "application/json"

    /// RFC 9457 problem responses.
    enum Problem {
        static let mediaType = "application/problem+json"
        /// RFC 9457 §4.2.1: the problem has no extra semantics beyond its HTTP status.
        static let defaultType = "about:blank"
    }
}

/// Values that identify this server process.
enum ServerConstants {
    static let loggerLabel = "santa-server"
}

/// Database names owned by the server.
enum DatabaseConstants {
    /// Table where the migrations runner records which migrations have been applied.
    static let migrationTableName = "schema_migrations"
}

/// Fixed log messages. Variable details go in metadata (`LogKey`), not in the message, so
/// lines can be searched and counted by message.
enum LogMessage {
    // server
    static let configured: Logger.Message = "Server configured"
    static let serverStopped: Logger.Message = "Server stopped by an error; exiting for the orchestrator to restart it"
    static let emailLogMode: Logger.Message =
        "EMAIL_SENDER is log: emails, with their links and codes, are written to the log instead of sent. Never use this in production."
    static let smtpUnencrypted: Logger.Message =
        "SMTP_SECURITY is none: email travels to the SMTP server unencrypted. Test mailboxes only."
    // http
    static let request: Logger.Message = "Request"
    static let unhandledError: Logger.Message = "Unhandled error"
    static let requestFailed: Logger.Message = "Request failed"
    // auth
    static let accessTokenRejected: Logger.Message = "Access token rejected"
    static let sessionCheckFailed: Logger.Message = "Session check failed"
    static let onboardingRequired: Logger.Message = "Request blocked until onboarding is finished"
    // sessions
    static let sessionCreated: Logger.Message = "Session created"
    static let refreshTokenRotated: Logger.Message = "Refresh token rotated"
    static let refreshTokenReused: Logger.Message = "Refresh token reused: session revoked"
    static let refreshRejected: Logger.Message = "Refresh rejected"
    static let suspendedRefresh: Logger.Message = "Refresh by a suspended user: all their sessions revoked"
    static let sessionRevoked: Logger.Message = "Session revoked"
    // accounts
    static let signedIn: Logger.Message = "Signed in"
    static let suspendedSignIn: Logger.Message = "Sign-in refused: account suspended"
    static let resolutionRetried: Logger.Message = "Account resolution retried after a concurrent sign-in"
    // email
    static let magicLinkSent: Logger.Message = "Magic link sent"
    static let magicLinkRateLimited: Logger.Message = "Magic link start rate limited"
    static let magicLinkRedeemed: Logger.Message = "Magic link redeemed"
    static let magicLinkRejected: Logger.Message = "Magic link rejected"
    static let magicLinkBurned: Logger.Message = "Magic link challenge burned after too many wrong codes"
    static let emailLogged: Logger.Message = "Email written to the log instead of sent"
    static let emailSent: Logger.Message = "Email accepted for delivery"
    static let emailFailed: Logger.Message = "Email not accepted for delivery"
    static let emailRetried: Logger.Message = "Email not accepted yet; trying again"
    // providers
    static let providersNotConfigured: Logger.Message = "Sign-in providers not configured; their endpoints answer 501"
    static let providerNotConfigured: Logger.Message = "Sign-in refused: provider not configured"
    static let providerTokenRejected: Logger.Message = "Provider ID token rejected"
    static let providerKeysFetched: Logger.Message = "Provider keys fetched"
    static let providerKeysUnavailable: Logger.Message = "Provider keys could not be fetched"
    static let providerKeysStale: Logger.Message = "Provider keys could not be refreshed; using the cached ones"
    static let appleTokenStored: Logger.Message = "Apple refresh token stored"
    static let appleExchangeFailed: Logger.Message = "Apple authorization code exchange failed; signed in without a revocation token"
    // groups
    static let groupCreated: Logger.Message = "Group created"
    static let groupUpdated: Logger.Message = "Group updated"
    static let groupDeleted: Logger.Message = "Group deleted"
    static let inviteCodeRotated: Logger.Message = "Invite code rotated"
    static let inviteCodeCollision: Logger.Message = "New invite code was taken; trying another"
    static let inviteLookupFailed: Logger.Message = "Invite code not found"
    static let inviteLookupRateLimited: Logger.Message = "Invite lookups rate limited"
    static let memberJoined: Logger.Message = "Member joined"
    static let memberLeft: Logger.Message = "Member left"
    static let memberRemoved: Logger.Message = "Member removed by the organizer"
    static let secretNameChanged: Logger.Message = "Secret name changed"
    static let wishlistItemAdded: Logger.Message = "Wishlist item added"
    static let wishlistItemReplaced: Logger.Message = "Wishlist item replaced"
    static let wishlistItemDeleted: Logger.Message = "Wishlist item deleted"
    static let wishlistReminderSent: Logger.Message = "Wishlist reminder requested"
    static let exclusionsReplaced: Logger.Message = "Exclusions replaced"
    static let groupDrawn: Logger.Message = "Group drawn"
    static let drawReset: Logger.Message = "Draw reset"
    static let drawRepaired: Logger.Message = "Draw repaired after a member left"
    static let joinRequested: Logger.Message = "Join request created"
    static let joinRequestDeclined: Logger.Message = "Join request declined"
    static let joinRequestApproved: Logger.Message = "Join request approved"
    static let requestRateLimited: Logger.Message = "Too many requests from one user"

    // account deletion
    static let accountDeleted: Logger.Message = "Account deleted"
    static let appleRevoked: Logger.Message = "Apple link revoked"
    static let appleTokenAlreadyInvalid: Logger.Message = "Apple token already invalid: nothing to revoke"
    static let appleRevocationFailed: Logger.Message = "Apple revocation failed, will retry"
    static let appleRevocationOverdue: Logger.Message = "Apple revocation still failing after 7 days: needs the operator"
    // notifications
    static let deviceRegistered: Logger.Message = "Push device registered"
    static let notificationNotQueued: Logger.Message = "Notification could not be queued"
    static let notificationDropped: Logger.Message = "Notification dropped: nobody it's for any more"
    static let notificationDelivered: Logger.Message = "Notification delivered"
    static let pushLogged: Logger.Message = "Push notification written to the log instead of sent"
    static let pushPlatformUnconfigured: Logger.Message = "Push notification skipped: the platform's service isn't configured"
    static let pushTokenForgotten: Logger.Message = "Push token rejected as invalid, forgotten"
    static let pushFailed: Logger.Message = "Push notification not delivered"
    static let pushNotConfigured: Logger.Message =
        "Push services not configured: notifications are written to the log instead of sent."
    // users
    static let profileUpdated: Logger.Message = "Profile updated"
    static let profileUpdateRejected: Logger.Message = "Profile update rejected"
}

/// Human-readable `detail` text for problem responses.
enum ErrorDetail {
    static let notImplemented = "This endpoint is not built yet."
    static let appleNotConfigured = "Sign in with Apple isn't configured on this server."
    static let googleNotConfigured = "Sign in with Google isn't configured on this server."
}

/// Messages for `validation_failed` field errors.
enum FieldErrorMessage {
    static let displayNameLength = "Must be 1 to 100 characters after trimming."
    static let termsVersion = "Must be the current terms version."
    static let email = "Must be an email address."
    static let code = "Must be 6 digits."
    static let verifyShape = "Send either token, or email and code."
    static let groupName = "Must be 1 to 80 characters after trimming."
    static let groupDescription = "Must be at most 1000 characters."
    static let budgetAmount = "Must be zero or more."
    static let budgetCurrency = "Must be an ISO 4217 currency code, such as EUR."
    static let exchangeDateFormat = "Must be a date written YYYY-MM-DD."
    static let exchangeDatePast = "Can't be in the past."
    static let secretName = "Must be 1 to 30 characters after trimming."
    static let suggestionCount = "Must be 1 to 10."
    static let exclusionNotMembers = "Both people must be members of the group."
    static let exclusionSelf = "A member can't be excluded from themselves."

    static func tooManyExclusions(_ maximum: Int) -> String { "At most \(maximum) pairs." }
    static let modeRequired = "Required for a drawn group: insert or redraw."
    static let modeUnwanted = "Only for drawn groups; leave it out for an open group."
    static let excludedUserNotMember = "Must be a current member of the group."
    static let deviceToken = "Must be 1 to 4096 characters."
    static let appVersion = "At most 32 characters."

    static func tooManyExcludedUsers(_ maximum: Int) -> String { "At most \(maximum) members." }
    static let secretNameNotUsed = "This group doesn't use secret names."
    static let clearAndSet = "Can't both set and clear the same field."
    static let wishlistTitle = "Must be 1 to 200 characters after trimming."
    static let wishlistURL = "Must be an http or https link of at most 2000 characters."
    static let wishlistNote = "Must be at most 500 characters."
}
