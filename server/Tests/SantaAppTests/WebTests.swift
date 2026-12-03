//
//  WebTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Configuration
import Foundation
import HTTPTypes
import HummingbirdTesting
import NIOCore
import SantaAPI
@testable import SantaApp
import Testing

extension TestResponse {
    var text: String { String(buffer: body) }
    func header(_ name: String) -> String? { headers[HTTPField.Name(name)!] }
}

@Suite("Security headers (spec §8)")
struct SecurityHeaderTests {
    @Test("Every response carries them: API answers, errors, unknown routes, HEAD")
    func everywhere() async throws {
        try await withAuthHarness { harness in
            let user = try await harness.user("Ann")
            for response in [
                try await harness.send(.get, Endpoint.groups, token: user),
                try await harness.send(.get, Endpoint.me),
                try await harness.send(.get, Endpoint.unknown),
                try await harness.send(.head, Endpoint.health),
            ] {
                #expect(response.header("Strict-Transport-Security") == "max-age=31536000")
                #expect(response.header("X-Content-Type-Options") == "nosniff")
                #expect(response.header("X-Frame-Options") == "DENY")
                #expect(response.header("Referrer-Policy") == "no-referrer")
                #expect(response.header("Content-Security-Policy") == "default-src 'none'; frame-ancestors 'none'")
            }
        }
    }

    @Test("A page that sets its own policy keeps it")
    func pagesKeepTheirOwn() async throws {
        try await withAuthHarness { harness in
            let page = try await harness.send(.get, "/auth/email?t=x")
            #expect(page.header("Content-Security-Policy") == "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'")
            #expect(page.headers[values: HTTPField.Name("Content-Security-Policy")!].count == 1)
            #expect(page.header("Strict-Transport-Security") == "max-age=31536000")
        }
    }
}

@Suite("App links and the invite page (spec §10)")
struct AppLinkTests {
    static func configure(_ config: inout AppConfig) {
        config.links.iosAppIDs = ["TEAM123456.com.example.santa"]
        config.links.androidPackage = "com.example.santa"
        config.links.androidCertFingerprints = ["AA:BB:CC"]
        config.links.appStoreURL = "https://apps.apple.com/app/id1?x=\"<b>"
        config.links.playStoreURL = "https://play.google.com/store/apps/details?id=com.example.santa"
    }

    @Test("Without apps configured, neither association file is served; a blank package counts as none")
    func unconfigured() async throws {
        try await withAuthHarness(configure: { $0.links.androidPackage = "" }) { harness in
            let apple = try await harness.send(.get, AppLinks.appleAssociationPath)
            let android = try await harness.send(.get, AppLinks.androidAssociationPath)
            #expect(apple.status == .notFound && android.status == .notFound)
        }
    }

    @Test("Apple's file names the iOS apps and the paths they open: magic links and invites")
    func apple() async throws {
        try await withAuthHarness(configure: Self.configure) { harness in
            let response = try await harness.send(.get, AppLinks.appleAssociationPath)
            #expect(response.status == .ok)
            #expect(response.header("Content-Type") == "application/json")
            #expect(response.header("Cache-Control") == "public, max-age=3600")
            let json = try #require(try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])
            let details = try #require(((json["applinks"] as? [String: Any])?["details"] as? [[String: Any]])?.first)
            #expect(details["appIDs"] as? [String] == ["TEAM123456.com.example.santa"])
            #expect((details["components"] as? [[String: String]])?.compactMap { $0["/"] } == ["/auth/email", "/join/*"])
        }
    }

    @Test("Google's file names the Android app and its signing certificates")
    func android() async throws {
        try await withAuthHarness(configure: Self.configure) { harness in
            let response = try await harness.send(.get, AppLinks.androidAssociationPath)
            #expect(response.status == .ok)
            let statement = try #require((try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [[String: Any]])?.first)
            #expect(statement["relation"] as? [String] == ["delegate_permission/common.handle_all_urls"])
            let target = try #require(statement["target"] as? [String: Any])
            #expect(target["namespace"] as? String == "android_app")
            #expect(target["package_name"] as? String == "com.example.santa")
            #expect(target["sha256_cert_fingerprints"] as? [String] == ["AA:BB:CC"])
        }
    }

    @Test("A package without fingerprints, or fingerprints without a package, stops the server")
    func incompleteAndroid() async throws {
        for configure in [{ (c: inout AppConfig) in c.links.androidPackage = "p" }, { (c: inout AppConfig) in c.links.androidCertFingerprints = ["F"] }] {
            var config = TestDatabase.baseConfig()
            configure(&config)
            await #expect(throws: ConfigurationError.incompleteAndroidLinks) { _ = try await buildApplication(config: config) }
        }
        #expect(!ConfigurationError.incompleteAndroidLinks.description.isEmpty)
    }

