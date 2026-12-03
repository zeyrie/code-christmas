//
//  SecretNameGenerator.swift
//  SecretSantaServer
//
//  Created by Abilash S on 03/12/26.
//

/// Festive secret names, "Adjective Noun" such as "Jolly Reindeer" (spec §5.6): suggested to
/// people choosing one, and given to anyone in a secret-names group who doesn't choose. English
/// only in v1 (spec §9).
enum SecretNameGenerator {
    static let adjectives = [
        "Jolly", "Merry", "Frosty", "Snowy", "Twinkling", "Cozy", "Sparkly", "Glittering",
        "Cheerful", "Gentle", "Brave", "Sleepy", "Dancing", "Giggling", "Fuzzy", "Golden",
        "Silver", "Starry", "Wintry", "Crisp", "Rosy", "Bright", "Swift", "Clever",
        "Happy", "Lucky", "Nimble", "Quiet", "Shiny", "Toasty", "Velvet", "Whistling",
        "Wandering", "Bouncy", "Peppermint", "Candlelit", "Moonlit", "Snug", "Jingly", "Sugary",
    ]
    static let nouns = [
        "Reindeer", "Snowman", "Mitten", "Pinecone", "Snowflake", "Penguin", "Elf", "Sleigh",
        "Lantern", "Acorn", "Robin", "Owl", "Fox", "Polar Bear", "Candle", "Cocoa",
        "Cookie", "Gumdrop", "Icicle", "Jingle Bell", "Nutcracker", "Ornament", "Pudding", "Ribbon",
        "Scarf", "Snowball", "Star", "Teddy", "Toboggan", "Wreath", "Yeti", "Walrus",
        "Hedgehog", "Badger", "Squirrel", "Holly", "Mistletoe", "Chestnut", "Marshmallow", "Gingerbread",
    ]
    static let separator = " "

    /// Every name the generator can make.
    static var all: [String] {
        adjectives.flatMap { adjective in nouns.map { adjective + separator + $0 } }
    }

    /// Up to `count` different names, none of them in `taken` (compared ignoring case, as
    /// uniqueness is). Fewer only if almost every name is taken.
    static func names(
        _ count: Int,
        excluding taken: some Sequence<String>,
        using generator: inout some RandomNumberGenerator
    ) -> [String] {
        let taken = Set(taken.map { $0.lowercased() })
        return Array(all.filter { !taken.contains($0.lowercased()) }.shuffled(using: &generator).prefix(count))
    }

    /// One name not in `taken`. A group holds at most `maxMembers` names, far fewer than the
    /// generator can make, so there's always one.
    static func name(excluding taken: some Sequence<String>, using generator: inout some RandomNumberGenerator) -> String {
        names(1, excluding: taken, using: &generator)[0]
    }
}
