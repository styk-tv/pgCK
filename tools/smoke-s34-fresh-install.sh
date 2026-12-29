#!/usr/bin/env bash
# s34 — install-from-zero gate (answers oci-germination's install-cascade NOTIFY, 2026-06-11).
#
# Contract: a VIRGIN postgres-18 cluster + `CREATE EXTENSION pgck CASCADE` MUST yield a
# working governed 2-arg dispatch for a REAL `ck_participant` login session — with ZERO
# manual steps (no CALL bootstrap_kernel, no ALTER OWNER, no extra grants). The full
# board flow (boot + import_module from the shipped /ontology layout) must work, and the
# v3.9 floor must hold for the participant (no table reach, no pgrdf reach).
#
# v3.11 / pgRDF 0.6.25 ordering: BEFORE boot arms the enforcement surface, a governed
# write FAILS CLOSED (the engine no longer passes conformant-against-nothing). The
# keystone dispatch therefore runs AFTER boot; the pre-boot refusal is itself asserted.
#
# This reproduces the exact consumer journey of ociger-ck-allinone (fresh cluster, OCI
# artifact mounts) instead of the booted database the smoke-s4 suite runs against.
#
# Run: just smoke-s34   (builds first)
set -euo pipefail

DC="${DOCKER_CONTEXT:-colima}"
NAME=pgck-s34
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXT="$ROOT/src/target/ext"
# Mount the exact base-install script for each extension's declared default_version
# (NOT `ls pgrdf--*.sql | head -1` — that picks the alphabetically-first file, which
# for pgRDF >=0.6 is the `pgrdf--0.5.1--0.6.14.sql` UPGRADE script, not the install
# script; `CREATE EXTENSION ... CASCADE` on a virgin cluster needs the base install
# script matching default_version). Deriving from the control file keeps this gate
# correct across version bumps with zero edits here.
ctl_default_version() { sed -n "s/^default_version = '\(.*\)'/\1/p" "$1"; }
PGCK_SQL="pgck--$(ctl_default_version "$EXT"/share/extension/pgck.control).sql"
PGRDF_SQL="pgrdf--$(ctl_default_version "$EXT"/share/extension/pgrdf.control).sql"