    @Test("The invite page shows the code as people type it, with the store links, and never the group")
    func invitePage() async throws {
        try await withAuthHarness(configure: Self.configure) { harness in
            let ann = try await harness.user("Ann")
            let group = try await harness.createGroup(ann, name: "Very Secret Office Party")
            let response = try await harness.send(.get, "/join/\(group.inviteCode.lowercased())")
            #expect(response.status == .ok)
            #expect(response.header("Content-Type") == "text/html; charset=utf-8")
            #expect(response.header("Cache-Control") == "no-store")
            let page = response.text
            #expect(page.contains("\(group.inviteCode.prefix(4))-\(group.inviteCode.suffix(4))"))
            #expect(!page.contains("Very Secret Office Party") && !page.contains("Ann"))
            #expect(page.contains("https://apps.apple.com/app/id1?x=&quot;&lt;b&gt;"))
            #expect(page.contains("https://play.google.com/store/apps/details?id=com.example.santa"))

            // Anything that can't be a code isn't shown back.
            let junk = try await harness.send(.get, "/join/%3Cscript%3E")
            #expect(junk.status == .ok && !junk.text.contains("<script>") && !junk.text.contains("<strong>"))
        }
    }

    @Test("Without store links, the page still says how to join")
    func noStores() async throws {
        try await withAuthHarness { harness in
            let page = try await harness.send(.get, "/join/ABCDEFGH").text
            #expect(page.contains("ABCD-EFGH") && !page.contains("<a href"))
            // Typed with a space or a hyphen, as people do.
            #expect(try await harness.send(.get, "/join/abcd%20efgh").text.contains("ABCD-EFGH"))
            #expect(try await harness.send(.get, "/join/abcd-efgh").text.contains("ABCD-EFGH"))
            // Broken percent-encoding is just not a code.
            #expect(!(try await harness.send(.get, "/join/%E0%A4%A").text.contains("<strong>")))
        }
    }

    /// The variable names are written out on purpose: they're what operators set.
    @Test("Environment variable names map to the link settings and the request limit")
    func environmentNames() {
        let set = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [
            "LINKS_IOS_APP_IDS": "T.a,T.b", "LINKS_ANDROID_PACKAGE": "p", "LINKS_ANDROID_CERT_FINGERPRINTS": "F1,F2",
            "LINKS_APP_STORE_URL": "https://a", "LINKS_PLAY_STORE_URL": "https://p", "LIMITS_REQUESTS_PER_USER": "50",
        ])))
        #expect(set.links.iosAppIDs == ["T.a", "T.b"])
        #expect(set.links.androidPackage == "p" && set.links.androidCertFingerprints == ["F1", "F2"])
        #expect(set.links.appStoreURL == "https://a" && set.links.playStoreURL == "https://p")
        #expect(set.limits.requestsPerUser == 50)
        let defaults = AppConfig(reader: ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: [:])))
        #expect(defaults.limits.requestsPerUser == 600 && defaults.links.iosAppIDs.isEmpty && defaults.links.androidPackage == nil)
    }
}

@Suite("The general request limit (spec §8)")
struct RequestLimitTests {
    @Test("Past the limit in 10 minutes, a user gets 429 until the window ends; others aren't affected")
    func limit() async throws {
        try await withAuthHarness(configure: { $0.limits.requestsPerUser = 3 }) { harness in
            let ann = try await harness.user("Ann")
            let bob = try await harness.user("Bob")
            for _ in 0..<3 { SessionTests.expectStatus(try await harness.send(.get, Endpoint.me, token: ann), .ok) }
            harness.clock.advance(by: 60)
            let refused = try await harness.send(.get, Endpoint.me, token: ann)
            SessionTests.expectStatus(refused, .tooManyRequests, .rateLimited)
            #expect(refused.header("Retry-After") == "540")
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.me, token: bob), .ok)
            // Requests without a token aren't a user's.
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.health), .noContent)

            harness.clock.advance(by: 540)
            SessionTests.expectStatus(try await harness.send(.get, Endpoint.me, token: ann), .ok)
            #expect(harness.logs.entries(LogMessage.requestRateLimited, from: .auth).count == 1)
        }
    }

    @Test("Windows that have ended are forgotten")
    func pruning() {
        let clock = TestClock()
        let limiter = RequestRateLimiter(limit: 2, timeSource: clock)
        #expect(limiter.admit(UUID()) == nil)
        #expect(limiter.admit(UUID()) == nil)
        #expect(limiter.trackedUsers == 2)
        clock.advance(by: AuthRules.requestWindow)
        let returning = UUID()
        #expect(limiter.admit(returning) == nil)
        #expect(limiter.trackedUsers == 1)
        #expect(limiter.admit(returning) == nil)
        #expect(limiter.admit(returning) == 600)
    }

    @Test("A window that ended between prunings starts afresh")
    func expiredBeforePruning() {
        let clock = TestClock()
        let window = AuthRules.requestWindow
        let limiter = RequestRateLimiter(limit: 1, timeSource: clock)
        let user = UUID()
        _ = limiter.admit(UUID())
        clock.advance(by: window * 0.9)
        #expect(limiter.admit(user) == nil)
        clock.advance(by: window * 0.5)
        _ = limiter.admit(UUID())
        // The user's window ended, but the last pruning was too recent to drop it.
        clock.advance(by: window * 0.7)
        #expect(limiter.admit(user) == nil)
    }
}
