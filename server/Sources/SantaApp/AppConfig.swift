//
//  AppConfig.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

public import Configuration
public import Logging

/// Server configuration, read once at startup.
///
/// Keys are hierarchical. With `EnvironmentVariablesProvider`, `postgres.host` is read
/// from `POSTGRES_HOST`, `limits.maxMembers` from `LIMITS_MAX_MEMBERS`, and so on.
/// Key names are in `Key`, and defaults for local development are in `Default`.
public struct AppConfig: Sendable {
    public struct HTTP: Sendable {
        public var host: String
        public var port: Int
    }

    public struct Postgres: Sendable {
        public var host: String
        public var port: Int
        public var username: String
        public var password: String
        public var database: String
    }

    /// Access-token settings (spec §4.1).
    public struct Auth: Sendable {
        /// `iss` of every access token.
        public var issuer: String
        /// `aud` of every access token.
        public var audience: String
        /// Base64 of the 32-byte Ed25519 private key seed that signs access tokens. Required:
        /// `buildApplication` refuses to start without a valid one. Generate one with
        /// `openssl rand -base64 32`.
        public var signingKey: String?
    }

    /// Terms of service (spec §3.2).
    public struct Terms: Sendable {
        /// The version users must have accepted to finish onboarding.
        public var currentVersion: Int
    }

    /// Product limits that the spec leaves to configuration (spec §5.3).
    public struct Limits: Sendable {
        /// Maximum members per group, counting pending join requests.
        public var maxMembers: Int
        /// Maximum exclusion pairs per group.
        public var maxExclusions: Int
    }

    /// Configuration key names. Scopes are joined with their keys, so `Key.HTTP.scope` +
    /// `Key.HTTP.port` is `http.port`, which is the `HTTP_PORT` environment variable.
    enum Key {
        enum HTTP {
            static let scope: ConfigKey = "http"
            static let host: ConfigKey = "host"
            static let port: ConfigKey = "port"
        }

        enum Postgres {
            static let scope: ConfigKey = "postgres"
            static let host: ConfigKey = "host"
            static let port: ConfigKey = "port"
            static let user: ConfigKey = "user"
            static let password: ConfigKey = "password"
            static let database: ConfigKey = "database"
        }

        enum Auth {
            static let scope: ConfigKey = "auth"
            static let issuer: ConfigKey = "issuer"
            static let audience: ConfigKey = "audience"
            static let signingKey: ConfigKey = "signingKey"
        }

        enum Terms {
            static let scope: ConfigKey = "terms"
            static let currentVersion: ConfigKey = "currentVersion"
        }

        enum Limits {
            static let scope: ConfigKey = "limits"
            static let maxMembers: ConfigKey = "maxMembers"
            static let maxExclusions: ConfigKey = "maxExclusions"
        }

        enum Log {
            static let scope: ConfigKey = "log"
            static let level: ConfigKey = "level"
        }
    }

    /// Defaults for local development. `scripts/db.sh` uses the same Postgres values;
    /// keep the two in sync.
    enum Default {
        enum HTTP {
            static let host = "127.0.0.1"
            static let port = 8080
        }

        enum Postgres {
            static let host = "127.0.0.1"
            static let port = 5432
            static let user = "santa"
            static let password = "santa"
            static let database = "santa"
        }

        enum Auth {
            static let issuer = "secret-santa"
            static let audience = "secret-santa-api"
        }

        enum Terms {
            static let currentVersion = 1
        }

        enum Limits {
            static let maxMembers = 30
            static let maxExclusions = 100
        }

        enum Log {
            static let level = Logger.Level.info
        }
    }

    public var http: HTTP
    public var postgres: Postgres
    public var auth: Auth
    public var terms: Terms
    public var limits: Limits
    public var logLevel: Logger.Level

    public init(reader: ConfigReader) {
        let http = reader.scoped(to: Key.HTTP.scope)
        self.http = HTTP(
            host: http.string(forKey: Key.HTTP.host, default: Default.HTTP.host),
            port: http.int(forKey: Key.HTTP.port, default: Default.HTTP.port)
        )

        let postgres = reader.scoped(to: Key.Postgres.scope)
        self.postgres = Postgres(
            host: postgres.string(forKey: Key.Postgres.host, default: Default.Postgres.host),
            port: postgres.int(forKey: Key.Postgres.port, default: Default.Postgres.port),
            username: postgres.string(forKey: Key.Postgres.user, default: Default.Postgres.user),
            password: postgres.string(
                forKey: Key.Postgres.password,
                isSecret: true,
                default: Default.Postgres.password
            ),
            database: postgres.string(forKey: Key.Postgres.database, default: Default.Postgres.database)
        )

        let auth = reader.scoped(to: Key.Auth.scope)
        self.auth = Auth(
            issuer: auth.string(forKey: Key.Auth.issuer, default: Default.Auth.issuer),
            audience: auth.string(forKey: Key.Auth.audience, default: Default.Auth.audience),
            signingKey: auth.string(forKey: Key.Auth.signingKey, isSecret: true)
        )

        let terms = reader.scoped(to: Key.Terms.scope)
        self.terms = Terms(
            currentVersion: terms.int(forKey: Key.Terms.currentVersion, default: Default.Terms.currentVersion)
        )

        let limits = reader.scoped(to: Key.Limits.scope)
        self.limits = Limits(
            maxMembers: limits.int(forKey: Key.Limits.maxMembers, default: Default.Limits.maxMembers),
            maxExclusions: limits.int(forKey: Key.Limits.maxExclusions, default: Default.Limits.maxExclusions)
        )

        let log = reader.scoped(to: Key.Log.scope)
        let level = log.string(forKey: Key.Log.level, default: Default.Log.level.rawValue)
        self.logLevel = Logger.Level(rawValue: level) ?? Default.Log.level
    }
}
