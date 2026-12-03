# Deploying

The server runs as a container on a Dokploy machine, behind Dokploy's Traefik, with Postgres 18
as a Dokploy database next to it (spec §11). Images are built on a Mac, never on servers, and
there is no CI.

## Versions

Releases are git tags `server-v<semver>` on `development`, and images are named after them:

| Build | Image tags | Where it runs |
|---|---|---|
| A tagged commit | `0.1.0-beta.1` and the short commit (`4e3f296`) | the sandbox first, then production |
| Commits after a tag | `0.1.0-beta.1-3-g4e3f296` (`git describe`: three commits later) | the sandbox only |
| Uncommitted changes | `…-dirty` | the Mac only; never pushed |

Pre-releases are numbered (`-beta.1`, `-beta.2`, …) so they sort; a plain `0.1.0` is newer than
all of them. The image carries the version in its OCI labels and as `SANTA_VERSION`, the server
logs it at startup, and `/v1/health` returns it as `Santa-Version`, so
`curl -sI https://santa.zeyrie.com/v1/health` says what production runs.

To release:

1. Merge into `development`, tag, and build and push from the tag:

   ```sh
   git checkout development && git pull
   git tag -a server-v0.1.0-beta.2 -m "Secret Santa server 0.1.0-beta.2" && git push origin server-v0.1.0-beta.2
   scripts/db.sh start                                  # the smoke test uses it
   scripts/build-image.sh --push
   ```

2. **Sandbox:** on both apps (`santa-sandbox-server`, `santa-proxycheck-server`), change the
   image tag, save, deploy, then run `e2e/run.sh`.
3. **Production:** in **secret-santa → santa-server → General → Provider (Docker)**, change the
   image to `registry.zeyrie.link/santa-server:<version>` and **save before pressing Deploy**.
   Deploy only redeploys the image that is saved on the app; pressing it alone restarts the
   old version.
4. **Check what is live:**

   ```sh
   curl -sI https://santa.zeyrie.com/v1/health | grep -i santa-version
   ```

   It must name the new version. If it names the old one after the deployment finished, the
   new one didn't stay up and Docker Swarm rolled back: read the app's logs (a configuration
   error says which setting is wrong).

**Before a release that adds a database migration** (a new file in `Database/Migrations`),
take a manual backup ("Run manually" on santa-postgres's Backups tab).

**To roll back**, set the previous version's tag and deploy. That works when the release added
no migration. If it did, the older version refuses to start: the migration library stops when
the database holds migrations it doesn't know ("applied migrations are inconsistent"). Then
either ship a fixed version forward, or restore the backup taken before the release (below),
which loses what was written since, and deploy the previous version.

## Building and shipping an image

`build-image.sh` cross-compiles static binaries for x86-64 and arm64 (Swift Static Linux SDK,
swift.org toolchain via `swiftly`), strips them, packs them into one multi-architecture Alpine
image, and **starts each architecture against the local Postgres, requiring `/v1/health` to
answer with the image's version**. An image that can't start never leaves the Mac. With
`--push` it then pushes every tag, and stops on any failure. Each machine pulls its own
architecture: the sandbox's is x86-64, debian-prod's arm64.

Then, in Dokploy, set the app's image to the new tag and deploy. **Wait for the deployment to
finish and check the running container's image**: Docker Swarm quietly rolls back to the old
image if the new one doesn't stay up. Run `e2e/run.sh` against the sandbox before production.

## A production environment

1. **Machine.** Pick a Dokploy deploy server. In its Traefik configuration, allow only TLS 1.3
   and enable HTTP/3; this applies to every app on that machine.
2. **Postgres 18.** A Dokploy Postgres with no external port. Set up its daily backup to an
   S3 destination, then restore one to prove it works (below).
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

## Backups

Dokploy writes each backup to `<database app name>/<prefix>/<time>.sql.gz` in the bucket; for
production, `santa-postgres-dk2hhn/santa/`. A backup can be taken at any time with "Run
manually" on the database's Backups tab.

## Restoring a backup

Dokploy only restores a backup into the database it was taken from ("Backup file does not
belong to this service" otherwise), so a restore replaces that database's contents.

1. **Stop `santa-server`.** A restore drops and recreates every table. A server left running
   sees its tables vanish: its job queue fails, and requests that land mid-restore are
   written into, or lost from, the snapshot. (If it is left running anyway, it logs "Server
   stopped by an error" and exits, and Dokploy starts it again once the tables are back.)
2. On the database: **Backups → Restore**, the destination, the backup file, and database
   `santa`. The log ends with "Restore completed successfully".
3. **Start `santa-server`**, then check: `/v1/health` answers 204, the startup log has no
   errors, the job scheduler reports the last scheduled date from before the backup, and a
   sign-in email goes out (it reads and writes the restored tables).

To rehearse without touching production's data, copy the file in the bucket to another
database's folder (`<other app name>/<prefix>/`) and restore it there.

Tested on 3 December 2026: a manual backup of production restored in place, with the server
running, which is how the crash on vanished tables was found and turned into the logged exit
above.

## The sandbox

`secret-santa-sandbox` on `zeyrie-vks4`: see `e2e/README.md`.
