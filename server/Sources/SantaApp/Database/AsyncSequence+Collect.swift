//
//  AsyncSequence+Collect.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

extension AsyncSequence {
    /// Reads every element. Query results must be read to the end before the same connection
    /// runs another query, so database code collects rows with this instead of returning
    /// from inside a `for try await` loop.
    func collect() async throws -> [Element] {
        var elements: [Element] = []
        for try await element in self {
            elements.append(element)
        }
        return elements
    }
}
