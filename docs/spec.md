# Hushmas: Product & Server Specification (v1)

Status: **Final (v1), revised after review** · Last updated: 2026-11-30

This document is the source of truth for v1 behaviour. The API contract lives in
[`api/openapi.yaml`](../api/openapi.yaml) and must stay consistent with this spec.

---

## 1. Overview

Hushmas is a Secret Santa app: an organizer creates a group, friends join through an invite,
each person writes a wishlist, the server draws who-gives-to-whom, and each
participant sees only their own giftee and that person's wishlist.

### 1.1 Clients and server

| Component | Technology |
|---|---|
| iOS app | Native Swift / SwiftUI |
| Android app | Flutter (Android only) |
| Server | Swift 6, Hummingbird 2, Postgres |
| API contract | OpenAPI 3.0.3, generating the server stubs, the Swift client, and the Dart client |
| Hosting | Linux VPS (Zoho Catalyst still to be evaluated, see §11) |

### 1.2 Glossary

| Term | Meaning |
|---|---|
| **Group** | One gift exchange (e.g. "Family Christmas 2026"). |
| **Organizer** | The member who created the group. Always also a participant in v1. |
| **Member** | Any participant in a group, organizer included. |
| **Draw** | Server-side generation of all assignments for a group. |
| **Assignment** | A giver→receiver pair. *Santa* = giver, *giftee* = receiver. |
| **Exclusion** | A pair of members who must not be assigned to each other (either direction). |
| **Join request** | A request to join a group that has already been drawn, waiting for the organizer. |

---

## 2. Scope

### 2.1 In v1
- Sign in with Apple (iOS), Google (iOS + Android), magic email link + code (both).
- Profile: display name; terms acceptance; account deletion.
- Groups: create, edit, delete; invite by code/link; join; leave; remove member.
- Join requests for drawn groups, decided by the organizer (insert, redraw, or decline).
- Wishlists, visible only to the owner and their Santa.
- Exclusions (organizer-managed).
- Draw (single-cycle preferred), reset draw, automatic repair when a member leaves after the draw.
- "My giftee" view, including the giftee's wishlist.
- Push notifications (APNs for iOS, FCM for Android), plus email for the draw result.

