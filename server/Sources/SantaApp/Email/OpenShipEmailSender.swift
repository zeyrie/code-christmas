//
//  OpenShipEmailSender.swift
//  SecretSantaServer
//
//  Created by Abilash S on 04/12/26.
//

import AsyncHTTPClient
import Foundation
import Logging
import NIOCore
import NIOHTTP1

/// OpenShip's sending API (https://openship.io/docs/api/mail).
enum OpenShipRules {
    static let sendURL = "https://api.openship.io/api/mail/send"
    /// Per attempt. A connection that's refused is retried until then, so an outage costs
    /// this much per attempt; sign-in waits for its email, so the whole stays under 20 s.
    static let timeout: TimeAmount = .seconds(5)
    /// The pauses before the second and third attempts.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(2)]
    static let maximumBodySize = 64 * 1024
    /// Answers worth another try with the same idempotency key: a timeout, a throttle, and the
    /// service's own failures. Anything else in 4xx won't change by asking again.
    static let requestTimeout = 408
    static let tooManyRequests = 429
    static let serverErrors = 500...599
    static let accepted = 200...299

    enum Field {
        static let authorization = "Authorization"
        static let bearer = "Bearer "
        static let contentType = "Content-Type"
        static let json = "application/json"
    }
}

/// Sends email through OpenShip's sending API (`EMAIL_SENDER=openship`), with a key that can
/// only send from one domain. Each email gets its own idempotency key, kept across retries,
/// so a retry after a lost answer can't send it twice.
struct OpenShipEmailSender: EmailSender {
    let apiKey: String
    /// The `From` address. The API takes a bare address, so `EMAIL_FROM_NAME` isn't used.
    let from: String
    let replyTo: String?
    let logger: Logger
    /// The API's address; tests point it at a local server.
    var sendURL = OpenShipRules.sendURL
    var retryDelays = OpenShipRules.retryDelays
    var timeout = OpenShipRules.timeout
    /// Waits between attempts; tests don't.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// The JSON the API takes.
    struct Payload: Encodable {
        let from: String
        let to: [String]
        let replyTo: [String]?
        let subject: String
        let text: String
        let idempotencyKey: String
    }

    enum Outcome {
        case accepted
        /// Refused for good, with the HTTP status.
        case refused(Int)
        /// Worth another try: the status, or the error that kept the request from an answer.
        case retryable(Logger.Metadata)
    }

    func payload(for email: EmailMessage, idempotencyKey: String) -> Payload {
        Payload(
            from: from, to: [email.to], replyTo: replyTo.map { [$0] }, subject: email.subject, text: email.textBody,
            idempotencyKey: idempotencyKey
        )
    }

    /// - Throws: `EmailDeliveryError.failed` when the email isn't accepted, after retrying
    ///   what's worth retrying. The log has the status or error, never the address or content.
    func send(_ email: EmailMessage) async throws {
        let body = try JSONEncoder().encode(payload(for: email, idempotencyKey: UUID().uuidString.lowercased()))
        for attempt in 0...retryDelays.count {
            switch await post(body) {
            case .accepted:
                logger.debug(LogMessage.emailSent)
                return
            case .refused(let status):
                logger.error(LogMessage.emailFailed, metadata: [LogKey.status: "\(status)"])
                throw EmailDeliveryError.failed
            case .retryable(var metadata):
                metadata[LogKey.attempt] = "\(attempt + 1)"
                guard attempt < retryDelays.count else {
                    logger.error(LogMessage.emailFailed, metadata: metadata)
                    throw EmailDeliveryError.failed
                }
                logger.warning(LogMessage.emailRetried, metadata: metadata)
                try await pause(retryDelays[attempt])
            }
        }
    }

    func post(_ body: Data) async -> Outcome {
        var request = HTTPClientRequest(url: sendURL)
        request.method = .POST
        request.headers.add(name: OpenShipRules.Field.authorization, value: OpenShipRules.Field.bearer + apiKey)
        request.headers.add(name: OpenShipRules.Field.contentType, value: OpenShipRules.Field.json)
        request.body = .bytes(ByteBuffer(bytes: body))
        let status: Int
        do {
            let response = try await HTTPClient.shared.execute(request, timeout: timeout)
            status = Int(response.status.code)
            // The receipt names the address in some refusals; it's read and dropped.
            _ = try? await response.body.collect(upTo: OpenShipRules.maximumBodySize)
        } catch {
            return .retryable([LogKey.error: "\(String(reflecting: error))"])
        }
        if OpenShipRules.accepted.contains(status) { return .accepted }
        if status == OpenShipRules.requestTimeout || status == OpenShipRules.tooManyRequests || OpenShipRules.serverErrors.contains(status) {
            return .retryable([LogKey.status: "\(status)"])
        }
        return .refused(status)
    }
}
