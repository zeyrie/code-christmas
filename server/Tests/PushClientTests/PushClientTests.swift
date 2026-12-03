//
//  PushClientTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import AsyncHTTPClient
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import JWTKit
import NIOCore
@testable import PushClient
import Synchronization
import Testing

/// The test keys (see Fixtures/README.md).
enum Fixtures {
    static let directory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")

    static func text(_ name: String) throws -> String {
        try String(contentsOf: directory.appending(path: name), encoding: .utf8)
    }

    static func apnsKey() throws -> ES256PrivateKey { try ES256PrivateKey(pem: try text("apns-test-key.p8")) }
    static func serviceAccount() throws -> Data { Data(try text("fcm-service-account.json").utf8) }
}

/// A clock tests move by hand.
final class TestNow: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: @Sendable () -> Date { { self.current.withLock { $0 } } }
    func advance(by interval: TimeInterval) { current.withLock { $0 += interval } }
}

/// What a fake service received.
final class Received: Sendable {
    struct Request: Sendable {
        let path: String
        let headers: HTTPFields
        let body: String
    }

    private let storage = Mutex<[Request]>([])
    var requests: [Request] { storage.withLock { $0 } }

    func record(_ request: inout Hummingbird.Request) async throws {
        let body = String(buffer: try await request.collectBody(upTo: 1024 * 1024))
        let entry = Request(path: request.uri.path, headers: request.headers, body: body)
        storage.withLock { $0.append(entry) }
    }
}

/// Answers from a queue, in order, then 200 with an empty object.
final class Replies: Sendable {
    private let queue: Mutex<[(HTTPResponse.Status, String)]>
    init(_ replies: [(HTTPResponse.Status, String)] = []) { queue = Mutex(replies) }
    func next() -> (HTTPResponse.Status, String) {
        queue.withLock { $0.isEmpty ? (.ok, "{}") : $0.removeFirst() }
    }
}

/// Runs a fake service whose routes record each request and reply from `replies`.
func withFakeService(
    paths: [String: Replies],
    _ body: @Sendable (_ base: String, _ received: Received) async throws -> Void
) async throws {
    let received = Received()
    let router = Router()
    for (path, replies) in paths {
        router.post(RouterPath(path)) { request, _ -> Response in
            var request = request
            try await received.record(&request)
            let (status, text) = replies.next()
            return Response(status: status, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(string: text)))
        }
    }
    try await Application(router: router).test(.live) { client in
        try await body("http://localhost:\(client.port!)", received)
    }
}

