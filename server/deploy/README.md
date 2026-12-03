# Deploying

The server runs as a container on a Dokploy machine, behind Dokploy's Traefik, with Postgres 18
as a Dokploy database next to it (spec §11). Images are built on a Mac, never on servers, and
there is no CI.

## Building and shipping an image

```sh
scripts/db.sh start                                                # the smoke test uses it
scripts/build-image.sh registry.zeyrie.link/santa-server:$(git rev-parse --short HEAD)
container image push registry.zeyrie.link/santa-server:<sha>
```

`build-image.sh` cross-compiles static binaries for x86-64 and arm64 (Swift Static Linux SDK,
swift.org toolchain via `swiftly`), strips them, packs them into one multi-architecture Alpine
image, and **starts each architecture against the local Postgres, requiring `/v1/health`**. An
image that can't start never leaves the Mac. Each machine pulls its own architecture: the
sandbox's is x86-64, debian-prod's arm64.

Then, in Dokploy, set the app's image to the new tag and deploy. **Wait for the deployment to
finish and check the running container's image**: Docker Swarm quietly rolls back to the old
image if the new one doesn't stay up. Run `e2e/run.sh` against the sandbox before production.

## A production environment

1. **Machine.** Pick a Dokploy deploy server. In its Traefik configuration, allow only TLS 1.3
   and enable HTTP/3; this applies to every app on that machine.
2. **Postgres 18.** A Dokploy Postgres with no external port. Set up its daily backup to an
   S3 destination, then restore one into a scratch database to prove it works (below).
3. **Email.** OpenShip's sending API: a sending key for the verified domain (Emails → Sending →
   Create API key). DKIM, the bounce domain and DMARC on the sending domain. (Any provider's
   SMTP submission server works too, with `EMAIL_SENDER=smtp` and `SMTP_*`.)
4. **The server app**, from the registry image, with a domain and Let's Encrypt. Its environment:

| Setting | Value |
|---|---|
| `POSTGRES_HOST` / `POSTGRES_PASSWORD` | the Dokploy database's internal name and password |
| `AUTH_SIGNING_KEY` / `AUTH_EMAIL_CODE_KEY` | new values, `openssl rand -base64 32` each; never reused from the sandbox |
| `HTTP_PUBLIC_BASE_URL` | `https://<domain>` |
| `HTTP_TRUSTED_PROXIES` | `10.0.0.0/8` (Dokploy's network; check the machine's) |
| `EMAIL_SENDER=openship`, `OPENSHIP_MAIL_API_KEY`, `EMAIL_FROM_ADDRESS`, `EMAIL_REPLY_TO` | the sending key, an address on its domain, and an inbox for replies |
| `APPLE_*`, `GOOGLE_CLIENT_IDS` | sign-in credentials |
| `PUSH_APNS_*` (`PUSH_APNS_ENVIRONMENT=production`), `PUSH_FCM_SERVICE_ACCOUNT` | push credentials |
| `LINKS_*` | app IDs, Android package and fingerprints, store links |
| `LOG_FORMAT=json` | |

Leave every `LIMITS_*` at its default: the raised per-client limit is for the sandbox only.

5. **Check it**: `/v1/health` answers, the startup log has no warnings about log-only email or
   push, `/.well-known/apple-app-site-association` and `assetlinks.json` are served, and a
   phone can sign in and finish a draw.

## Restoring a backup

Restore the latest backup into a scratch Dokploy Postgres (Dokploy's backup list has
"Restore"), then point a throwaway server container at it and check `/v1/health` and that a
known user's groups are there. Do this once after setting up backups, and after any change to them.

## The sandbox

`secret-santa-sandbox` on `zeyrie-vks4`: see `e2e/README.md`.
