//
//  LandingPage.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import HTTPTypes
import Hummingbird
import NIOCore

/// The page a magic link opens when the app doesn't (spec §4.4): on a computer, or a phone
/// without the app. It never looks at or uses the token, so email link scanners can't use it
/// up, and it can't show the code because only the code's HMAC is stored.
enum LandingPage {
    static let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex">
        <title>Sign in to Secret Santa</title>
        <style>
        body { font-family: -apple-system, system-ui, sans-serif; max-width: 32rem; margin: 4rem auto; padding: 0 1.5rem; line-height: 1.5; }
        </style>
        </head>
        <body>
        <h1>Open Secret Santa to sign in</h1>
        <p>This link signs you in through the Secret Santa app. Open it on the phone where the app is installed.</p>
        <p>On another device? Open the app and enter the 6-digit code from the same email.</p>
        </body>
        </html>
        """

    static let htmlMediaType = "text/html; charset=utf-8"

    /// Keeps the token out of caches, referrers and other origins.
    static let headers: HTTPFields = [
        .contentType: htmlMediaType,
        .cacheControl: "no-store",
        HTTPField.Name("Referrer-Policy")!: "no-referrer",
        HTTPField.Name("X-Content-Type-Options")!: "nosniff",
        HTTPField.Name("Content-Security-Policy")!: "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
    ]

    static func response() -> Response {
        Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(string: html)))
    }
}