### 2.2 Later (explicitly not v1)
- Anonymous Santa↔giftee chat, and the moderation it requires (filter, block, report).
- Reveal day (showing who everyone's Santa was, and who was behind each secret name).
- "Avoid last year's pairing" / recurring groups.
- Reminders before the exchange date.
- Gift sent / received status.
- Shipping addresses.
- Manual account linking UI (v1 links automatically by verified email only).
- Session manager: list signed-in devices, sign out one, or sign out everywhere.
- Per-group nicknames shown in the member list (v1 has one display name per account;
  the secret names of §5.6 are a different thing and are in v1).
- Archiving (read-only groups after the exchange date) and data retention (deleting old
  groups). Must be weighed against "avoid last year's pairing", which needs old data.
- Translated emails (needs a stored language per user).
- Guest accounts ("Continue without an account"): `POST /auth/guest { displayName }`
  creates a user with no sign-in method. Guests can join groups but **not** organize
  them. Signing in with Apple, Google, or email later attaches that method to the guest
  account, keeping its data (`409 identity_in_use` if the method already belongs to
  another user). Inactive guests who are in no groups are cleaned up after 90 days.
- Sign in with Apple on Android.
- Organizer transfer endpoint; "organizer not participating" mode.
- Showing a requester their pending join requests in the group list.
- Self-service data export (handled by email to support in v1).
- Application-level field encryption (see §8).

---

## 3. Users and accounts

### 3.1 Data
```
User          id, displayName?, email? (verified only, unique), acceptedTermsVersion?, createdAt,
              suspendedAt?
AuthIdentity  id, userId, provider(apple|google|email), subject, email?,
              emailVerified, createdAt
              UNIQUE(provider, subject)
Session       id, userId, refreshTokenHash, createdAt, lastUsedAt, expiresAt,
              revokedAt?              -- one sign-in on one device; id is the token's `sid`
RetiredRefreshToken tokenHash, sessionId, retiredAt   -- earlier tokens, for reuse detection
EmailChallenge id, emailNormalized, tokenHash, codeHMAC, attempts, clientAddress?,
              createdAt, expiresAt, consumedAt?
AppleToken    userId, refreshToken, clientId, updatedAt
                                            -- the newest one, and the bundle ID it was issued
                                            -- for; only used to revoke on deletion
PendingAppleRevocation id, refreshToken, clientId, attempts, nextAttemptAt, createdAt
                                            -- revocations still to do after an account is gone
```

### 3.2 Onboarding
- `displayName` comes from Google, from Apple (first sign-in only), or is missing for
  email sign-in. It is 1–100 characters, trimmed. A longer name from a provider is
  truncated to 100 characters.
- `acceptedTermsVersion` must equal the server's current terms version.
- `GET /me` returns `needsOnboarding: true` when either is missing or out of date.
  Group endpoints return `403 onboarding_required` until onboarding is done.

### 3.3 Account deletion (App Store 5.1.1(v))
`DELETE /me { appleAuthorizationCode? }`. Deleting our data always succeeds; revoking the
Apple link (required by Apple for Sign in with Apple) is guaranteed to happen, at once or by
retry, and never holds up the deletion.

1. **Apple token, for users with an Apple identity.** The iOS app asks the user to confirm
   with Sign in with Apple before deleting, and sends the fresh `appleAuthorizationCode`.
   The server exchanges it for a refresh token (§4.2). Without a code, or if the exchange
   fails, it uses the stored `AppleToken`. If it has neither, it returns
   `409 apple_reauthorization_required` and **deletes nothing**: the app asks the user to
   confirm with Apple and tries again. (This is the only way deletion can be refused.)
2. For every group the user is in, apply the **leave** rules (§5.5). If the user is the
   organizer, ownership moves to the longest-standing remaining member. If no members
   remain, the group is deleted. Pending join requests are deleted.
3. Delete the user's wishlists, devices, sessions, and identities.
4. Hard-delete the `User` row.
5. **Revoke at Apple** (`POST https://appleid.apple.com/auth/revoke`) with the token from
   step 1, after the deletion has committed. (The pending revocation is recorded in the
   same transaction as the deletion, so it can't be lost if the server stops before Apple
   answers; Apple tokens are stored with the client ID they were issued for, which revoking
   needs.) If Apple can't be reached or errors, the token
   stays in `PendingAppleRevocation` and a background job (§9), run every minute, retries
   with exponential backoff (1 minute, doubling, at most 6 hours apart) until Apple accepts it. If Apple
   says the token is already invalid, there's nothing left to revoke and the row is
   dropped. Each failed attempt is logged; a revocation still pending after 7 days is
   logged at `error` so the operator can follow up.

### 3.4 Suspended users
If `suspendedAt` is set (manually, by the operator), sign-in and refresh return
`403 account_suspended`, and all the user's sessions are revoked. Every request checks
the user row (§4.1), so the suspension takes effect immediately, and any request made
with an existing access token also returns `403 account_suspended`.

---

## 4. Authentication

All three providers end the same way: the server issues **its own** token pair.

### 4.1 Server tokens
| Token | Format | Lifetime | Storage on client |
|---|---|---|---|
| Access | JWT signed with Ed25519 (`EdDSA`), RFC 9068 profile (below) | 15 min | memory |
| Refresh | opaque 256-bit random, base64url | 30 days, sliding, no absolute cap | Keychain / `flutter_secure_storage` |

- **Access token format** (JWT access-token profile, RFC 9068): header `typ: at+jwt`,
  `alg: EdDSA`, and `kid` naming the signing key, so keys can be rotated. Claims `iss`
  (the server), `aud` (the API), `sub` (user ID), `sid` (session ID), `iat`, `exp`, and a
  unique `jti`. A token with any other `typ`, `alg`, `iss` or `aud` is rejected.
- **Sliding expiry:** each refresh pushes the refresh token's expiry 30 days out, so
  anyone who opens the app at least once a month stays signed in. After 30 days without
  use, the user signs in again.
- Each refresh **rotates** the token: the old one becomes invalid immediately.
- **Reuse detection**: if a refresh token that was already rotated is used again, the
  whole session is revoked (every token it ever had), and the user must sign in again on
  that device. A session keeps one ID for its whole life, so push tokens (§9) stay linked
  to it across refreshes. Two simultaneous refreshes with the same token count as reuse:
  one succeeds, then the session is revoked.
- Only `SHA-256(refreshToken)` is stored.
- Access tokens are **checked against the database on every request**. After the
  signature and expiry are verified, one primary-key lookup loads the session (`sid`) and
  its user:
  - expired token → `401 token_expired`;
  - session revoked or missing, or user deleted → `401 unauthenticated`;
  - user suspended → `403 account_suspended`;
  - otherwise the user row is attached to the request and also drives the onboarding gate
    (§3.2).

  So logout, refresh-token reuse, suspension, and account deletion take effect
  immediately, not when the access token expires.

### 4.1.1 Logout
`POST /auth/logout` requires a **valid** (unexpired) access token and has no body. If the
token has expired, the client refreshes first and then calls logout, as with any other
endpoint. The server revokes that one session (`sid`) and deletes the push token linked
to it (§9). Other devices stay signed in. Signing out everywhere belongs to the later
session manager (§2.2).

### 4.2 Sign in with Apple (iOS only)
1. The client generates a random `nonce` and passes `SHA256(nonce)` to `ASAuthorization`.
2. The client sends `identityToken`, `authorizationCode`, the raw `nonce`, and (on first
   sign-in) `givenName`/`familyName` to `POST /auth/apple`.
3. The server verifies the identity token using Apple's JWKS, and checks
   `iss = https://appleid.apple.com`, `aud = <bundle id>`, `exp`, and
   `nonce = SHA256(raw nonce)`.
4. The server exchanges `authorizationCode` at Apple's `/auth/token`, using a client
   secret JWT (ES256, signed with the `.p8` key) and stores the Apple refresh token for
   revocation on account deletion (§3.3). Every successful exchange replaces the stored
   token with the newest one.
5. **If the exchange fails** (Apple unreachable, code expired), the user is still signed
   in: step 3 already proved who they are, and the token is only needed for deletion,
   which has its own way to get one (§3.3). The failure is logged at `error`.
6. The display name comes from `givenName` and `familyName` (first sign-in only), joined
   with a space.

### 4.3 Google (iOS + Android)
1. The client obtains an ID token from the Google Sign-In SDK (iOS) or `google_sign_in` (Flutter).
2. `POST /auth/google { idToken }`.
3. The server verifies it using Google's JWKS: `iss ∈ {accounts.google.com, https://accounts.google.com}`,
   `aud ∈` configured client IDs (the iOS client ID and the server/web client ID used by
   Android), and `exp`.

### 4.3.1 Provider keys and configuration (Apple and Google)
- ID tokens are verified against each provider's published keys (JWKS: Apple
  `https://appleid.apple.com/auth/keys`, Google `https://www.googleapis.com/oauth2/v3/certs`).
  Keys are cached for the response's `Cache-Control: max-age` (an hour if it has none). A
  token naming an unknown key triggers a refetch, at most once a minute per provider.
- Both providers are optional, so local work runs without real credentials (§12). A
  provider is configured only when all its settings are present (Google:
  `GOOGLE_CLIENT_IDS`; Apple: `APPLE_BUNDLE_IDS`, `APPLE_TEAM_ID`, `APPLE_KEY_ID`,
  `APPLE_PRIVATE_KEY`). An unconfigured provider's endpoint returns `501 not_implemented`
  saying so, and the server warns at startup. A partly configured provider stops the
  server.

### 4.4 Magic link + code (iOS + Android)
1. `POST /auth/email/start { email }` always returns `202`, whether or not the
   address has an account.
