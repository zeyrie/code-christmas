//
//  PushMessage.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

/// A notification, as a message key and arguments the app turns into text in the phone's
/// language (APNs `loc-key`/`loc-args`, FCM `body_loc_key`/`body_loc_args`), plus data for the
/// app to act on, such as which screen to open.
public struct PushMessage: Sendable, Equatable {
    public var key: String
    public var arguments: [String]
    /// Custom data. Keys mustn't be `aps`, which APNs reserves.
    public var data: [String: String]

    public init(key: String, arguments: [String] = [], data: [String: String] = [:]) {
        self.key = key
        self.arguments = arguments
        self.data = data
    }
}

/// What became of a notification.
public enum PushResult: Sendable, Equatable {
    case delivered
    /// The device token is no longer valid (the app was removed, or the token belongs to
    /// another app); it should be forgotten.
    case invalidToken
}

/// A notification the service refused for a reason other than the device token.
public enum PushError: Error, Sendable, Equatable {
    /// The service answered with this status and, when it gave one, its reason.
    case rejected(status: Int, reason: String?)
    /// Signing in to the service failed (FCM's OAuth token exchange).
    case authenticationFailed(status: Int)
    /// A credential that isn't one, such as a service account file without a key.
    case invalidCredentials
}
