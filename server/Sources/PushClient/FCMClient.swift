//
//  FCMClient.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

public import AsyncHTTPClient
public import Foundation
public import JWTKit
import NIOCore
import NIOHTTP1

/// Where and as whom to send through Firebase Cloud Messaging (HTTP v1 API).
public struct FCMConfiguration: Sendable {
    public var projectID: String
    /// The service account's `client_email`.
    public var clientEmail: String
    public var privateKey: Insecure.RSA.PrivateKey
    /// Where access tokens come from (the service account's `token_uri`).
    public var tokenURL: String
    /// The messaging API's address, or a test server.
    public var baseURL: String

    public static let defaultTokenURL = "https://oauth2.googleapis.com/token"
    public static let defaultBaseURL = "https://fcm.googleapis.com"

    public init(
        projectID: String,
        clientEmail: String,
        privateKey: Insecure.RSA.PrivateKey,
        tokenURL: String = Self.defaultTokenURL,
        baseURL: String = Self.defaultBaseURL
    ) {
        self.projectID = projectID
        self.clientEmail = clientEmail
        self.privateKey = privateKey
        self.tokenURL = tokenURL
        self.baseURL = baseURL
    }

    /// From a service account key file, as downloaded from the Firebase console.
    ///
    /// - Throws: `PushError.invalidCredentials` for a file that isn't one.
    public init(serviceAccount json: Data, baseURL: String = Self.defaultBaseURL) throws(PushError) {
        struct ServiceAccount: Decodable {
            let project_id: String
            let client_email: String
            let private_key: String
            let token_uri: String?
        }
        guard let account = try? JSONDecoder().decode(ServiceAccount.self, from: json),
              let key = try? Insecure.RSA.PrivateKey(pem: account.private_key)
        else { throw .invalidCredentials }
        self.init(
            projectID: account.project_id, clientEmail: account.client_email, privateKey: key,
            tokenURL: account.token_uri ?? Self.defaultTokenURL, baseURL: baseURL
        )
    }
}

