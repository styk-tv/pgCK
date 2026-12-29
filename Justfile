set shell := ["bash", "-uc"]
export DOCKER_CONTEXT := env_var_or_default("DOCKER_CONTEXT", "colima")

pgrdf_ver := "0.6.44"
pg := "18"
arch := "arm64"
stack := "docker compose -f compose/compose.yml"

# The shared folder: the builder writes it, the database loads it. It must be
# under $HOME, because Colima shares only the home directory.
ext := justfile_directory() + "/src/target/ext"
# The shared folder of the pgck.localhost bench.
bench_ext := env_var_or_default("CK_EXT_DIR", env_var("HOME") + "/.colima/localhost.pgck/ext")

colima-up:
    colima status >/dev/null 2>&1 || colima start

# ---- the local stack: pgck-dev -----------------------------------------------

# Build pgCK in Colima, put it in the shared folder, reload pgck-dev.
build: (builder ext)
    CK_EXT_DIR="{{ext}}" tools/reload.sh

# Start pgck-dev. Builds first if the shared folder is empty.
up: colima-up
    test -f "{{ext}}/lib/pgrdf.so" || just pgrdf-fetch
    test -f "{{ext}}/lib/pgck.so" || just builder "{{ext}}"
    CK_EXT_DIR="{{ext}}" {{stack}} -p pgck-dev up -d --wait pgck

# Stop pgck-dev. Its data stays.
down:
    {{stack}} -p pgck-dev down

psql:
    docker exec -it pgck-dev psql -U pgck -d pgck

# Fetch the released pgRDF into the shared folder.
pgrdf-fetch:
    mkdir -p "{{ext}}"
    cd "{{ext}}" && \
      gh release download "v{{pgrdf_ver}}" --repo styk-tv/pgRDF \
        --pattern "pgrdf-{{pgrdf_ver}}-pg{{pg}}-glibc-{{arch}}.tar.gz" \
        --pattern "SHA256SUMS" --clobber && \
      grep "pg{{pg}}-glibc-{{arch}}" SHA256SUMS | shasum -a 256 -c - && \
      tar xzf "pgrdf-{{pgrdf_ver}}-pg{{pg}}-glibc-{{arch}}.tar.gz" --strip-components=1

# Run the builder: `package` delivers to a folder, `test` runs the Rust tests.
[private]
builder out mode="package": colima-up
    mkdir -p "{{out}}"
    for v in pgck-target-pg{{pg}} ck-build-cargo-registry ck-build-cargo-git ck-build-pgrx; do docker volume create "$v" >/dev/null; done
    tools/wait-for-sync.sh
    CK_EXT_DIR="{{out}}" {{stack}} -p pgck-dev run --rm --name pgck-builder builder {{mode}}

# ---- a door on this computer: http://127.0.0.1:8787 --------------------------------

# Start the released door of this version, or bring a running one to it. Its data stays.
door: colima-up
    mkdir -p ~/.config/CKDEV/public
    docker compose -f compose/door.yml up -d --wait

# Stop it. Its data stays.
door-down:
    docker compose -f compose/door.yml down

# ---- the pgck.localhost bench --------------------------------------------------

# Build for the bench. Delivers only: the bench is shared, so it is not reloaded.
ck-build mode="package": (builder bench_ext mode)

# Check that the bench's shared folder holds what the builder produced.
ck-artifacts:
    cd "{{bench_ext}}/lib" && shasum -a 256 -c pgck.so.sha256
    cat "{{bench_ext}}/pgck.build.json"

# ---- release tests ---------------------------------------------------------------

# The governed SQL suite (s4…s98), in its own throwaway stack.
smoke-s4: pgrdf-fetch (builder ext)
    CK_EXT_DIR="{{ext}}" tools/smoke-s4.sh

# s34 — install-from-zero gate: a virgin cluster + CREATE EXTENSION pgck CASCADE must yield
# a working governed dispatch as a REAL ck_participant login, zero manual steps, floor intact
# (answers oci-germination's install-cascade NOTIFY). Separate from smoke-s4 by design:
# smoke-s4 runs with a kernel loaded; s34 proves the from-zero consumer journey.
smoke-s34: pgrdf-fetch (builder ext)
    tools/smoke-s34-fresh-install.sh

# The Rust tests of the login and message path, which need the nats-client feature.
test-login:
    tools/test-login.sh

# The door a user starts, with this repo's build in it, on http://127.0.0.1:8788: broker,
# database, web front, real logins. It is checked and removed. `just test-door up` leaves it
# running, and trusts the public keys in the files named after it. `just test-door down`.
test-door mode="check" *jwks: colima-up
    tools/test-door.sh {{mode}} {{jwks}}

# The three-state obligation ledger. A STATUS REPORT, not a gate: it exits 0
# whatever it finds, so obligations can be watched as they flip. It becomes a
# gate the day every row is GREEN. RED means "fails for the stated reason" and
# is a specification; BROKEN means the TEST is wrong and is never acceptable.
tdd-report: up
    cat src/sql/test/tdd/tdd00_harness.sql src/sql/test/tdd/tdd01_obligations.sql src/sql/test/tdd/tdd99_report.sql | docker exec -i pgck-dev psql -U pgck -d pgck -q

# ---- web -------------------------------------------------------------------------

browser-demo-test:
    pytest -q tests/test_web.py

browser-demo-run:
    uvicorn web.app:app --host "${PGCK_BROWSER_HOST:-0.0.0.0}" --port "${PGCK_BROWSER_PORT:-8000}"

webui:
    uvicorn web.app:app --host "${PGCK_BROWSER_HOST:-0.0.0.0}" --port "${PGCK_BROWSER_PORT:-8000}"
