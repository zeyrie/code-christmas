# End-to-end API tests

[Hurl](https://hurl.dev) files that test a deployed server from the outside, only through its
public URL, the way the apps use it. Sign-in emails are read from a test mailbox (Mailpit) over
its API, as a person would read them; the server has nothing test-only.

| File | Covers |
|---|---|
| `auth.hurl` | Magic link and code, newest email only, the landing page, onboarding, refresh rotation and reuse, logout, credentials, providers |
| `groups.hurl` | Create, validate, list, edit (partial, all-or-nothing, `clear`), invite code rotation, delete |
| `membership.hurl` | Invites as typed, joining, the member list, who may do what, leaving and removal, secret names and suggestions |
| `wishlists.hurl` | Own wishlist only, validation, replace, 50 items, `hasWishlist`, reminders |
| `draw.hurl` | Exclusions (merging, validation, saved when impossible), draw check, the draw, assignments without identifying details, reset and redraw, secret-names assignments |
| `requests.hurl` | After the draw: join requests, approval by insert or redraw (and when impossible), decline, leaving with repair, the 3-member minimum, reset converting requests |
| `account.hurl` | Deleting an account: ownership moves to the first to join, a sole member's group goes, a drawn group is repaired or reopens below three, the account stops working at once |
| `devices.hurl` | Registering a session's push token, replacing it, validation, and its ending with the session |
| `web.hurl` | Security headers, the invite page, the app-link files |
| `limits.hurl` | Sign-in starts per address, unknown invite codes per user |
| `errors.hurl` | The problem format, unreadable and oversized bodies, wrong methods, `HEAD` |
| `proxy.hurl` | A forged `X-Forwarded-For` can't dodge the per-client limit (against the proxy-check server) |

Every address and group includes the run's ID, so runs never collide, and each file signs in its
own users, so files run in parallel. Concurrency races and exact expiry times stay in the
in-process Swift tests, which control the clock.

## Running

```sh
export MAILPIT_PASSWORD=…     # the test mailbox
export DOKPLOY_API_KEY=…      # for the sandbox
e2e/run.sh                    # everything, in a throwaway Dokploy sandbox
e2e/run.sh auth.hurl          # one file
e2e/run.sh --local auth.hurl  # with Hurl on this machine (brew install hurl)
```

The default mode creates a Dokploy sandbox from Hurl's image on the server's machine, copies the
files in, runs them, brings the JUnit report back to `e2e/reports/`, and removes the sandbox even
when tests fail. Running there takes about a second; from far away, network latency makes it
much slower.

## The environment it runs against

Dokploy project `secret-santa-sandbox` on `zeyrie-vks4`:

| Service | URL | Notes |
|---|---|---|
| `santa-server` | `https://santa-sandbox.zeyrie.top` | `EMAIL_SENDER=smtp` to Mailpit, per-client sign-in limit raised (every test request comes from one address) |
| `santa-proxycheck` | `https://santa-proxy.zeyrie.top` | the same image with a per-client limit of 3 and its own database, for `proxy.hurl` |
| Mailpit | `https://santa-mail.zeyrie.top` | web UI and API behind basic auth; SMTP only inside the project |
| Postgres 18 (×2) | none | one per server |

Deploying a new build: `server/scripts/build-image.sh --push` (images are named after the
version; see `server/deploy/README.md`), set the image tag on both apps, and redeploy.
