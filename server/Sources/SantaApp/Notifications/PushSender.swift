//
//  PushSender.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import JWTKit
import Logging
import PushClient

/// Delivers one push notification to one device.
protocol PushSender: Sendable {
    func send(_ message: PushMessage, to device: StoredDevice) async throws -> PushResult
}

/// Writes each notification's key and platform to the log instead of sending it, when no push
/// service is configured. Never the token, nor the arguments, which carry names.
struct LogPushSender: PushSender {
    let logger: Logger

    func send(_ message: PushMessage, to device: StoredDevice) async throws -> PushResult {
        logger.info(LogMessage.pushLogged, metadata: [
            LogKey.messageKey: .string(message.key), LogKey.platform: .string(device.platform.rawValue),
        ])
        return .delivered
    }
}

/// Sends through APNs to iOS devices and FCM to Android ones. A platform whose service isn't
/// configured is skipped, and logged.
struct LivePushSender: PushSender {
    let apns: APNsClient?
    let fcm: FCMClient?
    let logger: Logger

    func send(_ message: PushMessage, to device: StoredDevice) async throws -> PushResult {
        switch device.platform {
        case .ios:
            if let apns { return try await apns.send(message, to: device.token) }
        case .android:
            if let fcm { return try await fcm.send(message, to: device.token) }
        }
        logger.warning(LogMessage.pushPlatformUnconfigured, metadata: [LogKey.platform: .string(device.platform.rawValue)])
        return .delivered
    }
}

/// The push services the configuration turns on, checked at startup.
struct PushSettings: Sendable {
    let apns: APNsConfiguration?
    let fcm: FCMConfiguration?

    var isConfigured: Bool { apns != nil || fcm != nil }

    /// - Throws: `ConfigurationError` for partly configured APNs, a bad key or environment,
    ///   or a service account file that isn't one.
    init(_ config: AppConfig.Push) throws(ConfigurationError) {
        let present = [
            (PushSettingName.apnsTeamID, config.apnsTeamID),
            (PushSettingName.apnsKeyID, config.apnsKeyID),
            (PushSettingName.apnsPrivateKey, config.apnsPrivateKey),
            (PushSettingName.apnsTopic, config.apnsTopic),
        ]
        let missing = present.filter { ($0.1 ?? "").isEmpty }.map(\.0)
        if missing.count == present.count {
            apns = nil
        } else {
            guard missing.isEmpty else { throw .incompleteAPNsConfiguration(missing: missing) }
            guard let environment = APNsConfiguration.Environment(rawValue: config.apnsEnvironment) else {
                throw .invalidAPNsEnvironment(config.apnsEnvironment)
            }
            // Environment variables often carry a PEM's newlines as "\n".
            let pem = config.apnsPrivateKey!.replacingOccurrences(of: "\\n", with: "\n")
            guard let key = try? ES256PrivateKey(pem: pem) else { throw .invalidAPNsPrivateKey }
            apns = APNsConfiguration(
                teamID: config.apnsTeamID!, keyID: config.apnsKeyID!, privateKey: key, topic: config.apnsTopic!, environment: environment
            )
        }
        if let account = config.fcmServiceAccount, !account.isEmpty {
            guard let fcm = try? FCMConfiguration(serviceAccount: Data(account.utf8)) else { throw .invalidFCMServiceAccount }
            self.fcm = fcm
        } else {
            fcm = nil
        }
    }
}

/// The environment variable names of push settings, for error messages.
enum PushSettingName {
    static let apnsTeamID = "PUSH_APNS_TEAM_ID"
    static let apnsKeyID = "PUSH_APNS_KEY_ID"
    static let apnsPrivateKey = "PUSH_APNS_PRIVATE_KEY"
    static let apnsTopic = "PUSH_APNS_TOPIC"
}
