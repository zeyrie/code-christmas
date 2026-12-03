//
//  Devices.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import Logging
import PostgresNIO
import SantaAPI

/// Push devices (spec §9): one push token per session.
struct Devices: Sendable {
    let postgres: PostgresClient
    let store: DeviceStore
    let timeSource: any TimeSource
    let logger: Logger

    static let tokenLengths = 1...4096
    static let maximumAppVersionLength = 32

    /// `PUT /devices`: links the push token to the caller's session, replacing the session's
    /// previous one. A token another session had moves here. The token is deleted when the
    /// session ends.
    ///
    /// - Throws: `APIError(.validationFailed)` for a token of the wrong length or a long app version.
    func register(_ registration: Components.Schemas.DeviceRegistration, userID: UUID, sessionID: UUID) async throws {
        var errors = FieldErrors()
        let token = GroupRules.trimmed(registration.token)
        if !Self.tokenLengths.contains(token.count) { errors.add(DeviceField.token, FieldErrorMessage.deviceToken) }
        let appVersion = registration.appVersion.map(GroupRules.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        if let appVersion, appVersion.count > Self.maximumAppVersionLength {
            errors.add(DeviceField.appVersion, FieldErrorMessage.appVersion)
        }
        try errors.check()
        let platform: StoredDevice.Platform = switch registration.platform {
        case .ios: .ios
        case .android: .android
        }
        try await store.register(
            userID: userID, sessionID: sessionID, platform: platform, token: token, appVersion: appVersion,
            at: timeSource.now, on: postgres
        )
        logger.info(LogMessage.deviceRegistered, metadata: [LogKey.platform: .string(platform.rawValue)])
    }
}

enum DeviceField {
    static let token = "token"
    static let appVersion = "appVersion"
}