2. The server creates an `EmailChallenge` with a 256-bit link token and a 6-digit code.
   Neither is stored in the clear: the link token as `SHA-256(token)`, and the code as
   `HMAC-SHA256(key, code)` with a server-held key, because a plain hash of a 6-digit
   code could be reversed by trying all 10⁶ codes. It expires after **15 minutes** and can
   be used once.
   **Only the newest challenge per email is live:** starting a new one consumes any
   earlier unused challenge for that address, so only the latest email's link and code
   work. Redeeming an old one returns `401 unauthenticated`, and the app says "This link
   has expired; use the latest email."
   Emails are normalized by trimming and lowercasing. No provider-specific rewriting
   (dots, `+tags`) is done.
3. The email contains:
   - The link `https://<domain>/auth/email?t=<token>`, which is a Universal Link /
     App Link, so it opens the app if installed.
   - The code, for when the email is read on a different device.
4. Redeeming:
   - Link: the app calls `POST /auth/email/verify { token }`.
   - Code: the app calls `POST /auth/email/verify { email, code }`. The code is checked
     against that email's live challenge only. After **5 wrong codes** the challenge is
     burned, and the user starts again. With the start limit below, that's at most 25
     guesses per hour against 10⁶ codes.
   - A successful redemption proves the address, so the email identity counts as
     **verified** for account linking (§4.5).
5. **A `GET` never consumes a token.** The `/auth/email` web page never reads the token: it
   only says to open the link on the phone with the app, or to enter the 6-digit code from
   the same email in the app. (It can't show the code: only its HMAC is stored.) It's sent
   with `Cache-Control: no-store`, `Referrer-Policy: no-referrer` and a strict CSP, so the
   token in its URL doesn't leak. This keeps email link scanners from using up the token.
6. Rate limits: 5 starts / hour / email; 20 starts / hour / client address. (These, and the
   invite-lookup limit of §5.3, are configuration with these values as defaults, so a test
   environment can raise them.) Both are
   counted from the challenges themselves (how many were created in the last hour), so
   they survive restarts. Over a limit, `429 rate_limited` with `Retry-After` set to when
   the earliest start in the window turns an hour old.
   The client address is the connection's, except behind a trusted proxy (Caddy or Traefik;
   `HTTP_TRUSTED_PROXIES`, addresses or CIDR ranges, default the same host), where it's the rightmost
   `X-Forwarded-For` hop that isn't itself a trusted proxy. Anyone else's
   `X-Forwarded-For` is ignored, so it can't be used to dodge the limit.
7. In production, email goes through OpenShip's sending API (`EMAIL_SENDER=openship`), with a
   key that can only send from the sending domain. Each email has its own idempotency key; a
   throttle (429), timeout (408), server error (5xx) or unreachable API is retried twice, after
   1 s and 2 s, with the same key, so a retry can't send it twice. Each attempt has 5 s. Other
   refusals aren't retried. Test environments submit over SMTP (`EMAIL_SENDER=smtp`) to a test
   mailbox (Mailpit), which also works with any provider's submission server.
   `EMAIL_REPLY_TO` sets where replies go, since the sending address has no inbox.
   `EMAIL_SENDER=log` writes each email, with its link and code, to the
   log instead of sending it. It is for local work only: the server warns at startup
   whenever it's on, and an unknown `EMAIL_SENDER` stops the server rather than falling
   back to it. An email that isn't accepted fails the request (500); the log records the
   HTTP status, or the SMTP step and reply code, never the provider's text, which can repeat
   the address.

### 4.5 Account resolution and linking
After a provider identity has been verified:
1. If an `AuthIdentity(provider, subject)` already exists, sign in that user.
2. Otherwise, if the identity has a **verified** email that matches an existing user's
   email, attach the new identity to that user.
3. Otherwise, create a new user.

Apple "Hide My Email" relay addresses won't match a real address. Users with one can
still sign in on Android with a magic link sent to the relay address, because Apple
forwards it to them.

---

## 5. Groups

### 5.1 Data
```
Group        id, name, description?, budgetAmountMinor?, currency?, exchangeDate,
             secretNames(bool), state(open|drawn), organizerId, inviteCode,
             createdAt, drawnAt?, lastReminderAt?
Membership   groupId, userId, role(organizer|member), secretName?, joinedAt
             PK(groupId, userId)
             UNIQUE(groupId, lower(secretName))   -- set only in secret-names groups
             -- joinedAt is stored (used for ownership transfer, §3.3) but never
             -- returned by the API (§5.6)
JoinRequest  groupId, userId, secretName?, createdAt
             PK(groupId, userId)
Exclusion    groupId, userLow, userHigh            -- stored ordered, symmetric
             PK(groupId, userLow, userHigh)
WishlistItem id, groupId, userId, title, url?, note?, createdAt, updatedAt
             -- one wishlist per user per group; listed by createdAt; belongs to the
             -- membership, so leaving the group deletes it
RateLimitEvent scope, key, at   -- counted per scope and key over a window (§5.3)
```

### 5.2 States
```
            draw
  open ─────────────▶ drawn
    ▲                   │
    └────── reset ──────┘        (organizer may delete in either state)
```

| Action | open | drawn |
|---|---|---|
| Join via invite | ✅ joins immediately | ✅ creates a join request (§5.4) |
| Decide a join request | ✅ leftovers only (§5.4 step 4) | ✅ (organizer) |
| Leave / remove member | ✅ | ✅ with repair (§6.4) |
| Edit group details | ✅ | ✅ |
| Edit exclusions | ✅ | ❌ (only through join approval) |
| Edit own wishlist | ✅ | ✅ |
| Change own secret name (§5.6) | ✅ | ❌ |
| Send wishlist reminder (organizer) | ✅ | ✅ |
| Draw | ✅ (organizer) | ❌ |
| Reset draw | ❌ | ✅ (organizer) |
| View my giftee + their wishlist | ❌ | ✅ |
| Delete group (final, no undo) | ✅ | ✅ |

There is no archived state in v1. Groups stay usable after the exchange date, and the
apps show groups whose exchange date has passed under "Past".

