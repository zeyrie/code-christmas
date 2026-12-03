//
//  AppLinks.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

/// The files that let the server's links open the apps (spec §10): Apple's
/// `apple-app-site-association` for Universal Links and Google's `assetlinks.json` for App
/// Links. Both cover the magic-link landing page and invite links. Each is served only once
/// its apps are configured.
struct AppLinks: Sendable {
    let iosAppIDs: [String]
    let android: (package: String, fingerprints: [String])?

    static let appleAssociationPath = "/.well-known/apple-app-site-association"
    static let androidAssociationPath = "/.well-known/assetlinks.json"
    static let jsonMediaType = "application/json"
    /// Apple and Google fetch these when apps are installed and updated; an hour is plenty fresh.
    static let cacheControl = "public, max-age=3600"
    /// The paths the apps open: magic links and invites.
    static let appPaths = [EmailRules.landingPath, InvitePage.pathPrefix + "*"]
    static let handleAllURLs = "delegate_permission/common.handle_all_urls"
    static let androidNamespace = "android_app"

    /// - Throws: `ConfigurationError.incompleteAndroidLinks` when only one of the package and
    ///   its fingerprints is set.
    init(_ config: AppConfig.Links) throws(ConfigurationError) {
        iosAppIDs = config.iosAppIDs
        switch (config.androidPackage.flatMap { $0.isEmpty ? nil : $0 }, config.androidCertFingerprints) {
        case (nil, []): android = nil
        case (let package?, let fingerprints) where !fingerprints.isEmpty: android = (package, fingerprints)
        default: throw .incompleteAndroidLinks
        }
    }

    /// The iOS file, or nil when no iOS app is configured.
    var appleAssociation: Data? {
        guard !iosAppIDs.isEmpty else { return nil }
        let association: [String: Any] = ["applinks": ["details": [[
            "appIDs": iosAppIDs,
            "components": Self.appPaths.map { ["/": $0] },
        ]]]]
        return try? JSONSerialization.data(withJSONObject: association, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The Android file, or nil when no Android app is configured.
    var androidAssociation: Data? {
        guard let android else { return nil }
        let statements: [[String: Any]] = [[
            "relation": [Self.handleAllURLs],
            "target": ["namespace": Self.androidNamespace, "package_name": android.package, "sha256_cert_fingerprints": android.fingerprints],
        ]]
        return try? JSONSerialization.data(withJSONObject: statements, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The file as a response, served as JSON with no redirect, or 404 when it isn't configured.
    static func response(_ file: Data?) -> Response {
        guard let file else { return Response(status: .notFound) }
        return Response(
            status: .ok,
            headers: [.contentType: jsonMediaType, .cacheControl: cacheControl],
            body: .init(byteBuffer: ByteBuffer(bytes: file))
        )
    }
}
