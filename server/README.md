# Secret Santa server

Swift 6.4 (tools version 6.4, Swift 6 language mode), Hummingbird 2, Postgres 18.
The production host needs a Swift 6.4 toolchain too. Behaviour: [`docs/spec.md`](../docs/spec.md).
Contract: [`api/openapi.yaml`](../api/openapi.yaml). Build order: [`docs/plan.md`](../docs/plan.md).

## Run locally

```sh
scripts/db.sh start          # Postgres 18 in Apple `container` on 127.0.0.1:5432
export AUTH_SIGNING_KEY="$(openssl rand -base64 32)"     # required
export AUTH_EMAIL_CODE_KEY="$(openssl rand -base64 32)"  # required
# Apple and Google sign-in are off unless configured; their endpoints answer 501 meanwhile.
swift run santa-server       # http://127.0.0.1:8080/v1/health → 204
swift test                   # needs the database running
scripts/linux-test.sh        # the same tests on Linux (Swift 6.4, Ubuntu 24.04) in Apple `container`
```

`scripts/db.sh` also has `stop`, `reset` (deletes the data), `psql` and `status`.

`scripts/linux-test.sh` mounts the repository read-only, uses the exact versions in
`Package.resolved`, and keeps its build output in the `santa-linux-build` volume, so only
the first run builds every dependency (about a minute). Extra arguments go to `swift test`,
for example `scripts/linux-test.sh --filter DrawEngineTests`. It uses 6 CPUs and 8 GB by
default; set `LINUX_TEST_CPUS` and `LINUX_TEST_MEMORY` to change that.

## Layout

| Target | Contents |
|---|---|
| `SantaAPI` | Types and server stubs generated from `api/openapi.yaml` (symlinked in). |
| `DrawEngine` | The draw (spec §6): check, single-cycle draw, insert, repair. Pure Swift, no dependencies. |
| `PushClient` | Sends push notifications through APNs (ES256 provider tokens, reused for 50 minutes) and FCM (HTTP v1, service-account OAuth). Depends only on AsyncHTTPClient and JWTKit, so it can become a package of its own. |
| `SMTPClient` | Sends plain-text email over SMTP: STARTTLS or implicit TLS, `AUTH PLAIN` or `LOGIN`, RFC 5322 and MIME encoding. Depends only on SwiftNIO and NIOSSL and knows nothing of the app, so it can become a package of its own. |
| `SantaApp` | `buildApplication`, configuration, error handling, database, migrations, `APIHandler`. |
| `SantaServer` | The `santa-server` executable. |
| `DrawEngineTests` | Property tests over seeded random groups, checked against brute force on small groups. No database needed. |
| `PushClientTests` | Both clients against fake services on localhost: signed tokens, payloads, token reuse, dead device tokens, refusals. |
| `SMTPClientTests` | The whole conversation against a scripted fake SMTP server on localhost (plain, STARTTLS and TLS, with a fixture certificate), plus the encoding. No database or network needed. |
| `SantaAppTests` | Swift Testing. Each test gets its own fresh database, dropped afterwards. |

Endpoints that aren't built yet are in `SantaApp/API/APIHandler+NotImplemented.swift` and
return `501 not_implemented`. When a segment implements one, move it out of that file.

Migrations are listed in `Database.migrations` and applied at startup, before the server
accepts requests. Append new ones; never edit or reorder applied ones.

## Conventions

**Swift settings.** Every target uses the Swift 6 language mode, so strict concurrency
checking is complete and data races are compile errors. It also enables the three upcoming
features the Hummingbird packages use (`swiftSettings` in `Package.swift`):

| Feature | Effect |
|---|---|
| `MemberImportVisibility` | A file must import every module whose members it uses. |
| `ExistentialAny` | Existentials must be written `any P`. |
| `InternalImportsByDefault` | Imports are internal; write `public import` when a public API exposes a type. |

`NonisolatedNonsendingByDefault`, `InferIsolatedConformances` and `ImmutableWeakCaptures`
are left off on purpose. The server has no global actors or `weak` captures, and Hummingbird
isn't built with `NonisolatedNonsendingByDefault`, so enabling it would mean `@concurrent`
annotations on every middleware.

**Stores own the SQL; services own the rules.**

