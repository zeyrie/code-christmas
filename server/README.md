# Secret Santa server

Swift 6.4 (tools version 6.4, Swift 6 language mode), Hummingbird 2, Postgres 18.
The production host needs a Swift 6.4 toolchain too. Behaviour: [`docs/spec.md`](../docs/spec.md).
Contract: [`api/openapi.yaml`](../api/openapi.yaml). Build order: [`docs/plan.md`](../docs/plan.md).

## Run locally

```sh
scripts/db.sh start          # Postgres 18 in Apple `container` on 127.0.0.1:5432
export AUTH_SIGNING_KEY="$(openssl rand -base64 32)"   # required; the server won't start without it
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
| `SantaApp` | `buildApplication`, configuration, error handling, database, migrations, `APIHandler`. |
| `SantaServer` | The `santa-server` executable. |
| `DrawEngineTests` | Property tests over seeded random groups, checked against brute force on small groups. No database needed. |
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
| `AUTH_ISSUER` / `AUTH_AUDIENCE` | `secret-santa` / `secret-santa-api` |
| `TERMS_CURRENT_VERSION` | `1` |
| `LIMITS_MAX_MEMBERS` | `30` |
| `LIMITS_MAX_EXCLUSIONS` | `100` |
| `LOG_LEVEL` | `info` |

Errors are returned as RFC 9457 `application/problem+json`, with a `code` from spec §10.
