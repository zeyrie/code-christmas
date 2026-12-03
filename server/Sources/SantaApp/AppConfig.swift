//
//  AppConfig.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

public import Configuration
public import Logging
import PushClient
import SMTPClient

/// Server configuration, read once at startup.
///
/// Keys are hierarchical. With `EnvironmentVariablesProvider`, `postgres.host` is read
/// from `POSTGRES_HOST`, `limits.maxMembers` from `LIMITS_MAX_MEMBERS`, and so on.
/// Key names are in `Key`, and defaults for local development are in `Default`.
public struct AppConfig: Sendable {
    /// Which build this is: set by the image (`SANTA_VERSION`, `SANTA_REVISION`), not by
    /// operators.
    public struct Build: Sendable {
        /// The release version, such as `0.1.0-beta.1`, or `dev`.
        public var version: String
        /// The git commit the image was built from.
        public var revision: String
    }

    public struct HTTP: Sendable {
        public var host: String
        public var port: Int
        /// Addresses or CIDR ranges of reverse proxies (Caddy, Traefik) whose `X-Forwarded-For`
        /// is believed. Requests from anywhere else are identified by their own address.
        public var trustedProxies: Set<String>
        /// The server's public origin, such as `https://santa.example`, used in links sent by
        /// email.
        public var publicBaseURL: String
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
        /// Base64 of a 32-byte key for the HMAC of magic-link codes (spec §4.4). Required, like
        /// `signingKey`.
        public var emailCodeKey: String?
    }

    /// Sign in with Google (spec §4.3). Optional: configured only when `clientIDs` is set.
    public struct Google: Sendable {
        /// Accepted `aud` values: the iOS client ID and the server client ID Android uses.
        public var clientIDs: [String]
    }

    /// Sign in with Apple (spec §4.2). Optional: configured only when every field is set.
    public struct Apple: Sendable {
        /// Accepted `aud` values, and the `client_id` for code exchange.
        public var bundleIDs: [String]
        public var teamID: String?
        /// ID of the Sign in with Apple key the `.p8` file belongs to.
        public var keyID: String?
        /// The `.p8` key's PEM. Newlines may be written as `\n`.
        public var privateKey: String?
    }

    /// Push notifications (spec §9). Each service is on only when all its settings are set;
    /// without either, notifications are written to the log.
    public struct Push: Sendable {
        public var apnsTeamID: String?
        public var apnsKeyID: String?
        /// The APNs `.p8` key's PEM. Newlines may be written as `\n`.
        public var apnsPrivateKey: String?
        /// The iOS app's bundle ID.
        public var apnsTopic: String?
        /// `production` (the default) or `sandbox`, for development builds of the app.
        public var apnsEnvironment: String
        /// The Firebase service account key file's JSON.
        public var fcmServiceAccount: String?
    }

    /// Sending email (spec §11).
    public struct Email: Sendable {
        /// Which sender delivers email (`EMAIL_SENDER`). `log` writes each email, link and code
        /// included, to the log instead of sending it: for local work only. Checked at startup:
        /// an unknown value stops the server rather than falling back to `log`.
        public var sender: String
        /// The `From` of every email.
        public var fromAddress: String
        public var fromName: String
        /// Where replies go (`EMAIL_REPLY_TO`), when the `From` address has no inbox.
        public var replyTo: String?
        /// For `smtp`: the server to submit mail to (`SMTP_*`). Checked at startup when
        /// `smtp` is the sender.
        public var smtp: SMTP
        /// For `openship`: the sending API's key (`OPENSHIP_MAIL_API_KEY`). Checked at
        /// startup when `openship` is the sender.
        public var openShipAPIKey: String?
    }

