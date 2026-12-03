//
//  InvitePage.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

/// The page an invite link opens when the app doesn't (spec §5.3, §10): it says how to join,
/// with the store links and the code to type. It never looks the code up, so it says nothing
/// about the group, and can't be used to guess codes.
struct InvitePage: Sendable {
    let appStoreURL: String?
    let playStoreURL: String?

    static let pathPrefix = "/join/"
    static let path = pathPrefix + ":code"
    static let codeParameter = "code"

    /// The page for a typed code: shown back the way people type it, or not at all when it
    /// can't be one. The code arrives from the path still percent-encoded.
    func html(code typed: String) -> String {
        let code = InviteCode.normalize(typed.removingPercentEncoding ?? typed).map { "\($0.prefix(4))-\($0.suffix(4))" }
        let stores = [(appStoreURL, "Get it on the App Store"), (playStoreURL, "Get it on Google Play")]
            .compactMap { url, label in url.map { "<p><a href=\"\(Self.escaped($0))\">\(label)</a></p>" } }
            .joined(separator: "\n")
        let codeLine = code.map { "<p>Your invite code is <strong>\($0)</strong>. In the app, choose Join and enter it.</p>" }
            ?? "<p>Open the app and choose Join to enter the invite code you were given.</p>"
        return """
            <!doctype html>
            <html lang="en">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="robots" content="noindex">
            <title>Join a Secret Santa group</title>
            <style>
            body { font-family: -apple-system, system-ui, sans-serif; max-width: 32rem; margin: 4rem auto; padding: 0 1.5rem; line-height: 1.5; }
            </style>
            </head>
            <body>
            <h1>You're invited to a Secret Santa group</h1>
            <p>Open this link on your phone with the Secret Santa app installed, and it opens the invite.</p>
            \(codeLine)
            \(stores)
            </body>
            </html>
            """
    }

    func response(code: String) -> Response {
        Response(status: .ok, headers: LandingPage.headers, body: .init(byteBuffer: ByteBuffer(string: html(code: code))))
    }

    /// `text`, safe inside an HTML attribute.
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