func json(_ text: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

@Suite("APNs client")
struct APNsClientTests {
    static let message = PushMessage(key: "draw_completed", arguments: ["Office party"], data: ["groupId": "g-1"])
    static let devicePath = "/3/device/:token"

    static func client(_ base: String, now: TestNow) throws -> APNsClient {
        APNsClient(
            configuration: APNsConfiguration(teamID: "TEAM123456", keyID: "KEY1234567", privateKey: try Fixtures.apnsKey(), topic: "com.example.santa", baseURL: base),
            now: now.now
        )
    }

    @Test("A notification goes to the device's path with a signed provider token, the app's topic and the localized alert")
    func send() async throws {
        let now = TestNow()
        try await withFakeService(paths: [Self.devicePath: Replies()]) { base, received in
            let result = try await Self.client(base, now: now).send(Self.message, to: "abc123")
            #expect(result == .delivered)
            let request = try #require(received.requests.first)
            #expect(request.path == "/3/device/abc123")
            #expect(request.headers[HTTPField.Name("apns-topic")!] == "com.example.santa")
            #expect(request.headers[HTTPField.Name("apns-push-type")!] == "alert")
            #expect(request.headers[HTTPField.Name("apns-priority")!] == "10")

            let token = try #require(request.headers[.authorization]?.split(separator: " ").last.map(String.init))
            let keys = await JWTKeyCollection().add(ecdsa: try Fixtures.apnsKey().publicKey, kid: "KEY1234567")
            let claims = try await keys.verify(token, as: APNsClient.ProviderClaims.self)
            #expect(claims.iss.value == "TEAM123456")
            #expect(claims.iat.value == now.now())
            #expect(request.headers[.authorization]?.hasPrefix("bearer ") == true)

            let body = try json(request.body)
            let aps = try #require(body["aps"] as? [String: Any])
            let alert = try #require(aps["alert"] as? [String: Any])
            #expect(alert["loc-key"] as? String == "draw_completed")
            #expect(alert["loc-args"] as? [String] == ["Office party"])
            #expect(aps["sound"] as? String == "default")
            #expect(body["groupId"] as? String == "g-1")
        }
    }

    @Test("The provider token is reused for 50 minutes, then replaced")
    func tokenReuse() async throws {
        let now = TestNow()
        try await withFakeService(paths: [Self.devicePath: Replies()]) { base, received in
            let client = try Self.client(base, now: now)
            _ = try await client.send(Self.message, to: "a")
            now.advance(by: 49 * 60)
            _ = try await client.send(Self.message, to: "a")
            now.advance(by: 60)
            _ = try await client.send(Self.message, to: "a")
            let tokens = received.requests.map { $0.headers[.authorization] }
            #expect(tokens[0] == tokens[1])
            #expect(tokens[1] != tokens[2])
        }
    }

    static let cases: [(HTTPResponse.Status, String, Result<PushResult, PushError>)] = [
        (.gone, #"{"reason":"Unregistered"}"#, .success(.invalidToken)),
        (.badRequest, #"{"reason":"BadDeviceToken"}"#, .success(.invalidToken)),
        (.badRequest, #"{"reason":"DeviceTokenNotForTopic"}"#, .success(.invalidToken)),
        (.badRequest, #"{"reason":"PayloadTooLarge"}"#, .failure(.rejected(status: 400, reason: "PayloadTooLarge"))),
        (.internalServerError, "", .failure(.rejected(status: 500, reason: nil))),
    ]

    @Test("A dead device token is reported as such; other refusals are errors with Apple's reason", arguments: cases)
    func outcomes(status: HTTPResponse.Status, body: String, expected: Result<PushResult, PushError>) async throws {
        try await withFakeService(paths: [Self.devicePath: Replies([(status, body)])]) { base, _ in
            let client = try Self.client(base, now: TestNow())
            switch expected {
            case .success(let result): #expect(try await client.send(Self.message, to: "a") == result)
            case .failure(let error): await #expect(throws: error) { try await client.send(Self.message, to: "a") }
            }
        }
    }

    @Test("A provider token Apple refuses is replaced on the next send")
    func expiredProviderToken() async throws {
        let now = TestNow()
        try await withFakeService(paths: [Self.devicePath: Replies([(.forbidden, #"{"reason":"ExpiredProviderToken"}"#)])]) { base, received in
            let client = try Self.client(base, now: now)
            await #expect(throws: PushError.rejected(status: 403, reason: "ExpiredProviderToken")) { try await client.send(Self.message, to: "a") }
            now.advance(by: 1)
            #expect(try await client.send(Self.message, to: "a") == .delivered)
            let tokens = received.requests.map { $0.headers[.authorization] }
            #expect(tokens[0] != tokens[1])
        }
    }

    @Test("Each environment has Apple's address")
    func environments() throws {
        #expect(APNsConfiguration.Environment.production.baseURL == "https://api.push.apple.com")
        #expect(APNsConfiguration.Environment.sandbox.baseURL == "https://api.sandbox.push.apple.com")
        let configuration = APNsConfiguration(teamID: "T", keyID: "K", privateKey: try Fixtures.apnsKey(), topic: "t", environment: .sandbox)
        #expect(configuration.baseURL == "https://api.sandbox.push.apple.com")
    }
}

@Suite("FCM client")
struct FCMClientTests {
    static let message = APNsClientTests.message
    static let sendPath = "/v1/projects/santa-test/messages:send"
    static let tokenPath = "/token"

    static func client(_ base: String, now: TestNow) throws -> FCMClient {
        var configuration = try FCMConfiguration(serviceAccount: try Fixtures.serviceAccount(), baseURL: base)
        configuration.tokenURL = base + tokenPath
        return FCMClient(configuration: configuration, now: now.now)
    }

    static func tokenReply(_ token: String = "access-1", expiresIn: Int = 3600) -> (HTTPResponse.Status, String) {
        (.ok, #"{"access_token":"\#(token)","expires_in":\#(expiresIn),"token_type":"Bearer"}"#)
    }

    @Test("A service account file gives the project, the account and its key; anything else is refused")
    func serviceAccount() throws {
        let configuration = try FCMConfiguration(serviceAccount: try Fixtures.serviceAccount())
        #expect(configuration.projectID == "santa-test")
        #expect(configuration.clientEmail == "push@santa-test.iam.gserviceaccount.com")
        #expect(configuration.tokenURL == "https://oauth2.googleapis.com/token")
        #expect(configuration.baseURL == "https://fcm.googleapis.com")
        #expect(throws: PushError.invalidCredentials) { try FCMConfiguration(serviceAccount: Data("{}".utf8)) }
        // Without a token_uri, Google's is used.
        var account = try #require(try JSONSerialization.jsonObject(with: try Fixtures.serviceAccount()) as? [String: Any])
        account["token_uri"] = nil
        let withoutTokenURI = try FCMConfiguration(serviceAccount: try JSONSerialization.data(withJSONObject: account))
        #expect(withoutTokenURI.tokenURL == FCMConfiguration.defaultTokenURL)
        let badKey = #"{"project_id":"p","client_email":"e","private_key":"not a key"}"#
        #expect(throws: PushError.invalidCredentials) { try FCMConfiguration(serviceAccount: Data(badKey.utf8)) }
    }

    @Test("It signs in with the service account's assertion, then sends the localized body and data")
    func send() async throws {
        let now = TestNow()
        try await withFakeService(paths: [Self.tokenPath: Replies([Self.tokenReply()]), Self.sendPath: Replies()]) { base, received in
            #expect(try await Self.client(base, now: now).send(Self.message, to: "device-1") == .delivered)
            let exchange = try #require(received.requests.first { $0.path == Self.tokenPath })
            let form = Dictionary(uniqueKeysWithValues: exchange.body.split(separator: "&").map {
                let parts = $0.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding! }
                return (parts[0], parts[1])
            })
            #expect(form["grant_type"] == "urn:ietf:params:oauth:grant-type:jwt-bearer")
            let key = try Insecure.RSA.PrivateKey(pem: try Fixtures.text("fcm-test-key.pem"))
            let keys = await JWTKeyCollection().add(rsa: key.publicKey, digestAlgorithm: .sha256)
            let claims = try await keys.verify(try #require(form["assertion"]), as: FCMClient.AssertionClaims.self)
            #expect(claims.iss.value == "push@santa-test.iam.gserviceaccount.com")
            #expect(claims.scope == "https://www.googleapis.com/auth/firebase.messaging")
            #expect(claims.aud.value == [base + Self.tokenPath])
            #expect(claims.exp.value.timeIntervalSince(claims.iat.value) == 3600)

            let send = try #require(received.requests.first { $0.path == Self.sendPath })
            #expect(send.headers[.authorization] == "Bearer access-1")
            let message = try #require(try json(send.body)["message"] as? [String: Any])
            #expect(message["token"] as? String == "device-1")
            let notification = try #require((message["android"] as? [String: Any])?["notification"] as? [String: Any])
            #expect(notification["body_loc_key"] as? String == "draw_completed")
            #expect(notification["body_loc_args"] as? [String] == ["Office party"])
            #expect(message["data"] as? [String: String] == ["groupId": "g-1"])
        }
    }

    @Test("The access token is reused until a minute before it expires")
    func tokenReuse() async throws {
        let now = TestNow()
        try await withFakeService(paths: [
            Self.tokenPath: Replies([Self.tokenReply("access-1"), Self.tokenReply("access-2")]), Self.sendPath: Replies(),
        ]) { base, received in
            let client = try Self.client(base, now: now)
            _ = try await client.send(Self.message, to: "d")
            now.advance(by: 3600 - 61)
            _ = try await client.send(Self.message, to: "d")
            now.advance(by: 1)
            _ = try await client.send(Self.message, to: "d")
            let used = received.requests.filter { $0.path == Self.sendPath }.map { $0.headers[.authorization] }
            #expect(used == ["Bearer access-1", "Bearer access-1", "Bearer access-2"])
        }
    }

    static let cases: [(HTTPResponse.Status, String, Result<PushResult, PushError>)] = [
        (.notFound, #"{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}"#, .success(.invalidToken)),
        (.badRequest, #"{"error":{"status":"INVALID_ARGUMENT"}}"#, .success(.invalidToken)),
        (.tooManyRequests, #"{"error":{"status":"RESOURCE_EXHAUSTED","details":[{"errorCode":"QUOTA_EXCEEDED"}]}}"#,
         .failure(.rejected(status: 429, reason: "QUOTA_EXCEEDED"))),
        (.internalServerError, "", .failure(.rejected(status: 500, reason: nil))),
    ]

    @Test("A dead device token is reported as such; other refusals are errors with FCM's code", arguments: cases)
    func outcomes(status: HTTPResponse.Status, body: String, expected: Result<PushResult, PushError>) async throws {
        try await withFakeService(paths: [Self.tokenPath: Replies([Self.tokenReply()]), Self.sendPath: Replies([(status, body)])]) { base, _ in
            let client = try Self.client(base, now: TestNow())
            switch expected {
            case .success(let result): #expect(try await client.send(Self.message, to: "d") == result)
            case .failure(let error): await #expect(throws: error) { try await client.send(Self.message, to: "d") }
            }
        }
    }

    @Test("A refused access token is replaced on the next send; a failed sign-in is an error")
    func authentication() async throws {
        try await withFakeService(paths: [
            Self.tokenPath: Replies([Self.tokenReply("access-1"), Self.tokenReply("access-2"), (.badRequest, #"{"error":"invalid_grant"}"#)]),
            Self.sendPath: Replies([(.unauthorized, #"{"error":{"status":"UNAUTHENTICATED"}}"#)]),
        ]) { base, received in
            let now = TestNow()
            let client = try Self.client(base, now: now)
            await #expect(throws: PushError.rejected(status: 401, reason: "UNAUTHENTICATED")) { try await client.send(Self.message, to: "d") }
            #expect(try await client.send(Self.message, to: "d") == .delivered)
            #expect(received.requests.filter { $0.path == Self.sendPath }.last?.headers[.authorization] == "Bearer access-2")

            now.advance(by: 3600)
            await #expect(throws: PushError.authenticationFailed(status: 400)) { try await client.send(Self.message, to: "d") }
        }
    }
}
