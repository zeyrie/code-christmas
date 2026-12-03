//
//  Application+build.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import Foundation
public import Hummingbird
import Jobs
import JobsPostgres
import Logging
import OpenAPIHummingbird
import PostgresMigrations
import PostgresNIO
import SantaAPI
import ServiceLifecycle
import SMTPClient

/// Builds the server. Used by the executable and by tests.
///
/// Before the server accepts requests, all pending database migrations are applied.
///
/// - Parameters:
///   - timeSource: The clock every expiry decision uses. Tests pass one they control.
///   - logHandlers: Where log lines go. Defaults to standard output in the configured format;
///     tests pass one that captures them.
///   - emailSender: Overrides the sender `EMAIL_SENDER` names; tests pass one that captures emails.
///   - providerClients: Overrides the clients that call Apple and Google; tests pass fakes.
/// - Throws: `ConfigurationError` if required configuration is missing or invalid, so the
///   server refuses to start.
public func buildApplication(
    config: AppConfig,
    timeSource: any TimeSource = SystemTimeSource(),
    logHandlers: Logs.HandlerFactory? = nil,
    emailSender: (any EmailSender)? = nil,
    providerClients: ProviderClients? = nil
) async throws -> some ApplicationProtocol {
    try await buildApplication(
        config: config, timeSource: timeSource, logHandlers: logHandlers, emailSender: emailSender,
        providerClients: providerClients, notificationQueue: nil, pushSender: nil
    )
}

/// `buildApplication`, with the notification queue and push sender tests replace.
///
/// - Parameters:
///   - notificationQueue: Overrides the Postgres job queue notifications go to; tests pass one
///     that records them.
///   - pushSender: Overrides the sender the push settings make; tests pass one that captures.
func buildApplication(
    config: AppConfig,
    timeSource: any TimeSource = SystemTimeSource(),
    logHandlers: Logs.HandlerFactory? = nil,
    emailSender: (any EmailSender)? = nil,
    providerClients: ProviderClients? = nil,
    notificationQueue: (any NotificationEventQueue)?,
    pushSender: (any PushSender)?
) async throws -> some ApplicationProtocol {
    let logs = try Logs(
        defaultLevel: config.logLevel,
        componentLevels: config.logComponentLevels,
        format: config.logFormat,
        factory: logHandlers
    )
    let serverLogger = logs.logger(.server)
    let databaseLogger = logs.logger(.database)

    let postgres = Database.makeClient(config: config.postgres, logger: databaseLogger)
    let migrations = await Database.makeMigrations()
    // Notifications are delivered by background jobs in Postgres (spec §9). The job queue's
    // tables join the server's migrations.
    let notificationsLogger = logs.logger(.notifications)
    var jobQueue: JobQueue<PostgresJobQueue>?
    if notificationQueue == nil {
        jobQueue = JobQueue(
            await PostgresJobQueue(client: postgres, migrations: migrations, logger: notificationsLogger),
            logger: notificationsLogger
        )
    }
    let services = try await AppServices(
        config: config, postgres: postgres, timeSource: timeSource, logs: logs,
        notificationQueue: notificationQueue ?? JobsNotificationQueue(queue: jobQueue!, logger: notificationsLogger),
        emailSender: emailSender, providerClients: providerClients, pushSender: pushSender
    )
    var backgroundServices: [any Service] = []
    if let jobQueue {
        services.registerJobs(on: jobQueue)
        // Apple revocations still pending after account deletion (spec §3.3), every minute.
        var schedule = JobSchedule()
        schedule.addJob(AppleRevocationJob(), schedule: .everyMinute())
        backgroundServices = [jobQueue.processor(), await schedule.scheduler(on: jobQueue, named: AppleRevocationJob.jobName)]
    }

    let httpLogger = logs.logger(.http)
    let router = Router(context: AppRequestContext.self)
    // Outermost, so the access line sees the final status and every line has the request ID.
    router.add(middleware: RequestLoggingMiddleware(logger: httpLogger))
    // Outside the problem middleware, so error responses carry them too.
    router.add(middleware: SecurityHeadersMiddleware())
    router.add(middleware: ProblemMiddleware(logger: httpLogger))
    router.add(middleware: RequestBodyLimitMiddleware())
    router.add(middleware: ClientAddressMiddleware(trustedProxies: config.http.trustedProxies))

    // Outside the API (spec §10): the pages magic links and invites open in a browser, and the
    // files that let those links open the apps.
    router.get(.init(EmailRules.landingPath)) { _, _ in LandingPage.response() }
    let invitePage = InvitePage(appStoreURL: config.links.appStoreURL, playStoreURL: config.links.playStoreURL)
    router.get(.init(InvitePage.path)) { _, context in
        invitePage.response(code: context.parameters.get(InvitePage.codeParameter) ?? "")
    }
    let appLinks = try AppLinks(config.links)
    router.get(.init(AppLinks.appleAssociationPath)) { _, _ in AppLinks.response(appLinks.appleAssociation) }
    router.get(.init(AppLinks.androidAssociationPath)) { _, _ in AppLinks.response(appLinks.androidAssociation) }

    let auth = AuthMiddleware(
        tokens: services.tokens,
        sessions: services.sessions,
        currentTermsVersion: config.terms.currentVersion,
        rateLimiter: RequestRateLimiter(limit: config.limits.requestsPerUser, timeSource: timeSource),
        logger: logs.logger(.auth)
    )
    try APIHandler(services: services).registerHandlers(
        on: router,
        serverURL: APIContract.baseURL,
        middlewares: [EmptyBodyMiddleware(), auth]
    )

    var app = Application(
        // HEAD is answered around the router: routes are matched by method before any
        // middleware runs.
        responder: HeadResponder(router.buildResponder()),
        configuration: .init(address: .hostname(config.http.host, port: config.http.port)),
        services: [postgres] + backgroundServices,
        logger: serverLogger
    )
    app.beforeServerStarts { [databaseLogger] in
        try await migrations.apply(client: postgres, logger: databaseLogger, dryRun: false)
    }
    serverLogger.info(LogMessage.configured, metadata: [LogKey.configuration: .dictionary(config.loggableSummary(logs))])
    if emailSender == nil {
        // `AppServices` has already refused an unknown sender.
        switch EmailSenderKind(rawValue: config.email.sender)! {
        case .log: serverLogger.warning(LogMessage.emailLogMode)
        case .smtp where config.email.smtp.security == SMTPConfiguration.Security.none.rawValue:
            serverLogger.warning(LogMessage.smtpUnencrypted)
        case .smtp, .openship: break
        }
    }
    if pushSender == nil, !(try PushSettings(config.push)).isConfigured {
        serverLogger.warning(LogMessage.pushNotConfigured)
    }
    let unconfigured = [
        services.providerSignIn.apple == nil ? Components.Schemas.AuthProvider.apple.rawValue : nil,
        services.providerSignIn.google == nil ? Components.Schemas.AuthProvider.google.rawValue : nil,
    ].compactMap { $0 }
    if !unconfigured.isEmpty {
        serverLogger.warning(LogMessage.providersNotConfigured, metadata: [
            LogKey.providers: .array(unconfigured.map { .string($0) }),
        ])
    }
    return app
}