    /// The SMTP server for `EMAIL_SENDER=smtp`: a provider's submission server, or a test
    /// mailbox such as Mailpit.
    public struct SMTP: Sendable {
        public var host: String?
        /// Defaults to the usual port for `security`: 587, 465 or 25.
        public var port: Int?
        /// `starttls` (the default), `tls`, or `none` for test mailboxes only.
        public var security: String
        /// Set both, or neither to send without logging in.
        public var username: String?
        public var password: String?
        /// The name the server gives in `EHLO`.
        public var clientName: String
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
        /// Magic-link starts per address per hour (spec §4.4).
        public var emailStartsPerAddress: Int
        /// Magic-link starts per client address per hour (spec §4.4). Every request of an
        /// automated test run comes from one address, so test environments raise this.
        public var emailStartsPerClient: Int
        /// Unknown invite codes per user per hour (spec §5.3).
        public var failedInviteLookups: Int
        /// Requests per signed-in user per 10 minutes, across the API (spec §8).
        public var requestsPerUser: Int
    }

    /// What lets links open the apps (spec §10): Universal Links and App Links, and the store
    /// links on the invite page. Each part is served only once it's set.
    public struct Links: Sendable {
        /// `TEAMID.bundle.id` of each iOS app, for `apple-app-site-association`.
        public var iosAppIDs: [String]
        /// The Android app's package, for `assetlinks.json`, with its signing certificates'
        /// SHA-256 fingerprints.
        public var androidPackage: String?
        public var androidCertFingerprints: [String]
        public var appStoreURL: String?
        public var playStoreURL: String?
    }

    /// Configuration key names. Scopes are joined with their keys, so `Key.HTTP.scope` +
    /// `Key.HTTP.port` is `http.port`, which is the `HTTP_PORT` environment variable.
    enum Key {
        enum HTTP {
            static let scope: ConfigKey = "http"
            static let host: ConfigKey = "host"
            static let port: ConfigKey = "port"
            static let trustedProxies: ConfigKey = "trustedProxies"
            static let publicBaseURL: ConfigKey = "publicBaseURL"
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
            static let emailCodeKey: ConfigKey = "emailCodeKey"
        }

        enum Email {
            static let scope: ConfigKey = "email"
            static let sender: ConfigKey = "sender"
            static let fromAddress: ConfigKey = "fromAddress"
            static let fromName: ConfigKey = "fromName"
            static let replyTo: ConfigKey = "replyTo"
        }

        enum OpenShip {
            static let scope: ConfigKey = "openship"
            static let mailAPIKey: ConfigKey = "mailApiKey"
        }

        enum Push {
            static let scope: ConfigKey = "push"
            static let apnsTeamID: ConfigKey = "apnsTeamId"
            static let apnsKeyID: ConfigKey = "apnsKeyId"
            static let apnsPrivateKey: ConfigKey = "apnsPrivateKey"
            static let apnsTopic: ConfigKey = "apnsTopic"
            static let apnsEnvironment: ConfigKey = "apnsEnvironment"
            static let fcmServiceAccount: ConfigKey = "fcmServiceAccount"
        }

        enum SMTP {
            static let scope: ConfigKey = "smtp"
            static let host: ConfigKey = "host"
            static let port: ConfigKey = "port"
            static let security: ConfigKey = "security"
            static let username: ConfigKey = "username"
            static let password: ConfigKey = "password"
            static let clientName: ConfigKey = "clientName"
        }

        enum Google {
            static let scope: ConfigKey = "google"
            static let clientIDs: ConfigKey = "clientIds"
        }

        enum Apple {
            static let scope: ConfigKey = "apple"
            static let bundleIDs: ConfigKey = "bundleIds"
            static let teamID: ConfigKey = "teamId"
            static let keyID: ConfigKey = "keyId"
            static let privateKey: ConfigKey = "privateKey"
        }

        enum Terms {
            static let scope: ConfigKey = "terms"
            static let currentVersion: ConfigKey = "currentVersion"
        }

        enum Limits {
            static let scope: ConfigKey = "limits"
            static let maxMembers: ConfigKey = "maxMembers"
            static let maxExclusions: ConfigKey = "maxExclusions"
            static let emailStartsPerAddress: ConfigKey = "emailStartsPerAddress"
            static let emailStartsPerClient: ConfigKey = "emailStartsPerClient"
            static let failedInviteLookups: ConfigKey = "failedInviteLookups"
            static let requestsPerUser: ConfigKey = "requestsPerUser"
        }