### 5.3 Rules and limits
- Name 1–80 characters; description ≤ 1000 characters.
- Budget is optional and **informational only**: the server checks its format and never
  enforces it. `budgetAmountMinor` is an integer in minor units (cents), and `currency`
  is an ISO 4217 code, checked against the real list (so `XYZ` is refused). Both are present or both are absent. A single amount, not a range.
- Exchange date is required and is a calendar date with no timezone. A date that is
  sent, on create or edit, can't be in the past. To allow for time zones, "the past"
  means before *yesterday* in UTC. A date that isn't sent isn't checked, so a group whose
  date has passed can still have its other details edited.
- **Editing group details** (`PATCH /groups/{id}`, organizer) is a partial update: only
  the fields sent are changed. Every field sent is validated, and if any of them fails
  the whole request is rejected with `400 validation_failed` listing each bad field, and
  nothing is saved. `description` and `budget` are removed by naming them in
  `clear: ["description", "budget"]`. Naming a field in `clear` and also sending it is a
  `400`. `secretNames` can be sent only while the organizer is the only member
  (`409 setting_locked` after that, unless the value sent equals the current one).
- Members: **3 to `maxMembers`**, where `maxMembers` is server configuration (default 30).
  At least 3 are needed to draw. Every limit check reads this one value.
- **Capacity:** pending join requests count against the limit, so a group is full when
  `members + pending join requests = maxMembers`. When it's full, joining an open group and
  requesting to join a drawn group both return `409 group_full`. As a result, approving a
  request can never push a group over the limit. To make room, the organizer declines a
  request or removes a member.
- Invite code: 8 characters from Crockford base32 (no I, L, O, U), about 40 bits. Every
  member can see and share it; only the organizer can rotate it. Codes are read the way
  people type them: any case, hyphens and spaces ignored, and I or L read as 1 and O as 0,
  as Crockford's decoding does.
- Name and description are trimmed; a blank description means none.
- Invite link: `https://<domain>/join/<code>` (Universal Link / App Link).
- Joining requires being signed in, and is rate-limited (10 failed code lookups / hour / user).
- There are no personal invitations. Anyone with the code can join, and people who are
  already members are rejected: `POST /invites/{code}/join` by an existing member returns
  `409 already_member`.
- Wishlist: **one per user per group**, edited **one item at a time** (add, replace,
  delete). Each call only ever touches the caller's own items. At most 50 items
  (`409 wishlist_full`). `title` 1–200 characters, `url` an optional http(s) URL of at
  most 2000 characters, `note` ≤ 500 characters. Items are listed in the order they were
  added; reordering comes later.
- A wishlist is optional. The draw doesn't require anyone to have one.
- **Wishlist visibility:** a member's wishlist can be seen only by that member and,
  once the group is drawn, by their Santa. The organizer has no special access.
- **Wishlist status:** in plain groups, the member list shows whether each person *has*
  a wishlist (`hasWishlist`, yes/no only). In secret-names groups it's left out, because
  it would reveal who the giftee is (§5.6). In both kinds of group, the organizer can send
  a reminder to everyone without a wishlist (`POST /groups/{id}/wishlist-reminders`),
  without seeing who they are, or even how many. At most once per 24 hours per group (`429`).
- **Member list:** sorted by display name ignoring case, then by user ID so the order is
  stable, with no join times (§5.6). (A user ID shows when the *account* was created, not
  when the person joined.)
- Exclusions: at most `maxExclusions` pairs per group (configuration, default 100;
  `400 validation_failed` above it).
- Exclusions are managed and seen only by the organizer. Both IDs must be current
  members, and a member can't be excluded from themselves (`400 validation_failed`).
- Every exclusions response includes a **draw check** (§6.7), so the organizer finds out
  about an impossible combination as soon as it's saved, not when they press "Draw".

### 5.4 Joining a drawn group (join requests)
1. `POST /invites/{code}/join` on a drawn group creates a `JoinRequest` and returns
   `202 { status: pending }`. Repeating the call while the request is pending returns
   the same `202`. If the group is at capacity (§5.3), it returns `409 group_full`.
2. The organizer is notified, and sees pending requests in `GET /groups/{id}/join-requests`.
3. The organizer either declines the request (`DELETE …/join-requests/{userId}`, which
   notifies the requester) or approves it:
   `POST …/join-requests/{userId}/approve { mode, excludedUserIds? }`. In a drawn group,
   `mode` is required (`400 validation_failed` without it).
   - `excludedUserIds`: existing members the newcomer must not be paired with. These
     are added to the group's exclusions permanently.
   - `mode = insert`: the server picks a random member X, with current giftee Y, such
     that both `X → N` and `N → Y` are allowed, and replaces `X → Y` with `X → N → Y`.
     Only X's giftee and Y's Santa change: X gets "Your giftee has changed" and Y gets
     "Your Santa has changed". If no such X exists, it returns
     `422 insertion_infeasible`, and the organizer can choose `redraw` instead.
   - `mode = redraw`: a full draw (§6.2) over all members plus N. If that is
     infeasible (including because of the new `excludedUserIds`), it returns
     `422 draw_infeasible` with the problems (§6.7).
   - On any failure nothing changes, and the request stays pending.
   - **In secret-names groups, `insert` gives the newcomer away to X** (X's new giftee is
     obviously the person who just appeared in the member list). The apps should
     recommend `redraw` there; the server allows both.
