//
//  HTTPKeysFetcher.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

/// Fetches provider keys over HTTPS with the shared HTTP client.
struct HTTPKeysFetcher: KeysFetcher {
    static let timeout: TimeAmount = .seconds(10)
    static let maximumBodySize = 1024 * 1024

    func fetchKeys(from url: String) async throws -> FetchedKeys {
        let response = try await HTTPClient.shared.execute(HTTPClientRequest(url: url), timeout: Self.timeout)
        guard response.status == .ok else { throw HTTPFetchError.status(Int(response.status.code)) }
        let body = try await response.body.collect(upTo: Self.maximumBodySize)
        return FetchedKeys(
            json: String(buffer: body),
            maxAge: Self.maxAge(fromCacheControl: response.headers.first(name: "Cache-Control"))
        )
    }

    /// The `max-age` directive of a `Cache-Control` value, in seconds (RFC 9111 §5.2.2.1).
    static func maxAge(fromCacheControl value: String?) -> TimeInterval? {
        guard let value else { return nil }
        for directive in value.split(separator: ",") {
            let parts = directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "max-age", let seconds = Int(parts[1]), seconds >= 0 {
                return TimeInterval(seconds)
            }
        }
        return nil
    }
}

enum HTTPFetchError: Error, Equatable {
    case status(Int)
}