| Layer | Holds | Example |
|---|---|---|
| Stores (`Database/Stores/`) | All SQL for a group of tables, and decoding rows into typed records. No rules. | `SessionStore.rotateToken(…)` |
| Services (`Auth/`, `Users/`, …) | The spec's rules, deciding what to read and write. No SQL. | `Sessions.refresh` decides rotate, reuse, expired or suspended |
| Handlers (`API/`) | Mapping between the generated API types and services. | `APIHandler.refreshTokens` |

Store methods take a `QueryRunner`: the connection pool, or the connection of a
transaction, so a service can run several stores in one transaction. Stores are concrete
types with no mocks; their tests (`StoreTests`) run against real Postgres, because the
behaviour that matters most (locks, constraints, rollback) only exists there.
`ArchitectureTests` fails if SQL or a direct query appears anywhere outside the stores,
the migrations and `QueryRunner.swift`.

**Logging.** Each part of the server has its own logger (`santa.server`, `http`, `auth`,
`sessions`, `accounts`, `users`, `email`, `groups`, `notifications`, `database`), so one part can be turned up in
production without the rest: `LOG_COMPONENT_LEVELS=auth=debug`.

| Level | Used for |
|---|---|
| `trace` | Driver internals (Postgres) |
| `debug` | Routine refusals: expired token, failed validation, onboarding gate, retries |
| `info` | Normal events: access line per request, sign-in (and how the account was found), session created or revoked, profile updated, magic link sent or redeemed |
| `notice` | Worth a look: a token that fails its signature or header checks, a suspended user acting, a burned challenge, a rate limit hit |
| `warning` | Likely abuse: a reused refresh token |
| `error` | Unexpected failures, with full detail (only in the log, never in the response) |

Rules for new code:
- Messages are fixed text in `LogMessage`; details go in metadata under `LogKey` names, so
  lines can be searched and counted.
- Metadata holds IDs, counts, reasons and durations. Never tokens, codes, email addresses,
  names, invite codes, secret names, group names or wishlist content (`LoggingTests` runs a whole session and fails if any appear).
- Every line written while handling a request gets `request_id`, plus `user_id` and
  `session_id` once authenticated, automatically.
- Each meaningful event is logged once, by the service that decides it, not by stores.

**No free-standing string literals.** Paths, media types, config keys and defaults, table
names, log messages, metadata keys and error text are each defined once and referenced
by name:

| Where | What |
|---|---|
| `SantaApp/Constants/Constants.swift` | `APIContract` (base path, media types, problem type), `ServerConstants`, `DatabaseConstants`, `LogMessage`, `LogMetadataKey`, `ErrorDetail` |
| `AppConfig.Key` / `AppConfig.Default` | Configuration key names and local defaults |
| `ErrorCode` | Error codes; the raw value is the wire value |
| `Tests/…/Support/Endpoint.swift` | Request paths used in tests |

The exceptions are SQL text, test names and test fixtures (such as a malformed JSON body,
or the environment variable names that `ConfigTests` pins on purpose).

**Tests.** See the testing rules in [`docs/plan.md`](../docs/plan.md). In short: tests
pin down rules rather than restating values, cover every line of logic, and are never
changed without discussing it first.

## Configuration

Read from environment variables. Defaults suit local development.

