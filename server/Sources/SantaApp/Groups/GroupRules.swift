//
//  GroupRules.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

import Foundation

/// Fixed rules for groups, members and wishlists (spec §5.3, §5.6). The member limit is
/// configuration (`AppConfig.Limits`), not a rule here.
enum GroupRules {
    static let nameLengths = 1...80
    static let maximumDescriptionLength = 1000
    static let secretNameLengths = 1...30
    /// How many secret-name suggestions one request may ask for, and how many it gets by default.
    static let secretNameSuggestionCounts = 1...10
    static let defaultSecretNameSuggestions = 5

    static let maximumWishlistItems = 50
    static let wishlistTitleLengths = 1...200
    static let maximumWishlistURLLength = 2000
    static let maximumWishlistNoteLength = 500
    static let wishlistURLSchemes: Set<String> = ["http", "https"]

    /// The organizer may send a wishlist reminder at most once in this long, per group.
    static let reminderInterval: TimeInterval = 24 * 60 * 60

    /// Failed invite-code lookups allowed per user in `inviteLookupWindow` (spec §5.3): the
    /// default of `AppConfig.Limits`.
    static let failedInviteLookups = 10
    static let inviteLookupWindow: TimeInterval = 60 * 60

    /// Trims whitespace at both ends.
    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An exchange date sent on create or edit may not be before yesterday in UTC, which
    /// leaves room for every time zone (spec §5.3).
    static func isAcceptableExchangeDate(_ date: CalendarDate, now: Date) -> Bool {
        date >= CalendarDate(now, in: .utc).adding(days: -1)
    }

    /// ISO 4217 codes, from Foundation's list.
    static let currencyCodes: Set<String> = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    /// An `http` or `https` URL with a host, at most `maximumWishlistURLLength` characters.
    static func isAcceptableWishlistURL(_ text: String) -> Bool {
        guard text.count <= maximumWishlistURLLength, let components = URLComponents(string: text),
            let scheme = components.scheme?.lowercased(), wishlistURLSchemes.contains(scheme),
            let host = components.host, !host.isEmpty
        else { return false }
        return true
    }
}

/// A calendar date with no time zone, `YYYY-MM-DD` (spec §10).
struct CalendarDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    /// Parses `YYYY-MM-DD`, rejecting dates that don't exist (`2026-02-30`).
    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        var components = DateComponents(year: year, month: month, day: day)
        components.calendar = .utcGregorian
        guard components.isValidDate else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// The date `instant` falls on in `timeZone`.
    init(_ instant: Date, in timeZone: TimeZone) {
        var calendar = Calendar.utcGregorian
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: instant)
        self.year = components.year!
        self.month = components.month!
        self.day = components.day!
    }

    private init(components: DateComponents) {
        self.year = components.year!
        self.month = components.month!
        self.day = components.day!
    }

    func adding(days: Int) -> CalendarDate {
        let calendar = Calendar.utcGregorian
        let start = calendar.date(from: DateComponents(year: year, month: month, day: day))!
        let moved = calendar.date(byAdding: .day, value: days, to: start)!
        return CalendarDate(components: calendar.dateComponents([.year, .month, .day], from: moved))
    }

    var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func < (lhs: CalendarDate, rhs: CalendarDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

extension Calendar {
    static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .utc
        return calendar
    }()
}

extension TimeZone {
    static let utc = TimeZone(identifier: "UTC")!
}

/// Invite codes: 8 characters of Crockford base32, about 40 bits (spec §5.3).
enum InviteCode {
    static let length = 8
    /// Crockford's alphabet: digits and letters without I, L, O and U.
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// A new random code from the system CSPRNG.
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
    }

    /// The code as stored, from what someone typed: case-insensitive, hyphens and spaces
    /// ignored, and I or L read as 1 and O as 0, as Crockford's decoding does. Nil if it
    /// can't be a code.
    static func normalize(_ typed: String) -> String? {
        let code = String(typed.uppercased().compactMap { character -> Character? in
            switch character {
            case "-", " ": nil
            case "I", "L": "1"
            case "O": "0"
            default: character
            }
        })
        guard code.count == length, code.allSatisfy(alphabet.contains) else { return nil }
        return code
    }
}
