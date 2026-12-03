//
//  HTTPEdgeTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import HTTPTypes
import HummingbirdTesting
import NIOCore
import SantaAPI
@testable import SantaApp
import Testing

@Suite("Requests the API can't use, HEAD, and body size")
struct HTTPEdgeTests {
    static let json: HTTPFields = [.contentType: "application/json"]

    @Test("A body the API can't read gets a plain explanation, never the parser's own words", arguments: [
        ("application/json", #"{"name": "Broken","#, RequestProblem.unreadable),
        ("application/json", #"{"name": 42, "exchangeDate": "2099-01-01", "secretNames": "yes"}"#, RequestProblem.unreadable),
        ("text/plain", #"{"name": "Plain"}"#, RequestProblem.notJSON),
    ])
    func unreadableBodies(contentType: String, body: String, detail: String) async throws {
        try await withAuthHarness { harness in
            let user = try await harness.user("Ann")
            let response = try await harness.send(
                .post, Endpoint.groups,
                headers: [.contentType: contentType, .authorization: "Bearer \(user)"],
                body: ByteBuffer(string: body)
            )
            SessionTests.expectStatus(response, .badRequest, .validationFailed)
            let problem = try response.decode(Components.Schemas.Problem.self)
            #expect(problem.detail == detail)
            for leak in ["Decoding", "codingPath", "Swift", "underlying"] {
                #expect(!String(buffer: response.body).contains(leak), "\(leak)")
            }
        }
    }

    @Test("Each kind of unreadable request has its own explanation")
    func details() {
        #expect(RequestProblem.detail(for: .unsupportedMediaType) == RequestProblem.notJSON)
        #expect(RequestProblem.detail(for: .contentTooLarge) == RequestProblem.tooLarge)
        #expect(RequestProblem.detail(for: .badRequest) == RequestProblem.unreadable)
    }

    /// Hummingbird's 413 is answered as 400 validation_failed, as S2 decided (FrameworkErrorTests).
    @Test("Bodies over 64 KiB are refused before anything reads them, saying why; ones at the limit are read")
    func bodyLimit() async throws {
        try await withAuthHarness { harness in
            let limit = RequestBodyLimitMiddleware<AppRequestContext>.maximumBytes
            #expect(limit == 65_536)
            let over = try await harness.send(
                .post, Endpoint.emailStart, headers: Self.json, body: ByteBuffer(repeating: UInt8(ascii: " "), count: limit + 1)
            )
            SessionTests.expectStatus(over, .badRequest, .validationFailed)
            #expect(try over.decode(Components.Schemas.Problem.self).detail == RequestProblem.tooLarge)
            #expect(harness.outbox.messages.isEmpty)

            // Padding the JSON with spaces up to the limit: it's read, and the email goes out.
            let json = #"{"email": "ann@example.com"}"#
            let padded = json + String(repeating: " ", count: limit - json.utf8.count)
            let atLimit = try await harness.send(.post, Endpoint.emailStart, headers: Self.json, body: ByteBuffer(string: padded))
            SessionTests.expectStatus(atLimit, .accepted)
            #expect(harness.outbox.messages.count == 1)
        }
    }

    @Test("HEAD answers like GET, with the same status and headers and no body")
    func head() async throws {
        try await withAuthHarness { harness in
            let health = try await harness.send(.head, Endpoint.health)
            #expect(health.status == .noContent)

            let landing = try await harness.send(.head, "/auth/email?t=abc")
            let landingGet = try await harness.send(.get, "/auth/email?t=abc")
            #expect(landing.status == .ok)
            #expect(landing.body.readableBytes == 0)
            #expect(landingGet.body.readableBytes > 0)
            for name in [HTTPField.Name.cacheControl, .contentType, HTTPField.Name("Referrer-Policy")!] {
                #expect(landing.headers[name] == landingGet.headers[name], "\(name)")
            }

            // Errors too: the problem's status, without the problem.
            let me = try await harness.send(.head, Endpoint.me)
            #expect(me.status == .unauthorized)
            #expect(me.body.readableBytes == 0)
        }
    }

    @Test("A wrong method is answered like an unknown route, 404, revealing nothing about the routes (S2 decision)")
    func wrongMethod() async throws {
        try await withAuthHarness { harness in
            SessionTests.expectStatus(try await harness.send(.delete, Endpoint.health), .notFound, .notFound)
            SessionTests.expectStatus(try await harness.send(.put, Endpoint.emailStart), .notFound, .notFound)
        }
    }
}
