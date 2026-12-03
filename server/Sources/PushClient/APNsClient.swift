//
//  APNsClient.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

public import AsyncHTTPClient
public import Foundation
public import JWTKit
import NIOCore
import NIOHTTP1

/// Where and as whom to send to Apple's push service.
public struct APNsConfiguration: Sendable {
    public enum Environment: String, Sendable, CaseIterable {
        case production
        case sandbox

        public var baseURL: String {
            switch self {
            case .production: "https://api.push.apple.com"
            case .sandbox: "https://api.sandbox.push.apple.com"
            }
        }
    }

    public var teamID: String
    /// The ID of the `.p8` key.
    public var keyID: String
    public var privateKey: ES256PrivateKey
    /// The app's bundle ID.
    public var topic: String
    /// The service's address: `Environment.baseURL`, or a test server.
    public var baseURL: String

    public init(teamID: String, keyID: String, privateKey: ES256PrivateKey, topic: String, environment: Environment) {
        self.init(teamID: teamID, keyID: keyID, privateKey: privateKey, topic: topic, baseURL: environment.baseURL)
    }

    public init(teamID: String, keyID: String, privateKey: ES256PrivateKey, topic: String, baseURL: String) {
        self.teamID = teamID
        self.keyID = keyID
        self.privateKey = privateKey
        self.topic = topic
        self.baseURL = baseURL
    }
}

/// Sends alerts through APNs over HTTP/2, signed with a provider token (an ES256 JWT) that's
/// reused for 50 minutes: Apple refuses tokens older than an hour and throttles new ones.
public actor APNsClient {
    public let configuration: APNsConfiguration
    let httpClient: HTTPClient
    let now: @Sendable () -> Date
    private var token: (value: String, issuedAt: Date)?

    static let tokenLifetime: TimeInterval = 50 * 60
    static let timeout: TimeAmount = .seconds(10)
    /// The reasons APNs gives for a token that will never work again.
    static let invalidTokenReasons: Set<String> = ["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered"]
    /// The reasons that mean our provider token is no good, so the next send makes a new one.
    static let providerTokenReasons: Set<String> = ["ExpiredProviderToken", "InvalidProviderToken"]

    enum Header {
        static let authorization = "authorization"
        static let topic = "apns-topic"
        static let pushType = "apns-push-type"
        static let priority = "apns-priority"
        static let contentType = "content-type"
        static let alert = "alert"
        static let immediately = "10"
        static let json = "application/json"
        static let bearer = "bearer "
    }

    static let devicePath = "/3/device/"
    static let goneStatus = 410

    public init(
        configuration: APNsConfiguration,
        httpClient: HTTPClient = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.httpClient = httpClient
        self.now = now
    }

    /// Sends `message` to the device with `deviceToken` (hex).
    ///
    /// - Throws: `PushError.rejected` for anything but delivery or a dead token; network errors as they are.
    public func send(_ message: PushMessage, to deviceToken: String) async throws -> PushResult {
        var request = HTTPClientRequest(url: configuration.baseURL + Self.devicePath + deviceToken)
        request.method = .POST
        request.headers.add(name: Header.authorization, value: Header.bearer + (try await providerToken()))
        request.headers.add(name: Header.topic, value: configuration.topic)
        request.headers.add(name: Header.pushType, value: Header.alert)
        request.headers.add(name: Header.priority, value: Header.immediately)
        request.headers.add(name: Header.contentType, value: Header.json)
        request.body = .bytes(ByteBuffer(bytes: try Self.payload(message)))

        let response = try await httpClient.execute(request, timeout: Self.timeout)
        if response.status == .ok { return .delivered }
        let reason = Self.reason(in: try await response.body.collect(upTo: 64 * 1024))
        if Int(response.status.code) == Self.goneStatus || reason.map(Self.invalidTokenReasons.contains) == true {
            return .invalidToken
        }
        if let reason, Self.providerTokenReasons.contains(reason) { token = nil }
        throw PushError.rejected(status: Int(response.status.code), reason: reason)
    }

    /// The body APNs expects: the alert in `aps`, the data beside it.
    static func payload(_ message: PushMessage) throws -> Data {
        var body: [String: Any] = message.data
        body[Payload.aps] = [
            Payload.alert: [Payload.locKey: message.key, Payload.locArgs: message.arguments],
            Payload.sound: Payload.defaultSound,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    enum Payload {
        static let aps = "aps"
        static let alert = "alert"
        static let locKey = "loc-key"
        static let locArgs = "loc-args"
        static let sound = "sound"
        static let defaultSound = "default"
    }

    /// The `reason` of an APNs error body, if it has one.
    static func reason(in body: ByteBuffer) -> String? {
        struct ErrorBody: Decodable { let reason: String }
        return try? JSONDecoder().decode(ErrorBody.self, from: Data(body.readableBytesView)).reason
    }

    /// The current provider token, or a new one once it's 50 minutes old.
    func providerToken() async throws -> String {
        let current = now()
        if let token, current.timeIntervalSince(token.issuedAt) < Self.tokenLifetime { return token.value }
        let issuedAt = Date(timeIntervalSince1970: current.timeIntervalSince1970.rounded(.down))
        let keys = await JWTKeyCollection().add(ecdsa: configuration.privateKey, kid: JWKIdentifier(string: configuration.keyID))
        let value = try await keys.sign(
            ProviderClaims(iss: IssuerClaim(value: configuration.teamID), iat: IssuedAtClaim(value: issuedAt)),
            kid: JWKIdentifier(string: configuration.keyID)
        )
        token = (value, issuedAt)
        return value
    }

    struct ProviderClaims: JWTPayload {
        let iss: IssuerClaim
        let iat: IssuedAtClaim

        func verify(using algorithm: some JWTAlgorithm) async throws {}
    }
}