fail() { echo "s34 FAIL: $*" >&2; exit 1; }
cleanup() { docker --context "$DC" rm -fv "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

echo "s34: virgin cluster (no volume) + $PGCK_SQL + $PGRDF_SQL"
docker --context "$DC" run -d --name "$NAME" \
  -e POSTGRES_USER=postgres -e POSTGRES_PASSWORD=fresh -e POSTGRES_DB=fresh \
  -v "$EXT/lib/pgrdf.so":/usr/lib/postgresql/18/lib/pgrdf.so:ro \
  -v "$EXT/share/extension/pgrdf.control":/usr/share/postgresql/18/extension/pgrdf.control:ro \
  -v "$EXT/share/extension/$PGRDF_SQL":"/usr/share/postgresql/18/extension/$PGRDF_SQL":ro \
  -v "$EXT/lib/pgck.so":/usr/lib/postgresql/18/lib/pgck.so:ro \
  -v "$EXT/share/extension/pgck.control":/usr/share/postgresql/18/extension/pgck.control:ro \
  -v "$EXT/share/extension/$PGCK_SQL":"/usr/share/postgresql/18/extension/$PGCK_SQL":ro \
  -v "$ROOT/ontology":/ontology:ro \
  docker.io/library/postgres:18.7-trixie \
  postgres -c shared_preload_libraries=pgrdf,pgck >/dev/null

# first boot initdb's then restarts; wait for STABLE readiness
for i in $(seq 1 60); do
  if docker --context "$DC" exec "$NAME" pg_isready -U postgres -d fresh >/dev/null 2>&1; then
    sleep 2
    docker --context "$DC" exec "$NAME" pg_isready -U postgres -d fresh >/dev/null 2>&1 && break
  fi
  sleep 1
  [ "$i" = 60 ] && fail "cluster never became ready"
done

SU()   { docker --context "$DC" exec -i "$NAME" psql -U postgres       -d fresh -v ON_ERROR_STOP=1 -tAc "$1"; }
PART() { docker --context "$DC" exec -i "$NAME" psql -U ck_participant -d fresh -v ON_ERROR_STOP=1 -tAc "$1"; }

# (0) the one install step a consumer runs
SU "CREATE EXTENSION pgck CASCADE;" >/dev/null
echo "s34: CREATE EXTENSION pgck CASCADE ✓"

# (1) ask-1: seal-path tables exist with NO further action
[ "$(SU "SELECT (to_regclass('ckp.instances') IS NOT NULL AND to_regclass('ckp.ledger') IS NOT NULL AND to_regclass('ckp.proof') IS NOT NULL AND to_regclass('ckp.outbox') IS NOT NULL)::text")" = "true" ] \
  || fail "(ask 1) ckp.{instances,ledger,proof,outbox} missing after CREATE EXTENSION — bootstrap is still manual"
echo "s34: tables exist out-of-the-box ✓"

# (2a) FAIL-CLOSED PRE-BOOT — v3.11 / pgRDF 0.6.25: an absent shapes surface
# no longer yields a vacuous conforms=true (the conformant-against-nothing
# hole is closed engine-side). Before boot arms the gate, a governed write
# MUST refuse — the old contract ("seal works with zero prep") was standing
# on exactly the vacuous pass this version exists to kill.
R="$(PART "SELECT ckp.dispatch('instance.create','{\"task\":{\"target_kernel\":\"s34\",\"title\":\"fresh-install\"}}'::jsonb)->>'ok'")" \
  || fail "(ask 2a) pre-boot dispatch ERRORED (should refuse cleanly, ok=false)"
[ "$R" = "false" ] || fail "(ask 2a) pre-boot governed write must FAIL CLOSED (no shapes loaded), got ok=$R"
echo "s34: pre-boot governed write refused — fail-closed, not vacuous ✓"

# (2b) the documented arming step: boot + module import from /ontology.
# Still zero MANUAL prep in the consumer sense — no grants, no bootstrap_kernel,
# no ALTER OWNER; boot is the first-start step every consumer image runs.
SU "CALL ckp.boot();" >/dev/null
echo "s34: boot from the shipped v3.11 /ontology layout ✓"

# 0.4.40: the board pair is RETIRED, so this step now asserts the REFUSAL rather
# than the import. ckp:Task and ckp:Goal do not exist in the v3.11 root, and a
# module reaches a surface only through a sealed ckp:Adoption naming its digest.
# A refusal is a result: it must name the retirement, not report a missing file.
IMP_OUT="$(SU "CALL ckp.import_module('task','demo');" </dev/null 2>&1 || true)"
case "$IMP_OUT" in
  *"RETIRED, not missing"*) : ;;
  *"could not open file"*)  fail "import_module('task') failed on a MISSING FILE — the retirement must be named, not discovered by absence" ;;
  *)                        fail "import_module('task') did not refuse with the retirement reason; got: $IMP_OUT" ;;
esac
echo "s34: retired board module refuses WITH A REASON ✓"

# 0.4.79 — THE CONTRACT GAINED ONE STEP, AND IT IS THE RIGHT ONE. Sealing now
# NAMES ITS KERNEL. Before, an unset ckp.project silently resolved to the project
# 'demo' — an example that entered on the repo's first day and became the
# jurisdiction of every unattributed write (finding-1787292096161920000). This
# gate passed on that invention. It now sets ckp.project explicitly, which is
# what every real deployment already does (the bundles pin it in pgck.conf), and
# it exercises clause 5: a CANONICAL name with nothing sealed behind it yet keeps
# the germination path open, so a fresh install can still seal from zero.
#
# (2c) THE KEYSTONE — governed 2-arg dispatch as a REAL ck_participant login,
# now against an ARMED gate.
# 0.4.40: the keystone seals a type the v3.11 ROOT declares, not the retired
# board pair. ckp:Supersession is the minimal one — SupersessionShape requires
# exactly ckp:supersedes (IRI, minCount 1) — so this exercises the whole chain
# (participant login -> dispatch -> admitted-type -> SHACL gate -> seal) without
# depending on a kernel being loaded. The old payload was {"task":{…}}, which
# minted …/v3.7/Task and only ever passed because the #46 allowance waved it
# through; it is now correctly refused, which is the point of deleting it.
# 0.4.64: unattributed seals REFUSE — the mint is gone. On the door the trusted
# ingress sets ckp.requester from the verified bearer (TR-02); this raw login
# has no ingress, so it DECLARES its identity the sanctioned way. (At SQL level
# the GUC is declared-not-verified by design — the cryptographic floor is the
# door; SQL access was always full trust.)
R="$(PART "SELECT ckp.dispatch('instance.create','{\"type\":\"https://conceptkernel.org/ontology/v3.11/core#Supersession\",\"supersedes\":\"urn:ckp:s34/probe\"}'::jsonb)->>'ok' FROM (SELECT set_config('ckp.requester','s34-participant',true), set_config('ckp.project','s34',true)) _id")" \
  || fail "(ask 2c) dispatch as ck_participant ERRORED on a fresh cluster"