        enum Build {
            static let scope: ConfigKey = "santa"
            static let version: ConfigKey = "version"
            static let revision: ConfigKey = "revision"
        }

        enum Links {
            static let scope: ConfigKey = "links"
            static let iosAppIDs: ConfigKey = "iosAppIds"
            static let androidPackage: ConfigKey = "androidPackage"
            static let androidCertFingerprints: ConfigKey = "androidCertFingerprints"
            static let appStoreURL: ConfigKey = "appStoreUrl"
            static let playStoreURL: ConfigKey = "playStoreUrl"
        }

        enum Log {
            static let scope: ConfigKey = "log"
            static let level: ConfigKey = "level"
            static let format: ConfigKey = "format"
            static let componentLevels: ConfigKey = "componentLevels"
        }
    }

    /// Defaults for local development. `scripts/db.sh` uses the same Postgres values;
    /// keep the two in sync.
    enum Default {
        enum HTTP {
            static let host = "127.0.0.1"
            static let port = 8080
            /// Caddy runs on the same host (spec §11).
            static let trustedProxies = ["127.0.0.1", "::1"]
            static let publicBaseURL = "http://127.0.0.1:8080"
        }

        enum Email {
            static let sender = EmailSenderKind.log.rawValue
            static let fromAddress = "no-reply@santa.localhost"
            static let fromName = "Secret Santa"
        }

        enum SMTP {
            static let security = SMTPConfiguration.Security.startTLS.rawValue
            static let clientName = SMTPConfiguration.defaultClientName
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
            static let format = LogFormat.text
        }

        enum Build {
            static let version = "dev"
            static let revision = "unknown"
        }
    }

    public var build: Build
    public var http: HTTP
    public var postgres: Postgres
    public var auth: Auth
    public var email: Email
    public var push: Push
    public var google: Google
    public var apple: Apple
    public var terms: Terms
    public var limits: Limits
    public var links: Links
    /// The level for every log component without its own (`LOG_LEVEL`). An unknown value
    /// falls back to `info`.
    public var logLevel: Logger.Level
    /// `text` or `json` (`LOG_FORMAT`). An unknown value falls back to `text`.
    public var logFormat: LogFormat
    /// Levels for single components, overriding `logLevel` (`LOG_COMPONENT_LEVELS`), such as
    /// `auth=debug,database=warning`. Checked at startup: an unknown component or level stops
    /// the server.
    public var logComponentLevels: String?

