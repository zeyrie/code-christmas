//
//  SMTPEncodingTests.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation
import NIOCore
@testable import SMTPClient
import Testing

@Suite("SMTP replies")
struct SMTPReplyTests {
    @Test("Single-line, multi-line and bare replies")
    func replies() throws {
        var parser = SMTPResponseParser()
        #expect(try parser.parse("220 mail.example.com ESMTP") == SMTPResponse(code: 220, lines: ["mail.example.com ESMTP"]))
        #expect(try parser.parse("250-first") == nil)
        #expect(parser.isMidResponse)
        #expect(try parser.parse("250-second") == nil)
        #expect(try parser.parse("250 last") == SMTPResponse(code: 250, lines: ["first", "second", "last"]))
        #expect(!parser.isMidResponse)
        #expect(try parser.parse("354") == SMTPResponse(code: 354, lines: [""]))
    }

    @Test("Lines that aren't SMTP replies are refused", arguments: [
        "", "25", "2a0 x", "+25 x", "199 too low", "600 too high", "250x no separator", "250_x",
    ])
    func malformed(line: String) {
        var parser = SMTPResponseParser()
        #expect(throws: SMTPError.malformedResponse) { try parser.parse(line) }
    }

    @Test("Every line of one reply must carry the same code")
    func mixedCodes() throws {
        var parser = SMTPResponseParser()
        _ = try parser.parse("250-first")
        #expect(throws: SMTPError.malformedResponse) { try parser.parse("251 second") }
    }

