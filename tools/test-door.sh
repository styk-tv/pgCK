#!/usr/bin/env bash
# test-door.sh — a complete throwaway door on http://127.0.0.1:8788, and its checks.
#
#   test-door.sh check          build, start, run tests/door/check.mjs, remove
#   test-door.sh up [jwks…]     build, start, check, and leave it running. Each argument is
#                               a file with public keys the door should trust as well.
#   test-door.sh down           remove it
#
# It is compose/door.yml, the door a user starts, with this repo's build in it. Only
# containers and volumes named pgck-door are touched.
# Run: just test-door · just test-door up · just test-door down
set -euo pipefail
cd "$(dirname "$0")/.."
export DOCKER_CONTEXT="${DOCKER_CONTEXT:-colima}"
export DOOR_STATE="$PWD/src/target/door"
export PGCK_KEYS="$DOOR_STATE/public" PGCK_PORT=8788
mode="${1:-check}"; shift || true

stack() { docker compose -p pgck-door -f compose/door.yml -f tests/door/compose.yml "$@"; }
down() { stack down -v >/dev/null 2>&1 || true; }
[ "$mode" != down ] || { down; echo "door: removed"; exit 0; }

[ -f src/target/ext/lib/pgrdf.so ] || just pgrdf-fetch

# Its own folder, so a later build does not change files under a running door.
mkdir -p "$DOOR_STATE/ext"
just builder "$DOOR_STATE/ext" >"$DOOR_STATE/build.log" 2>&1 || { tail -30 "$DOOR_STATE/build.log"; echo "door FAIL: build" >&2; exit 1; }
cp src/target/ext/lib/pgrdf.so "$DOOR_STATE/ext/lib/"
cp src/target/ext/share/extension/pgrdf* "$DOOR_STATE/ext/share/extension/"

down
node tests/door/keys.mjs "$DOOR_STATE" "$@"
[ "$mode" = up ] || trap down EXIT
stack up -d --wait --quiet-pull >"$DOOR_STATE/up.log" 2>&1 || {
  tail -5 "$DOOR_STATE/up.log"
  for c in setup law db; do docker logs --tail 10 "pgck-door-$c" 2>&1 | grep -v '://'; done
  echo "door FAIL: it did not start" >&2; exit 1; }
DOOR_DB=pgck-door-db node tests/door/check.mjs "$DOOR_STATE" || { docker logs --tail 40 pgck-door-db 2>&1 | grep -i pgck | grep -v '://'; exit 1; }
[ "$mode" != up ] || echo "door: running on http://127.0.0.1:$PGCK_PORT — 'just test-door down' removes it"