| Variable | Default |
|---|---|
| `HTTP_HOST` / `HTTP_PORT` | `127.0.0.1` / `8080` |
| `POSTGRES_HOST` / `POSTGRES_PORT` | `127.0.0.1` / `5432` |
| `POSTGRES_USER` / `POSTGRES_PASSWORD` / `POSTGRES_DATABASE` | `santa` / `santa` / `santa` |
| `AUTH_SIGNING_KEY` | none: **required**. Base64 of a 32-byte Ed25519 seed (`openssl rand -base64 32`). |
| `AUTH_EMAIL_CODE_KEY` | none: **required**. Base64 of 32 bytes, the key for magic-link code HMACs. |
| `AUTH_ISSUER` / `AUTH_AUDIENCE` | `secret-santa` / `secret-santa-api` |
| `GOOGLE_CLIENT_IDS` | none (Google sign-in off). Accepted ID-token audiences: the iOS client ID and the server client ID Android uses, comma-separated. |
| `APPLE_BUNDLE_IDS` / `APPLE_TEAM_ID` / `APPLE_KEY_ID` / `APPLE_PRIVATE_KEY` | none (Sign in with Apple off). All four or none: a partial set stops the server. The private key is the `.p8` PEM; newlines may be written as `\n`. |
| `EMAIL_SENDER` | `log`: writes emails, link and code included, to the log. Local work only; the server warns at startup. `smtp`: submits them to the `SMTP_*` server. `openship`: sends through OpenShip's API. |
| `EMAIL_FROM_ADDRESS` / `EMAIL_FROM_NAME` | `no-reply@santa.localhost` / `Secret Santa`. OpenShip's API takes a bare address, so it doesn't use the name. |
| `EMAIL_REPLY_TO` | none: where replies go, for a `From` address without an inbox |
| `OPENSHIP_MAIL_API_KEY` | none; required for `openship`. A sending key for the `From` address's domain. Secret. |
| `PUSH_APNS_TEAM_ID` / `PUSH_APNS_KEY_ID` / `PUSH_APNS_PRIVATE_KEY` / `PUSH_APNS_TOPIC` | none: all four turn on APNs (the `.p8` key's PEM, newlines may be `\n`; the topic is the iOS bundle ID). Partly set stops the server. |
| `PUSH_APNS_ENVIRONMENT` | `production`, or `sandbox` for development builds |
| `PUSH_FCM_SERVICE_ACCOUNT` | none: the Firebase service account key file's JSON turns on FCM. Without APNs or FCM, notifications are logged. |
| `LIMITS_REQUESTS_PER_USER` | `600`: requests per signed-in user per 10 minutes (spec §8), counted per instance |
| `LINKS_IOS_APP_IDS` | none: `TEAMID.bundle.id` of each iOS app; serves `apple-app-site-association` |
| `LINKS_ANDROID_PACKAGE` / `LINKS_ANDROID_CERT_FINGERPRINTS` | none: both serve `assetlinks.json` (fingerprints are the signing certificates' SHA-256, comma-separated). One without the other stops the server. |
| `LINKS_APP_STORE_URL` / `LINKS_PLAY_STORE_URL` | none: store links on the invite page |
| `SMTP_HOST` | none; required for `smtp` |
| `SMTP_SECURITY` | `starttls` (required upgrade, port 587), `tls` (implicit, 465), or `none` (test mailboxes such as Mailpit only; the server warns at startup) |
| `SMTP_PORT` | the usual port for `SMTP_SECURITY` |
| `SMTP_USERNAME` / `SMTP_PASSWORD` | none: both, or neither to send without logging in. Refused with `none`. |
| `SMTP_CLIENT_NAME` | `localhost`: the name given in `EHLO` |
| `HTTP_PUBLIC_BASE_URL` | `http://127.0.0.1:8080`: the origin used in emailed links |
| `HTTP_TRUSTED_PROXIES` | `127.0.0.1,::1`: proxies whose `X-Forwarded-For` is believed; addresses or CIDR ranges such as `10.0.0.0/8` |
| `TERMS_CURRENT_VERSION` | `1` |
| `LIMITS_MAX_MEMBERS` | `30` |
| `LIMITS_MAX_EXCLUSIONS` | `100` |
| `LIMITS_EMAIL_STARTS_PER_ADDRESS` / `LIMITS_EMAIL_STARTS_PER_CLIENT` | `5` / `20`: magic-link starts per hour (spec §4.4). Test environments raise the per-client one, since every automated request comes from one address. |
| `LIMITS_FAILED_INVITE_LOOKUPS` | `10`: unknown invite codes per user per hour (spec §5.3) |
| `LOG_LEVEL` | `info`: the level for every component without its own |
| `LOG_COMPONENT_LEVELS` | none. Per-component levels, such as `auth=debug,database=warning`. An unknown component or level stops the server. |
| `SANTA_VERSION` / `SANTA_REVISION` | `dev` / `unknown`. Set by the image, from the git tag and commit; not for operators. `/v1/health` returns the version as `Santa-Version`. |
| `LOG_FORMAT` | `text`; `json` writes one JSON object per line for log collectors |

Errors are returned as RFC 9457 `application/problem+json`, with a `code` from spec §10.
