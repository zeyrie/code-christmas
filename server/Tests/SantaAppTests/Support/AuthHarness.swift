//
//  AuthHarness.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import PostgresNIO
import SantaAPI
import Testing
@testable import SantaApp

/// The app on a fresh database, with a clock the test controls, plus direct access to the
/// same services and database for setting up users and inspecting what was stored.
struct AuthHarness: Sendable {
    let client: any TestClientProtocol
    let services: AppServices
    let postgres: PostgresClient
    let clock: TestClock
    let config: AppConfig
    /// Every line the app and its services logged, at every level.
    let logs: LogRecorder
    /// Every email the app and its services sent.
    let outbox: EmailOutbox
    /// Every notification event the app and its services queued; `deliver()` delivers them.
    let notifications: NotificationRecorder
    /// Every push notification delivered.
    let pushes: PushOutbox

    /// Delivers every queued notification event, as the background jobs would.
    func deliver() async throws {
        for event in notifications.take() { try await services.notifications.deliver(event) }
    }

    /// Signs in as `identity`, the way S3 and S4 will after verifying a provider.
    func signIn(_ identity: VerifiedIdentity) async throws -> Components.Schemas.AuthResponse {
        try await services.accounts.signIn(identity)
    }

    /// Signs in a new user and finishes their onboarding.
    func onboardedUser(_ name: String = "Test User") async throws -> Components.Schemas.AuthResponse {
        let response = try await signIn(.google(name: name))
        let updated = try await services.users.update(
            userID: UUID(wire: response.user.id)!,
            with: .init(acceptedTermsVersion: config.terms.currentVersion)
        )
        #expect(!updated.needsOnboarding(currentTermsVersion: config.terms.currentVersion))
        return response
    }

    /// Sends a request with no body.
    func send(
        _ method: HTTPRequest.Method,
        _ path: String,
        token: String? = nil,
        authorization: String? = nil
    ) async throws -> TestResponse {
        try await send(method, path, headers: headers(token: token, authorization: authorization), body: nil)
    }

    /// Sends a request with `body` encoded as JSON.
    func send(
        _ method: HTTPRequest.Method,
        _ path: String,
        token: String? = nil,
        json body: some Encodable
    ) async throws -> TestResponse {
        var headers = headers(token: token, authorization: nil)
        headers[.contentType] = APIContract.jsonMediaType
        return try await send(method, path, headers: headers, body: ByteBuffer(bytes: try JSONEncoder().encode(body)))
    }

    private func headers(token: String?, authorization: String?) -> HTTPFields {
        var headers: HTTPFields = [:]
        if let token { headers[.authorization] = "Bearer \(token)" }
        if let authorization { headers[.authorization] = authorization }
        return headers
    }

    /// Sends exactly these headers and bytes, for requests the API shouldn't be able to use.
    func send(
        _ method: HTTPRequest.Method,
        _ path: String,
        headers: HTTPFields,
        body: ByteBuffer?
    ) async throws -> TestResponse {
        try await client.execute(uri: path, method: method, headers: headers, body: body) { $0 }
    }

    /// Runs SQL directly, for setting up states the API can't reach (suspension, deletion).
    func execute(_ query: PostgresQuery) async throws {
        try await postgres.query(query, logger: TestDatabase.logger)
    }
}

/// Runs `body` against a fresh database, with the app and its services sharing it. Logging
/// is at `trace` for every component, captured in `AuthHarness.logs`.
///
/// - Parameters:
///   - configure: Changes to the configuration, such as turning on sign-in providers.
///   - providerClients: Fakes for Apple and Google.
func withAuthHarness(
    configure: @Sendable (inout AppConfig) -> Void = { _ in },
    providerClients: ProviderClients? = nil,
    _ body: @escaping @Sendable (AuthHarness) async throws -> Void
) async throws {
    try await TestDatabase.withFreshDatabase { baseConfig in
        var traced = baseConfig
        traced.logLevel = .trace
        traced.logComponentLevels = nil
        configure(&traced)
        let config = traced
        let clock = TestClock()
        let recorder = LogRecorder()
        let outbox = EmailOutbox()
        let notifications = NotificationRecorder()
        let pushes = PushOutbox()
        let app = try await buildApplication(
            config: config, timeSource: clock, logHandlers: recorder.factory, emailSender: outbox,
            providerClients: providerClients, notificationQueue: notifications, pushSender: pushes
        )
        try await app.test(.router) { client in
            try await TestDatabase.withClient(config.postgres) { postgres in
                let logs = try Logs(
                    defaultLevel: config.logLevel, componentLevels: nil, format: .text, factory: recorder.factory
                )
                let services = try await AppServices(
                    config: config, postgres: postgres, timeSource: clock, logs: logs, notificationQueue: notifications,
                    emailSender: outbox, providerClients: providerClients, pushSender: pushes
                )
                try await body(
                    AuthHarness(
                        client: client, services: services, postgres: postgres, clock: clock, config: config,
                        logs: recorder, outbox: outbox, notifications: notifications, pushes: pushes
                    )
                )
            }
        }
    }
}

extension VerifiedIdentity {
    /// A Google identity with a fresh subject unless one is given.
    static func google(
        subject: String = UUID().wire,
        email: String? = nil,
        verified: Bool = true,
        name: String? = "Test User"
    ) -> VerifiedIdentity {
        VerifiedIdentity(provider: .google, subject: subject, email: email, emailVerified: verified, displayName: name)
    }

    static func apple(
        subject: String = UUID().wire,
        email: String? = nil,
        verified: Bool = true,
        name: String? = nil
    ) -> VerifiedIdentity {
        VerifiedIdentity(provider: .apple, subject: subject, email: email, emailVerified: verified, displayName: name)
    }
}

extension TestResponse {
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try Self.decoder.decode(type, from: Data(body.readableBytesView))
    }

    /// Dates arrive as RFC 3339 strings (spec §10), with or without fractional seconds.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            return try Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))
        }
        return decoder
    }()

    /// The problem `code`, or nil if the body isn't a problem.
    var problemCode: String? {
        (try? decode(Components.Schemas.Problem.self))?.code
    }
}

extension Endpoint {
    static let refresh = path("/auth/refresh")
    static let logout = path("/auth/logout")
    /// An endpoint that needs onboarding, used to see whether the gate lets a request through.
    static let groups = path("/groups")
}