extension AppConfig {
    /// What the server is running with, for the startup line. No secrets: keys are left out
    /// (the server only gets this far when both are valid).
    func loggableSummary(_ logs: Logs) -> Logger.Metadata {
        [
            "version": .string(build.version),
            "revision": .string(build.revision),
            "http": "\(http.host):\(http.port)",
            "postgres": "\(postgres.username)@\(postgres.host):\(postgres.port)/\(postgres.database)",
            "auth_issuer": .string(auth.issuer),
            "auth_audience": .string(auth.audience),
            "email_sender": .string(email.sender),
            "smtp_host": .string(email.smtp.host ?? ""),
            "smtp_port": .string(email.smtp.port.map { "\($0)" } ?? ""),
            "smtp_security": .string(email.smtp.security),
            "smtp_username_set": "\(email.smtp.username != nil)",
            "email_reply_to": .string(email.replyTo ?? ""),
            "openship_key_set": "\(email.openShipAPIKey != nil)",
            "google_client_ids": .array(google.clientIDs.map { .string($0) }),
            "apple_bundle_ids": .array(apple.bundleIDs.map { .string($0) }),
            "apple_team_id": .string(apple.teamID ?? ""),
            "public_base_url": .string(http.publicBaseURL),
            "trusted_proxies": .array(http.trustedProxies.sorted().map { .string($0) }),
            "terms_version": "\(terms.currentVersion)",
            "max_members": "\(limits.maxMembers)",
            "max_exclusions": "\(limits.maxExclusions)",
            "email_starts_per_address": "\(limits.emailStartsPerAddress)",
            "email_starts_per_client": "\(limits.emailStartsPerClient)",
            "failed_invite_lookups": "\(limits.failedInviteLookups)",
            "log_format": .string(logFormat.rawValue),
            "log_levels": .dictionary(
                Dictionary(uniqueKeysWithValues: LogComponent.allCases.map {
                    ($0.rawValue, .string(logs.level(for: $0).rawValue))
                })
            ),
        ]
    }
}

extension AppServices {
    /// The background jobs: delivering notifications (spec §9), and retrying Apple revocations
    /// (spec §3.3).
    func registerJobs(on queue: JobQueue<some JobQueueDriver>) {
        queue.registerJob(parameters: NotificationJob.self) { [notifications] job, _ in
            try await notifications.deliver(job.event)
        }
        queue.registerJob(parameters: AppleRevocationJob.self) { [appleRevocations] _, _ in
            try await appleRevocations.retryDue()
        }
    }
}