4. **Whenever a group returns to `open`** (a reset by the organizer §6.5, a failed repair
   §6.4, or an account deletion §3.3), pending requests are turned into memberships
   automatically, oldest first, as long as there's room under `maxMembers`, because
   anyone can join an open group. Capacity already counts pending requests (§5.3), so
   normally they all fit. The exception is when `maxMembers` was lowered in configuration;
   then any requests that don't fit stay pending.
   In an `open` group, the organizer approves a leftover request with no `mode` (the
   requester simply becomes a member, with `409 group_full` if there's still no room)
   or declines it; sending a `mode` there is a `400`. `excludedUserIds` may still be sent:
   each must be a current member, at most `maxMembers` − 1 of them, and the group's
   exclusions stay within `maxExclusions` (`400 validation_failed` otherwise).
5. A requester isn't a member until approved. They can't see the group, and the group
   doesn't appear in `GET /groups`. `GET /invites/{code}` shows their status as `pending`.

### 5.5 Leaving and removal
- A member can leave. The organizer can remove any other member.
- **The organizer cannot leave.** They can delete the group instead. (Account deletion
  is the exception: ownership moves automatically, see §3.3.)
- In the `drawn` state, leaving triggers repair (§6.4).
- When a member leaves, their wishlist and their exclusions for that group are deleted.
- **No blocking in v1:** someone who left, was removed, or was declined can use the invite
  code again like anyone else (joining an open group immediately, or sending a new join
  request to a drawn one). If someone keeps coming back, the organizer rotates the code.

### 5.6 Secret names
An optional way to play: Santas know only a **secret name** for their giftee, not who
it is. The secret name is also the gift tag, so gifts are labelled with it and collected
at the exchange.

**Setting it up**
- The organizer turns on `secretNames` when creating the group. It can only be changed
  while the organizer is the only member (`409 setting_locked` after that). Turning it off
  removes the organizer's secret name; turning it on later gives them a generated one.
- Every member of a secret-names group always has a secret name, so the draw never meets
  one without. Each member picks one for that group (the organizer when creating it,
  others when joining or requesting to join), or leaves it out and gets a generated one.
  The invite preview tells the app whether to ask.
- **Suggestions** come from the server: `GET /secret-names/suggestions?invite={code}&count=5`
  returns random festive "Adjective Noun" names (English in v1, §9), such as "Jolly
  Reindeer", leaving out names already taken in that group (members and pending join
  requests), so any of them can be used as is. Without `invite`, the names suit a group
  being created. An unknown code counts against the invite-lookup limit (§5.3). Generated
  names are picked the same way, while the group is locked, so two people joining at once
  can't be given the same one.
- 1–30 characters, trimmed. Unique within the group, case-insensitively, across both
  members and pending join requests (`409 secret_name_taken`). Can be changed with
  `PUT /groups/{id}/secret-name` until the draw (`409 group_not_open` after).
- In plain groups, sending a secret name is a `400`.
- A secret name is only a label. Members are always identified by their user ID (the
  `Membership` key), never by secret name, so renaming one changes nothing else.

**What each person sees**
| Where | Shows |
|---|---|
| Member list, join requests, exclusions, organizer | Real display names only |
| My assignment | The giftee's **secret name only** (no user ID, no real name) and their wishlist |
| My own group detail | My own secret name |

**Rules that keep the mapping secret.** These apply in both kinds of group, so there's
one behaviour to build and test:
1. No response ever contains a real name or user ID together with a secret name, for
   anyone, organizer included. In secret-names groups, the assignment carries no user ID.
2. The giftee's wishlist is returned without item IDs or timestamps, so edit times can't
   be matched against other activity.
3. The member list has no join times and is sorted by name, so join order can't be
   matched either.