    public init(reader: ConfigReader) {
        let build = reader.scoped(to: Key.Build.scope)
        self.build = Build(
            version: build.string(forKey: Key.Build.version, default: Default.Build.version),
            revision: build.string(forKey: Key.Build.revision, default: Default.Build.revision)
        )
        let http = reader.scoped(to: Key.HTTP.scope)
        self.http = HTTP(
            host: http.string(forKey: Key.HTTP.host, default: Default.HTTP.host),
            port: http.int(forKey: Key.HTTP.port, default: Default.HTTP.port),
            trustedProxies: Set(http.stringArray(forKey: Key.HTTP.trustedProxies, default: Default.HTTP.trustedProxies)),
            publicBaseURL: http.string(forKey: Key.HTTP.publicBaseURL, default: Default.HTTP.publicBaseURL)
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
            signingKey: auth.string(forKey: Key.Auth.signingKey, isSecret: true),
            emailCodeKey: auth.string(forKey: Key.Auth.emailCodeKey, isSecret: true)
        )

        let email = reader.scoped(to: Key.Email.scope)
        self.email = Email(
            sender: email.string(forKey: Key.Email.sender, default: Default.Email.sender),
            fromAddress: email.string(forKey: Key.Email.fromAddress, default: Default.Email.fromAddress),
            fromName: email.string(forKey: Key.Email.fromName, default: Default.Email.fromName),
            replyTo: email.string(forKey: Key.Email.replyTo),
            smtp: SMTP(reader: reader.scoped(to: Key.SMTP.scope)),
            openShipAPIKey: reader.scoped(to: Key.OpenShip.scope).string(forKey: Key.OpenShip.mailAPIKey, isSecret: true)
        )

        let push = reader.scoped(to: Key.Push.scope)
        self.push = Push(
            apnsTeamID: push.string(forKey: Key.Push.apnsTeamID),
            apnsKeyID: push.string(forKey: Key.Push.apnsKeyID),
            apnsPrivateKey: push.string(forKey: Key.Push.apnsPrivateKey, isSecret: true),
            apnsTopic: push.string(forKey: Key.Push.apnsTopic),
            apnsEnvironment: push.string(forKey: Key.Push.apnsEnvironment, default: APNsConfiguration.Environment.production.rawValue),
            fcmServiceAccount: push.string(forKey: Key.Push.fcmServiceAccount, isSecret: true)
        )

        let google = reader.scoped(to: Key.Google.scope)
        self.google = Google(clientIDs: google.stringArray(forKey: Key.Google.clientIDs, default: []))

        let apple = reader.scoped(to: Key.Apple.scope)
        self.apple = Apple(
            bundleIDs: apple.stringArray(forKey: Key.Apple.bundleIDs, default: []),
            teamID: apple.string(forKey: Key.Apple.teamID),
            keyID: apple.string(forKey: Key.Apple.keyID),
            privateKey: apple.string(forKey: Key.Apple.privateKey, isSecret: true)
        )

        let terms = reader.scoped(to: Key.Terms.scope)
        self.terms = Terms(
            currentVersion: terms.int(forKey: Key.Terms.currentVersion, default: Default.Terms.currentVersion)
        )

        let limits = reader.scoped(to: Key.Limits.scope)
        self.limits = Limits(
            maxMembers: limits.int(forKey: Key.Limits.maxMembers, default: Default.Limits.maxMembers),
            maxExclusions: limits.int(forKey: Key.Limits.maxExclusions, default: Default.Limits.maxExclusions),
            emailStartsPerAddress: limits.int(forKey: Key.Limits.emailStartsPerAddress, default: EmailRules.startsPerEmail),
            emailStartsPerClient: limits.int(forKey: Key.Limits.emailStartsPerClient, default: EmailRules.startsPerClient),
            failedInviteLookups: limits.int(forKey: Key.Limits.failedInviteLookups, default: GroupRules.failedInviteLookups),
            requestsPerUser: limits.int(forKey: Key.Limits.requestsPerUser, default: AuthRules.requestsPerUser)
        )

        let links = reader.scoped(to: Key.Links.scope)
        self.links = Links(
            iosAppIDs: links.stringArray(forKey: Key.Links.iosAppIDs, default: []),
            androidPackage: links.string(forKey: Key.Links.androidPackage),
            androidCertFingerprints: links.stringArray(forKey: Key.Links.androidCertFingerprints, default: []),
            appStoreURL: links.string(forKey: Key.Links.appStoreURL),
            playStoreURL: links.string(forKey: Key.Links.playStoreURL)
        )

        let log = reader.scoped(to: Key.Log.scope)
        let level = log.string(forKey: Key.Log.level, default: Default.Log.level.rawValue)
        self.logLevel = Logger.Level(rawValue: level) ?? Default.Log.level
        let format = log.string(forKey: Key.Log.format, default: Default.Log.format.rawValue)
        self.logFormat = LogFormat(rawValue: format) ?? Default.Log.format
        self.logComponentLevels = log.string(forKey: Key.Log.componentLevels)
    }
}

extension AppConfig.SMTP {
    init(reader smtp: ConfigReader) {
        self.init(
            host: smtp.string(forKey: AppConfig.Key.SMTP.host),
            port: smtp.int(forKey: AppConfig.Key.SMTP.port),
            security: smtp.string(forKey: AppConfig.Key.SMTP.security, default: AppConfig.Default.SMTP.security),
            username: smtp.string(forKey: AppConfig.Key.SMTP.username),
            password: smtp.string(forKey: AppConfig.Key.SMTP.password, isSecret: true),
            clientName: smtp.string(forKey: AppConfig.Key.SMTP.clientName, default: AppConfig.Default.SMTP.clientName)
        )
    }
}