[ "$R" = "true" ] || fail "(ask 2c) dispatch as ck_participant returned ok=$R"
echo "s34: governed dispatch as ck_participant ok:true (v3.11 type, gated) ✓"

# (3) 0.4.77 — THE PIN LEDGER GATE: adopt BOTH shipped modules by digest.
# Measured 2026-08-20 on ociger-pg18-pgrdf-pgck-nats-micro:v0.2.4 (fresh 0.4.76):
# ckp.adoption_pins existed only in bootstrap_kernel()/the 0.4.60--61 migration,
# so the SECOND Adoption seal died mid-recomposition on every fresh install and
# fleet.adoptions hard-errored — and THIS gate passed throughout, because it
# never sealed two Adoptions. A check that cannot fail is not a check: two
# governed Adoptions are now the floor, and fleet.adoptions must answer.
[ "$(SU "SELECT (to_regclass('ckp.adoption_pins') IS NOT NULL)::text")" = "true" ] \
  || fail "(ask 3) ckp.adoption_pins missing after CREATE EXTENSION — the pin ledger is still migration/bootstrap-only"
WAVE_D="$(SU "SELECT encode(digest(convert_to(pg_read_file('/ontology/v3.11/modules/wave.ttl'),'UTF8'),'sha256'),'hex')")"
LEX_D="$(SU "SELECT encode(digest(convert_to(pg_read_file('/ontology/v3.11/modules/lexicon.ttl'),'UTF8'),'sha256'),'hex')")"
SU "SELECT pgrdf.load_turtle('/ontology/v3.11/modules/wave.ttl', pgrdf.add_graph('urn:ckp:module:wave'), NULL, false);" >/dev/null
SU "SELECT pgrdf.load_turtle('/ontology/v3.11/modules/lexicon.ttl', pgrdf.add_graph('urn:ckp:module:lexicon'), NULL, false);" >/dev/null
A1="$(PART "SELECT ckp.dispatch('instance.create', jsonb_build_object('type','https://conceptkernel.org/ontology/v3.11/core#Adoption','adopts','urn:ckp:module:wave','intoProject','urn:ckp:project:demo','intoEpoch',0,'sourceDigest','$WAVE_D'))->>'ok' FROM (SELECT set_config('ckp.requester','s34-participant',true), set_config('ckp.project','s34',true)) _id")" \
  || fail "(ask 3) FIRST Adoption ERRORED"
[ "$A1" = "true" ] || fail "(ask 3) first Adoption refused (ok=$A1)"
A2="$(PART "SELECT ckp.dispatch('instance.create', jsonb_build_object('type','https://conceptkernel.org/ontology/v3.11/core#Adoption','adopts','urn:ckp:module:lexicon','intoProject','urn:ckp:project:demo','intoEpoch',0,'sourceDigest','$LEX_D'))->>'ok' FROM (SELECT set_config('ckp.requester','s34-participant',true), set_config('ckp.project','s34',true)) _id")" \
  || fail "(ask 3) SECOND Adoption ERRORED — the 0.4.76 adoption_pins defect shape (relation missing mid-recomposition)"
[ "$A2" = "true" ] || fail "(ask 3) second Adoption refused (ok=$A2)"
FLT="$(PART "SELECT ckp.dispatch('fleet.adoptions','{}'::jsonb)->>'ok'")" \
  || fail "(ask 3) fleet.adoptions ERRORED on a fresh install"
[ "$FLT" = "true" ] || fail "(ask 3) fleet.adoptions returned ok=$FLT"
echo "s34: two governed Adoptions sealed + fleet.adoptions answers — pin ledger at install ✓"

# (3b) wave-3.12 lexicon revision — THE CLOSED SET HAS TEETH, both halves on the
# LIVE composed law (not the file audit): a bogus lex:symptom must REFUSE naming
# the clause; a declared symptom must SEAL — the pair ships together because a
# gate that overshoots is a write outage and a gate that undershoots is prose
# (measured live 2026-08-26: the bogus symptom SEALED on the shipped bits).
BAD="$(PART "SELECT ckp.dispatch('instance.create', jsonb_build_object('type','https://conceptkernel.org/ontology/v3.11/core#Supersession','https://conceptkernel.org/ontology/v3.11/core#supersedes','urn:s34:lexgate','https://conceptkernel.org/ontology/v3.11/lexicon#symptom','urn:not:a:declared:symptom'))::text FROM (SELECT set_config('ckp.requester','s34-participant',true), set_config('ckp.project','demo',true)) _id")" \
  || fail "(ask 3b) bogus-symptom probe ERRORED"
