//
//  TimeSource.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

public import Foundation

/// Where the server gets the current time. Every expiry decision reads it from here, never
/// from `Date()` or the database's `now()`, so tests can move time forward.
public protocol TimeSource: Sendable {
    var now: Date { get }
}

/// The real clock.
public struct SystemTimeSource: TimeSource {
    public init() {}

    public var now: Date { Date() }
}
