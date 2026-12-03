# Server work plan

The server is built in segments, one at a time. Each segment is finished, meaning built,
tested, and reviewed, before the next one starts. Section numbers (§) refer to
[`spec.md`](spec.md). Client apps (iOS, Flutter) are planned separately.

Every segment ends with:
- `swift build` clean, with no warnings under Swift 6 strict concurrency.
- `swift test` green (Swift Testing), including new tests for that segment.
- The same build and tests green on Linux (`server/scripts/linux-test.sh`: Swift 6.4 on
  Ubuntu 24.04, the production platform), so nothing Apple-only slips in.
- `api/openapi.yaml` and `docs/spec.md` updated if anything changed.
- New behaviour logs its meaningful events (see the logging conventions in `server/README.md`),
  with tests that the events are logged and that nothing secret is.
- A review, then a commit only once you've approved it.

**Testing rules** (apply to every segment):
- Tests pin down rules: each one fails if the behaviour it describes changes. Prefer
  properties checked over many inputs (with a seeded generator, so failures reproduce) and
  independent ground truth (such as brute force on small inputs) over hand-picked examples.
- No pseudo-tests that only restate a value just set (`x = 5` then `#expect(x == 5)`),
  unless the value is itself a rule (for example a wire code from the spec).
- Every line of logic is covered. Code that no test can reach is removed or made a
  stated precondition.
- Finalized tests (committed at the end of a segment) are never changed, weakened or
  deleted without discussing it first. Tests still being written in the current segment
  can be adjusted freely until the segment is finalized.

## Order and dependencies

```
S0 Skeleton ─┬─▶ S2 Accounts & sessions ─┬─▶ S3 Magic link
             │                           └─▶ S4 Apple & Google
             │                           └─▶ S5 Groups & wishlists ─▶ S6 Exclusions & draw ─▶ S7 Changes after the draw
S1 Draw engine (pure Swift, no server) ──────────────────────────────▶ S6
                                                                                         S8 Notifications (after S5, wired into S6–S7)
                                                                                         S9 Account deletion (after S7, S8)
                                                                                         S10 Test deployment (last)
```

S1 doesn't depend on anything, so it can be built alongside S0 or S2.

---

## S0: Skeleton
**Goal:** a running Hummingbird server with the foundations every later segment uses.
- Swift package (newest tools version, Swift 6 mode): an executable app target, an app library target, and test targets.
- Hummingbird 2 app with configuration loaded from the environment, and `GET /health`.
- OpenAPI generator wired to `api/openapi.yaml`. Endpoints that haven't been built return `501`.
- Error middleware producing RFC 9457 problem+json with `code`.
- Postgres connection (`postgres-nio`), a migrations runner, and local Postgres via Apple `container` (a script to start and stop it).
- Test helpers: start the app against a fresh test database.

**Done when:** `GET /health` returns 204 in a test, and migrations run on an empty database.

## S1: Draw engine (pure Swift module, no database, no HTTP)
**Goal:** all the matching logic, fully unit-tested on its own (§6).
- Draw check: Hopcroft–Karp perfect matching, and on failure produce `not_enough_members` /
  `member_fully_excluded` / `no_valid_draw` with a Hall's-theorem violator set (§6.7).
- Draw: randomized single-cycle search with a step budget, falling back to a random perfect matching (§6.2).
- Insert a newcomer: X → N → Y (§5.4).
- Repair after a leave: X → L → Y becomes X → Y, else full redraw (§6.4).
- Injectable random number generator, so tests can be deterministic.

**Done when:** tests cover, for 3 to 30 members (the default `maxMembers`), that every result is valid (each gives once and
receives once, nobody gets themselves, no exclusion is broken); that impossible inputs are
reported with the right members; and that insert and repair change only the expected pairs.

## S2: Accounts & sessions
**Goal:** users exist and can hold sessions (§3, §4.1).
- Tables: users, auth identities, sessions.
- Access JWT (Ed25519, RFC 9068 profile) issue and verify; refresh-token rotation (30 days,
  sliding) with reuse detection; logout.
- Auth middleware: verify the JWT, then load the session and user on every request (§4.1),
  covering revoked sessions, deleted users, suspension, and the onboarding gate.
- `GET /me`, `PATCH /me`.
- Account resolution and linking by verified email (§4.5), as a shared service that S3 and S4 call.

**Done when:** tests cover token expiry, rotation, reuse revoking the family, the onboarding gate,
and that an access token stops working immediately after logout, suspension, or user deletion.
(Users are created by test helpers here; real sign-in arrives in S3 and S4.)

## S3: Magic link sign-in
**Goal:** the first real way to sign in (§4.4).
- Email challenges (SHA-256 link token, HMAC-SHA256 code, 15-minute expiry, single use,
  5 wrong-code limit, only the newest challenge live).
- `POST /auth/email/start`, `POST /auth/email/verify`.
- Email sender interface, with a **log-only implementation** for local work.
- `/auth/email` landing page (a `GET` never consumes the token).
- Rate limiting (per email, per IP).