echo "$BAD" | grep -q '"ok": *false' || fail "(ask 3b) a BOGUS lex:symptom SEALED — the closed set is still prose"
echo "$BAD" | grep -q 'lexicon#symptom' || fail "(ask 3b) refused, but not on the symptom path: $BAD"
GOOD="$(PART "SELECT ckp.dispatch('instance.create', jsonb_build_object('type','https://conceptkernel.org/ontology/v3.11/core#Supersession','https://conceptkernel.org/ontology/v3.11/core#supersedes','urn:s34:lexgate2','https://conceptkernel.org/ontology/v3.11/lexicon#symptom','https://conceptkernel.org/ontology/v3.11/lexicon#sym-passes-vacuously'))->>'ok' FROM (SELECT set_config('ckp.requester','s34-participant',true), set_config('ckp.project','demo',true)) _id")" \
  || fail "(ask 3b) declared-symptom probe ERRORED"
[ "$GOOD" = "true" ] || fail "(ask 3b) a DECLARED symptom REFUSED — the gate overshoots (emission-and-shape rule breached)"
echo "s34: lexicon closed set gates live — bogus symptom refused on its path, declared symptom seals ✓"

# (4) 0.4.42 — the board is DOMAIN vocabulary now, so a fresh install that has
# booted but loaded NO KERNEL cannot create board tasks: urn:ckp:board/Task is
# declared by tests/examples/example.kernel.ttl, which ckp.load_kernel puts into
# urn:ckp:<project>/kernel/ck. No kernel, no shape, no admitted type — R2 refuses
# it fail-closed. This is the assertion that flipped when the #46 transitional
# allowance was deleted: it previously demanded ok:true, which only ever held
# because every …/ontology/v3.7/% type was waved past the admitted-type check and
# then took a VACUOUS conforms:true from a gate that targeted nothing.
R="$(PART "SELECT ckp.dispatch('task.create','{\"task\":{\"target_kernel\":\"s34\",\"title\":\"board task\",\"goal\":\"v0.4.2\"}}'::jsonb)->>'ok'")" || R="errored"
[ "$R" != "true" ] || fail "board task.create SEALED on a fresh install with no kernel loaded — fail-closed breached"
echo "s34: board verb refused with no kernel loaded (ok=$R) — R2 holds on a virgin substrate ✓"

# (5) the floor HOLDS for the same real login: no table reach, no pgrdf reach
if PART "SELECT count(*) FROM ckp.instances" >/dev/null 2>&1; then
  fail "FLOOR BREACH — ck_participant read ckp.instances directly"
fi
if PART "SELECT pgrdf.add_graph('urn:s34:breach')" >/dev/null 2>&1; then
  fail "FLOOR BREACH — ck_participant reached pgrdf"
fi
echo "s34: floor holds (participant: no tables, no pgrdf) ✓"

# (6) pgRDF was there first, with a graph of its own. pgCK takes over what belongs to it, tables
# before their sequences: PostgreSQL refuses the other order.
SU "CREATE DATABASE with_pgrdf;" >/dev/null
SU() { docker --context "$DC" exec -i "$NAME" psql -U postgres -d with_pgrdf -v ON_ERROR_STOP=1 -tAc "$1"; }
SU "CREATE EXTENSION pgrdf;" >/dev/null
SU "SELECT pgrdf.parse_turtle('<urn:a> <urn:b> <urn:c> .', pgrdf.add_graph('urn:s34:mine'), 'urn:s34#');" >/dev/null
SU "CREATE EXTENSION pgck CASCADE;" >/dev/null || fail "(6) pgCK does not install next to an existing pgRDF"
R="$(SU "SELECT count(*) FROM pg_class c WHERE c.relnamespace = 'pgrdf'::regnamespace AND c.relkind IN ('r','p','S') AND pg_get_userbyid(c.relowner) <> 'ck_substrate'")"
[ "$R" = "0" ] || fail "(6) $R of pgRDF's tables and sequences still belong to somebody else"
[ "$(SU "SELECT count(*) FROM pgrdf.sparql('SELECT ?o WHERE { GRAPH <urn:s34:mine> { <urn:a> <urn:b> ?o } }')")" = "1" ] || fail "(6) the graph that was there is gone"
SU "CALL ckp.boot();" >/dev/null || fail "(6) boot"
echo "s34: installs next to a pgRDF that was there first ✓"

echo "s34_fresh_install: PASS"