4. `hasWishlist` is left out in secret-names groups (otherwise, if only Bob has no
   wishlist and my giftee's is empty, my giftee is Bob). Reminders replace it (§5.3).

**What the server can't hide:**
- Clues people give themselves (their choice of name, or what they put on their wishlist).
- The newcomer case described for `insert` in §5.4.
- When a member leaves after the draw, their Santa gets "Your giftee has changed" and so
  learns which secret name belonged to the person who left. Harmless, since they've gone.

All of these are accepted as part of the game.

---

## 6. The draw

### 6.1 Inputs and constraints
- Members `M` (3 ≤ n ≤ `maxMembers`), and the symmetric exclusion set `E`.
- Allowed edges: `g → r` where `g ≠ r` and `{g, r} ∉ E`.
- Each member gives exactly once and receives exactly once.

### 6.2 Algorithm
1. **Draw check** (§6.7). If it isn't drawable, fail with `422 draw_infeasible` and the
   check's problems.
2. **Single cycle (preferred)**: randomized backtracking search for a Hamiltonian
   cycle over the allowed edges. Candidate order is shuffled, branches that leave some
   member unable to join the loop are cut off early, and the search stops after a fixed
   step budget (1,000,000 steps). With n ≤ 30 this almost always
   finishes quickly.
3. **Fallback (any valid derangement)**: model it as bipartite perfect matching
   (givers × receivers, allowed edges) with shuffled adjacency, and solve with
   Hopcroft–Karp. This is exact, and always succeeds once the draw check has passed.
4. Randomness comes from `SystemRandomNumberGenerator`, which is a CSPRNG (`getrandom`
   on Linux).

The same function serves the initial draw, redraws (§5.4, §6.4), and the reset path.

### 6.3 Atomicity
- Runs in one transaction:
  `UPDATE groups SET state='drawn', drawn_at=now() WHERE id=$1 AND state='open'`.
  If zero rows are updated, return `409 group_not_open`. Then insert all assignments.
- Join-request approval and repair lock the group row (`SELECT … FOR UPDATE`), so two
  changes can never interleave.
- After commit: notify every member by push and email that the draw is done. The
  notification never names the giftee.

### 6.4 Repair when a member leaves after the draw
Let `X → L → Y` be the chain through the leaving member `L`.
1. If `n − 1 < 3`, the leave is rejected with `409 would_drop_below_minimum`. The
   organizer can delete the group or reset the draw instead. For account deletion,
   the group is reset to `open` (with the same steps as §6.5).
2. If `X → Y` is allowed (not excluded, `X ≠ Y`): delete `X→L` and `L→Y` and insert
   `X→Y`. Only X's giftee and Y's Santa change.
3. Otherwise: run a full redraw (§6.2) over the remaining members. If that is
   infeasible, reset the group to `open` (with the same steps as §6.5) and notify the
   organizer.
4. Notifications: X gets "Your giftee has changed" and Y gets "Your Santa has changed".
   After a full redraw, everyone gets "Names have been redrawn" instead.

### 6.5 Reset
`DELETE /groups/{id}/draw` (organizer, `drawn` only) runs these steps in one transaction:
1. Delete all assignments and set the state to `open`.
2. Turn pending join requests into memberships, oldest first, while there's room under
   `maxMembers`. Requests that don't fit stay pending for the organizer (§5.4 step 4).
3. Notify all members ("draw reset"), and each converted requester ("request approved").

The same steps run whenever a group returns to `open` for any other reason: a failed
repair (§6.4) or an account deletion (§3.3).

### 6.6 Data
```
Assignment  id, groupId, giverId, receiverId, createdAt
            UNIQUE(groupId, giverId), UNIQUE(groupId, receiverId)
```
The assignment `id` is internal and never exposed to clients.

### 6.7 Draw check (feasibility)
A side-effect-free check of whether the current members and exclusions allow any valid
draw. It is exact: a valid draw exists exactly when the giver/receiver bipartite graph
has a perfect matching (§6.2 step 3).

**When it runs**
- `GET` and `PUT /groups/{id}/exclusions`: returned as `drawCheck` in the response.
  Exclusions are **saved even if the check fails**, because members joining or leaving
  can change the result. The organizer gets a warning, not an error.
- `POST /groups/{id}/draw` and join-request approval: if the check fails, the request
  is rejected with `422` and the same problems in the body.

**Result**: `{ drawable: Bool, problems: [DrawProblem] }`. Each problem has a `code`
and `memberIds`:

| Code | Meaning | `memberIds` |
|---|---|---|
| `not_enough_members` | Fewer than 3 members. | empty |
| `member_fully_excluded` | This member is excluded from everyone else, so they can't give or receive. One problem per such member. | `[member]` |
| `no_valid_draw` | No single member is fully excluded, but a group of them is boxed in: these *k* members can only give to fewer than *k* people. Found as a Hall's-theorem violator from the failed matching. | the boxed-in members |

Example of `no_valid_draw`: Anna, Ben, and Chris are each excluded from everyone except
Dana. Three people would all have to give to one person, so the problem names Anna, Ben,
and Chris.

The check only proves that *some* valid draw exists. The draw may still fall back from a
single cycle to smaller loops (§6.2 step 3); that's allowed and isn't reported as a problem.

---

## 7. App Store notes

| Guideline | How v1 meets it |
|---|---|
| 4.8 Login services | Sign in with Apple is offered on iOS, because Google sign-in is offered there. |
| 5.1.1(v) Account deletion | `DELETE /me` in the app (§3.3), including Apple token revocation. |
| 1.2 User-generated content | Group names, descriptions, and wishlists are user-written, but only seen inside invite-only groups (and wishlists only by one other person). v1 provides terms acceptance (§3.2), a published support contact, and manual suspension (§3.4). If review asks for in-app reporting, add `POST /reports` for a group or wishlist. |

---

## 8. Security model

**Decision:** standard good practice, without application-level field encryption.
Rationale: the data is low-sensitivity, and the realistic way a pairing leaks is
through the API (which access control handles). On a single VPS, field encryption
would keep its key on the same machine as the data, so it would add little.

| Control | Detail |
|---|---|
| Transport | HTTPS only, **TLS 1.3 only**, with HTTP/2 and HTTP/3 to clients (Traefik on the Dokploy machine, automatic Let's Encrypt certificates). Traefik reaches the server over Dokploy's private network. Every response carries HSTS (one year), `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer` and a CSP that loads nothing; pages set their own stricter policy. |
| Database | Postgres reachable only on Dokploy's private network (no published port). Disk encryption where the machine offers it. |
| Backups | Daily Postgres backups by Dokploy to an off-site S3 bucket, with tested restores (the deploy runbook). The dumps are protected by the bucket's own encryption and access control rather than encrypted by us. |
| Access control | Every query is scoped to the caller's memberships. Assignment reads are limited to `giverId = caller`. Wishlist reads are limited to the owner and the owner's Santa. |
| Pair secrecy | No endpoint returns another member's assignment or Santa. The organizer has no special view. |
| Logging | Structured logs per component (`server`, `http`, `auth`, `sessions`, `accounts`, `users`, `email`, `groups`, `notifications`, `database`), each with its own level (`LOG_LEVEL`, `LOG_COMPONENT_LEVELS`), as text or JSON lines (`LOG_FORMAT`). Every line written during a request carries its request ID, and once authenticated the user and session IDs. One access line per request with the route **template** (never the path, which carries invite codes and IDs), status and duration. Never logged: assignment pairs, tokens, codes, email addresses, names, invite codes, secret names, group names, wishlist content. The only exception is `EMAIL_SENDER=log` in local work (§4.4). |
| Push | Never names a giftee. |
| Secrets | Read from the environment (Dokploy's encrypted environment settings): access-token signing key (Ed25519), email-code HMAC key, Apple `.p8`, APNs key, FCM service account, email API key. |
| Rate limiting | Auth and join limits as specified. Generic 600 requests / 10 min / signed-in user across the API (`LIMITS_REQUESTS_PER_USER`), counted in memory per server instance from the user's first request in the window, `429 rate_limited` with `Retry-After` past it. |
| Tests | Access-control tests proving that no member, organizer included, can read another member's assignment, Santa, or wishlist (other than their own giftee's); and that no response links a secret name to a real name or user ID (§5.6). |

---

## 9. Notifications

| Event | Recipients | Channel |
|---|---|---|
| Member joined (open group) | Organizer | push |
| Join request received | Organizer | push |
| Wishlist reminder (organizer-triggered) | Members with no wishlist items | push |
| Join request approved / declined | Requester | push |
| Draw completed | All members | push + email |
| Giftee changed (insert or repair) | X | push |
| Santa changed (insert or repair) | Y | push |
| Giftee updated their wishlist (drawn groups only) | Their Santa | push, coalesced (below) |
| Redrawn / draw reset | All members | push |
| Removed from group | Removed member | push |
| Apple revocation retry (after account deletion, §3.3) | Apple, not a person | background job |
| Group deleted | All members except the organizer | push |

**Wishlist-update coalescing:** the first add, edit, or delete schedules one notification
15 minutes later, and further changes before it's sent are folded into it. After one is
sent, that Santa gets no other wishlist notification for an hour; changes made during
that hour produce a single notification when the hour is up. The timers belong to the
Santa→giftee pair, so a new Santa (after insert, repair, or redraw) starts with fresh ones.

**Recipients are resolved when a job runs, not when it's queued.** A job stores the
event (group, subject member), not a list of recipients. When it runs, it works out who
should get it from the current data. If nobody qualifies any more, it's dropped. For
example:
- "Giftee updated their wishlist" goes to whoever is that giftee's Santa *now*. If the
  group has been reset or the giftee has left, it's dropped.
- A wishlist reminder skips anyone who has since left or added an item.
- "Giftee changed" / "Santa changed" are dropped if the group is no longer drawn.
- Anything for a group that has since been deleted is dropped, except "Group deleted",
  whose recipients are stored with the job because the group is already gone.

Devices: `Device(id, userId, sessionId, platform(ios|android), token, appVersion?, updatedAt)`.
- `PUT /devices` links the push token to the session in the caller's access token.
  Each session has at most one push token, and each push token belongs to one session:
  re-registering a token under another session (e.g. a different user signs in on the
  same phone) moves it.
- The push token is deleted whenever its session ends: logout, a refresh-token reuse
  revoking the family, suspension, or account deletion. So no separate "unregister"
  endpoint is needed.
- Tokens that APNs or FCM reject as invalid are deleted.

**Text and language:** push notifications carry a message key and arguments (APNs
`loc-key` / `loc-args`, FCM `body_loc_key` / `body_loc_args`), and each app turns them into
text in the phone's language. The server holds no translations. Emails are English-only
in v1.

| Message key | Event | Arguments |
|---|---|---|
| `member_joined` | Member joined | member's display name, group name |
| `join_requested` | Join request received | requester's display name, group name |
| `wishlist_reminder` | Wishlist reminder | group name |
| `join_approved` / `join_declined` | Join request approved / declined | group name |
| `draw_completed` | Draw completed (also emailed) | group name |
| `giftee_changed` / `santa_changed` | Giftee / Santa changed | group name |
| `wishlist_updated` | Giftee updated their wishlist | group name |
| `redrawn` / `draw_reset` | Redrawn / draw reset | group name |
| `removed` | Removed from group | group name |
| `group_deleted` | Group deleted | group name |

No argument is ever a giftee's name. Every push also carries data for the app: `event` (the
message key) and, unless the group is gone, `groupId`. A redraw after an approval or a
repair sends `redrawn` to everyone; a repair that leaves no valid draw reopens the group and
sends `draw_reset`. A newcomer slotted in by `insert` gets `join_approved`; the Santa who now
gives to them gets `giftee_changed`, and their giftee `santa_changed`.

Each delivery tries every device and inbox once: a device APNs or FCM rejects as invalid is
deleted, and any other failure is logged without stopping the rest, since a retry would
repeat the notifications already delivered. APNs (`PUSH_APNS_*`) and FCM
(`PUSH_FCM_SERVICE_ACCOUNT`) are each on only when fully configured; a partly configured APNs
stops the server, and with neither, notifications are written to the log (key and platform
only) and the server warns at startup.

Delivery runs through background jobs (Hummingbird `Jobs`, Postgres driver), so API
requests never wait on APNs, FCM, or email.

---

## 10. API conventions

- Base path `/v1`. JSON only. The contract is in `api/openapi.yaml`.
- IDs: UUIDv7 strings (RFC 9562), generated by Postgres with `uuidv7()`. Timestamps: RFC 3339 UTC. Dates: `YYYY-MM-DD`.
- Auth: `Authorization: Bearer <access token>` on everything except `/health` and the
  sign-in endpoints under `/auth/*`. `/auth/logout` is the exception under `/auth/*`: it
  requires a valid access token (§4.1.1).
- Partial updates use `PATCH`: `PATCH /me` (no field can be cleared) and
  `PATCH /groups/{id}` (fields removed via `clear`, §5.3). Exclusions are replaced whole
  with `PUT`. Wishlists are edited one item at a time.
- Validation is all-or-nothing: every field sent is checked, every failure is listed in
  `errors`, and nothing is saved if any field fails.
- Optional fields are left out of responses rather than sent as `null`.
- A request the API can't read (malformed JSON, wrong types, not JSON) is `400
  validation_failed` with a plain `detail`, never the parser's own description. Request
  bodies are limited to 64 KiB (`400 validation_failed` above it, saying so).
- A method a route doesn't support is answered like an unknown route (`404 not_found`), so
  responses reveal nothing about which routes exist. `HEAD` is answered for every `GET`
  route, with the same status and headers and no body.
- Errors: RFC 9457 `application/problem+json` with a machine-readable `code`:

| Code | HTTP |
|---|---|
| `validation_failed` | 400 |
| `unauthenticated`, `token_expired` | 401 |
| `forbidden`, `onboarding_required`, `account_suspended` | 403 |
| `not_found` (also used for resources the caller can't see) | 404 |
| `group_not_open`, `group_not_drawn`, `group_full`, `wishlist_full`, `secret_name_taken`, `setting_locked`, `already_member`, `organizer_cannot_leave`, `would_drop_below_minimum`, `apple_reauthorization_required` | 409 |
| `draw_infeasible` (body includes `drawProblems`, §6.7), `insertion_infeasible` | 422 |
| `rate_limited` | 429 (with `Retry-After`) |
| `internal_error` (details are logged, never returned) | 500 |
| `not_implemented` (an endpoint not built yet, or a sign-in provider not configured, §4.3.1) | 501 |

### 10.1 Endpoint map

| Method | Path | Who | Purpose |
|---|---|---|---|
| GET | `/health` | public | Liveness |
| POST | `/auth/apple` | public | Sign in with Apple |
| POST | `/auth/google` | public | Sign in with Google |
| POST | `/auth/email/start` | public | Send magic link + code |
| POST | `/auth/email/verify` | public | Redeem link token or code |
| POST | `/auth/refresh` | public | Rotate the refresh token |
| POST | `/auth/logout` | user | Revoke the current session |
| GET | `/me` | user | Profile + onboarding status |
| PATCH | `/me` | user | Update display name, accept terms |
| DELETE | `/me` | user | Delete account |
| PUT | `/devices` | user | Register / refresh this session's push token |
| GET | `/groups` | user | My groups |
| POST | `/groups` | user | Create a group (caller becomes organizer) |
| GET | `/groups/{groupId}` | member | Group detail |
| PATCH | `/groups/{groupId}` | organizer | Update details (partial) |
| DELETE | `/groups/{groupId}` | organizer | Delete group |
| POST | `/groups/{groupId}/invite-code` | organizer | Rotate invite code |
| GET | `/invites/{code}` | user | Preview a group, and my status in it |
| POST | `/invites/{code}/join` | user | Join (open group) or request to join (drawn group) |
| GET | `/groups/{groupId}/join-requests` | organizer | Pending join requests |
| POST | `/groups/{groupId}/join-requests/{userId}/approve` | organizer | Approve with `insert` or `redraw` |
| DELETE | `/groups/{groupId}/join-requests/{userId}` | organizer | Decline |
| GET | `/groups/{groupId}/members` | member | List members |
| DELETE | `/groups/{groupId}/members/{userId}` | organizer / self | Remove or leave |
| PUT | `/groups/{groupId}/secret-name` | member | Change my secret name (secret-names groups, before the draw) |
| GET | `/secret-names/suggestions` | user | Festive secret-name suggestions, optionally for a group by invite code |
| POST | `/groups/{groupId}/wishlist-reminders` | organizer | Remind members without a wishlist |
| GET | `/groups/{groupId}/wishlist` | member | My wishlist |
| POST | `/groups/{groupId}/wishlist/items` | member | Add an item |
| PUT | `/groups/{groupId}/wishlist/items/{itemId}` | member | Replace an item |
| DELETE | `/groups/{groupId}/wishlist/items/{itemId}` | member | Delete an item |
| GET | `/groups/{groupId}/exclusions` | organizer | List exclusions |
| PUT | `/groups/{groupId}/exclusions` | organizer | Replace exclusions (open only) |
| POST | `/groups/{groupId}/draw` | organizer | Run the draw |
| DELETE | `/groups/{groupId}/draw` | organizer | Reset the draw |
| GET | `/groups/{groupId}/assignment` | member | My giftee and their wishlist |

Web routes served by the server, outside the API: `/.well-known/apple-app-site-association`
and `/.well-known/assetlinks.json` (each served once its apps are configured with `LINKS_*`,
404 until then; both cover `/auth/email` and `/join/*`), `/auth/email` (magic link landing
page), and `/join/{code}` (invite landing page with store links and the code as typed; it
never looks the code up, so it says nothing about the group).

---

## 11. Operations

- **Host:** a Dokploy machine running the server as a container, Traefik in front, and
  Postgres 18 as a Dokploy database on the same machine for v1 (decided at S10; Postgres 19
  later, when there's a reason). The image is a static Linux binary on Alpine, cross-compiled
  and smoke-tested on a Mac (`server/scripts/build-image.sh`), pushed to the private registry,
  and pulled by Dokploy; nothing is compiled on servers, and there is no CI. The runbook is
  `server/deploy/README.md`. The image holds x86-64 and arm64 builds (the sandbox is x86-64,
  production arm64).
- **Versions:** releases are git tags `server-v<semver>`, starting at `0.1.0-beta.1` while
  the server is in beta testing. Images are tagged with the version; production runs only
  tagged releases. `/v1/health` returns the version in `Santa-Version`.
- **Failure:** the HTTP server, the database client and the background jobs run as one
  service group; if any of them fails, the server logs "Server stopped by an error" with the
  error and exits with status 1, and the orchestrator (Docker Swarm under Dokploy) starts it
  again. Configuration errors stop it at startup with a message saying what to fix.
- **Restores:** Dokploy restores a backup only into the database it came from. Stop the
  server first (runbook).
- **Zoho Catalyst:** still to be evaluated. It is only viable if it can run a Swift
  binary or container *and* provide Postgres (its native Data Store is not Postgres).
- **Email:** OpenShip's sending API from `no-reply@hushmas.app`, replies to
  `hello@hushmas.app`, with DKIM, a bounce domain for SPF, and DMARC. SMTP
  submission stays supported for test mailboxes and other providers.
- **Push:** APNs token-based auth (`.p8`), and FCM HTTP v1 with a service account.
- **Environments:** local (Postgres in Apple `container`), the sandbox (Dokploy project
  `secret-santa-sandbox`, with Mailpit as the mailbox, for the end-to-end suite), and
  production.

---

## 12. Open items (deferred until deploying to a test machine)
Until then, every value below comes from configuration with local placeholders, and
emails are written to the server log instead of being sent.
- [x] Domain: `hushmas.app` for links and pages, `api.hushmas.app` for the API (`santa.zeyrie.com`
  still answers, for links shared before the move); bundle ID and Android package
  `com.zeyrie.santa`. The app's name is Hushmas.
- [x] Support email address: `hello@hushmas.app`.
- [ ] Terms of service and privacy policy text (the terms version feeds §3.2).
- [x] Hosting: Dokploy with Traefik, Postgres 18, Dokploy backups (§8, §11). Zoho Catalyst
  isn't pursued.
- [x] The production machine (`debian-prod`), and its bucket for backups (`prod-backup`,
  prefix `santa/`).
- [x] Email provider account (OpenShip).
- [x] Apple and Google credentials (bundle ID, Services key, OAuth client IDs, APNs key, FCM
  project). The Android OAuth client waits for the app's signing certificate.
- [ ] Sign in with Apple's server-to-server notifications (account deleted, consent revoked):
  an endpoint to register with the App ID before the App Store release.
- [ ] The apps' link settings: iOS app IDs, Android package and signing-certificate fingerprints,
  store links (`LINKS_*`).