**Done when:** a test signs in end to end with both the link token and the code, and the
limits and expiry are tested.

## S4: Apple & Google sign-in
**Goal:** the other two providers (§4.2, §4.3, §4.3.1).
- JWKS fetching and caching; ID-token verification (issuer, audience, expiry, nonce for Apple).
- Apple authorization-code exchange, storing the Apple refresh token.
- `POST /auth/apple`, `POST /auth/google`.

**Done when:** tests pass using tokens signed by a test key, served from a fake JWKS.
Real credentials are only needed at S10.

## S5: Groups, membership & wishlists
**Goal:** everything before the draw (§5.1–5.3, §5.5 for open groups).
- Groups: create, list, detail, partial update (`PATCH`, all-or-nothing validation, `clear`),
  delete; invite codes and rotation.
- `GET /invites/{code}`, `POST /invites/{code}/join` (open groups), with the `maxMembers` limit (pending join requests count against it).
- Members list; leave and remove (open groups).
- Own wishlist: `GET`, plus add / replace / delete one item.
- Secret names (§5.6): the group setting, choosing a name on create/join, changing it, uniqueness.
- Wishlist reminders (the push itself is wired in S8).

**Done when:** tests cover the organizer-vs-member permissions, limits, and invite-code lookup
rate limit.

## S6: Exclusions & draw
**Goal:** the core feature (§5.3, §6.1–6.3, §6.5, §6.7). Needs S1 and S5.
- `GET` / `PUT` exclusions, with `drawCheck` in the response.
- `POST /draw` (atomic, single run) and `DELETE /draw` (reset).
- `GET /assignment`, including the giftee's wishlist.
- **Secrecy tests:** no member, organizer included, can read anyone else's assignment,
  Santa, or wishlist (only their own giftee's), and no response links a secret name to a
  real name or user ID.

**Done when:** a full flow (create, join, exclude, draw, view giftee) passes in tests, and two
concurrent draws produce exactly one result.

## S7: Changes after the draw
**Goal:** keep a drawn group valid as people come and go (§5.4, §5.5, §6.4).
- Leave and remove in drawn groups, with repair.
- Join requests: create, list, approve (`insert` / `redraw`, `excludedUserIds`), decline.
- Every return to `open` (reset, failed repair, account deletion) turns pending requests into
  memberships while there's room; leftovers are approved without a `mode`.
- Row locking, so concurrent changes can't interleave.

**Done when:** tests cover each repair path, both approval modes, the failure cases leaving
everything unchanged, and the 3-member minimum.

## S8: Notifications
**Goal:** tell people what happened (§9).
- `PUT /devices`, linking the push token to the caller's session; delete it whenever that session ends.
- Push payloads use message keys (localized on the phone), not server-side text.
- Background jobs (Hummingbird Jobs, Postgres driver).
- APNs and FCM senders, plus email for the draw result, each behind an interface with a
  log-only implementation for local work.
- Trigger every event in §9 from S5–S7. Notification text never names a giftee.
- Wishlist-update coalescing (15-minute batch, then at most one per hour per Santa→giftee pair).
- Apple revocation retries (§3.3): a job that works through `PendingAppleRevocation` with
  exponential backoff, drops rows Apple reports as already invalid, and logs at `error` after 7 days.
- Jobs resolve recipients when they run, not when queued (§9), and drop themselves if nobody qualifies.

**Done when:** tests confirm that each event queues the right notification to the right people,
that a queued notification follows a Santa change or is dropped after a reset, that invalid
tokens get deleted, and that a failed Apple revocation is retried with backoff until it succeeds.

## S9: Account deletion
**Goal:** the remaining lifecycle rule (§3.3).
- `DELETE /me { appleAuthorizationCode? }`: leave rules in every group, ownership transfer,
  data removal, then Apple revocation (§3.3).
- Apple users: exchange the fresh code, else use the stored token, else
  `409 apple_reauthorization_required` with nothing deleted.
- Revocation after the deletion commits; on failure, hand off to the S8 retry job. Deletion
  never waits on Apple.

**Done when:** tests cover deleting an organizer, deleting a member of a drawn group, and
deleting the last member of a group; and, for Apple users, revocation with a fresh code, with
only a stored token, the 409 when there's neither (with nothing deleted), and an Apple outage
(data deleted, revocation queued).

## S10: Test deployment
**Goal:** the server running on a test machine, reachable by the apps.
- Decide the deferred items (spec §12): name, domain, support email, email provider, Catalyst vs VPS.
- Dokploy and Traefik (TLS 1.3 only, HTTP/2 and HTTP/3) instead of Caddy and systemd;
  Postgres 18; Dokploy's daily backups to an off-site bucket, with a tested restore (§8).
  Images built and smoke-tested locally, pushed to the registry; no CI.
- Spec items still missing at S10: the general request limit (§8), security headers, the
  app-link files and invite page (§10).
- `apple-app-site-association` and `assetlinks.json`; real Apple, Google, APNs, FCM, and email credentials.

**Done when:** a phone can sign in, and complete a draw against the test server.
