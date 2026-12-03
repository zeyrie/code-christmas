#!/bin/sh
#
#  run.sh
#  SecretSantaServer
#
#  Created by Abilash S on 03/12/26.
#
# Runs the end-to-end API tests (e2e/*.hurl) against a deployed server, from the outside:
# only through its public URL and the test mailbox's API, the way a real client works.
#
#   e2e/run.sh [--local] [file.hurl ...]
#
# By default the tests run in a throwaway Dokploy sandbox on the server's machine: one is
# created from Hurl's image, the files are copied in, Hurl runs, the JUnit report comes back
# to e2e/reports/, and the sandbox is removed, even when tests fail. With --local, Hurl runs
# on this machine instead (brew install hurl), which is quicker while writing tests.
#
# Environment:
#   SANTA_BASE_URL     the API, default https://santa-sandbox.zeyrie.top
#   SANTA_PROXY_URL    the proxy-check server (proxy.hurl), default https://santa-proxy.zeyrie.top
#   MAILPIT_URL        the test mailbox, default https://santa-mail.zeyrie.top
#   MAILPIT_USER       default santa
#   MAILPIT_PASSWORD   required
#   DOKPLOY_URL        default https://deploy.zeyrie.link (sandbox mode)
#   DOKPLOY_API_KEY    required in sandbox mode
#   DOKPLOY_SERVER_ID  the machine to run on, default zeyrie-vks4's
set -eu

HURL_IMAGE="ghcr.io/orange-opensource/hurl:8.1.0"
BASE="${SANTA_BASE_URL:-https://santa-sandbox.zeyrie.top}"
PROXY_BASE="${SANTA_PROXY_URL:-https://santa-proxy.zeyrie.top}"
MAILPIT="${MAILPIT_URL:-https://santa-mail.zeyrie.top}"
MAILPIT_USER="${MAILPIT_USER:-santa}"
: "${MAILPIT_PASSWORD:?Set MAILPIT_PASSWORD to the test mailbox password}"
DOKPLOY="${DOKPLOY_URL:-https://deploy.zeyrie.link}/api"
SERVER_ID="${DOKPLOY_SERVER_ID:-2N_u896OrcX09zl1UtW9Y}"

E2E_DIR="$(cd "$(dirname "$0")" && pwd)"
REPORTS="$E2E_DIR/reports"
mkdir -p "$REPORTS"
rm -f "$REPORTS/report.xml"

LOCAL=0
if [ "${1:-}" = "--local" ]; then LOCAL=1; shift; fi
cd "$E2E_DIR"
if [ "$#" -gt 0 ]; then FILES="$*"; else FILES="$(ls *.hurl)"; fi

# One run's values. `run` keeps every address and group unique, so runs never collide and
# each address stays far below the per-address sign-in limit.
RUN="$(date -u +%Y%m%d%H%M%S)-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
day() { date -u -v"$1"d +%Y-%m-%d 2>/dev/null || date -u -d "$1 days" +%Y-%m-%d; }
VARIABLES="base=$BASE
proxy_base=$PROXY_BASE
mailpit=$MAILPIT
mailpit_user=$MAILPIT_USER
run=$RUN
exchange_date=$(day +30)
later_date=$(day +60)
yesterday=$(day -1)
past_date=$(day -3)"

# Files the tests send that are too big to keep in the repository (errors.hurl).
big_body() { python3 -c 'import sys; sys.stdout.write("{\"email\": \"" + "a" * 70000 + "@example.com\"}")'; }

# Flags for every run; each mode adds where the variables file, files and report are.
HURL_ARGS="--test --jobs 4 --no-color --secret mailpit_password=$MAILPIT_PASSWORD"

echo "e2e run $RUN against $BASE"
if [ "$LOCAL" = 1 ]; then
    printf '%s\n' "$VARIABLES" > "$REPORTS/vars.env"
    big_body > "$REPORTS/big-body.json"
    status=0
    # shellcheck disable=SC2086
    hurl $HURL_ARGS --variables-file "$REPORTS/vars.env" --file-root "$REPORTS" --report-junit "$REPORTS/report.xml" $FILES || status=$?
    rm -f "$REPORTS/vars.env" "$REPORTS/big-body.json"
    exit $status
fi

: "${DOKPLOY_API_KEY:?Set DOKPLOY_API_KEY for sandbox mode, or use --local}"
api() { # api METHOD endpoint [json]
    curl -sS -X "$1" "$DOKPLOY/$2" -H "x-api-key: $DOKPLOY_API_KEY" -H "content-type: application/json" ${3:+-d "$3"}
}
json() { python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))'; }
# Dokploy's replies can carry raw control characters from command output, so parse leniently.
field() { python3 -c "import json,sys; print(json.loads(sys.stdin.read(), strict=False).get('$1', ''))"; }

SANDBOX="$(api POST sandbox.create "{\"image\":\"$HURL_IMAGE\",\"name\":\"santa-e2e-$RUN\",\"serverId\":\"$SERVER_ID\",\"cpu\":1,\"memoryMb\":512,\"timeoutMs\":600000,\"networkMode\":\"internet\"}" | field sandboxId)"
[ -n "$SANDBOX" ] || { echo "Couldn't create a sandbox" >&2; exit 1; }
cleanup() { api POST sandbox.remove "{\"sandboxId\":\"$SANDBOX\"}" > /dev/null || true; }
trap cleanup EXIT INT TERM
echo "sandbox $SANDBOX on $SERVER_ID"

put() { # put remote-path < content
    api POST sandbox.writeFile "{\"sandboxId\":\"$SANDBOX\",\"path\":\"$1\",\"content\":$(json)}" > /dev/null
}
for file in $FILES; do put "/home/user/e2e/$file" < "$file"; done
printf '%s\n' "$VARIABLES" | put /home/user/e2e/vars.env
big_body | put /home/user/e2e/files/big-body.json

RESULT="$(api POST sandbox.exec "{\"sandboxId\":\"$SANDBOX\",\"cwd\":\"/home/user/e2e\",\"timeoutMs\":600000,\"cmd\":$(printf 'hurl %s --variables-file vars.env --file-root files --report-junit report.xml %s 2>&1' "$HURL_ARGS" "$(echo $FILES)" | json)}")"
echo "$RESULT" | python3 -c 'import json,sys; r=json.loads(sys.stdin.read(), strict=False); sys.stdout.write(r.get("stdout","")); sys.stdout.write(r.get("stderr",""))'
api GET "sandbox.readFile?sandboxId=$SANDBOX&path=/home/user/e2e/report.xml" | python3 -c 'import json,sys; d=sys.stdin.read()
try: d=json.loads(d, strict=False); d=d.get("content", d) if isinstance(d, dict) else d
except ValueError: pass
sys.stdout.write(d)' > "$REPORTS/report.xml" || true
echo "JUnit report: $REPORTS/report.xml"
exit "$(echo "$RESULT" | field exitCode)"
