//
//  AppServices.swift
//  SecretSantaServer
//
//  Created by Abilash S on 01/12/26.
//

import Logging
import PostgresNIO

/// Everything handlers and middleware use, built once at startup.
struct AppServices: Sendable {
    let config: AppConfig
    let postgres: PostgresClient
    let timeSource: any TimeSource
    let tokens: AccessTokens
    let userStore: UserStore
    let identityStore: IdentityStore
    let sessionStore: SessionStore
    let sessions: Sessions
    let users: Users
    let accounts: Accounts

    /// - Throws: `ConfigurationError` if the signing key is missing or invalid.
    init(config: AppConfig, postgres: PostgresClient, timeSource: any TimeSource, logger: Logger) async throws {
        let key = try SigningKey(configured: config.auth.signingKey)
        let tokens = await AccessTokens(
            key: key, issuer: config.auth.issuer, audience: config.auth.audience, timeSource: timeSource
        )
        let userStore = UserStore(logger: logger)
        let identityStore = IdentityStore(logger: logger)
        let sessionStore = SessionStore(logger: logger)
        let sessions = Sessions(
            postgres: postgres, store: sessionStore, tokens: tokens, timeSource: timeSource, logger: logger
        )
        let users = Users(
            postgres: postgres, userStore: userStore, identityStore: identityStore,
            currentTermsVersion: config.terms.currentVersion
        )
        self.config = config
        self.postgres = postgres
        self.timeSource = timeSource
        self.tokens = tokens
        self.userStore = userStore
        self.identityStore = identityStore
        self.sessionStore = sessionStore
        self.sessions = sessions
        self.users = users
        self.accounts = Accounts(
            postgres: postgres, userStore: userStore, identityStore: identityStore, sessions: sessions,
            users: users, timeSource: timeSource, logger: logger
        )
    }
}
