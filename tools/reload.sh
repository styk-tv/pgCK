#!/usr/bin/env bash
# reload.sh — make the running pgck-dev use the build in the shared folder.
#
# PostgreSQL loads pgCK once, at startup, so a new binary needs a restart. The SQL
# is updated after it, because new SQL may call functions only the new binary has.
# Ends by comparing the running build with the delivered one.
#
# Run: just build   (builds first)
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=pgck-dev
EXT="${CK_EXT_DIR:-src/target/ext}"

if [ -z "$(docker ps -q -f name=^$NAME$)" ]; then
  echo "reload: $NAME is not running. 'just up' starts it with this build."
  exit 0
fi

docker restart "$NAME" >/dev/null
if ! docker compose -f compose/compose.yml -p "$NAME" up -d --wait --no-recreate pgck >/dev/null 2>&1; then
  docker logs --tail 20 "$NAME"
  echo "reload FAIL: $NAME did not come back" >&2
  exit 1
fi

SQL() { docker exec -i "$NAME" psql -U pgck -d pgck -v ON_ERROR_STOP=1 -qtA -c "$1"; }
SQL "SET client_min_messages=warning; ALTER EXTENSION pgrdf UPDATE; ALTER EXTENSION pgck UPDATE;"

want=$(sed -n 's/.*"build_id": "\(.*\)".*/\1/p' "$EXT/pgck.build.json")
have=$(SQL "SELECT ckp.build_id()")
if [ "$want" != "$have" ]; then
  echo "reload FAIL: built $want, running $have" >&2
  exit 1
fi
ver=$(SQL "SELECT extversion FROM pg_extension WHERE extname='pgck'")
echo "reload: $NAME runs pgck $ver · $have"
