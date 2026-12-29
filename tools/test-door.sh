#!/usr/bin/env bash
# test-door.sh — a complete throwaway door on http://127.0.0.1:8787, and its checks.
#
#   test-door.sh check          build, start, run tests/door/check.mjs, remove
#   test-door.sh up [jwks…]     build, start, check, and leave it running. Each argument is
#                               a file with public keys the door should trust as well.
#   test-door.sh down           remove it
#
# Only containers and the volume named pgck-door are touched.
# Run: just test-door · just door · just door-down
set -euo pipefail
cd "$(dirname "$0")/.."
export DOCKER_CONTEXT="${DOCKER_CONTEXT:-colima}"
STATE="$PWD/src/target/door"
export DOOR_EXT_DIR="$STATE/ext"
export DOOR_KEYS_DIR="$STATE/public"
export CKLIB_DIR="${CKLIB_DIR:-$(cd .. && pwd)/CK.Lib.Js}"
mode="${1:-check}"; shift || true

stack() { docker compose -f tests/door/compose.yml --env-file "$STATE/door.env" "$@"; }
down() { [ ! -f "$STATE/door.env" ] || stack down -v >/dev/null 2>&1 || true; }
[ "$mode" != down ] || { down; echo "door: removed"; exit 0; }

[ -f "$CKLIB_DIR/ck.js" ] || { echo "door FAIL: no client in CKLIB_DIR=$CKLIB_DIR" >&2; exit 1; }
[ -f src/target/ext/lib/pgrdf.so ] || just pgrdf-fetch

# Its own folder, so a later build does not change files under a running door.
mkdir -p "$DOOR_EXT_DIR" "$DOOR_KEYS_DIR"
just builder "$DOOR_EXT_DIR" >"$STATE/build.log" 2>&1 || { tail -30 "$STATE/build.log"; echo "door FAIL: build" >&2; exit 1; }
cp src/target/ext/lib/pgrdf.so "$DOOR_EXT_DIR/lib/"
cp src/target/ext/share/extension/pgrdf* "$DOOR_EXT_DIR/share/extension/"

down
node tests/door/keys.mjs "$STATE" "$@"
[ "$mode" = up ] || trap down EXIT
stack up -d --wait || { docker logs --tail 30 pgck-door-db; echo "door FAIL: it did not start" >&2; exit 1; }
node tests/door/check.mjs "$STATE" || { docker logs --tail 40 pgck-door-db 2>&1 | grep -i pgck; exit 1; }
[ "$mode" != up ] || echo "door: running on http://127.0.0.1:8787 — 'just door-down' removes it"
