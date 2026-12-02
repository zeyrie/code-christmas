//
//  SMTPResponse.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import NIOCore

/// A server's reply: a three-digit code and one or more lines of text (RFC 5321 §4.2).
public struct SMTPResponse: Sendable, Equatable {
    public let code: Int
    /// The text of each line, without the code and separator.
    public let lines: [String]

    public init(code: Int, lines: [String]) {
        self.code = code
        self.lines = lines
    }
}

/// The reply codes this client acts on.
enum SMTPReplyCode {
    static let serviceReady = 220
    static let closing = 221
    static let authenticated = 235
    static let ok = 250
    static let willForward = 251
    static let continueAuthentication = 334
    static let startMailInput = 354
}

/// Splits received bytes into lines. Lines end in CRLF; a bare LF is accepted too.
struct SMTPLineBuffer {
    /// RFC 5321 allows 512 bytes per reply line; this leaves room for servers that exceed it
    /// while still bounding memory.
    static let maximumLineLength = 4096
    static let lineFeed = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")

    private var buffer = ByteBuffer()

    /// Whether bytes are waiting that don't yet make a whole line.
    var isEmpty: Bool { buffer.readableBytes == 0 }

    mutating func append(_ bytes: inout ByteBuffer) {
        buffer.writeBuffer(&bytes)
    }

    /// The next whole line, without its line ending, or nil until one has arrived.
    mutating func nextLine() throws(SMTPError) -> String? {
        guard let end = buffer.readableBytesView.firstIndex(of: Self.lineFeed) else {
            if buffer.readableBytes > Self.maximumLineLength { throw .responseTooLong }
            return nil
        }
        // The line feed was found among the readable bytes, so they're all there.
        var line = buffer.readBytes(length: end - buffer.readerIndex)!
        buffer.moveReaderIndex(forwardBy: 1)
        if line.last == Self.carriageReturn { line.removeLast() }
        if line.count > Self.maximumLineLength { throw .responseTooLong }
        buffer.discardReadBytes()
        return String(decoding: line, as: UTF8.self)
    }
}

/// Assembles reply lines into replies. `250-…` continues a reply and `250 …` (or a bare `250`)
/// ends it; every line of one reply carries the same code.
struct SMTPResponseParser {
    static let maximumLines = 128
    static let codeLength = 3
    static let finalSeparator = UInt8(ascii: " ")
    static let continuationSeparator = UInt8(ascii: "-")
    static let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
    static let codes = 200...599

    private var code: Int?
    private var lines: [String] = []

    /// Whether some lines of a reply have arrived but not its last.
    var isMidResponse: Bool { code != nil }

    /// Takes one line. Returns the reply once its last line has arrived.
    mutating func parse(_ line: String) throws(SMTPError) -> SMTPResponse? {
        let bytes = Array(line.utf8)
        guard bytes.count >= Self.codeLength, bytes.prefix(Self.codeLength).allSatisfy(Self.digits.contains),
              let code = Int(String(decoding: bytes.prefix(Self.codeLength), as: UTF8.self)),
              Self.codes.contains(code)
        else { throw .malformedResponse }
        let separator = bytes.count > Self.codeLength ? bytes[Self.codeLength] : Self.finalSeparator
        guard separator == Self.finalSeparator || separator == Self.continuationSeparator,
              self.code == nil || self.code == code
        else { throw .malformedResponse }

        lines.append(String(decoding: bytes.dropFirst(Self.codeLength + 1), as: UTF8.self))
        if separator == Self.continuationSeparator {
            guard lines.count < Self.maximumLines else { throw .responseTooLong }
            self.code = code
            return nil
        }
        defer {
            self.code = nil
            lines = []
        }
        return SMTPResponse(code: code, lines: lines)
    }
}

/// The extensions a server lists in its `EHLO` reply (RFC 5321 §4.1.1.1): every line after the
/// first is a keyword and its parameters.
struct SMTPExtensions {
    private let parameters: [String: [String]]

    init(_ hello: SMTPResponse) {
        var parameters: [String: [String]] = [:]
        for line in hello.lines.dropFirst() {
            let words = line.split(separator: " ").map { $0.uppercased() }
            guard let keyword = words.first else { continue }
            parameters[keyword] = Array(words.dropFirst())
        }
        self.parameters = parameters
    }

    func supports(_ keyword: String) -> Bool { parameters[keyword] != nil }

    func parameters(of keyword: String) -> [String] { parameters[keyword] ?? [] }
}
