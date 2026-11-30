#!/bin/sh
#
#  db.sh
#  SecretSantaServer
#
#  Created by Abilash S on 30/11/26.
#
# Local Postgres for development and tests, using Apple `container`.
#
#   scripts/db.sh start   create (first time) or start the container
#   scripts/db.sh stop    stop it (data is kept)
#   scripts/db.sh reset   delete the container and its data
#   scripts/db.sh psql    open psql inside the container
#   scripts/db.sh status
#
# Override with POSTGRES_PORT, POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DATABASE.
# The defaults below must match AppConfig.Default.Postgres (Sources/SantaApp/AppConfig.swift).
set -eu

NAME="santa-postgres"
IMAGE="docker.io/library/postgres:17-alpine"
PORT="${POSTGRES_PORT:-5432}"
USER="${POSTGRES_USER:-santa}"
PASSWORD="${POSTGRES_PASSWORD:-santa}"
DATABASE="${POSTGRES_DATABASE:-santa}"

exists() { container inspect "$NAME" >/dev/null 2>&1; }

wait_ready() {
    printf "Waiting for Postgres"
    i=0
    until container exec "$NAME" pg_isready -U "$USER" -d "$DATABASE" >/dev/null 2>&1; do
        i=$((i + 1))
        if [ "$i" -gt 60 ]; then echo " timed out"; exit 1; fi
        printf "."
        sleep 1
    done
    echo " ready on 127.0.0.1:$PORT"
}

case "${1:-}" in
start)
    container system status >/dev/null 2>&1 || container system start
    if exists; then
        container start "$NAME" >/dev/null 2>&1 || true
    else
        container run -d --name "$NAME" \
            -p "127.0.0.1:$PORT:5432" \
            -e POSTGRES_USER="$USER" \
            -e POSTGRES_PASSWORD="$PASSWORD" \
            -e POSTGRES_DB="$DATABASE" \
            "$IMAGE" >/dev/null
    fi
    wait_ready
    ;;
stop)
    container stop "$NAME" >/dev/null && echo "Stopped"
    ;;
reset)
    container stop "$NAME" >/dev/null 2>&1 || true
    container rm "$NAME" >/dev/null 2>&1 || true
    echo "Removed $NAME and its data"
    ;;
psql)
    exec container exec -it "$NAME" psql -U "$USER" -d "$DATABASE"
    ;;
status)
    container ls -a | awk -v n="$NAME" 'NR == 1 || $1 == n'
    ;;
*)
    echo "usage: $0 start|stop|reset|psql|status" >&2
    exit 2
    ;;
esac
