# Secret Santa: App Screens

The screens of the v1 apps, iOS and Android alike, with what each shows and the API it uses
(spec §10.1). Behaviour lives in the spec; this lists where it appears. Both apps support light
and dark mode.

"Organizer" marks what only the group's organizer sees. Every group screen is for members only.

## 1. Signing in

| # | Screen | Shows and does | API |
|---|---|---|---|
| 1.1 | **Sign in** | The app's name and illustration, Continue with Apple (iOS only), Google, and Email; links to the terms and privacy policy | `POST /auth/apple`, `POST /auth/google` |
| 1.2 | **Email** | Enter an email address; sends the link and code | `POST /auth/email/start` |
| 1.3 | **Check your email** | The address it went to, a 6-digit code field, resend (rate limited, §4.4), use a different address. Tapping the emailed link on the phone opens the app and signs in without the code | `POST /auth/email/verify` |
| 1.4 | **Onboarding** | Display name (prefilled from Apple or Google when known) and accepting the current terms; shown until both are done | `GET /me`, `PATCH /me` |

## 2. Groups

| # | Screen | Shows and does | API |
|---|---|---|---|
| 2.1 | **Groups** (home) | My groups, each with its name, exchange date, state (open or drawn) and my role. Empty state: create a group, or join with a code. Entry to profile | `GET /groups` |
| 2.2 | **Create group** / **Edit group** (organizer) | Name, description, budget and currency, exchange date, secret names on or off (locked once anyone else joins, §5.6); when creating with secret names, my own secret name with suggestions. Editing also deletes the group | `POST /groups`, `PATCH /groups/{id}`, `DELETE /groups/{id}`, `GET /secret-names/suggestions` |
| 2.3 | **Join a group** | Enter an invite code, or arrive from an invite link (`/join/{code}`). Preview: group name, organizer, member count, exchange date, and whether I'm already in it. For secret-names groups, pick a secret name (suggestions) or let one be generated | `GET /invites/{code}`, `GET /secret-names/suggestions`, `POST /invites/{code}/join` |
| 2.4 | **Request sent** | Joining a drawn group sends a request to the organizer; this says so | (result of 2.3) |

## 3. A group

One screen whose content follows the group's state (§5.2).

| # | Screen | Shows and does | API |
|---|---|---|---|
| 3.1 | **Group, before the draw** | Details (date, budget, description), members, invite (code, link, share sheet), my wishlist, my secret name (changeable). Organizer: exclusions, the draw check (§6.7), **Draw**, rotate the invite code, remind members without a wishlist, edit the group | `GET /groups/{id}`, `GET /groups/{id}/members`, `GET /groups/{id}/wishlist`, `PUT /groups/{id}/secret-name`, `POST /groups/{id}/invite-code`, `POST /groups/{id}/wishlist-reminders`, `POST /groups/{id}/draw` |
| 3.2 | **Group, after the draw** | **My giftee**: their name, or their secret name only in secret-names groups, and their wishlist. Also my wishlist and the members. Organizer: join requests (with a count), reset the draw | `GET /groups/{id}/assignment`, plus 3.1's reads, `DELETE /groups/{id}/draw` |
| 3.3 | **The giftee reveal** | The moment the giftee is first shown after a draw | `GET /groups/{id}/assignment` |
| 3.4 | **Wishlist item** | Add or edit an item: title, link, note; delete | `POST`, `PUT`, `DELETE /groups/{id}/wishlist/items…` |
| 3.5 | **Members** | Everyone in the group by display name. Leave the group; organizer: remove a member (with the repair rules of §6.4 when drawn) | `GET /groups/{id}/members`, `DELETE /groups/{id}/members/{userId}` |
| 3.6 | **Exclusions** (organizer, open groups) | Pairs who mustn't draw each other; add and remove pairs, with the draw check updating as they change | `GET`, `PUT /groups/{id}/exclusions` |
| 3.7 | **Join requests** (organizer, drawn groups) | Each pending request; approve by inserting the person into the draw or redrawing everyone, or decline | `GET /groups/{id}/join-requests`, `POST …/approve`, `DELETE …/{userId}` |

## 4. Me

| # | Screen | Shows and does | API |
|---|---|---|---|
| 4.1 | **Profile** | Display name (editable), the sign-in methods in use, sign out, delete account, terms, privacy policy, support email | `GET`, `PATCH /me`, `POST /auth/logout` |
| 4.2 | **Delete account** | What deleting does to my groups (§3.3), and confirming. Apple users may be asked to sign in with Apple again so the link can be revoked (`409 apple_reauthorization_required`) | `DELETE /me` |

## 5. Across the app

- **Notifications permission:** asked at a moment it makes sense (after creating or joining a
  first group), never at launch; the device token is registered after. `PUT /devices`.
- **Links:** `https://santa.zeyrie.com/auth/email?t=…` (1.3) and `/join/{code}` (2.3) open the
  app when it's installed.
- **Errors and empty states:** offline, the server's problem responses (§10), and each list's
  empty state.
