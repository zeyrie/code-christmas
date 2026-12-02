//
//  UUID+Wire.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Foundation

extension UUID {
    /// The form used in the API and in tokens: lowercase, as RFC 9562 recommends.
    var wire: String { uuidString.lowercased() }

    /// Parses an ID from the API or a token. Accepts either case.
    init?(wire: String) {
        self.init(uuidString: wire)
    }
}