    @Test("A reply of more lines than allowed is refused")
    func tooManyLines() throws {
        var parser = SMTPResponseParser()
        for _ in 1..<SMTPResponseParser.maximumLines { #expect(try parser.parse("250-x") == nil) }
        #expect(throws: SMTPError.responseTooLong) { try parser.parse("250-x") }
    }

    @Test("Bytes become lines at CRLF or LF, waiting for the rest of a partial line")
    func lines() throws {
        var lines = SMTPLineBuffer()
        #expect(lines.isEmpty)
        var bytes = ByteBuffer(string: "220 one\r\n250 two\n25")
        lines.append(&bytes)
        #expect(try lines.nextLine() == "220 one")
        #expect(try lines.nextLine() == "250 two")
        #expect(try lines.nextLine() == nil)
        #expect(!lines.isEmpty)
        bytes = ByteBuffer(string: "0 three\r\n")
        lines.append(&bytes)
        #expect(try lines.nextLine() == "250 three")
        #expect(lines.isEmpty)
    }

    @Test("A line longer than allowed is refused, whether or not its end has arrived", arguments: ["", "\r\n"])
    func longLine(ending: String) throws {
        var lines = SMTPLineBuffer()
        var bytes = ByteBuffer(string: String(repeating: "x", count: SMTPLineBuffer.maximumLineLength + 1) + ending)
        lines.append(&bytes)
        #expect(throws: SMTPError.responseTooLong) { try lines.nextLine() }

        var fits = SMTPLineBuffer()
        bytes = ByteBuffer(string: String(repeating: "x", count: SMTPLineBuffer.maximumLineLength) + ending)
        fits.append(&bytes)
        #expect(try fits.nextLine()?.count == (ending.isEmpty ? nil : SMTPLineBuffer.maximumLineLength))
    }

    @Test("EHLO extensions are read case-insensitively, with their parameters, ignoring the greeting line")
    func extensions() {
        let hello = SMTPResponse(code: 250, lines: ["mail.example.com hello STARTTLS", "starttls", "Auth plain LOGIN", "", "SIZE 1000"])
        let extensions = SMTPExtensions(hello)
        #expect(extensions.supports("STARTTLS"))
        #expect(extensions.parameters(of: "AUTH") == ["PLAIN", "LOGIN"])
        #expect(extensions.parameters(of: "SIZE") == ["1000"])
        #expect(!extensions.supports("MAIL.EXAMPLE.COM"))
        #expect(!extensions.supports("PIPELINING"))
        #expect(extensions.parameters(of: "PIPELINING") == [])
    }
}

@Suite("SMTP message encoding")
struct SMTPEncodingTests {
    static let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A message is its header, a blank line, and the body as base64 in lines of 76")
    func wholeMessage() throws {
        let body = String(repeating: "Ho ho ho! ", count: 12) + "\n.\nÜnïcödé"
        let message = SMTPMessage(
            from: SMTPAddress("santa@example.com", name: "Secret Santa"),
            to: [SMTPAddress("ann@example.com"), SMTPAddress("bob@example.org", name: "Bob")],
            subject: "Your sign-in link",
            textBody: body
        )
        let encoded = SMTPMessageEncoder.encode(message, date: Self.date, messageID: "id@example.com")
        let (header, encodedBody) = try #require(encoded.split(separator: "\r\n\r\n", maxSplits: 1).map(String.init).pair)
        #expect(header == [
            "Date: Fri, 15 Jan 2027 08:00:00 +0000",
            "From: \"Secret Santa\" <santa@example.com>",
            "To: <ann@example.com>,\r\n \"Bob\" <bob@example.org>",
            "Subject: Your sign-in link",
            "Message-ID: <id@example.com>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: base64",
        ].joined(separator: "\r\n"))
        #expect(encoded.hasSuffix("\r\n"))
        let bodyLines = encodedBody.split(separator: "\r\n")
        #expect(bodyLines.dropLast().allSatisfy { $0.count == 76 })
        #expect(bodyLines.last!.count <= 76)
        #expect(Data(base64Encoded: bodyLines.joined()).map { String(decoding: $0, as: UTF8.self) } == body)
        // No line starts with a dot, so the message needs no dot-stuffing.
        #expect(!encoded.split(separator: "\r\n").contains { $0.hasPrefix(".") })
    }

    @Test("Mailboxes: bare, quoted with escapes, or encoded when not plain ASCII", arguments: [
        (SMTPAddress("a@b.co"), "<a@b.co>"),
        (SMTPAddress("a@b.co", name: ""), "<a@b.co>"),
        (SMTPAddress("a@b.co", name: #"Ann "The Elf" \ Smith"#), #""Ann \"The Elf\" \\ Smith" <a@b.co>"#),
        (SMTPAddress("a@b.co", name: "Zoë"), "=?utf-8?B?\(base64("Zoë"))?= <a@b.co>"),
        (SMTPAddress("a@b.co", name: "Evil\r\nBcc: x@y.z"), "=?utf-8?B?\(base64("Evil\r\nBcc: x@y.z"))?= <a@b.co>"),
    ])
    func mailboxes(mailbox: SMTPAddress, expected: String) {
        #expect(SMTPMessageEncoder.mailbox(mailbox) == expected)
    }

    @Test("Subjects stay as they are when printable ASCII that fits; otherwise they're encoded words")
    func subjects() {
        let field = "Subject: "
        let fits = String(repeating: "a", count: 78 - field.count)
        #expect(SMTPMessageEncoder.text(fits, after: field) == fits)
        let long = fits + "a"
        #expect(SMTPMessageEncoder.text(long, after: field) == SMTPMessageEncoder.encodedWords(long))
        // A line break can't start a new header field.
        let injected = "Hi\r\nBcc: x@y.z"
        #expect(SMTPMessageEncoder.text(injected, after: field) == "=?utf-8?B?\(base64(injected))?=")
        #expect(SMTPMessageEncoder.text("Noël", after: field) == "=?utf-8?B?\(base64("Noël"))?=")
    }

    @Test("Long text becomes folded words of whole characters, each within 75 characters", arguments: [
        String(repeating: "Frohe Weihnachten 🎄 ", count: 8),
        String(repeating: "é", count: 100),
        String(repeating: "a", count: 45),
    ])
    func encodedWords(text: String) throws {
        let words = SMTPMessageEncoder.encodedWords(text).components(separatedBy: "\r\n ")
        #expect(words.allSatisfy { $0.count <= 75 && $0.hasPrefix("=?utf-8?B?") && $0.hasSuffix("?=") })
        let decoded = try words.map { word in
            let payload = word.dropFirst("=?utf-8?B?".count).dropLast("?=".count)
            return String(decoding: try #require(Data(base64Encoded: String(payload))), as: UTF8.self)
        }
        #expect(decoded.joined() == text)
        // Splitting inside a character would make a word undecodable on its own.
        #expect(decoded.allSatisfy { !$0.contains("\u{FFFD}") })
    }

    @Test("A single character longer than a word's share gets a word of its own")
    func oversizedCharacter() {
        let heavy = "e" + String(repeating: "\u{0301}", count: 30)
        #expect(heavy.count == 1 && heavy.utf8.count > 45)
        let words = SMTPMessageEncoder.encodedWords("ab" + heavy + "cd").components(separatedBy: "\r\n ")
        #expect(words == ["ab", heavy, "cd"].map { "=?utf-8?B?\(base64($0))?=" })
    }

    @Test("Dates are RFC 5322, in UTC", arguments: [
        (0.0, "Thu, 01 Jan 1970 00:00:00 +0000"),
        (-1.0, "Wed, 31 Dec 1969 23:59:59 +0000"),
        (-86_400.5, "Tue, 30 Dec 1969 23:59:59 +0000"),
        (951_782_400.0, "Tue, 29 Feb 2000 00:00:00 +0000"),
        (1_709_164_800.0, "Thu, 29 Feb 2024 00:00:00 +0000"),
        (1_796_234_709.9, "Wed, 02 Dec 2026 18:05:09 +0000"),
        (4_102_444_799.0, "Thu, 31 Dec 2099 23:59:59 +0000"),
        (-11_644_473_600.0, "Mon, 01 Jan 1601 00:00:00 +0000"),
    ])
    func dates(seconds: Double, expected: String) {
        #expect(SMTPMessageEncoder.rfc5322Date(Date(timeIntervalSince1970: seconds)) == expected)
    }

    @Test("Addresses must fit between angle brackets: printable ASCII, no spaces or brackets, something@something")
    func addresses() throws {
        for valid in ["a@b", "ann.lee+santa@example.co.uk", "\"odd\"@example.com", String(repeating: "a", count: 250) + "@b.c"] {
            #expect(throws: Never.self) { try SMTPMessageEncoder.validate(valid) }
        }
        for invalid in [
            "", "ann", "@example.com", "ann@", "ann lee@example.com", "ann@example.com\r\nRCPT TO:<x@y.z>",
            "<ann@example.com>", "ann@exa>mple.com", "zoë@example.com", String(repeating: "a", count: 251) + "@b.c",
        ] {
            #expect(throws: SMTPError.invalidAddress, "\(invalid)") { try SMTPMessageEncoder.validate(invalid) }
        }
        #expect(SMTPMessageEncoder.domain(of: "a@b@example.com") == "example.com")
    }
}

extension Array {
    /// The two elements of a two-element array.
    var pair: (Element, Element)? { count == 2 ? (self[0], self[1]) : nil }
}

@Suite("Reply-To")
struct SMTPReplyToTests {
    @Test("A reply address goes right after From, written like any mailbox; without one there's no field")
    func header() {
        let base = SMTPMessage(from: SMTPAddress("no-reply@example.com"), to: [SMTPAddress("ann@example.com")], subject: "s", textBody: "b")
        var replying = base
        replying.replyTo = SMTPAddress("hello@example.com", name: "Zoë")
        let lines = SMTPMessageEncoder.encode(replying, date: SMTPEncodingTests.date, messageID: "x").split(separator: "\r\n")
        #expect(lines[1] == "From: <no-reply@example.com>")
        #expect(lines[2] == "Reply-To: =?utf-8?B?\(base64("Zoë"))?= <hello@example.com>")
        #expect(lines[3] == "To: <ann@example.com>")
        #expect(throws: Never.self) { try SMTPMessageEncoder.validate(replying) }
        #expect(!SMTPMessageEncoder.encode(base, date: SMTPEncodingTests.date, messageID: "x").contains("Reply-To"))
    }

    @Test("A reply address that couldn't be one is refused like any other")
    func invalid() {
        let message = SMTPMessage(
            from: SMTPAddress("no-reply@example.com"), to: [SMTPAddress("ann@example.com")], subject: "s", textBody: "b",
            replyTo: SMTPAddress("x>\r\nBcc: y@z.co")
        )
        #expect(throws: SMTPError.invalidAddress) { try SMTPMessageEncoder.validate(message) }
    }
}
