#!/usr/bin/env bash
# test-login.sh — the Rust tests of the login and message path (feature nats-client).
#
# `just builder … test` and the CI `test` job build the default features, which leave
# this code out. Runs in the shared builder image, reads src/ read-only, writes nothing.
#
# Run: just test-login
set -euo pipefail
cd "$(dirname "$0")/.."

docker run --rm --name pgck-login-tests \
  -v "$PWD/src:/src:ro" \
  -v pgck-target-login:/target \
  -v ck-build-cargo-registry:/usr/local/cargo/registry \
  -v ck-build-cargo-git:/usr/local/cargo/git \
  -v ck-build-pgrx:/pgrx \
  -e CARGO_TARGET_DIR=/target -e PGRX_HOME=/pgrx/home \
  --entrypoint bash "${CK_RUST_BUILDER:-ck-rust-builder:trixie-pg18}" -c '
    set -e
    cd /src
    # The library is a PostgreSQL extension, so its test binary is linked with the
    # server symbols left open. These tests never call into the server.
    cargo test --locked --no-default-features --features pg18,nats-client --lib -- \
      auth_callout jwt_verify nats_client inbound_dispatch code_question code_worker '"${*:-}"
