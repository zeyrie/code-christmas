//
//  SMTPMessage.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation

/// A mailbox: an address and, optionally, the name shown with it.
public struct SMTPAddress: Sendable, Equatable {
    public var address: String
    public var name: String?

    public init(_ address: String, name: String? = nil) {
        self.address = address
        self.name = name
    }
}

/// A plain-text email.
public struct SMTPMessage: Sendable, Equatable {
    public var from: SMTPAddress
    public var to: [SMTPAddress]
    public var subject: String
    public var textBody: String
    /// Where replies go instead of `from`.
    public var replyTo: SMTPAddress?

    public init(from: SMTPAddress, to: [SMTPAddress], subject: String, textBody: String, replyTo: SMTPAddress? = nil) {
        self.from = from
        self.to = to
        self.subject = subject
        self.textBody = textBody
        self.replyTo = replyTo
    }
}

/// Turns a message into what goes after `DATA` (RFC 5322 with MIME).
///
/// Every line it writes is a header field, a folded continuation (starting with a space), the
/// blank line, or base64 (whose alphabet has no `.`), so no line starts with a dot and the
/// message needs no dot-stuffing (RFC 5321 §4.5.2). Names and subjects that aren't plain
/// printable ASCII are written as RFC 2047 encoded words, which also keeps line breaks in
/// them from becoming new header fields.
enum SMTPMessageEncoder {
    static let lineEnd = "\r\n"
    static let fold = "\r\n "
    static let bodyLineLength = 76
    /// RFC 5322 recommends header lines of at most 78 characters.
    static let headerLineLength = 78
    /// Bytes of text per encoded word: 45 bytes are 60 base64 characters, which with the 12
    /// of `=?utf-8?B?…?=` stays within RFC 2047's 75.
    static let encodedWordBytes = 45
    static let encodedWordPrefix = "=?utf-8?B?"
    static let encodedWordSuffix = "?="
    static let maximumAddressLength = 254
    static let printableASCII = UInt8(0x20)...UInt8(0x7E)
    static let addressCharacters = UInt8(0x21)...UInt8(0x7E)
    static let forbiddenInAddress: Set<UInt8> = [UInt8(ascii: "<"), UInt8(ascii: ">")]
    static let at: Character = "@"

    enum Header {
        static let date = "Date: "
        static let from = "From: "
        static let replyTo = "Reply-To: "
        static let to = "To: "
        static let subject = "Subject: "
        static let messageID = "Message-ID: "
        static let mime = "MIME-Version: 1.0"
        static let contentType = "Content-Type: text/plain; charset=utf-8"
        static let encoding = "Content-Transfer-Encoding: base64"
        static let recipientSeparator = ","
    }

    /// Checks that `address` can go between the angle brackets of `MAIL FROM` and `RCPT TO`.
    static func validate(_ address: String) throws(SMTPError) {
        let bytes = Array(address.utf8)
        guard bytes.count <= maximumAddressLength,
              bytes.allSatisfy({ addressCharacters.contains($0) && !forbiddenInAddress.contains($0) }),
              let separator = address.lastIndex(of: at), separator != address.startIndex,
              address.index(after: separator) != address.endIndex
        else { throw .invalidAddress }
    }

    /// The part after the last `@` of a valid address.
    static func domain(of address: String) -> Substring {
        address[address.index(after: address.lastIndex(of: at)!)...]
    }

    /// Checks the sender and every recipient.
    static func validate(_ message: SMTPMessage) throws(SMTPError) {
        guard !message.to.isEmpty else { throw .noRecipients }
        try validate(message.from.address)
        if let replyTo = message.replyTo { try validate(replyTo.address) }
        for recipient in message.to { try validate(recipient.address) }
    }

    /// The message's header and body, each line ending in CRLF. `message` must be valid.
    static func encode(_ message: SMTPMessage, date: Date, messageID: String) -> String {
        let recipients = message.to.map(mailbox).joined(separator: Header.recipientSeparator + fold)
        let header = [
            Header.date + rfc5322Date(date),
            Header.from + mailbox(message.from),
        ] + (message.replyTo.map { [Header.replyTo + mailbox($0)] } ?? []) + [
            Header.to + recipients,
            Header.subject + text(message.subject, after: Header.subject),
            Header.messageID + "<\(messageID)>",
            Header.mime,
            Header.contentType,
            Header.encoding,
        ]
        let body = Data(message.textBody.utf8).base64EncodedString()
        let bodyLines = stride(from: 0, to: body.count, by: bodyLineLength).map { offset in
            let start = body.index(body.startIndex, offsetBy: offset)
            let end = body.index(start, offsetBy: bodyLineLength, limitedBy: body.endIndex) ?? body.endIndex
            return String(body[start..<end])
        }
        return (header + [""] + bodyLines).map { $0 + lineEnd }.joined()
    }

    /// `"Name" <address>`, `=?utf-8?B?…?= <address>`, or `<address>` without a name.
    static func mailbox(_ mailbox: SMTPAddress) -> String {
        guard let name = mailbox.name, !name.isEmpty else { return "<\(mailbox.address)>" }
        let phrase = isPrintableASCII(name)
            ? "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            : encodedWords(name)
        return phrase + " <\(mailbox.address)>"
    }

    /// Unstructured header text: as it is when it's printable ASCII and fits on the line,
    /// otherwise as encoded words.
    static func text(_ value: String, after field: String) -> String {
        isPrintableASCII(value) && field.count + value.utf8.count <= headerLineLength ? value : encodedWords(value)
    }

    static func isPrintableASCII(_ value: String) -> Bool {
        value.utf8.allSatisfy(printableASCII.contains)
    }

    /// `value` as base64 encoded words of whole characters, folded one per line. A single
    /// character longer than a word's share (a long run of combining marks) gets a word of its
    /// own rather than being split.
    static func encodedWords(_ value: String) -> String {
        var chunks: [String] = []
        var current = ""
        for character in value {
            if !current.isEmpty, current.utf8.count + character.utf8.count > encodedWordBytes {
                chunks.append(current)
                current = ""
            }
            current.append(character)
        }
        chunks.append(current)
        return chunks
            .map { encodedWordPrefix + Data($0.utf8).base64EncodedString() + encodedWordSuffix }
            .joined(separator: fold)
    }

    static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let secondsPerDay = 86_400
    /// 1 January 1970 was a Thursday.
    static let epochWeekday = 4

    /// `Wed, 02 Dec 2026 18:05:09 +0000`, in UTC (RFC 5322 §3.3).
    static func rfc5322Date(_ date: Date) -> String {
        let seconds = Int(date.timeIntervalSince1970.rounded(.down))
        let days = Int((Double(seconds) / Double(secondsPerDay)).rounded(.down))
        let secondOfDay = seconds - days * secondsPerDay
        let (year, month, day) = civilDate(daysSinceEpoch: days)
        let weekday = ((days + epochWeekday) % 7 + 7) % 7
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(weekdays[weekday]), \(two(day)) \(months[month - 1]) \(year) "
            + "\(two(secondOfDay / 3600)):\(two(secondOfDay / 60 % 60)):\(two(secondOfDay % 60)) +0000"
    }

    /// The proleptic Gregorian date of a day count from 1970-01-01 (Howard Hinnant's
    /// `civil_from_days`).
    static func civilDate(daysSinceEpoch: Int) -> (year: Int, month: Int, day: Int) {
        let z = daysSinceEpoch + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}