/// Sends notifications through FCM, signed in with an OAuth access token that a service
/// account's RS256 assertion is exchanged for, reused until a minute before it expires.
public actor FCMClient {
    public let configuration: FCMConfiguration
    let httpClient: HTTPClient
    let now: @Sendable () -> Date
    private var accessToken: (value: String, expiresAt: Date)?

    static let scope = "https://www.googleapis.com/auth/firebase.messaging"
    static let grantType = "urn:ietf:params:oauth:grant-type:jwt-bearer"
    static let assertionLifetime: TimeInterval = 3600
    static let renewalMargin: TimeInterval = 60
    static let timeout: TimeAmount = .seconds(10)
    /// The FCM error codes that mean the device token will never work again. FCM also says
    /// `INVALID_ARGUMENT` for a malformed message, but ours are always well formed.
    static let invalidTokenCodes: Set<String> = ["UNREGISTERED", "INVALID_ARGUMENT"]
    static let notFound = 404
    static let unauthorized = 401

    enum Field {
        static let grantType = "grant_type"
        static let assertion = "assertion"
        static let contentType = "content-type"
        static let authorization = "authorization"
        static let form = "application/x-www-form-urlencoded"
        static let json = "application/json"
        static let bearer = "Bearer "
    }

    public init(
        configuration: FCMConfiguration,
        httpClient: HTTPClient = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.httpClient = httpClient
        self.now = now
    }

    /// Sends `message` to the device with `deviceToken`.
    ///
    /// - Throws: `PushError.rejected` for anything but delivery or a dead token,
    ///   `.authenticationFailed` if no access token could be had; network errors as they are.
    public func send(_ message: PushMessage, to deviceToken: String) async throws -> PushResult {
        var request = HTTPClientRequest(url: "\(configuration.baseURL)/v1/projects/\(configuration.projectID)/messages:send")
        request.method = .POST
        request.headers.add(name: Field.authorization, value: Field.bearer + (try await currentAccessToken()))
        request.headers.add(name: Field.contentType, value: Field.json)
        request.body = .bytes(ByteBuffer(bytes: try Self.payload(message, to: deviceToken)))

        let response = try await httpClient.execute(request, timeout: Self.timeout)
        if response.status == .ok { return .delivered }
        let status = Int(response.status.code)
        let codes = Self.errorCodes(in: try await response.body.collect(upTo: 64 * 1024))
        if status == Self.notFound || !codes.isDisjoint(with: Self.invalidTokenCodes) { return .invalidToken }
        if status == Self.unauthorized { accessToken = nil }
        throw PushError.rejected(status: status, reason: codes.sorted().first)
    }

    /// The v1 `message`: the localized body for Android, and the data.
    static func payload(_ message: PushMessage, to deviceToken: String) throws -> Data {
        let body: [String: Any] = [Payload.message: [
            Payload.token: deviceToken,
            Payload.android: [Payload.notification: [Payload.bodyLocKey: message.key, Payload.bodyLocArgs: message.arguments]],
            Payload.data: message.data,
        ]]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    enum Payload {
        static let message = "message"
        static let token = "token"
        static let android = "android"
        static let notification = "notification"
        static let bodyLocKey = "body_loc_key"
        static let bodyLocArgs = "body_loc_args"
        static let data = "data"
    }

    /// Every error code an FCM error body names: its `status` and each detail's `errorCode`.
    static func errorCodes(in body: ByteBuffer) -> Set<String> {
        struct ErrorBody: Decodable {
            struct Inner: Decodable {
                struct Detail: Decodable { let errorCode: String? }
                let status: String?
                let details: [Detail]?
            }
            let error: Inner
        }
        guard let error = try? JSONDecoder().decode(ErrorBody.self, from: Data(body.readableBytesView)).error else { return [] }
        return Set([error.status].compactMap { $0 } + (error.details ?? []).compactMap(\.errorCode))
    }

    /// The current access token, or a new one when it's about to expire.
    func currentAccessToken() async throws -> String {
        let current = now()
        if let accessToken, current < accessToken.expiresAt.addingTimeInterval(-Self.renewalMargin) { return accessToken.value }

        let issuedAt = Date(timeIntervalSince1970: current.timeIntervalSince1970.rounded(.down))
        let keys = await JWTKeyCollection().add(rsa: configuration.privateKey, digestAlgorithm: .sha256)
        let assertion = try await keys.sign(AssertionClaims(
            iss: IssuerClaim(value: configuration.clientEmail),
            scope: Self.scope,
            aud: AudienceClaim(value: [configuration.tokenURL]),
            iat: IssuedAtClaim(value: issuedAt),
            exp: ExpirationClaim(value: issuedAt.addingTimeInterval(Self.assertionLifetime))
        ))
        var request = HTTPClientRequest(url: configuration.tokenURL)
        request.method = .POST
        request.headers.add(name: Field.contentType, value: Field.form)
        request.body = .bytes(ByteBuffer(string: Self.form([Field.grantType: Self.grantType, Field.assertion: assertion])))
        let response = try await httpClient.execute(request, timeout: Self.timeout)
        let body = try await response.body.collect(upTo: 64 * 1024)
        struct TokenResponse: Decodable {
            let access_token: String
            let expires_in: Int
        }
        guard response.status == .ok, let token = try? JSONDecoder().decode(TokenResponse.self, from: Data(body.readableBytesView)) else {
            throw PushError.authenticationFailed(status: Int(response.status.code))
        }
        accessToken = (token.access_token, current.addingTimeInterval(TimeInterval(token.expires_in)))
        return token.access_token
    }

    /// `application/x-www-form-urlencoded`, keys in a stable order.
    static func form(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&")
    }

    struct AssertionClaims: JWTPayload {
        let iss: IssuerClaim
        let scope: String
        let aud: AudienceClaim
        let iat: IssuedAtClaim
        let exp: ExpirationClaim

        func verify(using algorithm: some JWTAlgorithm) async throws {}
    }
}
