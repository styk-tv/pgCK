#!/usr/bin/env bash
# wait-for-sync.sh — wait until the builder sees src/ as it is on this machine.
#
# Colima shares folders over sshfs, which reports a file's old time for up to 20 seconds
# after an edit. cargo decides by file times, so a build started right after an edit could
# deliver the old code without saying so. Files edited in the last minute are compared, by
# time, from inside a container. Without such edits this returns at once.
#
# Run by every build (`just builder`).
set -euo pipefail
cd "$(dirname "$0")/.."

recent=$(find src -path src/target -prune -o -type f -mmin -1 -print)
[ -n "$recent" ] || exit 0
want=$(printf '%s\n' "$recent" | perl -ne 'chomp; print int((stat)[9]), " $_\n"')

printf '%s\n' "$want" | docker run --rm -i -v "$PWD/src:/repo/src:ro" --entrypoint bash \
  "${CK_RUST_BUILDER:-ck-rust-builder:trixie-pg18}" -c '
    cd /repo; end=$((SECONDS + 40))
    while read -r time file; do
      until [ "$(stat -c %Y "$file" 2>/dev/null)" = "$time" ]; do
        [ $SECONDS -lt $end ] || { echo "build FAIL: the builder still sees an old $file" >&2; exit 1; }
        sleep 0.5
      done
    done'
