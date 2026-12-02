//
//  IPAddressRange.swift
//  SecretSantaServer
//
//  Created by Abilash S on 02/12/26.
//

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

/// An IP address or a CIDR range (`10.0.0.0/8`, `fd00::/8`), for trusted proxies whose exact
/// address can change, such as a reverse proxy's container.
struct IPAddressRange: Sendable, Equatable {
    /// The network's bytes: 4 for IPv4, 16 for IPv6.
    let bytes: [UInt8]
    let prefixLength: Int

    /// Parses `address` or `address/prefix`. Nil if it isn't one.
    init?(_ text: String) {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let bytes = Self.parse(parts[0]) else { return nil }
        let maximum = bytes.count * 8
        var prefix = maximum
        if parts.count == 2 {
            guard let value = Int(parts[1]), (0...maximum).contains(value) else { return nil }
            prefix = value
        }
        self.bytes = bytes
        self.prefixLength = prefix
    }

    /// Whether `address` is in this range. An IPv4-mapped IPv6 address (`::ffff:10.0.0.1`)
    /// counts as the IPv4 address it carries.
    func contains(_ address: String) -> Bool {
        guard let candidate = Self.parse(address), candidate.count == bytes.count else { return false }
        let wholeBytes = prefixLength / 8
        guard candidate.prefix(wholeBytes) == bytes.prefix(wholeBytes) else { return false }
        let remainingBits = prefixLength % 8
        guard remainingBits > 0 else { return true }
        let mask = UInt8(0xFF << (8 - remainingBits) & 0xFF)
        return candidate[wholeBytes] & mask == bytes[wholeBytes] & mask
    }

    /// The bytes of an IPv4 or IPv6 address, with IPv4-mapped IPv6 reduced to IPv4.
    static func parse(_ text: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { Array($0) }
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        let mappedPrefix: [UInt8] = Array(repeating: 0, count: 10) + [0xFF, 0xFF]
        return Array(bytes.prefix(12)) == mappedPrefix ? Array(bytes.suffix(4)) : bytes
    }
}
