//
//  AppServices.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Logging
import PostgresNIO
import SMTPClient

/// Everything handlers and middleware use, built once at startup.
struct AppServices: Sendable {
    let config: AppConfig
    let postgres: PostgresClient
    let timeSource: any TimeSource
    let logs: Logs
    let tokens: AccessTokens
    let userStore: UserStore
    let identityStore: IdentityStore
    let sessionStore: SessionStore
    let sessions: Sessions
    let users: Users
    let accounts: Accounts
    let emailChallengeStore: EmailChallengeStore
    let emailSignIn: EmailSignIn
    let appleTokenStore: AppleTokenStore
    let providerSignIn: ProviderSignIn
    let groupStore: GroupStore
    let membershipStore: MembershipStore
    let wishlistStore: WishlistStore
    let rateLimitStore: RateLimitStore
    let groups: GroupService
    let members: MemberService
    let wishlists: WishlistService
    let drawStore: DrawStore
    let joinRequestStore: JoinRequestStore
    let draws: DrawService

    /// - Parameters:
    ///   - emailSender: Overrides the sender `config.email.sender` names; tests pass one that
    ///     captures emails.
    ///   - providerClients: Overrides the clients that call Apple and Google; tests pass fakes.
    /// - Throws: `ConfigurationError` if a key is missing or invalid, the email sender is
    ///   unknown, or Apple is partly configured.
    init(
        config: AppConfig,
        postgres: PostgresClient,
        timeSource: any TimeSource,
        logs: Logs,
        emailSender: (any EmailSender)? = nil,
        providerClients: ProviderClients? = nil
    ) async throws {
        let key = try SigningKey(configured: config.auth.signingKey)
        let codeKey = try EmailCodeKey(configured: config.auth.emailCodeKey)
        let configuredSender = try Self.emailSender(config.email, logger: logs.logger(.email))
        let google = GoogleSettings(config.google)
        let apple = try AppleSettings(config.apple)
        let tokens = await AccessTokens(
            key: key,
            issuer: config.auth.issuer,
            audience: config.auth.audience,
            timeSource: timeSource,
            logger: logs.logger(.auth)
        )
        let database = logs.logger(.database)
        let userStore = UserStore(logger: database)
        let identityStore = IdentityStore(logger: database)
        let sessionStore = SessionStore(logger: database)
        let sessions = Sessions(
            postgres: postgres, store: sessionStore, tokens: tokens, timeSource: timeSource,
            logger: logs.logger(.sessions)
        )
        let users = Users(
            postgres: postgres, userStore: userStore, identityStore: identityStore,
            currentTermsVersion: config.terms.currentVersion, logger: logs.logger(.users)
        )
        self.config = config
        self.postgres = postgres
        self.timeSource = timeSource
        self.logs = logs
        self.tokens = tokens
        self.userStore = userStore
        self.identityStore = identityStore
        self.sessionStore = sessionStore
        self.sessions = sessions
        self.users = users
        let accounts = Accounts(
            postgres: postgres, userStore: userStore, identityStore: identityStore, sessions: sessions,
            users: users, timeSource: timeSource, logger: logs.logger(.accounts)
        )
        self.accounts = accounts
        let emailChallengeStore = EmailChallengeStore(logger: database)
        self.emailChallengeStore = emailChallengeStore
        self.emailSignIn = EmailSignIn(
            postgres: postgres,
            store: emailChallengeStore,
            codeKey: codeKey,
            sender: emailSender ?? configuredSender,
            accounts: accounts,
            publicBaseURL: config.http.publicBaseURL,
            limits: config.limits,
            timeSource: timeSource,
            logger: logs.logger(.email)
        )

        let accountsLogger = logs.logger(.accounts)
        let keysFetcher = providerClients?.keys ?? HTTPKeysFetcher()
        let appleTokenStore = AppleTokenStore(logger: database)
        self.appleTokenStore = appleTokenStore
        self.providerSignIn = ProviderSignIn(
            google: google,
            apple: apple,
            googleKeys: ProviderKeys(
                url: ProviderRules.googleKeysURL, fetcher: keysFetcher, timeSource: timeSource, logger: accountsLogger
            ),
            appleKeys: ProviderKeys(
                url: ProviderRules.appleKeysURL, fetcher: keysFetcher, timeSource: timeSource, logger: accountsLogger
            ),
            appleTokens: providerClients?.appleTokens ?? apple.map { AppleTokenClient(settings: $0, timeSource: timeSource) },
            appleTokenStore: appleTokenStore,
            postgres: postgres,
            accounts: accounts,
            timeSource: timeSource,
            logger: accountsLogger
        )

        let groupsLogger = logs.logger(.groups)
        let groupStore = GroupStore(logger: database)
        let membershipStore = MembershipStore(logger: database)
        let wishlistStore = WishlistStore(logger: database)
        let rateLimitStore = RateLimitStore(logger: database)
        let groupService = GroupService(
            postgres: postgres, groups: groupStore, memberships: membershipStore, timeSource: timeSource,
            logger: groupsLogger
        )
        self.groupStore = groupStore
        self.membershipStore = membershipStore
        self.wishlistStore = wishlistStore
        self.rateLimitStore = rateLimitStore
        self.groups = groupService
        let drawStore = DrawStore(logger: database)
        let joinRequestStore = JoinRequestStore(logger: database)
        let draws = DrawService(
            postgres: postgres, groupService: groupService, groups: groupStore, memberships: membershipStore,
            draws: drawStore, wishlists: wishlistStore, requests: joinRequestStore, maxMembers: config.limits.maxMembers,
            maxExclusions: config.limits.maxExclusions, timeSource: timeSource, logger: groupsLogger
        )
        self.drawStore = drawStore
        self.joinRequestStore = joinRequestStore
        self.draws = draws
        self.members = MemberService(
            postgres: postgres, groupService: groupService, draws: draws, groups: groupStore, memberships: membershipStore,
            requests: joinRequestStore, rateLimits: rateLimitStore, maxMembers: config.limits.maxMembers,
            failedInviteLookups: config.limits.failedInviteLookups, timeSource: timeSource, logger: groupsLogger
        )
        self.wishlists = WishlistService(
            postgres: postgres, groupService: groupService, groups: groupStore, memberships: membershipStore,
            wishlists: wishlistStore, timeSource: timeSource, logger: groupsLogger
        )

    }

    /// The sender `EMAIL_SENDER` names.
    ///
    /// - Throws: `ConfigurationError.unknownEmailSender` for anything else, rather than
    ///   quietly writing emails to the log.
    static func emailSender(_ config: AppConfig.Email, logger: Logger) throws(ConfigurationError) -> any EmailSender {
        switch EmailSenderKind(rawValue: config.sender) {
        case .log:
            return LogEmailSender(logger: logger)
        case .smtp:
            let client = SMTPClient(configuration: try SMTPConfiguration(config.smtp))
            return SMTPEmailSender(client: client, from: SMTPAddress(config.fromAddress, name: config.fromName), logger: logger)
        case nil:
            throw .unknownEmailSender(config.sender)
        }
    }
}
