-- pgck 0.6.5 -> 0.6.6
--
-- Decisions outlive the door: a workspace gets a copy of what it recorded, and puts it back on a new one.
-- Everything that was recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;


DROP FUNCTION IF EXISTS ckp._proposals_of(text, text);
DROP FUNCTION IF EXISTS ckp._nth(text);
DROP FUNCTION IF EXISTS ckp._answers(text);
DROP FUNCTION IF EXISTS ckp._disputes(text);
DROP FUNCTION IF EXISTS ckp._said(text);
DROP FUNCTION IF EXISTS ckp._claims_of(text);
DROP FUNCTION IF EXISTS ckp._claims_seen(text);
DROP FUNCTION IF EXISTS ckp._seats(text, text);



ALTER TABLE ckp.ledger ADD COLUMN IF NOT EXISTS stands numeric;
ALTER TABLE ckp.orbit_job ADD COLUMN IF NOT EXISTS seen text;
INSERT INTO ckp.config(k,v) VALUES ('door_id', gen_random_uuid()::text) ON CONFLICT (k) DO NOTHING;

INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','kernel.copy',          'input.kernel.pgck.action.kernel.copy',          'instance'),
  ('pgck','kernel.restore',       'input.kernel.pgck.action.kernel.restore',       'instance'),
  ('pgck','wave.update',          'input.kernel.pgck.action.wave.update',          'instance'),
  ('pgck','code.load',            'input.kernel.pgck.action.code.load',            'instance'),
  ('pgck','code.query',           'input.kernel.pgck.action.code.query',           'instance'),
  ('pgck','code.graphs',          'input.kernel.pgck.action.code.graphs',          'instance'),
  ('pgck','code.drop',            'input.kernel.pgck.action.code.drop',            'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('invalid_graph',              '22023', 'a wave notes a moment, a commit, an address and a checksum of a code graph, never the graph. The reply''s `hint` says how'),
  ('code_closed',                '0A000', 'this door has no database for code graphs. Whoever runs it names one in pgck.code_database'),
  ('code_away',                  '57P03', 'the worker of the database for code graphs is not there at the moment. Nothing was done, so try again in a few seconds'),
  ('unsupported_question',       '22023', 'this question has a form that is not answered here. The reply''s `found` says what is in the way. One about code names its graph in GRAPH, and asks for nothing outside this door'),
  ('not_your_graph',             '42501', 'a code graph is added to and dropped by the workspace that loaded it'),
  ('no_such_graph',              '42704', 'no code graph was loaded under this address, or it was dropped. code.graphs lists those that are here'),
  ('graph_closed',               '55000', 'this code graph is complete, so nothing is added to it'),
  ('not_complete',               '55000', 'the code graph has another number of statements than `done` says. The reply has both'),
  ('invalid_line',               '22023', 'a code graph is loaded as N-Triples in whole lines, without nodes that have no name. The reply''s `line` is the first that is not'),
  ('word_has_two_numbers',       'XX001', 'the database for code graphs is damaged, so nothing is loaded into it. Make it anew and load the graphs again'),
  ('question_too_large',         '54000', 'this question goes further than the engine follows: a chain of 1024 steps, or a million pairs on one path. Nothing is shown, because a part of it would look like all of it. Name the graph and where the path begins or ends, or ask for fewer steps at a time'),
  ('took_too_long',              '57014', 'what concerns code graphs ends after 10 seconds, with the waiting. Nothing was changed'),
  ('invalid_design',             '22023', 'the design file of a wave is a place and a checksum, never the text. The reply''s `hint` says how')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'declared' WHERE plane IS NULL AND code LIKE 'undeclared\_%' ESCAPE '\';
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

CREATE OR REPLACE PROCEDURE ckp.bootstrap_kernel()
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $procedure$
BEGIN
  CREATE TABLE IF NOT EXISTS ckp.instances (
    id TEXT PRIMARY KEY, body JSONB NOT NULL,
    meta JSONB NOT NULL DEFAULT '{}'::jsonb,
    ts_created TIMESTAMPTZ NOT NULL DEFAULT now(),
    ts_updated TIMESTAMPTZ NOT NULL DEFAULT now()
  );
  CREATE TABLE IF NOT EXISTS ckp.ledger (
    seq BIGSERIAL PRIMARY KEY, instance_id TEXT NOT NULL,
    body_sha256 TEXT NOT NULL, sig TEXT NOT NULL,
    prev_seq BIGINT, ts TIMESTAMPTZ NOT NULL DEFAULT now(),
    stands NUMERIC
  );
  CREATE TABLE IF NOT EXISTS ckp.proof (
    id BIGSERIAL PRIMARY KEY, about TEXT NOT NULL,
    method TEXT NOT NULL, digest TEXT NOT NULL,
    verified_at TIMESTAMPTZ NOT NULL DEFAULT now()
  );
  CREATE TABLE IF NOT EXISTS ckp.outbox (
    seq           BIGSERIAL PRIMARY KEY,
    ledger_seq    BIGINT NOT NULL REFERENCES ckp.ledger(seq) ON DELETE CASCADE,
    subject       TEXT NOT NULL,
    payload       BYTEA NOT NULL,
    headers       JSONB NOT NULL DEFAULT '{}'::jsonb,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    enqueued_at   TIMESTAMPTZ NOT NULL DEFAULT now()
  );
  CREATE INDEX IF NOT EXISTS ckp_outbox_seq_idx ON ckp.outbox(seq);
  -- 0.4.61 — the adoption pin ledger (the defect: a module composed under a
  -- sourceDigest of sixty-four zeros; the pin was judged by AdoptionShape and
  -- consulted by NOTHING). The substrate cannot verify a FILE-BYTE digest from
  -- triples, so the honest split is: file verification belongs to the loader at
  -- the file door; the substrate pins the GRAPH's canonical digest at first
  -- composition and makes later drift DETECTABLE. Trust-on-first-sight, named.
  CREATE TABLE IF NOT EXISTS ckp.adoption_pins (
    graph_iri    TEXT NOT NULL,
    graph_digest TEXT NOT NULL,
    pinned_at    TIMESTAMPTZ NOT NULL DEFAULT now()
  );
  -- 0.6.1 — the pin belongs to the adoption. There was one for each module, taken once for the
  -- whole door and never again, so a module that was updated as advised, with a new Adoption and a
  -- Supersession, was drifted for good. A pin from before that names no adoption is history.
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS adoption TEXT;
  ALTER TABLE ckp.adoption_pins DROP CONSTRAINT IF EXISTS adoption_pins_pkey;
  CREATE UNIQUE INDEX IF NOT EXISTS adoption_pins_adoption_idx ON ckp.adoption_pins (adoption);
  -- 0.4.67: the structural plane joins the pin (reload-surviving digest +
  -- blank-node-immune counts). ADD COLUMN keeps pre-0.4.67 pins valid: their
  -- structural fields backfill at the next composition's re-pin or stay NULL,
  -- honestly reported as "pinned before the structural plane existed".
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS structural_digest TEXT;
  -- 0.4.90 (Q-3): existing installs already have refusal_registry, so
  -- CREATE TABLE IF NOT EXISTS cannot add the column — it must be ALTERed in,
  -- and the classification rule re-run, on every upgrade path.
  -- 0.4.97 (E-1, raised by pgRDF) — AN EPOCH WITHOUT ITS SURFACE CANNOT BE
  -- CHECKED AGAINST ANYTHING. ckp.kernel_epoch was (kernel, epoch) while
  -- ckp:EpochShape demands epoch AND surfaceDigest together — minCount 1 each,
  -- pattern ^[0-9a-f]{64}$ — so the table was weaker than the class it seals
  -- against, and a pin that records the position without the law it ran under is
  -- not a pin. (pgRDF attributed this to PassShape; wave:PassShape requires
  -- ofWave and director. The correction strengthens their point.)
  ALTER TABLE ckp.kernel_epoch ADD COLUMN IF NOT EXISTS surface_digest TEXT;

  -- Backfill ONLY from what was actually sealed. A kernel whose current epoch has
  -- no sealed ckp:Epoch keeps NULL rather than being handed a digest computed
  -- now: that would assert which surface was in force at a moment we never
  -- measured. Same rule as D-1's canonical backfill — absence is an answer.
  UPDATE ckp.kernel_epoch ke SET surface_digest = e.sd
    FROM (SELECT substring(i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy'
                           from '^urn:ckp:([a-z0-9-]+)/kernel/ck$') AS k,
                 (i.body->>'https://conceptkernel.org/ontology/v3.11/core#epoch')::int AS ep,
                 i.body->>'https://conceptkernel.org/ontology/v3.11/core#surfaceDigest' AS sd
            FROM ckp.instances i
           WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Epoch') e
   WHERE e.k = ke.kernel AND e.ep = ke.epoch AND ke.surface_digest IS NULL;

  ALTER TABLE ckp.refusal_registry ADD COLUMN IF NOT EXISTS plane TEXT;
  UPDATE ckp.refusal_registry SET plane = 'declared'
   WHERE code LIKE 'undeclared\_%' ESCAPE '\'
      OR code IN ('unresolved_shape','shape_violation','type_not_readable_here',
                  'detail_projects_nothing','op_has_no_projector');
  UPDATE ckp.refusal_registry SET plane = 'procedural'
   WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

  -- 0.4.94 (D-1) — A STORED DIGEST MUST CARRY ITS METHOD.
  -- `graph_digest` is populated with ckp._surface_digest(), the COPY plane:
  -- sha256 over rendered lines WITH blank-node labels, so it moves on every
  -- reload and no third party can recompute it. The column name now collides
  -- with pgrdf.graph_digest(), which since v0.6.32 means RDFC-1.0 — where equal
  -- IS proof. Measured on two doors: fd1 MATCHES and counts MATCH on every
  -- pinned graph, so the modules did not drift, while the stored value disagrees
  -- with the engine AND differs between doors for identical content. A reader
  -- diffing pins across doors concludes the module changed, and is wrong every
  -- time. Raised by pgRDF; reproduced here before accepting it.
  --
  -- Two columns, not four: `methods` names every plane in one place, and
  -- `canonical_digest` adds the plane that is actually comparable between
  -- parties. Existing readers are untouched.
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS methods JSONB;
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS canonical_digest TEXT;

  -- Backfill the METHODS of what is already stored — and deliberately NOT the
  -- canonical digest. We do not know what RDFC would have said at pin time, and
  -- computing it from the graph NOW would assert a historical fact we never
  -- measured. Absence is an answer; an invented pin is not.
  UPDATE ckp.adoption_pins SET methods = jsonb_build_object(
      'graph_digest',     'ckp-copy-sha256',
      'structural_digest','pgrdf-fd1-sha256',
      'canonical_digest', NULL)
   WHERE methods IS NULL;

  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS nodeshapes INTEGER;
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS properties INTEGER;
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS asserted INTEGER;
  -- 0.6.2: and which types it had, so that an update can name what comes and what goes
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS types TEXT[];
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS rules JSONB;   -- 0.6.3: what its rules were then
  -- 0.4.65 — the obligation registry (§5b): governed proof-producers run at
  -- seal-exit. Registered only through add_proof_obligation (propose→vote→
  -- apply); consulted by ckp.seal via ckp._run_proof_obligations.
  CREATE TABLE IF NOT EXISTS ckp.proof_obligations (
    project     TEXT NOT NULL,
    obligation  TEXT NOT NULL,
    target_type TEXT NOT NULL,
    check_name  TEXT NOT NULL,
    added_epoch INTEGER,
    active      BOOLEAN NOT NULL DEFAULT true,
    ts_added    TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (project, obligation)
  );
  DROP TRIGGER IF EXISTS ckp_ledger_after_insert ON ckp.ledger;
  CREATE TRIGGER ckp_ledger_after_insert
    AFTER INSERT ON ckp.ledger
    FOR EACH ROW EXECUTE FUNCTION ckp.ledger_to_outbox();

  -- CI-A-4: floor the runtime-created tables (instances/ledger/proof/outbox).
  CALL ckp._enforce_internal_floor();

  -- 0.4.57 — RESET THE ENGINE'S TERM CACHE. An aborted seal (every negative
  -- control in the suite is one) can leave pgrdf's shmem term cache in a state
  -- where a quad STORES but SHACL cannot SEE it — measured here as an Edge
  -- candidate whose serialized created_at triple was present in the TTL and
  -- absent from the validator's view, refusing conformant work. The engine's
  -- own remedy is pgrdf.shmem_reset() after any aborted seal; this bootstrap
  -- is the per-file entry point of every test, so each file starts clean.
  -- Guarded: older engines without the function skip silently.
  IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN
    PERFORM pgrdf.shmem_reset();
  END IF;

  -- 0.4.64 — the dev/test bootstrap NAMES its service identity, per the refusal
  -- ruling: unattributed seals refuse, and the sanctioned operator path is an
  -- explicitly declared service identity. Session-scoped, constant (never a
  -- fresh uuid — one suite, one accountable name), and only a default: a test
  -- that sets its own requester overrides it, and a test that must exercise
  -- the refusal clears it. This procedure is superuser-only; a participant
  -- cannot reach it.
  PERFORM set_config('ckp.requester', 'svc:bench-bootstrap', false);
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE ckp.load_kernel(IN p_path text, IN p_project text)
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $procedure$
DECLARE
  v_k   INT := (SELECT v::int FROM ckp.config WHERE k='kernel_graph_id');
  v_iri TEXT := format('urn:ckp:%s/kernel/ck', p_project);
  v_ttl TEXT;
BEGIN
  PERFORM ckp._store_first();
  PERFORM pgrdf.add_graph(v_k, v_iri);
  PERFORM pgrdf.clear_graph(v_k);
  v_ttl := pg_read_file(p_path);
  PERFORM pgrdf.parse_turtle(v_ttl, v_k, 'urn:ckp:kernel#');
  PERFORM pgrdf.materialize(v_k);
  -- Ring repair (#48, same pattern as ckp.boot): the kernel graph's quad table
  -- was just created owned by the CALLING superuser; the first seal's definer
  -- path reads it as ck_substrate. Re-assert the substrate floor over pgrdf.
  CALL ckp._let_in();
  -- No ambient board graph. task/goal are retired (see import_module above); the
  -- board is the adopted wave module, which arrives by Adoption, not by import.
END;
$procedure$;

CREATE OR REPLACE FUNCTION ckp._stamps_to_ttl(p_subj text, p_stamps jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N     text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_ttl text := '';
BEGIN
  IF p_subj IS NULL OR p_stamps IS NULL OR p_stamps = '{}'::jsonb THEN RETURN ''; END IF;

  -- onBehalfOf, session and changedBy are left out on purpose. Classes that were closed before these
  -- stamps existed do not list them, and would refuse every record that carries one.
  IF p_stamps ? (N||'producedBy') THEN
    v_ttl := v_ttl || '<'||p_subj||'> <'||N||'producedBy> <'||(p_stamps->>(N||'producedBy'))||'> .'||chr(10);
  END IF;
  IF p_stamps ? (N||'createdBy') THEN
    v_ttl := v_ttl || '<'||p_subj||'> <'||N||'createdBy> <'||(p_stamps->>(N||'createdBy'))||'> .'||chr(10);
  END IF;
  IF p_stamps ? (N||'sealedAtEpoch') THEN
    v_ttl := v_ttl || '<'||p_subj||'> <'||N||'sealedAtEpoch> '||(p_stamps->>(N||'sealedAtEpoch'))||' .'||chr(10);
  END IF;
  IF p_stamps ? (N||'conformsToShape') THEN
    v_ttl := v_ttl || '<'||p_subj||'> <'||N||'conformsToShape> <'||(p_stamps->>(N||'conformsToShape'))||'> .'||chr(10);
  END IF;
  -- 0.6.6: these only the records of the law have that came back from a file, and none of their classes is closed
  IF p_stamps ? (N||'restoredFrom') THEN
    v_ttl := v_ttl || COALESCE((SELECT string_agg(format('<%s> <%s%s> %s .%s', p_subj, N, x.name, x.term, chr(10)), '')
      FROM (SELECT f.name, to_jsonb(p_stamps->>(N||f.name))::text AS term FROM unnest(ARRAY['restoredFrom', 'recordedDigest', 'recordedBasis']) f(name) WHERE p_stamps ? (N||f.name)
            UNION ALL SELECT 'recordedAt', format('"%s"^^<http://www.w3.org/2001/XMLSchema#dateTime>', t) FROM jsonb_array_elements_text(p_stamps->(N||'recordedAt')) t
            UNION ALL SELECT 'recordedBy', '<'||(p_stamps->>(N||'recordedBy'))||'>' WHERE p_stamps ? (N||'recordedBy')) x), '');
  END IF;
  RETURN v_ttl;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._proposals_of(p_project text, p_state text)
 RETURNS TABLE(iri text, nth numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', ckp._nth(i.id) FROM ckp.instances i
   WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Proposal'
     AND substring(i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' from '^urn:ckp:([a-z0-9-]+)/') = p_project
     AND (p_state = 'all' OR i.body->>'https://conceptkernel.org/ontology/v3.11/core#proposalState' = p_state)
$function$
;

CREATE OR REPLACE FUNCTION ckp._orbit_mark(p_kernel text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT concat_ws(':', (SELECT e.epoch FROM ckp.kernel_epoch e WHERE e.kernel = p_kernel), count(*), ckp._micros(max(x.ts_updated)))
    FROM (SELECT i.ts_updated FROM ckp.instances i
           WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Signal'
             AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_kernel||'/kernel/ck'
          UNION ALL
          SELECT i.ts_updated FROM ckp.instances i WHERE i.body->>'@id' = 'urn:ckp:'||p_kernel||'/kernel') x;
$function$
;

CREATE OR REPLACE FUNCTION ckp.orbit_drain(p_max integer DEFAULT 4)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  r record; v_res jsonb; v_done int := 0; v_failed int := 0; v_report jsonb := '[]'::jsonb; v_mark text;
BEGIN
  -- 0.4.109 (C-11) — BOUNDED, ATTEMPT-COUNTED, FAIR. At most p_max jobs per
  -- drain and AT MOST ONE PER KERNEL — round-robin, so the wait scales with
  -- how many kernels are busy, never with how much the busiest one queued
  -- (SUBSTRATE-SCOPE §4.2). A failing job counts its attempts and at five is
  -- parked as 'failed' with its last error — re-selected-forever presents as
  -- THE LOOP WORKING (0.4.80), and a parked job is visible where a spinning
  -- one is not. The work itself is the DRAFT-only score tick: even executed,
  -- a crossing seals no vote and applies nothing.
  FOR r IN
    SELECT DISTINCT ON (kernel) id, kernel, crossing_at, attempt_count
      FROM ckp.orbit_job
     WHERE state = 'queued'
     ORDER BY kernel, crossing_at
     LIMIT GREATEST(p_max, 1)
  LOOP
    BEGIN
      PERFORM 1 FROM ckp.orbit_job WHERE id = r.id FOR UPDATE SKIP LOCKED;
      IF NOT FOUND THEN CONTINUE; END IF;
      PERFORM ckp._store_first();
      -- 0.6.6: nothing new since the last crossing, so nothing is computed and nothing recorded. The job itself
      -- shows that the schedule runs. One kernel without a single signal had written a Run every minute.
      v_mark := ckp._orbit_mark(r.kernel);
      IF v_mark = (SELECT j.seen FROM ckp.orbit_job j WHERE j.kernel = r.kernel AND j.state = 'done' AND j.seen IS NOT NULL ORDER BY j.crossing_at DESC LIMIT 1) THEN
        UPDATE ckp.orbit_job SET state='done', done_at=now(), attempt_count=attempt_count+1, seen=v_mark WHERE id = r.id;
        v_done := v_done + 1;
        v_report := v_report || jsonb_build_object('kernel', r.kernel, 'job', r.id, 'state', 'done', 'nothingNew', true);
        CONTINUE;
      END IF;
      v_res := ckp.score_tick(r.kernel);
      IF (v_res->>'ok')::boolean IS TRUE THEN
        UPDATE ckp.orbit_job SET state='done', done_at=now(), attempt_count=attempt_count+1, seen=v_mark WHERE id = r.id;
        v_done := v_done + 1;
        v_report := v_report || jsonb_build_object('kernel', r.kernel, 'job', r.id, 'state', 'done',
                                                   'drafted', v_res->'drafted');
      ELSE
        RAISE EXCEPTION '%', COALESCE(v_res->>'error','score_tick refused');
      END IF;
    EXCEPTION WHEN OTHERS THEN
      UPDATE ckp.orbit_job
         SET attempt_count = attempt_count + 1,
             last_error = SQLERRM,
             state = CASE WHEN attempt_count + 1 >= 5 THEN 'failed' ELSE 'queued' END
       WHERE id = r.id;
      v_failed := v_failed + 1;
      v_report := v_report || jsonb_build_object('kernel', r.kernel, 'job', r.id, 'state', 'attempt_failed', 'error', SQLERRM);
    END;
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'done', v_done, 'failed', v_failed, 'report', v_report);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._dispatch_route(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N      text := 'urn:ckp:board/';
  RL     text := 'http://www.w3.org/2000/01/rdf-schema#label';
  req    jsonb := p_payload->'req';
  res    jsonb;
  v_proj text := ckp._project();
  -- 0.4.80 — NO MANUFACTURED KEY. This COALESCE substituted the literal
  -- 'pgck-localhost' whenever nothing was configured, so absence produced a
  -- shared secret instead of a refusal. The key now comes from ckp.config,
  -- minted per install; ckp.seal already refuses when it is missing, and that
  -- refusal is the point.
  v_idk  text := COALESCE(NULLIF(current_setting('ckp.identity_key', true), ''),
                          (SELECT v FROM ckp.config WHERE k = 'identity_key'));
  v_canon  text;   -- CI-B-2: canonical instance.* name (registry lookup key)
  v_aff    jsonb;  -- CI-B-1: the sealed affordance row (the registry IS the routing authority)
  v_legacy text;   -- CI-B-2: the legacy handler name (alias window)
  v_told   text;
BEGIN
  -- 0.4.113 — TRANSACTION-LOCAL, NEVER SESSION. These were set with
  -- is_local = false, so a dispatch as kernel X left ckp.project = X on the
  -- SESSION after its transaction committed. The bgworker is one backend: the
  -- inbound relay sets ckp.project local per action (inbound_dispatch.rs), this
  -- line overrode it session-wide, and the orbit tick ran later in the same
  -- session — so ckp.seal's M2 stamp (producedBy, from ckp._project()) named
  -- whichever kernel had LAST dispatched, while the Run's @id and runOf named
  -- the orbit job's kernel. Measured 2026-09-24:
  -- ≥100 Runs of one kernel stamped producedBy another; a READ by a merely-rostered
  -- seat then primed the next tick to write into that seat's graph, which is
  -- how a never-germinated name acquired 1187 quads (the `ghosts` population).
  -- A dispatch leaves no kernel behind: s92 (a) is the cross-transaction probe.
  PERFORM set_config('ckp.project', v_proj, true);
  PERFORM set_config('ckp.identity_key', v_idk, true);

  -- CI-B-1/B-2 — the sealed registry is the SOLE routing authority. Resolve the canonical
  -- name + its sealed affordance row; an unregistered verb fails typed (unknown_affordance)
  -- with zero payload evaluation (no fallthrough); a delegate=true row is the Tier-2 tool
  -- seam; governance-plane verbs never execute here (proposal/vote/apply — CI-D). Otherwise
  -- resolve the legacy handler name (alias window) so the CASE below is unchanged and v0.3.0
  -- web2 keeps working.
  v_canon := ckp.verb_canon(p_verb);
  -- Resolve against the CALLING project, not a fixed kernel. This asked
  -- registry_lookup('pgck', ...) for every caller, so a verb registered by any
  -- other kernel was invisible and every non-pgck workspace got
  -- unknown_affordance. It looked correct only because the seed and the
  -- registrars were hard-coded to the same literal -- writer and reader wrong
  -- in the same direction. (smoke-s4 s41: registered under 's41-test',
  -- resolved under 'pgck'.)
  v_aff   := ckp.registry_lookup(v_proj, v_canon);
  IF v_aff IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_affordance', 'sqlstate', '42704', 'verb', p_verb)
      || jsonb_build_object('req', req);
  ELSIF COALESCE((v_aff->>'delegate')::boolean, false) THEN
    -- 0.4.113 — THE SEAM CARRIES THE CALL. This
    -- answered 0A000 with prose and told nobody: "the declared inTopic/outTopic
    -- carry the call" was a sentence, not a frame. ckp._carry_delegated answers
    -- verb_delegated AND enqueues one frame on event.kernel.<k>.<verb> — the
    -- subject family every seat of the kernel can already subscribe to — as the
    -- CALLING seat. The route's own req rides first so the carrier's effective
    -- req (the caller's, else minted) wins.
    RETURN jsonb_build_object('req', req) || ckp._carry_delegated(v_aff, v_proj, v_canon, p_payload);
  ELSIF v_aff->>'plane' = 'governance' THEN
    -- CI-D: the governance plane routes to the sealed type-change verbs (propose/vote/apply).
    IF v_canon = 'kernel.propose_change' THEN
      RETURN ckp.propose_change(v_proj, p_payload) || jsonb_build_object('req', req);
    ELSIF v_canon = 'kernel.vote' THEN
      RETURN ckp.vote(p_payload) || jsonb_build_object('req', req);
    ELSIF v_canon = 'kernel.apply' THEN
      RETURN ckp.apply(p_payload) || jsonb_build_object('req', req);
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'governance_plane_unavailable', 'sqlstate', '55000',
      'plane', 'governance', 'verb', p_verb, 'canonical', v_canon)
      || jsonb_build_object('req', req);
  -- Tier 2 (3/3b): a governed query affordance (SPARQL text sealed via the governance plane,
  -- compiled into ckp.plans at apply) routes here. The caller binds typed params only; the query
  -- text is the kernel's OWN sealed fact, never caller input.
  ELSIF v_aff->>'plane' = 'query' THEN
    RETURN ckp.run_query_affordance(v_canon, p_payload) || jsonb_build_object('req', req);
  -- Scoring-loop layer 3: a governed DERIVED-read affordance ({formula, scope} sealed via the
  -- governance plane, compiled into ckp.plans at apply) routes here. The caller binds only the
  -- concept; the formula is the kernel's OWN sealed fact. Returns the band-less {ok, value,
  -- scored, freshness} envelope — the role-floor-reachable read surface the scoring client calls.
  ELSIF v_aff->>'plane' = 'derived' THEN
    RETURN ckp.run_derived_affordance(v_canon, p_payload) || jsonb_build_object('req', req);
  END IF;
  -- CI-E-5: instance.query is the typed derived-QueryShape read (the legacy instances.list alias
  -- keeps its list behavior below — routed by the ORIGINAL verb, not the shared canonical).
  IF p_verb = 'instance.query' THEN
    RETURN ckp.query(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.reach' THEN
    RETURN ckp.reach(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.transition' THEN
    RETURN ckp.transition(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.snapshot' THEN
    RETURN ckp.snapshot(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'concept.match' THEN
    RETURN ckp.concept_match(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.explain' THEN
    RETURN ckp.explain(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.retire' THEN
    RETURN ckp.retire(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.validate' THEN
    RETURN ckp.validate_instance(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'decision.record' THEN
    RETURN ckp.record_decision(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'decision.recall' THEN
    RETURN ckp.recall(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'decision.in_force' THEN
    RETURN ckp.in_force(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'chat.recall' THEN
    RETURN ckp.recall_chat(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'kernel.copy' THEN
    RETURN ckp.copy_records(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'kernel.restore' THEN
    RETURN ckp.restore_records(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb IN ('decision.object', 'decision.answer', 'decision.concede') THEN
    RETURN ckp.dispute(p_verb, p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'proposal.recall' THEN
    RETURN ckp.recall_proposals(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb IN ('wave.open', 'wave.update', 'wave.invite', 'wave.join', 'wave.leave', 'wave.close', 'wave.status') THEN
    RETURN ckp.wave(p_verb, p_payload) || jsonb_build_object('req', req);
  -- Tier 2 (v0.4.4): generic typed create. A uniform {type:<class IRI>, …fields} body
  -- routes to the §4 generic path, which seals it against the kernel's OWN declared shape.
  -- The discriminator is a TOP-LEVEL `type`: the legacy concretion forms carry no top-level
  -- `type` (task.create -> {task:{…}}, kernel.create -> {name:…}). `name` is NOT a usable
  -- discriminator here — it is a perfectly ordinary property on a generic type — so a `{task}`
  -- body still wins (the established concretion path) but everything else with a `type` is generic.
  -- 0.4.51: `@type` and a nested `{body:{type}}` route here TOO, so the teaching
  -- refusal is reachable. Without this a caller following JSON-LD habit fell
  -- through to the task.create concretion and was told "kernel and title
  -- required" — an error about a verb it did not call, naming fields it never
  -- heard of. create_typed answers `type_not_readable_here` and names the two
  -- shapes that ARE read. Routing on a key it will then refuse is deliberate:
  -- the alternative is a correct-looking error from the wrong handler, which is
  -- the class of misdirection F9 filed.
  ELSIF p_verb = 'instance.create'
        AND (p_payload ? 'type' OR p_payload ? '@type'
             OR (p_payload ? 'body' AND ((p_payload->'body') ? 'type' OR (p_payload->'body') ? '@type')))
        AND NOT (p_payload ? 'task') THEN
    RETURN ckp.create_typed(p_payload) || jsonb_build_object('req', req);
  -- Tier 2 / v0.5 T4: generic typed update. instance.update with a `patch` sub-object patches
  -- by the type's declared properties (re-sealed); the legacy flat {id,…fields} form falls
  -- through to verb_to_legacy -> task.update.
  ELSIF p_verb = 'instance.update' AND (p_payload ? 'patch') THEN
    RETURN ckp.update_typed(p_payload) || jsonb_build_object('req', req);
  END IF;
  v_legacy := ckp.verb_to_legacy(p_verb, p_payload);

  CASE v_legacy

  -- ---- generic URN-addressed instance ops (the main goal) --------------
  WHEN 'instances.list', 'instances.last', 'instances.count', 'instance.get' THEN
    res := ckp._query(v_legacy, p_payload);

  -- ---- discovery -------------------------------------------------------
  -- B4: the surface in force, checked against the digests its epoch sealed.
  -- A READ, never a gate — a false positive here would take the substrate down,
  -- and legitimate drift exists. Findings name what was measured; empty = pass.
  WHEN 'orbit.next' THEN
    res := ckp.next_crossing(COALESCE(p_payload->>'kernel', v_proj));
  WHEN 'signal.boundary' THEN
    res := ckp.signal_boundary(p_payload);
  WHEN 'score.tick' THEN
    res := ckp.score_tick(COALESCE(p_payload->>'kernel', v_proj));
  WHEN 'surface.check' THEN
    res := ckp.surface_check(v_proj, COALESCE(p_payload->'perKernel' = 'true', false), COALESCE(p_payload->'roster' <> 'false', true));

  -- B3: the store-level G-1 audit — the cross-node integrity body locality puts
  -- beyond the instance gate (§4.5). B1a: authority resolved by traversal, with
  -- an empty chain reported AS empty (persona spec §3).
  WHEN 'integrity.check' THEN
    res := ckp.integrity_check(v_proj);

  -- 0.6.6: looked at here, answered by the worker of the other database
  WHEN 'code.load', 'code.query', 'code.graphs', 'code.drop' THEN
    res := ckp._code_call(p_verb, p_payload);

  WHEN 'authority.mine' THEN
    PERFORM ckp._note_chat(p_payload->>'threadName', p_payload->>'tool', p_payload->>'was');
    res := ckp.authority_of(NULL) || ckp._arrival_report(v_proj)
           || jsonb_build_object('epoch', ckp._epoch_of(v_proj), 'memory', ckp._memory(v_proj), 'proposals', ckp._proposals_waiting(v_proj), 'changedModules', ckp._changed_modules(v_proj),
             -- what this version understands and an older one would store as a field
             'accepts', '{"instance.create": ["@onlyDeclared"], "decision.record": ["places"], "decision.in_force": ["workspace"], "decision.object": ["ask"], "decision.answer": ["agrees"], "decision.concede": [], "chat.recall": ["chat", "wave", "since"], "wave.open": ["design"], "wave.update": ["wave", "goal", "design", "graph"], "kernel.copy": ["since", "after", "limit"], "kernel.restore": ["file", "records", "chats"]}'::jsonb
                        || CASE WHEN ckp._code_database() IS NULL THEN '{}' ELSE '{"code.load": ["graph", "text", "done"], "code.query": ["query", "limit"], "code.graphs": [], "code.drop": ["graph"]}'::jsonb END,
             'door', (SELECT c.v FROM ckp.config c WHERE c.k = 'door_id')) || ckp._my_wave();

  -- 0.4.51 — THE CHECKER SURFACE. Every one of these answered a question this
  -- kernel had to answer with a hand-written psql probe in PASS-30, which is a
  -- second surface by definition: a check that lives in someone's scratch
  -- directory cannot be re-run by the party who needs it, and it is not a fact.
  -- As governed verbs they are callable by any identity the kernel grants,
  -- their answers are attributable, and the negative control ships WITH the
  -- gate instead of beside it.
  WHEN 'wave.signals' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.signals'),
                    ckp.wave_signals(p_payload));

  -- one-version alias (0.4.63): routes, answers, and says where to go. Removed
  -- next release — nothing tagged ever carried the old name.
  WHEN 'wave.oracle' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.oracle'),
                    ckp.wave_signals(p_payload))
        || jsonb_build_object('deprecated', 'wave.oracle is wave.signals; this alias is removed next release');

  WHEN 'adoption.check' THEN
    res := ckp.adoption_check(p_payload);

  WHEN 'wave.project' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.project'),
                    ckp.wave_project_spine(p_payload));

  WHEN 'surface.typecheck' THEN
    res := ckp.surface_typecheck(p_payload, v_proj);

  WHEN 'surface.unshaped' THEN
    res := ckp.surface_unshaped(v_proj);

  -- 0.4.83 (B7) — the refusal registry is itself learnable through the door
  -- (a check that is not a verb does not exist): the closed set of refusal
  -- codes, their typed sqlstate classes, and what each teaches.
  WHEN 'surface.refusals' THEN
    -- 0.4.90 (Q-2 + Q-3). registryDigest is sha256 over the ordered list, so a
    -- client caches on the digest and re-reads only when the list moves. 0.6.1: over
    -- everything it says, not the names alone, or a new text never arrives. plane rides per row and is NULL where the classification
    -- would be a guess (see the registry table comment).
    -- NOTE: jsonb_strip_nulls is deliberately NOT applied to plane — a stripped
    -- key and an explicit null are different answers, and "we did not classify
    -- this one" must survive the wire. Only `teaches` is stripped when absent.
    res := jsonb_build_object('ok', true,
      'count', (SELECT count(*) FROM ckp.refusal_registry),
      'registryDigest', (SELECT encode(digest(string_agg(jsonb_build_array(code, sqlstate, teaches, plane)::text, E'\n' ORDER BY code), 'sha256'), 'hex')
                           FROM ckp.refusal_registry),
      'planes', (SELECT jsonb_object_agg(k, c) FROM (
                   SELECT COALESCE(plane,'unclassified') k, count(*) c
                     FROM ckp.refusal_registry GROUP BY 1) t),
      'refusals', COALESCE((SELECT jsonb_agg(
                    jsonb_strip_nulls(jsonb_build_object(
                      'code', code, 'sqlstate', sqlstate, 'teaches', teaches))
                    || jsonb_build_object('plane', plane)
                    ORDER BY sqlstate, code)
                  FROM ckp.refusal_registry), '[]'::jsonb),
      'note', 'an ok:false without a `code` is a fault, not a refusal. `error` is the code too, or a sentence '
              'when the record itself was refused. The sqlstate in a reply is the one of that case and can '
              'differ from the one here. plane:null means the classification would be a guess — 22023 and 42704 each '
              'carry codes of both planes; cache on registryDigest, not on count: it also changes with a text.');

  WHEN 'surface.declared' THEN
    res := ckp.surface_declared(p_payload, v_proj);

  WHEN 'surface.grounding' THEN
    res := ckp.surface_grounding(p_payload, v_proj);

  WHEN 'surface.explain' THEN
    res := ckp.surface_explain(p_payload, v_proj);

  WHEN 'fleet.adoptions' THEN
    res := ckp.fleet_adoptions(p_payload);

  WHEN 'project.resolve' THEN
    res := ckp.project_resolve(p_payload);

  WHEN 'affordances' THEN
    -- B1 (pgCK#56): derived from SEALED ckp:Affordance instances of THIS kernel,
    -- carrying inShape resolved into a real input contract, retirement honoured,
    -- and the registry/sealed drift reported under `unsealed` rather than merged.
    -- Was: an unfiltered SPARQL scan of a graph nobody writes, which returned []
    -- for a substrate holding sealed affordances — reads as "no grants", means
    -- "nothing declared".
    res := ckp.affordances_of(v_proj);

  WHEN 'kernels.list' THEN
    res := jsonb_build_object('ok', true, 'kernels', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('name', COALESCE(body->>RL, regexp_replace(id,'^backlog:','')),
        'id', id, 'urn', 'ckp://Kernel#'||ckp._slug(COALESCE(body->>RL, regexp_replace(id,'^backlog:','')))) ORDER BY id)
      FROM ckp.instances WHERE body->>'type' = N||'Goal' AND id LIKE 'backlog:%'), '[]'::jsonb));
    res := res || ckp._read_verdict(jsonb_array_length(res->'kernels'));

  WHEN 'provenance' THEN
    -- v0.4.15: id-form symmetry — resolve a bare-or-@id ref to the bare id the id-keyed
    -- tables use, so provenance(@id) is no longer a hollow envelope (matches reach/link/get).
    DECLARE tid text := ckp._resolve_id(p_payload->>'id');
    BEGIN
      -- 0.4.66: proofs are PLURAL since obligations (0.4.65). `proof` stays the
      -- byte-proof (the hmac row — what `verified` checks) so existing readers
      -- keep their meaning; `proofs` carries EVERY row, obligations included —
      -- "which agreed checks did this seal pass" must be readable at the door,
      -- or the obligation mark exists only for parties with table access.
      res := jsonb_build_object('ok', true, 'id', tid, 'verified', ckp.verify(tid),
        'body', (SELECT body FROM ckp.instances WHERE id=tid),
        'proof', (SELECT jsonb_build_object('digest',digest,'method',method,'verified_at',verified_at) FROM ckp.proof WHERE about=tid AND method='hmac+sha256' ORDER BY id DESC LIMIT 1),
        'proofs', COALESCE((SELECT jsonb_agg(jsonb_build_object('digest',digest,'method',method,'verified_at',verified_at) ORDER BY id) FROM ckp.proof WHERE about=tid),'[]'::jsonb),
        'ledger', COALESCE((SELECT jsonb_agg(jsonb_build_object('seq',seq,'prev_seq',prev_seq,'body_sha256',body_sha256,'ts',ts) ORDER BY seq) FROM ckp.ledger WHERE instance_id=tid),'[]'::jsonb));
    END;

  WHEN 'instance.verify' THEN
    -- 0.6.0: by the @id too. It used to answer false for a sound record that was named that way.
    res := jsonb_build_object('ok', true, 'id', p_payload->>'id', 'verified', ckp.verify(ckp._resolve_id(p_payload->>'id')));

  -- ---- participant input (kernel governs by sealing) -------------------
  WHEN 'participant.join' THEN
    res := jsonb_build_object('ok', true, 'sub', p_payload->>'name',
      'urn', 'urn:ckp:participant:'||ckp._slug(p_payload->>'name'));

  -- 0.4.43: germination as a GOVERNED act. kernel.create seals a board Goal and
  -- creates no kernel; the pgRDF route creates a correct kernel that belongs to
  -- nobody. This is the one that does both: client declares structure, substrate
  -- stamps ckp:ownedBy from the verified connection.
  WHEN 'kernel.germinate' THEN
    res := ckp.germinate_kernel(
             COALESCE(p_payload->>'project', p_payload->>'name'),
             p_payload->>'label',
             p_payload->>'projectKind',
             p_payload->>'agreement');

  WHEN 'kernel.create' THEN
    DECLARE nm text := p_payload->>'name'; gid text;
    BEGIN
      IF nm IS NULL OR btrim(nm)='' THEN res := jsonb_build_object('ok',false,'error','kernel name required');
      ELSE
        gid := 'backlog:'||nm;
        PERFORM ckp.seal(gid, jsonb_build_object('type', N||'Goal', '@id', 'ckp://Goal#'||gid, N||'goal_id', gid,
          RL, nm, N||'title', nm, N||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"')));
        res := jsonb_build_object('ok',true,'kernel',nm,'id',gid);
      END IF;
    END;

  WHEN 'task.create' THEN
    DECLARE t jsonb := p_payload->'task'; k text := p_payload->'task'->>'target_kernel';
            -- F-A (pgCK#9/#10): identity is SERVER-DERIVED from the verified connection
            -- (the ckp.requester GUC the trusted ingress sets from the NATS-verified bearer),
            -- NEVER the client payload. A payload {sub} is ignored — it cannot forge created_by.
            sub text := current_setting('ckp.requester', true); tid text; qseq int; v_body jsonb;
    BEGIN
      IF k IS NULL OR (p_payload->'task'->>'title') IS NULL THEN
        res := jsonb_build_object('ok',false,'error','kernel and title required');
      ELSE
        SELECT COALESCE(MAX((i.body->>(N||'queue_seq'))::int),0)+1 INTO qseq
          FROM ckp.instances i WHERE i.body->>(N||'target_kernel')=k AND i.body->>'type'=N||'Task';
        tid := 'task-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
        v_body := jsonb_build_object('type', N||'Task', '@id', 'ckp://Task#'||tid, N||'task_id', tid,
          N||'title', t->>'title', N||'part_of_goal', 'backlog:'||k, N||'target_kernel', k,
          N||'lifecycle_state', COALESCE(t->>'lifecycle_state','planned'),
          N||'priority', COALESCE(t->'priority','5'::jsonb), N||'queue_seq', to_jsonb(qseq),
          N||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
        IF sub IS NOT NULL THEN
          v_body := v_body || jsonb_build_object(N||'created_by','urn:ckp:participant:'||ckp._slug(sub),
                                             'participant', jsonb_build_object('sub', sub));
        END IF;
        PERFORM ckp.seal(tid, v_body);
        res := jsonb_build_object('ok',true,'id',tid,'verified',ckp.verify(tid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=tid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(tid);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      res := jsonb_build_object('ok',false,'error',SQLERRM) || ckp._told(v_told);
    END;

  WHEN 'task.update' THEN
    DECLARE tid text := p_payload->>'id'; cur jsonb; v_fld text;
    BEGIN
      SELECT body INTO cur FROM ckp.instances WHERE id=tid;
      -- 0.6.3: with none of these fields nothing was changed, and the answer was ok
      IF NOT p_payload ?| ARRAY['title','priority','lifecycle_state','part_of_goal','target_kernel'] THEN
        res := jsonb_build_object('ok', false, 'refused', true, 'error', 'invalid_patch', 'sqlstate', '22023',
          'hint', 'nothing was changed: the properties to change go into `patch`: {"id": …, "patch": {…}}');
      ELSIF cur IS NULL THEN res := jsonb_build_object('ok',false,'error','instance not found');
      ELSIF ckp._record_refusal(tid, cur, ckp._me()) IS NOT NULL THEN res := ckp._record_refusal(tid, cur, ckp._me());
      ELSE
        cur := cur - 'participant';
        -- Apply EVERY patchable task field the caller sent (closed allow-list = the task
        -- model's mutable properties; never arbitrary keys), preserving JSON type with ->
        -- not ->> so a number stays a number end-to-end. Pre-0.4.3 this hardcoded only
        -- lifecycle_state + priority — it silently dropped title and
        -- ->> coerced priority 1 → "1".
        FOREACH v_fld IN ARRAY ARRAY['title','priority','lifecycle_state','part_of_goal','target_kernel'] LOOP
          IF p_payload ? v_fld THEN
            cur := cur || jsonb_build_object(N||v_fld, p_payload->v_fld);
          END IF;
        END LOOP;
        PERFORM ckp.seal(tid, cur);
        res := jsonb_build_object('ok',true,'id',tid,'verified',ckp.verify(tid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=tid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(tid);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      res := jsonb_build_object('ok',false,'error',SQLERRM) || ckp._told(v_told);
    END;

  -- ---- board snapshot (web protocol verb the browser surfaces use) -------
  WHEN 'snapshot.board' THEN
    res := jsonb_build_object('ok', true,
      'kernels', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', i.body->>(N||'title'), 'id', i.id)
                    ORDER BY i.body->>(N||'title')), '[]'::jsonb)
                  FROM ckp.instances i WHERE i.body->>'type' = N||'Goal'),
      'tasks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                  'id', i.id,
                  'title', i.body->>(N||'title'),
                  'target_kernel', i.body->>(N||'target_kernel'),
                  'part_of_goal', i.body->>(N||'part_of_goal'),
                  'lifecycle_state', i.body->>(N||'lifecycle_state'),
                  'priority', i.body->(N||'priority'),
                  'queue_seq', i.body->(N||'queue_seq'),
                  'created_by', i.body->>(N||'created_by'),
                  'proof_digest', (SELECT p.digest FROM ckp.proof p WHERE p.about = i.id ORDER BY p.id DESC LIMIT 1),
                  'verified', ckp.verify(i.id))
                  ORDER BY i.body->>(N||'target_kernel'), NULLIF(i.body->>(N||'queue_seq'),'')::int), '[]'::jsonb)
                FROM ckp.instances i WHERE i.body->>'type' = N||'Task'));

  -- ---- raw instance bodies — bulk replay for CKHexStore + corpus capture ---
  -- returns the literal IRI-keyed JSON-LD bodies (with @id + type), the shape a
  -- browser quad store ingests and a fixture corpus records (SPEC.CK.HEXSTORE Q4).
  WHEN 'snapshot.bodies' THEN
    DECLARE k text := p_payload->>'kernel';
    BEGIN
      -- 0.6.4: a full copy like instance.snapshot, with more in it, so it needs the same permission.
      IF NOT ckp.has_grant(COALESCE(current_setting('ckp.requester', true), ''), 'snapshot') THEN
        RETURN jsonb_build_object('ok', false, 'error', 'snapshot_not_granted', 'sqlstate', '42501', 'req', req);
      END IF;
      res := jsonb_build_object('ok', true,
        'bodies', (SELECT coalesce(jsonb_agg(i.body ORDER BY i.id), '[]'::jsonb)
                   FROM ckp.instances i
                   WHERE k IS NULL OR i.body->>(N||'target_kernel') = k));
    END;

  -- ---- concept link (Edge) — captured so the structure is recoverable ---
  -- 0.4.51 — THE EDGE CLASS IS THE CALLER'S TO NAME, AND WAS A DEFAULT NOTHING
  -- DECLARED. This sealed N||'Edge' = urn:ckp:board/Edge unconditionally. That
  -- class is declared in ONE file, examples/example.kernel.ttl, which no module
  -- can load (import_module knows {task, goal}), so the path COULD NOT SEAL FOR
  -- ANY PARTICIPANT ON ANY KERNEL SURFACE, regardless of grants — measured:
  -- SELECT ?g ?p WHERE { GRAPH ?g { ?s ?p
  -- <urn:ckp:board/Edge> } } returns ZERO ROWS fleet-wide.
  --
  -- Worse, 0.4.42's own comment in ckp._type_admitted asserted the exit
  -- condition was met — "urn:ckp:board/{Task,Goal,Edge,Message} now carry shapes
  -- in the project kernel graph". They do not. That sentence is deleted with
  -- this default; a comment claiming a gate is a claim, and R1 applies to
  -- claims about our own code exactly as it applies to shapes.
  --
  -- The kernel declares what an edge IS; the substrate refuses what violates
  -- that. So the class comes from the caller and the property IRIs follow ITS
  -- namespace — the same rule create_typed's fallback already uses. A caller
  -- that names no class is REFUSED with the reason, never sealed under a class
  -- nobody declared.
  WHEN 'edge.create' THEN
    DECLARE src text := p_payload->>'source'; pred text := p_payload->>'predicate';
            tgt text := p_payload->>'target'; eid text; topic text;
            v_etype text := NULLIF(btrim(COALESCE(p_payload->>'type','')), '');
            v_ens   text;
            v_dpred jsonb := ckp.declared_predicates(v_proj);   -- T2: declared predicate set
    BEGIN
      IF src IS NULL OR pred IS NULL OR tgt IS NULL THEN
        res := jsonb_build_object('ok',false,'error','source, predicate, target required');
      ELSIF v_etype IS NULL THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','edge_type_required',
          'hint','instance.link requires {type}: the edge class THIS kernel declares (sh:targetClass or a declared rdfs:Class/owl:Class in its composed surface). There is no substrate default — the former one, urn:ckp:board/Edge, is declared by no loadable module and could never seal.');
      ELSIF position(':' in v_etype) = 0 THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','type_must_be_iri',
          'hint','instance.link {type} must be the full class IRI, e.g. urn:ckp:<project>/type/Edge');
      ELSIF ckp._type_name_refusal(v_etype) IS NOT NULL THEN
        res := ckp._type_name_refusal(v_etype);
      ELSIF src = tgt THEN
        res := jsonb_build_object('ok',false,'error','no self-loops (v3.7 Edge rule)');
      -- T2 (v0.4.9): when the kernel declares predicates, the link predicate MUST be one of them;
      -- a kernel that declares none stays permissive (back-compat).
      ELSIF jsonb_array_length(v_dpred) > 0 AND NOT (v_dpred @> to_jsonb(pred)) THEN
        res := jsonb_build_object('ok',false,'error','undeclared_predicate','predicate',pred,'declared',v_dpred);
      ELSE
        v_ens := left(v_etype, length(v_etype) - length(ckp._local_name(v_etype)));    -- the declared class's namespace
        eid := 'edge:'||src||'.'||pred||'.'||tgt;
        topic := 'link.'||pred||'.'||src||'.'||tgt;
        PERFORM ckp.seal(eid, jsonb_build_object('type', v_etype, '@id', 'ckp://Edge#'||eid,
          v_ens||'source', src, v_ens||'predicate', pred, v_ens||'target', tgt, v_ens||'topic', topic,
          v_ens||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"')));
        -- Tier 2 (3/3a): also materialize the traversable quad so instance.reach finds
        -- this participant-created link (the Edge instance alone is not traversable).
        res := jsonb_build_object('ok',true,'id',eid,'type',v_etype,'topic',topic,'verified',ckp.verify(eid),
          'reachable', ckp.materialize_edge(src, pred, tgt, v_proj)) || ckp._stamped(eid);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      res := jsonb_build_object('ok',false,'error',SQLERRM) || ckp._told(v_told);
    END;

  -- ---- a message over a link (the automated pigeon) — sealed = recoverable
  -- 0.4.51 — the SAME defect as edge.create, one class along, and untested by
  -- the party who found the first: this sealed N||'Message' = urn:ckp:board/
  -- Message, declared by no loadable module, so notify could not seal either.
  -- The class is the caller's to name; the property IRIs follow its namespace.
  WHEN 'notify' THEN
    DECLARE frm text := p_payload->>'from'; tgt text := p_payload->>'to';
            pred text := p_payload->>'predicate';
            -- F-A: server-derived identity (verified connection), never the payload (see task.create).
            bdy text := p_payload->>'body'; sub text := current_setting('ckp.requester', true); mid text; topic text; v_body jsonb;
            v_mtype text := NULLIF(btrim(COALESCE(p_payload->>'type','')), '');
            v_mns   text;
    BEGIN
      IF frm IS NULL OR tgt IS NULL OR bdy IS NULL THEN
        res := jsonb_build_object('ok',false,'error','from, to, body required');
      ELSIF v_mtype IS NULL THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','message_type_required',
          'hint','notify requires {type}: the message class THIS kernel declares. There is no substrate default — the former one, urn:ckp:board/Message, is declared by no loadable module and could never seal.');
      ELSIF position(':' in v_mtype) = 0 THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','type_must_be_iri',
          'hint','notify {type} must be the full class IRI, e.g. urn:ckp:<project>/type/Message');
      ELSIF ckp._type_name_refusal(v_mtype) IS NOT NULL THEN
        res := ckp._type_name_refusal(v_mtype);
      ELSE
        v_mns := left(v_mtype, length(v_mtype) - length(ckp._local_name(v_mtype)));
        mid := 'msg-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
        topic := 'link.'||pred||'.'||frm||'.'||tgt;
        v_body := jsonb_build_object('type', v_mtype, '@id', 'ckp://Message#'||mid,
          v_mns||'from', frm, v_mns||'to', tgt, v_mns||'predicate', pred, v_mns||'body', bdy, v_mns||'topic', topic,
          v_mns||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
        IF sub IS NOT NULL THEN v_body := v_body || jsonb_build_object(v_mns||'created_by','urn:ckp:participant:'||ckp._slug(sub)); END IF;
        PERFORM ckp.seal(mid, v_body);
        res := jsonb_build_object('ok',true,'id',mid,'type',v_mtype,'topic',topic,'verified',ckp.verify(mid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=mid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(mid);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      res := jsonb_build_object('ok',false,'error',SQLERRM) || ckp._told(v_told);
    END;

  -- ---- unknown verb = the Tier-2 tool-delegation seam ------------------
  ELSE
    res := jsonb_build_object('ok', false, 'delegate', true,
      'sqlstate', '0A000', 'error', 'verb not governed in-kernel: '||p_verb);
  END CASE;

  RETURN res || jsonb_build_object('req', req);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._only_looks(p_verb text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_verb = ANY (ARRAY[
    'adoption.check', 'affordances', 'authority.mine', 'chat.recall', 'code.graphs', 'code.query', 'concept.match', 'decision.in_force', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.provenance', 'instance.query', 'instance.reach', 'instance.snapshot', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernel.copy', 'kernels.list', 'project.resolve', 'proposal.recall', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp.ledger_to_outbox()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_body JSONB;
  v_proj TEXT;
BEGIN
  IF current_setting('ckp.restoring', true) IN ('on', 'quiet') THEN RETURN NEW; END IF;   -- 0.6.6: told once, at the end
  SELECT body INTO v_body FROM ckp.instances WHERE id = NEW.instance_id;
  IF v_body IS NULL THEN
    -- ledger row without a matching instance row should not happen
    -- (ckp.seal() inserts instance before ledger); skip rather than fail
    RETURN NEW;
  END IF;

  -- The producing kernel comes from the SEALED producedBy stamp
  -- (urn:ckp:<project>/kernel/ck) -- substrate-derived and unforgeable -- not
  -- from session state, which by trigger time may belong to another caller.
  v_proj := NULLIF(regexp_replace(
              COALESCE(v_body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy',''),
              '^urn:ckp:(.*)/kernel/ck$', '\1'), '');
  IF v_proj IS NULL OR v_proj = v_body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' THEN
    v_proj := ckp._project();
  END IF;

  INSERT INTO ckp.outbox(ledger_seq, subject, payload, headers)
  VALUES (
    NEW.seq,
    ckp.compute_publish_subject(v_body->>'type', v_proj),
    convert_to(v_body::text, 'UTF8'),
    jsonb_build_object(
      'Ck-Seq',        NEW.seq::text,
      'Content-Type',  'application/json'
    )
    -- F4 (msg.by): stamp the server-attributed sender `by` so peers (kernels, web bots, users) see
    -- who-said-what WITHOUT the client asserting it. `created_by` derives from the VERIFIED
    -- ckp.requester (F-A), never a client field — so `by` is un-forgeable.
    -- `by` reads the DERIVED core stamp first. It keyed only on the v3.8-era
    -- board property, which 5 instances carry against 73 with core createdBy --
    -- so after the 0.4.44 identity work the header was absent on virtually
    -- everything, and a subscriber could not tell who said what. Board form
    -- kept as the legacy fallback.
    -- 0.5.6: whoever wrote this version, which is not always who created the record. A chat
    -- leaves out the events that carry its own name, so with the creator's it never heard that
    -- somebody else had changed its record.
    || CASE WHEN ckp._me() IS NOT NULL
            -- 0.5.3: with the session, so a chat can tell its own writes from those of the
            -- next chat in the same workspace. It is then the connection's full name.
            THEN jsonb_build_object('by', concat_ws('_', ckp._me(), ckp._session()))
            WHEN v_body ? 'https://conceptkernel.org/ontology/v3.11/core#createdBy'
            THEN jsonb_build_object('by', concat_ws('_', v_body->>'https://conceptkernel.org/ontology/v3.11/core#createdBy',
                                                         v_body->>'https://conceptkernel.org/ontology/v3.11/core#session'))
            WHEN v_body ? 'urn:ckp:board/created_by'
            THEN jsonb_build_object('by', v_body->>'urn:ckp:board/created_by')
            ELSE '{}'::jsonb END
  );

  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._protect_governed(p_id text, p_body jsonb)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  GOVERNED text[] := ARRAY[C||'Kernel', C||'Project', C||'Vote', C||'Proposal', C||'Decision', C||'Seat', C||'Objection', C||'Answer', C||'CodeGraph'];
  WAVE     text := 'https://conceptkernel.org/ontology/v3.11/wave#Wave';
  FIXED    text[] := ARRAY['type', '@id', C||'adopts', C||'intoProject', C||'supersedes'];
  v_type   text := p_body->>'type';
  v_old    jsonb;
  v_was    text;
  v_what   text;
BEGIN
  IF current_setting('ckp.governed_act', true) = 'on' THEN RETURN; END IF;

  SELECT body INTO v_old FROM ckp.instances WHERE id = p_id;
  IF v_old->>'type' = ANY(GOVERNED) AND v_type IS DISTINCT FROM v_old->>'type' THEN
    v_what := format('%s is a %s and cannot be replaced by another type', p_id, substring(v_old->>'type' from '[^#]*$'));
  -- 0.6.1: who made one could change it, and so move a module out of another kernel's rules or back in
  ELSIF v_old->>'type' IN (C||'Adoption', C||'Supersession')
        AND EXISTS (SELECT 1 FROM unnest(FIXED) f WHERE p_body->>f IS DISTINCT FROM v_old->>f) THEN
    v_what := format('what %s says is fixed. Adopt anew with kernel.propose_change {op: adopt_module}, or create a Supersession of the adoption that is no longer to count', v_old->>'@id');
  ELSIF v_type = C||'Decision' THEN
    v_what := 'a decision is made with decision.record, answered with kernel.vote and withdrawn with instance.retire';
  -- 0.5.8: a wave with a state is one that chats join. Without it, it is a note on a board.
  ELSIF (v_type = WAVE AND p_body ? (C||'waveState')) OR (v_old->>'type' = WAVE AND v_old ? (C||'waveState')) THEN
    v_what := 'a wave is opened with wave.open, changed with wave.update and closed with wave.close';
  ELSIF v_type = C||'Seat' THEN
    v_what := 'a seat is offered with wave.invite, taken with wave.join and given up with wave.leave';
  ELSIF v_type = C||'CodeGraph' THEN
    v_what := 'the graph of a commit is noted with wave.update {graph}';
  ELSIF v_type IN (C||'Objection', C||'Answer') THEN
    v_what := 'an objection is raised with decision.object, answered with decision.answer and taken back with decision.concede';
  ELSIF v_type = ANY(GOVERNED) THEN
    IF v_old IS NULL THEN
      SELECT body INTO v_old FROM ckp.instances
       WHERE body->>'@id' = p_body->>'@id' AND body->>'type' = v_type
       ORDER BY ts_created DESC LIMIT 1;
    END IF;
    IF v_old IS NULL THEN
      IF v_type IN (C||'Kernel', C||'Project') THEN
        v_what := 'a kernel and its project are created by connecting from the workspace, or by kernel.germinate';
      -- 0.6.1: made by hand they counted for nothing, and still said "approve" or "applied" to a reader
      ELSIF v_type = C||'Vote' THEN
        v_what := 'a vote is cast with kernel.vote';
      ELSIF v_type = C||'Proposal' THEN
        v_what := 'a change is proposed with kernel.propose_change';
      END IF;
    ELSIF v_type = C||'Kernel' THEN
      IF p_body->>(C||'agreement') IS DISTINCT FROM v_old->>(C||'agreement')
         OR p_body->(C||'retiredAtEpoch') IS DISTINCT FROM v_old->(C||'retiredAtEpoch') THEN
        v_what := 'the rule of a kernel changes only through kernel.propose_change {op: set_kernel_policy, detail: {field: agreement, value: …}}, and a kernel is retired only by instance.retire';
      END IF;
    ELSIF v_type = C||'Project' THEN
      IF p_body->>(C||'ownedBy') IS DISTINCT FROM v_old->>(C||'ownedBy') THEN
        v_what := format('%s is owned by %s. The owner of a kernel changes only through kernel.propose_change {op: set_kernel_policy, detail: {field: owner, value: …}}',
                         v_old->>'@id', v_old->>(C||'ownedBy'));
      ELSIF p_body->>(C||'projectKind') IS DISTINCT FROM v_old->>(C||'projectKind') THEN
        v_what := 'who has to agree is said by the rule of the kernel, which changes only through kernel.propose_change {op: set_kernel_policy, detail: {field: agreement, value: …}}';
      END IF;
    ELSIF v_type = C||'Vote' THEN
      v_what := 'a vote is never rewritten. Vote again: the latest vote counts';
    ELSE
      v_was := v_old->>(C||'proposalState');
      IF (p_body - (C||'proposalState')) @> jsonb_strip_nulls(jsonb_build_object(
             C||'about', v_old->(C||'about'), C||'proposalOp', v_old->(C||'proposalOp'),
             C||'requiresQuorum', v_old->(C||'requiresQuorum'), 'proposalDetail', v_old->'proposalDetail')) IS NOT TRUE
         OR (p_body->>(C||'proposalState') IS DISTINCT FROM v_was
             AND NOT (v_was = 'draft' AND p_body->>(C||'proposalState') = 'pending')) THEN
        v_what := 'a proposal moves only by vote, and its content is fixed once proposed. Propose again instead';
      END IF;
    END IF;
  END IF;
  IF v_what IS NOT NULL THEN
    PERFORM ckp._refuse_seal(jsonb_build_object('sqlstate', '42501', 'error', 'governed_record', 'hint', v_what));
  END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._nth(p_id text)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT COALESCE(l.stands, l.seq) FROM ckp.ledger l WHERE l.instance_id = p_id ORDER BY l.seq LIMIT 1), 0);
$function$
;

CREATE OR REPLACE FUNCTION ckp._answers(p_iri text)
 RETURNS TABLE(id text, body jsonb, keeps boolean, nth numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.id, i.body, COALESCE((i.body->>'https://conceptkernel.org/ontology/v3.11/core#keeps')::boolean, false), ckp._nth(i.id) AS nth FROM ckp.instances i
   WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Answer'
   ORDER BY nth;
$function$
;

CREATE OR REPLACE FUNCTION ckp._disputes(p_iri text)
 RETURNS TABLE(iri text, id text, body jsonb, nth numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.body, ckp._nth(i.id) FROM ckp.instances i
   WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Objection'
     AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#objectionState' = 'open';
$function$
;

CREATE OR REPLACE FUNCTION ckp._said(p_about text)
 RETURNS TABLE(by text, yes boolean, reason text, nth numeric, id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>(C||'createdBy'), i.body->>(C||'voteValue') = 'approve', i.body->>(C||'reason'), ckp._nth(i.id), i.id
    FROM ckp.instances i, (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
   WHERE i.body->>'type' = C||'Vote' AND i.body->>(C||'about') = p_about
  UNION ALL
  SELECT i.body->>(C||'createdBy'), true, NULL, ckp._nth(i.id), i.id
    FROM ckp.instances i, (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
   WHERE i.body->>'type' = C||'Decision' AND i.body->>'@id' = p_about;
$function$
;

CREATE OR REPLACE FUNCTION ckp._restored(p_id text, p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object('from', p_body->>(C||'restoredFrom'),
           'at', ckp._utc((SELECT min(l.ts) FROM ckp.ledger l WHERE l.instance_id = p_id)),
           'basis', NULLIF(p_body->>(C||'recordedBasis'), p_body->>(C||'basis')),
           'missing', CASE WHEN p_body->>(C||'decisionState') = 'settled' THEN (SELECT jsonb_agg(w.name ORDER BY w.n) FROM unnest(ckp._circle(p_body)) WITH ORDINALITY w(name, n)
                                                                                 WHERE ckp._answer_of(p_body->>'@id', w.name) IS NOT TRUE) END))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k WHERE p_body ? (C||'restoredFrom');
$function$
;

CREATE OR REPLACE FUNCTION ckp._claims_of(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb, nth numeric, way text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.ts_created, st.state, i.body->>(C||'topic'),
         i.body->>'http://www.w3.org/2000/01/rdf-schema#label', i.body->>(C||'basis'), o.kernel, ckp._circle(i.body),
         st.state = 'settled' OR ((o.kernel = p_project OR o.way = 'person') AND st.state = 'waiting'),
         i.body, ckp._nth(i.id), o.way
    -- OFFSET 0: asked once, not once for every claim
    FROM (SELECT ckp._kernel_person(p_project) AS iri OFFSET 0) me
         CROSS JOIN LATERAL (
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_project||'/kernel/ck'
          UNION ALL
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith' ? ('urn:ckp:'||p_project||'/kernel')
          UNION ALL
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf' = me.iri
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' <> 'urn:ckp:'||p_project||'/kernel/ck') i
         CROSS JOIN (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel,
                                    CASE WHEN ckp._way(i.body->>(C||'wayOf')) = 'kernel'
                                          AND i.body->>(C||'wayOf') <> 'urn:ckp:'||p_project||'/kernel' THEN 'workspace'
                                         ELSE ckp._way(i.body->>(C||'wayOf')) END AS way) o
         CROSS JOIN LATERAL (SELECT CASE WHEN i.body ? (C||'restoredFrom') THEN ckp._state_for(i.body->>'@id', i.body, p_project)
                                         ELSE i.body->>(C||'decisionState') END AS state) st
   -- after a handover the former person's way is not that of the new one
   WHERE o.way <> 'person' OR i.body->>(C||'wayOf') = me.iri;
$function$
;

CREATE OR REPLACE FUNCTION ckp._claims_seen(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb, nth numeric, way text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT c.* FROM ckp._claims_of(p_project) c
         CROSS JOIN (SELECT COALESCE((SELECT w.role IN ('own-bot', 'person') FROM ckp._voice(ckp._me(), p_project) w), false)
                         OR ckp._acts_for(ckp._kernel_person(p_project)) AS theirs OFFSET 0) v
   WHERE c.way <> 'person' OR v.theirs;
$function$
;

CREATE OR REPLACE FUNCTION ckp._quotes_apart()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj  text := current_setting('ckp.project', true);
  v_req   text := current_setting('ckp.requester', true);
  v_graph text;
  v_n     int  := 0;
  r       record;
BEGIN
  FOR r IN SELECT id, body FROM ckp.instances
            WHERE body->>'type' = C||'Decision' AND body ? (C||'quote') ORDER BY ts_created, id LOOP
    PERFORM ckp._keep_quote(r.id, r.body->>(C||'quote'));
    PERFORM set_config('ckp.requester', 'svc:pgck', true), set_config('ckp.governed_act', 'on', true),
            set_config('ckp.project', substring(r.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/'), true);
    PERFORM ckp.seal(r.id, (r.body - (C||'quote')) || jsonb_build_object(C||'quoted', true));
    v_n := v_n + 1;
  END LOOP;
  PERFORM set_config('ckp.requester', COALESCE(v_req, ''), true), set_config('ckp.governed_act', '', true),
          set_config('ckp.project', COALESCE(v_proj, ''), true);
  FOR v_graph IN SELECT DISTINCT j->>'g' FROM pgrdf.sparql(
                   format('SELECT ?g WHERE { GRAPH ?g { ?s <%squote> ?o } }', C)) j WHERE j->>'g' LIKE 'urn:ckp:%' LOOP
    PERFORM pgrdf.sparql(format('DELETE WHERE { GRAPH <%s> { ?s <%squote> ?o } }', v_graph, C));
  END LOOP;
  UPDATE ckp.outbox SET payload = convert_to((convert_from(payload, 'UTF8')::jsonb - (C||'quote'))::text, 'UTF8')
   WHERE subject LIKE 'event.kernel.%.Decision.sealed' AND convert_from(payload, 'UTF8')::jsonb ? (C||'quote');
  RETURN v_n;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._decision(p_iri text, p_for text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',         i.body->>'@id',
      'topic',      i.body->>(C||'topic'),
      'decision',   i.body->>'http://www.w3.org/2000/01/rdf-schema#label',
      'reason',     i.body->>(C||'reason'),
      'from',       CASE WHEN o.kernel IS DISTINCT FROM COALESCE(p_for, ckp._project()) THEN o.kernel END,
      'with',       CASE WHEN i.body ? (C||'sharedWith') THEN to_jsonb(ckp._circle(i.body)) END,
      'for',        ckp._way(i.body->>(C||'wayOf')),
      'wave',       (SELECT jsonb_build_object('id', w->'id', 'name', w->'name') FROM (SELECT ckp._wave(i.body->>(C||'inWave')) AS w) x WHERE w IS NOT NULL),
      'madeIn',     ckp._wave(i.body->>(C||'madeInWave'))->>'name',
      'places',     i.body->(C||'place'),
      'rule',       CASE WHEN i.body->>(C||'workingRule') = 'true' THEN true END,
      'basis',      i.body->>(C||'basis'),
      'state',      CASE WHEN i.body ? (C||'restoredFrom') THEN ckp._state_for(p_iri, i.body, COALESCE(p_for, ckp._project())) ELSE i.body->>(C||'decisionState') END,
      'quote',      CASE WHEN o.reads THEN q.words END,
      'quoted',     CASE WHEN NOT o.reads AND q.words IS NOT NULL THEN true END,
      'disputed',   CASE WHEN i.body->>(C||'decisionState') IN ('settled', 'waiting') THEN ckp._disputed(p_iri) END,
      'replaces',   i.body->>(C||'replaces'),
      'withdrawn',  i.body->>(C||'stateReason'),
      'restored',   ckp._restored(i.id, i.body),
      'by',         (SELECT w.voice FROM ckp._voice(i.body->>(C||'createdBy'), o.kernel) w),
      'thread',     i.body->>(C||'threadId'),
      'threadName', i.body->>(C||'threadName'),
      'tool',       i.body->>(C||'threadTool'),
      'client',     i.body->>(C||'client'),
      'at',         to_char(i.ts_created AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision'
         CROSS JOIN LATERAL (SELECT p.kernel, ckp._reads_quotes(p.kernel)
                                 -- what a person said about their own way, all who work for them may check
                                 OR (ckp._way(i.body->>(C||'wayOf')) = 'person' AND ckp._acts_for(i.body->>(C||'wayOf'))) AS reads
           FROM (SELECT substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel) p) o
         -- the second is a 0.5.3 record before boot() has moved its words
         CROSS JOIN LATERAL (SELECT COALESCE((SELECT x.quote FROM ckp.quotes x WHERE x.decision = i.id),
                                             i.body->>(C||'quote')) AS words) q
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._answer_decision(p_iri text, p_value text, p_reason text, p_sent jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_body   jsonb;
  v_proj   text;
  v_circle text[];
  v_state  text;
  v_voice  text;
  v_role   text;
  v_vid    text;
  v_a      jsonb;
BEGIN
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||(v_body->>(C||'topic')), 0));
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  v_proj   := substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/');
  v_state  := v_body->>(C||'decisionState');
  v_circle := ckp._circle(v_body);
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_proj) w;

  -- 0.6.6: the claim came back from a file, and the answer of this workspace did not. It answers for itself only.
  IF v_state = 'settled' AND v_body ? (C||'restoredFrom') AND v_role IS DISTINCT FROM 'person'
     AND EXISTS (SELECT 1 FROM unnest(v_circle) n(name) CROSS JOIN LATERAL ckp._voice(ckp._me(), n.name) w
                  WHERE w.role = 'own-bot' AND ckp._answer_of(p_iri, n.name) IS DISTINCT FROM (p_value = 'approve')) THEN
    v_vid := ckp._cast_vote(p_iri, p_value, p_reason, p_sent);
    PERFORM ckp._tell_workspaces(p_iri, jsonb_build_object('id', v_vid, 'by', regexp_replace(v_voice, '^kernel:', ''), 'value', p_value, 'reason', p_reason));
    RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'value', p_value, 'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
  END IF;
  IF v_state = 'settled' AND p_value = 'approve'
     AND (v_role IS DISTINCT FROM 'person' OR v_body->>(C||'basis') = 'user-confirmed') THEN
    IF v_role = 'person' THEN PERFORM ckp._end_objections(p_iri, COALESCE(p_reason, 'the person said that the claim stands')); END IF;
    RETURN jsonb_build_object('ok', true, 'already', true, 'vote', NULL, 'value', p_value,
                              'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
  ELSIF v_state <> 'waiting' AND NOT (v_state = 'settled' AND v_role IS NOT DISTINCT FROM 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'decision_not_waiting',
                              'decision', ckp._decision(p_iri));
  END IF;
  -- 0.5.8: a no stops a claim, so only those it asks can say one: the workspace itself, the ones
  -- it names, their person, and any other agent where the kernel's rule asks for one.
  IF p_value = 'reject' AND NOT COALESCE(v_role IN ('own-bot', 'person'), false)
     AND NOT (v_role IS NOT DISTINCT FROM 'other-bot' AND ckp._agreement(p_iri)->>'rule' = 'bot+bot')
     AND NOT EXISTS (SELECT 1 FROM unnest(v_circle) n(name) CROSS JOIN LATERAL ckp._voice(ckp._me(), n.name) w
                      WHERE w.role IN ('own-bot', 'person')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_asked',
      'decision', ckp._decision(p_iri), 'you', v_voice,
      'hint', CASE WHEN ckp._way(v_body->>(C||'wayOf')) = 'person'
                   THEN format('this claim is for the person, so only they can say no to it. Tell %s what speaks against it', v_proj)
                   ELSE format('this claim asks only %s. Tell %s what speaks against it, or ask it to name your workspace in `with`',
                               array_to_string(v_proj || v_circle, ', '), v_proj) END);
  END IF;
  IF p_value = 'reject' AND p_reason IS NULL AND cardinality(v_circle) > 0 AND v_role IS DISTINCT FROM 'person' THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required',
      'hint', 'a no on a decision between workspaces needs `reason`: the others read it and answer it');
  END IF;
  IF p_value = 'approve' AND v_state = 'waiting' THEN
    v_a := ckp._cannot_agree(v_circle, v_body->>(C||'topic'), v_body->>(C||'basis'),
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    IF v_a IS NULL AND v_body->>(C||'workingRule') = 'true' THEN
      v_a := ckp._rules_full(CASE WHEN ckp._way(v_body->>(C||'wayOf')) = 'person' THEN ckp._workspaces_of(v_body->>(C||'wayOf'))
                                  ELSE v_proj || v_circle END, v_body->>(C||'topic'), v_body->>'http://www.w3.org/2000/01/rdf-schema#label',
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    END IF;
    IF v_a IS NOT NULL THEN RETURN v_a; END IF;
  END IF;

  v_vid := ckp._cast_vote(p_iri, p_value, p_reason, p_sent);
  IF v_role = 'person' THEN PERFORM ckp._end_objections(p_iri, COALESCE(p_reason, CASE p_value WHEN 'approve' THEN 'the person said that the claim stands' ELSE 'the claim was turned down' END)); END IF;
  IF v_state = 'settled' THEN
    PERFORM ckp._move_decision(p_iri, CASE p_value WHEN 'approve' THEN jsonb_build_object(C||'basis', 'user-confirmed')
                                                   ELSE jsonb_build_object(C||'decisionState', 'rejected') END);
  ELSE
    v_a := ckp._agreement(p_iri);
    IF v_a->>'state' = 'rejected' THEN
      PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'rejected'));
    ELSIF v_a->>'state' = 'settled' THEN
      PERFORM ckp._settle_decision(p_iri, v_a);
    END IF;
  END IF;
  PERFORM ckp._tell_workspaces(p_iri, jsonb_build_object('id', v_vid, 'by', regexp_replace(v_voice, '^kernel:', ''),
                                                         'value', p_value, 'reason', p_reason));
  RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'value', p_value,
                            'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.in_force(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_other text := NULLIF(btrim(p_payload->>'workspace'), '');
  v_proj  text := CASE WHEN v_other IS NULL THEN ckp._project() ELSE ckp._slug(v_other) END;
BEGIN
  IF v_other IS NOT NULL AND NOT ckp._workspace_exists(v_proj) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace', 'workspace', v_other);
  END IF;
  RETURN (
    WITH d AS MATERIALIZED (SELECT * FROM ckp._claims_seen(v_proj) x WHERE x.state = 'settled'),
    y AS MATERIALIZED (SELECT * FROM ckp._layers(v_proj)),
    w AS MATERIALIZED (SELECT x.iri, ckp._wave(x.iri)->>'name' AS name FROM (SELECT DISTINCT d.body->>(C||'madeInWave') AS iri FROM d) x WHERE x.iri IS NOT NULL)
    SELECT jsonb_build_object('ok', true, 'kernel', v_proj, 'ledger', (SELECT max(l.seq) FROM ckp.ledger l),
             'decisions', COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
               'id',       d.iri,
               'seq',      d.nth,
               'topic',    d.topic,
               'decision', d.words,
               'reason',   d.body->>(C||'reason'),
               'places',   d.body->(C||'place'),
               'for',      ckp._way(d.body->>(C||'wayOf')),
               'from',     NULLIF(d.kernel, v_proj),
               'rule',     CASE WHEN d.body->>(C||'workingRule') = 'true' THEN true END,
               'basis',    d.basis,
               'madeIn',   w.name,
               'chat',     COALESCE(d.body->>(C||'threadId'), d.body->>(C||'session')),
               'at',       ckp._utc(d.ts),
               'restored', ckp._restored(d.id, d.body),
               'disputed', ckp._disputed(d.iri))) ORDER BY d.nth DESC), '[]'::jsonb))
      FROM d LEFT JOIN y ON y.iri = d.iri LEFT JOIN w ON w.iri = d.body->>(C||'madeInWave')
     WHERE y.holds IS NOT FALSE);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._sha(p_body jsonb)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT encode(sha256(convert_to(p_body::text, 'UTF8')), 'hex') $function$
;

CREATE OR REPLACE FUNCTION ckp._as_filed(p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT (p_body - ARRAY[C||'restoredFrom', C||'recordedAt', C||'recordedDigest', C||'recordedBasis', C||'recordedBy'])
         || jsonb_strip_nulls(jsonb_build_object(C||'basis', p_body->(C||'recordedBasis'), C||'createdBy', p_body->(C||'recordedBy')))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k;
$function$
;

CREATE OR REPLACE FUNCTION ckp._micros(p_ts timestamp with time zone)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT (extract(epoch FROM p_ts) * 1000000)::bigint $function$
;

CREATE OR REPLACE FUNCTION ckp._state_for(p_iri text, p_body jsonb, p_project text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN s.state = 'settled' AND p_body ? 'https://conceptkernel.org/ontology/v3.11/core#restoredFrom' AND p_project = ANY (ckp._circle(p_body))
              THEN CASE ckp._answer_of(p_iri, p_project) WHEN true THEN 'settled' WHEN false THEN 'rejected' ELSE 'waiting' END
              ELSE s.state END
    FROM (SELECT p_body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' AS state) s;
$function$
;

CREATE OR REPLACE FUNCTION ckp._to_copy(p_kernel text)
 RETURNS TABLE(id text, body jsonb, from_ text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH own AS MATERIALIZED (
    SELECT i.id, i.body FROM ckp.instances i
     WHERE i.body->>'type' = ANY (ARRAY['https://conceptkernel.org/ontology/v3.11/core#Decision', 'https://conceptkernel.org/ontology/v3.11/core#Vote',
             'https://conceptkernel.org/ontology/v3.11/core#Objection', 'https://conceptkernel.org/ontology/v3.11/core#Answer', 'https://conceptkernel.org/ontology/v3.11/core#Proposal',
             'https://conceptkernel.org/ontology/v3.11/core#CodeGraph', 'https://conceptkernel.org/ontology/v3.11/core#Seat', 'https://conceptkernel.org/ontology/v3.11/wave#Wave'])
       AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_kernel||'/kernel/ck'
       -- a note on a board is an ordinary record
       AND (i.body->>'type' <> 'https://conceptkernel.org/ontology/v3.11/wave#Wave' OR i.body ? 'https://conceptkernel.org/ontology/v3.11/core#waveState')),
  claims AS MATERIALIZED (
    SELECT o.body->>'@id' AS iri FROM own o WHERE o.body->>'type' IN ('https://conceptkernel.org/ontology/v3.11/core#Decision', 'https://conceptkernel.org/ontology/v3.11/core#Proposal')),
  said AS MATERIALIZED (
    SELECT i.id, i.body FROM claims c JOIN ckp.instances i ON i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = c.iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Vote'
    UNION ALL
    SELECT i.id, i.body FROM claims c JOIN ckp.instances i ON i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = c.iri
                                            AND i.body->>'type' IN ('https://conceptkernel.org/ontology/v3.11/core#Objection', 'https://conceptkernel.org/ontology/v3.11/core#Answer')),
  answers AS (
    SELECT i.id, i.body FROM (SELECT s.body->>'@id' AS iri FROM said s WHERE s.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Objection'
                              UNION SELECT o.body->>'@id' FROM own o WHERE o.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Objection') o
           JOIN ckp.instances i ON i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = o.iri
                               AND i.body->>'type' IN ('https://conceptkernel.org/ontology/v3.11/core#Objection', 'https://conceptkernel.org/ontology/v3.11/core#Answer')),
  sat AS MATERIALIZED (
    SELECT i.id, i.body FROM ckp.instances i
     WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatOf' = 'urn:ckp:'||p_kernel||'/kernel')
  SELECT DISTINCT ON (x.id) x.id, x.body, NULLIF(ckp._record_kernel(x.body), p_kernel)
    FROM (SELECT * FROM own UNION ALL SELECT * FROM said UNION ALL SELECT * FROM answers UNION ALL SELECT * FROM sat
          UNION ALL SELECT w.id, w.body FROM sat s JOIN ckp.instances w ON w.body->>'@id' = s.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave'
                                                                       AND w.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave'
          UNION ALL SELECT c.id, c.body FROM ckp._claims_seen(p_kernel) c WHERE c.kernel <> p_kernel AND c.state = 'settled') x
  UNION ALL
  -- the kernel itself and its project. Whoever created them, they are its own.
  SELECT i.id, i.body, NULL FROM ckp.instances i
   WHERE (i.body->>'@id' = 'urn:ckp:'||p_kernel||'/kernel' AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel')
      OR (i.body->>'@id' = 'urn:ckp:project:'||p_kernel AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Project');
$function$
;

CREATE OR REPLACE FUNCTION ckp.copy_records(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj  text := ckp._project();
  v_bad   text;
  v_since bigint;
  v_limit int;
  v_after text := NULLIF(btrim(p_payload->>'after'), '');
  v_from  numeric;
BEGIN
  IF v_proj IS NULL OR NOT ckp._reads_quotes(v_proj) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_proj,
      'hint', 'a copy is for the agents of the workspace and for its person');
  END IF;
  v_bad := CASE WHEN p_payload->>'since' !~ '^[0-9]{1,18}$' THEN 'since' WHEN p_payload->>'limit' !~ '^[1-9][0-9]{0,4}$' THEN 'limit'
                WHEN v_after IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ckp.ledger l WHERE l.instance_id = v_after) THEN 'after' END;
  IF v_bad IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_param', 'param', v_bad,
      'hint', CASE v_bad WHEN 'since' THEN 'since is a number of the ledger: the `ledger` of the last reply' WHEN 'limit' THEN 'limit is a whole number from 1' ELSE 'after is the `next` of the last reply' END);
  END IF;
  v_since := (p_payload->>'since')::bigint; v_limit := (p_payload->>'limit')::int;
  IF v_after IS NOT NULL THEN v_from := ckp._nth(v_after); END IF;

  RETURN (
    WITH r AS MATERIALIZED (
      SELECT t.id, t.body, t.from_, n.nth, l.last,
             -- the words a person said, for whom they are also shown elsewhere
             CASE t.body->>'type' WHEN C||'Seat' THEN (SELECT jsonb_strip_nulls(jsonb_build_object('quote', s->'quote', 'task', s->'task')) FROM (SELECT ckp._seat(t.body->>'@id') AS s) x)
                                  WHEN C||'Decision' THEN (SELECT jsonb_build_object('quote', q.quote) FROM ckp.quotes q WHERE q.decision = t.id AND (t.from_ IS NULL OR ckp._acts_for(t.body->>(C||'wayOf')))) END AS words
        FROM ckp._to_copy(v_proj) t CROSS JOIN LATERAL (SELECT ckp._nth(t.id) AS nth) n CROSS JOIN LATERAL (SELECT max(g.seq) AS last FROM ckp.ledger g WHERE g.instance_id = t.id) l
       WHERE (v_since IS NULL OR l.last > v_since) AND (v_after IS NULL OR (n.nth, t.id) > (v_from, v_after))),
    page AS MATERIALIZED (
      SELECT * FROM (SELECT r.*, row_number() OVER w AS n, sum(octet_length(r.body::text) + COALESCE(octet_length(r.words::text), 0) + 400) OVER w AS size
                       FROM r WINDOW w AS (ORDER BY r.nth, r.id)) x
       WHERE x.n = 1 OR (x.n <= COALESCE(v_limit, x.n) AND x.size <= 512 * 1024)),
    shown AS MATERIALIZED (
      SELECT p.*, f.same, CASE WHEN f.same THEN f.was ELSE p.body END AS body_, CASE WHEN f.same THEN p.body->>(C||'recordedDigest') ELSE ckp._sha(p.body) END AS digest
        FROM page p CROSS JOIN LATERAL (SELECT y.was, COALESCE(ckp._sha(y.was) = p.body->>(C||'recordedDigest'), false) AS same
                                          FROM (SELECT CASE WHEN p.body ? (C||'restoredFrom') THEN ckp._as_filed(p.body) END AS was) y) f)
    SELECT jsonb_strip_nulls(jsonb_build_object('ok', true, 'kernel', v_proj, 'door', (SELECT c.v FROM ckp.config c WHERE c.k = 'door_id'),
                                                'ledger', (SELECT max(l.seq) FROM ckp.ledger l)))
      || jsonb_build_object('records', COALESCE((SELECT jsonb_agg(
             jsonb_strip_nulls(jsonb_build_object('id', s.id, 'seq', s.nth, 'last', s.last, 'digest', s.digest, 'from', s.from_, 'words', NULLIF(s.words, '{}'),
               'had', (SELECT jsonb_agg(h.sha ORDER BY h.sha) FROM (
                         SELECT l.body_sha256 AS sha FROM ckp.ledger l WHERE l.instance_id = s.id AND NOT (s.same AND l.seq = s.last)
                         UNION SELECT s.body->>(C||'recordedDigest')) h WHERE h.sha IS DISTINCT FROM s.digest AND h.sha IS NOT NULL),
               'recorded', CASE WHEN s.body ? (C||'restoredFrom') THEN jsonb_build_object('digest', s.body->(C||'recordedDigest'), 'from', s.body->(C||'restoredFrom'),
                             'at', ckp._utc((SELECT min(l.ts) FROM ckp.ledger l WHERE l.instance_id = s.id)), 'basis', s.body->(C||'recordedBasis'), 'by', s.body->(C||'recordedBy')) END))
             || jsonb_build_object('times', (SELECT jsonb_agg(ckp._micros(t) ORDER BY t) FROM unnest(ckp._times(s.id, s.body)) t), 'body', s.body_) ORDER BY s.n) FROM shown s), '[]'),
           'chats', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('chat', h.chat, 'name', h.name, 'tool', h.tool, 'firstSeen', ckp._micros(h.first_seen), 'lastSeen', ckp._micros(h.last_seen))) ORDER BY h.first_seen, h.chat)
                       FROM ckp.chats h WHERE h.workspace = v_proj
                        AND (h.session IN (SELECT p.body->>(C||'session') FROM page p) OR h.chat IN (SELECT unnest(ARRAY[p.body->>(C||'seatChat'), p.body->>(C||'invitedBy'), p.body->>(C||'endedBy')]) FROM page p))), '[]'))
      || COALESCE((SELECT jsonb_build_object('next', p.id) FROM page p WHERE p.n = (SELECT max(n) FROM page) AND p.n < (SELECT count(*) FROM r)), '{}'));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._one_of_ours(p_participant text, p_kernel text, p_person text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_participant = ckp._me(), false) OR EXISTS (
    SELECT 1 FROM ckp.arrivals a WHERE a.participant = p_participant AND a.kernel = p_kernel AND a.kind = 'bot' AND a.conflict IS NULL AND a.person IS NOT DISTINCT FROM p_person);
$function$
;

CREATE OR REPLACE FUNCTION ckp._add_words(p_id text, p_words jsonb)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ckp._keep_quote(x.key, left(x.words, 20000))
    FROM ckp.instances i CROSS JOIN LATERAL (VALUES
           (i.id,          NULLIF(p_words->>'quote', ''), i.body->>'https://conceptkernel.org/ontology/v3.11/core#quoted' = 'true'),
           (i.id||'#task', NULLIF(p_words->>'task', ''),  i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat')) x(key, words, has)
   WHERE i.id = p_id AND i.body ? 'https://conceptkernel.org/ontology/v3.11/core#restoredFrom' AND x.has AND x.words IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = x.key);
$function$
;

CREATE OR REPLACE FUNCTION ckp._put_back(p_rec jsonb, p_kernel text, p_file text, p_person text, p_agent text, p_is_person boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  WHO     text := '^urn:ckp:participant:[^[:space:]"<>{}|\\^`]+$';
  v_id    text  := p_rec->>'id';
  v_body  jsonb := p_rec->'body';
  v_kind  text  := substring(v_body->>'type' from '[^#]*$');
  v_sha   text  := ckp._sha(v_body);
  v_here  jsonb;
  v_new   jsonb;
  v_times timestamptz[];
  v_basis text := COALESCE(v_body->>(C||'recordedBasis'), v_body->>(C||'basis'));
  v_by    text := COALESCE(v_body->>(C||'recordedBy'), v_body->>(C||'createdBy'));
  v_low   boolean := false;
  v_why   text;
  v_hint  text;
  v_seat  text;
  v_top   jsonb;     -- what it is about
  v_first timestamptz;
  v_rule  text;
  v_place numeric;
  v_err   text;
BEGIN
  IF p_rec->>'digest' IS DISTINCT FROM v_sha THEN
    RETURN jsonb_build_object('done', 'refused', 'why', 'damaged', 'hint', 'the record does not have the digest beside it, so somebody or something changed it');
  END IF;
  IF COALESCE(v_body->>'type' <> ALL (ARRAY[C||'Decision', C||'Vote', C||'Objection', C||'Answer', C||'Proposal', C||'Seat', C||'CodeGraph', 'https://conceptkernel.org/ontology/v3.11/wave#Wave']), true)
     OR v_id !~ ('^'||lower(v_kind)||'-[0-9]{10,25}$') OR v_body->>'@id' IS DISTINCT FROM 'ckp://'||v_kind||'#'||v_id
     OR (v_kind = 'Wave' AND NOT v_body ? (C||'waveState')) THEN
    RETURN jsonb_build_object('done', 'refused', 'why', 'not-of-a-copy', 'hint', 'kernel.copy gives claims, votes, objections, answers, proposals, waves, seats and notes about code graphs, each under the id it was given here');
  END IF;

  SELECT i.body INTO v_here FROM ckp.instances i WHERE i.id = v_id;
  IF v_here IS NOT NULL THEN
    IF v_sha IS DISTINCT FROM v_here->>(C||'recordedDigest') AND NOT EXISTS (SELECT 1 FROM ckp.ledger l WHERE l.instance_id = v_id AND l.body_sha256 = v_sha) THEN
      RETURN jsonb_build_object('done', 'refused', 'why', 'differs', 'holder', ckp._record_kernel(v_here),
        'hint', CASE WHEN ckp._record_kernel(v_here) = p_kernel THEN 'this id is here already and never was what the file says. Nothing is overwritten'
                     ELSE format('this id belongs to a record of %s here. Nothing is overwritten. One of the two files is wrong: show both to your user', ckp._record_kernel(v_here)) END);
    END IF;
    PERFORM ckp._add_words(v_id, p_rec->'words');
    -- what an agent could not vouch for, the person can
    IF NOT p_is_person OR v_here->>(C||'recordedDigest') IS DISTINCT FROM v_sha OR NOT (v_here ? (C||'recordedBasis') OR COALESCE(v_here->>(C||'recordedBy') = ckp._me(), false)) THEN
      RETURN '{"done": "already"}';
    END IF;
    v_new := (v_here - (C||'recordedBasis')) || jsonb_strip_nulls(jsonb_build_object(C||'basis', v_here->(C||'recordedBasis')));
    IF v_here->>(C||'recordedBy') = ckp._me() THEN v_new := (v_new - (C||'recordedBy')) || jsonb_build_object(C||'createdBy', ckp._me()); END IF;
    SELECT l.stands INTO v_place FROM ckp.ledger l WHERE l.instance_id = v_id ORDER BY l.seq LIMIT 1;
  ELSE
    -- who made it goes into the record as it is, so it has to be a name and nothing else
    IF v_by IS NULL OR EXISTS (SELECT 1 FROM unnest(ARRAY['createdBy', 'recordedBy', 'onBehalfOf', 'changedBy', 'participant']) f WHERE v_body->>(C||f) !~ WHO)
       OR v_body->>(C||'session') !~ '^[A-Za-z0-9-]{1,200}$' OR COALESCE(v_body->>(C||'sealedAtEpoch'), '') !~ '^[0-9]{1,9}$' THEN
      v_why := 'damaged'; v_hint := 'it does not say who made it, in which chat or at which epoch, in the form of this door';
    ELSIF jsonb_typeof(p_rec->'times') IS DISTINCT FROM 'array' OR jsonb_array_length(p_rec->'times') NOT BETWEEN 1 AND 1000
       OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_rec->'times') t WHERE t IS NULL OR t !~ '^[0-9]{15,16}$') THEN
      v_why := 'damaged'; v_hint := 'times is the list of all times it was written, in microseconds, as kernel.copy gives it';
    ELSIF v_body->>(C||'wayOf') LIKE 'urn:ckp:participant:%' AND v_body->>(C||'wayOf') IS DISTINCT FROM COALESCE(p_person, ckp._kernel_person(p_kernel)) THEN
      v_why := 'of-another-person'; v_hint := 'it is about the way another person works';
    ELSIF v_body->>(C||'wayOf') LIKE 'urn:ckp:%/kernel' AND v_body->>(C||'wayOf') <> 'urn:ckp:'||p_kernel||'/kernel' THEN
      v_why := 'of-another-kernel'; v_hint := 'it is about what everybody does in another kernel';
    ELSIF v_kind = 'Proposal' AND v_body->>(C||'about') NOT LIKE 'urn:ckp:'||p_kernel||'/%' THEN
      v_why := 'of-another-kernel'; v_hint := 'it is about a change of another kernel';
    ELSIF v_kind = 'Answer' AND v_body->>(C||'keeps') = 'true'
       AND EXISTS (SELECT 1 FROM ckp.instances o WHERE o.body->>'@id' = v_body->>(C||'about') AND ckp._record_kernel(o.body) <> p_kernel) THEN
      v_why := 'of-another-kernel'; v_hint := 'an objection is kept by whoever raised it';
    ELSIF v_kind = 'Seat' AND NOT EXISTS (SELECT 1 FROM ckp.instances w WHERE w.body->>'@id' = v_body->>(C||'inWave') AND w.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave'
                                            AND w.body->>(C||'producedBy') = 'urn:ckp:'||p_kernel||'/kernel/ck') THEN
      v_why := 'wave-missing'; v_hint := 'its wave is not here, or is not one of this kernel. The wave stands before its seats in a copy';
    ELSIF v_kind = 'Seat' AND v_body->>(C||'seatState') = 'taken' THEN
      SELECT s.iri INTO v_seat FROM ckp._seats(NULL, v_body->>(C||'seatChat')) s WHERE s.state = 'taken' LIMIT 1;
      IF v_seat IS NOT NULL THEN v_why := 'chat-has-a-seat'; v_hint := format('the chat sits in another wave here now (%s). It comes back once that one is given up', v_seat); END IF;
    END IF;
    IF v_why IS NULL THEN
      v_times := ARRAY(SELECT 'epoch'::timestamptz + t::bigint * interval '1 microsecond' FROM jsonb_array_elements_text(p_rec->'times') t ORDER BY 1);
      IF v_times[1] < '2020-01-01' OR v_times[cardinality(v_times)] > clock_timestamp() + interval '5 minutes' THEN
        v_why := 'damaged'; v_hint := 'it would have been written before there was pgCK, or is from the future'; END IF;
    END IF;
    -- A file brings back what was lost. It gives no agent more than the agent could do here directly.
    IF v_why IS NULL THEN
      v_first := v_times[1];
      SELECT i.body INTO v_top FROM ckp.instances i
       WHERE i.body->>'@id' = CASE v_kind WHEN 'Seat' THEN v_body->>(C||'inWave') WHEN 'Decision' THEN v_body->>(C||'replaces') WHEN 'Proposal' THEN NULL ELSE v_body->>(C||'about') END;
      v_rule := COALESCE(ckp._agreement_rule(p_kernel), 'bot');
      IF v_kind = 'Decision' AND ckp._way(v_body->>(C||'wayOf')) = 'person' THEN v_rule := ckp._person_rule(v_rule); END IF;
      IF v_top IS NOT NULL AND NOT v_top ? (C||'restoredFrom') THEN
        v_why := 'was-not-lost'; v_hint := 'what it is about was made in this database and never lost, so this was not lost either. Say it here, with the verb for it';
      ELSIF v_kind = 'Vote' AND v_top->>(C||'decisionState') <> 'waiting' AND v_first > (SELECT max(t) FROM unnest(ckp._times(substring(v_top->>'@id' from '#(.*)$'), v_top)) t) THEN
        v_why := 'too-late'; v_hint := 'the claim was not open any more at that time';
      ELSIF v_kind = 'Vote' AND v_top->>'type' = C||'Decision' AND v_body->>(C||'voteValue') = 'reject' AND p_kernel <> ALL (ckp._record_kernel(v_top) || ckp._circle(v_top))
            AND ckp._agreement_rule(ckp._record_kernel(v_top)) IS DISTINCT FROM 'bot+bot' THEN
        v_why := 'not-asked'; v_hint := 'the claim does not ask this workspace, so it has no no to give';
      ELSIF NOT p_is_person AND v_rule <> 'bot' AND (v_body->>(C||'decisionState') = 'settled' OR v_body->>(C||'proposalState') = 'applied') THEN
        v_why := 'needs-person'; v_hint := format('in this kernel an agent does not settle it alone (%s). Your user puts the same file back with their own login, and then it holds', v_rule);
      ELSIF NOT p_is_person AND v_body->>(C||'decisionState') = 'settled' AND EXISTS (
              SELECT 1 FROM ckp.instances i WHERE i.body->>'type' = C||'Decision' AND i.body->>(C||'decisionState') = 'settled' AND NOT i.body ? (C||'restoredFrom')
                 AND i.body->>(C||'topic') = v_body->>(C||'topic') AND i.body->>(C||'wayOf') IS NOT DISTINCT FROM v_body->>(C||'wayOf') AND i.ts_created < v_first
                 AND (i.body->>(C||'producedBy') = 'urn:ckp:'||p_kernel||'/kernel/ck' OR i.body->(C||'sharedWith') ? ('urn:ckp:'||p_kernel||'/kernel'))) THEN
        v_why := 'was-not-lost'; v_hint := 'this topic was decided here before that, and the claim was never lost. A newer text for it is recorded with decision.record and `replaces`';
      END IF;
    END IF;
    IF v_why IS NULL AND p_agent IS NULL THEN v_why := 'no-agent'; v_hint := 'no agent of this workspace has signed in here yet'; END IF;
    IF v_why IS NOT NULL THEN RETURN jsonb_build_object('done', 'refused', 'why', v_why, 'hint', v_hint); END IF;

    v_new := (v_body - ARRAY[C||'recordedBasis', C||'recordedBy']) || jsonb_build_object(C||'restoredFrom', p_file, C||'recordedDigest', v_sha,
               C||'recordedAt', (SELECT jsonb_agg(DISTINCT to_char(t AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')) FROM unnest(v_times) t));
    -- No file says yes for the person. An agent only reports it, until they put the file back themselves.
    IF v_basis = 'user-confirmed' AND NOT p_is_person THEN
      v_new := v_new || jsonb_build_object(C||'basis', 'user-reported', C||'recordedBasis', v_basis); v_low := true;
    ELSIF v_basis IS NOT NULL THEN v_new := v_new || jsonb_build_object(C||'basis', v_basis); END IF;
    IF ckp._one_of_ours(v_by, p_kernel, p_person) THEN v_new := v_new || jsonb_build_object(C||'createdBy', v_by);
    ELSE
      v_new := v_new || jsonb_build_object(C||'createdBy', p_agent, C||'recordedBy', v_by);
      v_low := v_low OR ckp._is_person(v_by);
    END IF;
    -- Between two numbers of this ledger, by its old time. Of the same microsecond, the old number says which was first.
    SELECT COALESCE(max(l.seq), 0) + ckp._micros(v_times[1]) * 1e-16::numeric
           + CASE WHEN jsonb_typeof(p_rec->'seq') = 'number' AND (p_rec->>'seq')::numeric BETWEEN 0 AND 1e11 THEN trunc((p_rec->>'seq')::numeric) * 1e-28::numeric ELSE 0 END
      INTO v_place FROM ckp.ledger l WHERE l.stands IS NULL AND l.ts <= v_times[1];
  END IF;

  BEGIN
    PERFORM set_config('ckp.restoring', 'on', true);
    PERFORM ckp._make_record(p_kernel, v_id, v_new);
    PERFORM set_config('ckp.restoring', '', true);
    UPDATE ckp.ledger SET stands = v_place WHERE seq = (SELECT max(l.seq) FROM ckp.ledger l WHERE l.instance_id = v_id);
    PERFORM ckp._add_words(v_id, p_rec->'words');
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLERRM;
    -- terms first seen inside an aborted block are poisoned in the engine's cache (0.4.71)
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    RETURN jsonb_build_object('done', 'refused', 'why', 'does-not-fit', 'hint', v_err);
  END;
  RETURN jsonb_strip_nulls(jsonb_build_object('done', CASE WHEN v_here IS NULL THEN 'restored' ELSE 'raised' END, 'lowered', NULLIF(v_low, false)));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._not_in_force(p_kernel text)
 RETURNS TABLE(iri text, nth numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT p.iri, p.nth FROM ckp._proposals_of(p_kernel, 'applied') p JOIN ckp.instances i ON i.body->>'@id' = p.iri
   WHERE i.body ? 'https://conceptkernel.org/ontology/v3.11/core#restoredFrom' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#proposalOp' <> 'set_kernel_policy'
     -- done again, it was written again
     AND NOT EXISTS (SELECT 1 FROM ckp.ledger l WHERE l.instance_id = i.id AND l.stands IS NULL);
$function$
;

CREATE OR REPLACE FUNCTION ckp._do_again(p_id text, p_kernel text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_res jsonb;
  v_iri text := 'ckp://Proposal#'||p_id;
BEGIN
  BEGIN
    PERFORM set_config('ckp.restoring', 'quiet', true);   -- nobody is told of each step
    v_res := ckp._enact(v_iri, p_kernel, 0, 0);
    IF v_res->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION USING ERRCODE = 'CK066', MESSAGE = v_res::text; END IF;
    PERFORM set_config('ckp.restoring', '', true);
  EXCEPTION WHEN OTHERS THEN
    v_res := CASE WHEN SQLSTATE = 'CK066' THEN SQLERRM::jsonb ELSE jsonb_build_object('error', SQLSTATE, 'detail', SQLERRM) END;
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    RETURN jsonb_strip_nulls(jsonb_build_object('hint', COALESCE(v_res->'hint', v_res->'detail'), 'why', v_res->'error'));
  END;
  RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.restore_records(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj   text := ckp._project();
  v_role   text;
  v_file   text := p_payload->>'file';
  v_bad    text;
  v_person text;
  v_agent  text;
  r        jsonb;
  v_res    jsonb;
  v_from   text;
  v_n      jsonb := '{"restored": 0, "already": 0}';
  v_ids    text[] := ARRAY[]::text[];     -- what was written
  v_low    text[] := ARRAY[]::text[];
  v_up     text[] := ARRAY[]::text[];
  v_no     jsonb  := '[]';
  v_wait   jsonb  := '[]';
  v_diff   jsonb  := '{}';
  v_late   jsonb  := '{}';                 -- changes that could not be done again, by id
  v_did    text[] := ARRAY[]::text[];     -- and those that were
  v_start  timestamptz := clock_timestamp();
BEGIN
  SELECT w.role INTO v_role FROM ckp._voice(ckp._me(), v_proj) w;
  IF v_proj IS NULL OR v_role IS NULL OR v_role NOT IN ('own-bot', 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_proj,
      'hint', 'a file is put back by the agents of its workspace or by its person, into that workspace only');
  END IF;
  v_bad := CASE WHEN COALESCE(v_file, '') !~ '^sha256:[0-9a-f]{64}$' THEN 'file'
                WHEN jsonb_typeof(p_payload->'records') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'records') > 50
                  OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_payload->'records') x WHERE jsonb_typeof(x->'id') IS DISTINCT FROM 'string' OR jsonb_typeof(x->'body') IS DISTINCT FROM 'object') THEN 'records'
                WHEN p_payload ? 'chats' AND (jsonb_typeof(p_payload->'chats') <> 'array' OR jsonb_array_length(p_payload->'chats') > 200) THEN 'chats' END;
  IF v_bad IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_param', 'param', v_bad,
      'hint', CASE v_bad WHEN 'file' THEN 'file is sha256: and the 64 digits of the checksum of the file'
                         WHEN 'records' THEN 'records is a list of at most 50 records as kernel.copy gives them, in their order' ELSE 'chats is the list kernel.copy gives, at most 200 in one call' END);
  END IF;
  PERFORM ckp._store_first();
  v_person := CASE WHEN v_role = 'person' THEN ckp._me() ELSE (SELECT a.person FROM ckp._arrival() a) END;
  v_agent  := CASE WHEN v_role = 'person' THEN (SELECT a.participant FROM ckp.arrivals a WHERE a.kernel = v_proj AND a.kind = 'bot' AND a.conflict IS NULL AND a.person = v_person ORDER BY a.last_seen DESC LIMIT 1)
                   ELSE ckp._me() END;

  FOR r IN SELECT x FROM jsonb_array_elements(p_payload->'records') WITH ORDINALITY e(x, n) ORDER BY n LOOP
    -- who agrees in a kernel and whose it is come back by agreement, not from a file
    IF r->'body'->>'type' = C||'Kernel' AND r->'body'->>'@id' = 'urn:ckp:'||v_proj||'/kernel' THEN
      IF r->'body' ? (C||'agreement') AND r->'body'->>(C||'agreement') IS DISTINCT FROM ckp._agreement_rule(v_proj) THEN
        v_diff := v_diff || jsonb_build_object('agreement', jsonb_build_object('was', r->'body'->(C||'agreement'), 'is', ckp._agreement_rule(v_proj))); END IF;
      CONTINUE;
    ELSIF r->'body'->>'type' = C||'Project' AND r->'body'->>'@id' = 'urn:ckp:project:'||v_proj THEN
      IF r->'body'->>(C||'ownedBy') IS DISTINCT FROM ckp._kernel_owner(v_proj) THEN
        v_diff := v_diff || jsonb_build_object('owner', jsonb_build_object('was', r->'body'->(C||'ownedBy'), 'is', ckp._kernel_owner(v_proj))); END IF;
      CONTINUE;
    END IF;
    v_from := ckp._record_kernel(r->'body');
    IF v_from IS DISTINCT FROM v_proj THEN
      IF NOT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.id = r->>'id') THEN
        v_wait := v_wait || jsonb_build_object('workspace', v_from, 'id', r->'id');
      -- A seat belongs to the wave, and what was said for it to whoever has it. So the words come with that file.
      ELSIF EXISTS (SELECT 1 FROM ckp.instances i WHERE i.id = r->>'id' AND i.body->>'type' = C||'Seat' AND i.body->>(C||'seatOf') = 'urn:ckp:'||v_proj||'/kernel') THEN
        PERFORM ckp._add_words(r->>'id', r->'words');
      END IF;
      CONTINUE;
    END IF;
    v_res := ckp._put_back(r, v_proj, v_file, v_person, v_agent, v_role = 'person');
    CASE v_res->>'done'
      WHEN 'refused' THEN v_no := v_no || ((v_res - 'done') || jsonb_build_object('id', r->'id'));
      WHEN 'raised'  THEN v_up := v_up || (r->>'id'); v_ids := v_ids || (r->>'id');
      WHEN 'already' THEN v_n := v_n || jsonb_build_object('already', (v_n->>'already')::int + 1);
      ELSE v_n := v_n || jsonb_build_object('restored', (v_n->>'restored')::int + 1); v_ids := v_ids || (r->>'id');
    END CASE;
    IF v_res ? 'lowered' THEN v_low := v_low || (r->>'id'); END IF;
  END LOOP;

  -- What had taken effect takes effect again, in the order of the file. A few seconds at most in one call.
  FOR v_from IN SELECT i.id FROM ckp.instances i JOIN jsonb_array_elements(p_payload->'records') WITH ORDINALITY e(x, n) ON e.x->>'id' = i.id
                 WHERE i.body->>'@id' IN (SELECT p.iri FROM ckp._not_in_force(v_proj) p) AND (v_role = 'person' OR COALESCE(ckp._agreement_rule(v_proj), 'bot') = 'bot') ORDER BY e.n LOOP
    v_res := CASE WHEN clock_timestamp() - v_start > interval '8 seconds' THEN '{"why": "later", "hint": "this call took long enough. Send the same records again"}' ELSE ckp._do_again(v_from, v_proj) END;
    IF v_res IS NOT NULL THEN v_late := v_late || jsonb_build_object(v_from, v_res); ELSE v_did := v_did || ('ckp://Proposal#'||v_from); END IF;
  END LOOP;

  -- what its chats called themselves. One that has signed in here since has said it itself.
  INSERT INTO ckp.chats AS h (chat, workspace, session, person, name, tool, first_seen, last_seen)
  SELECT DISTINCT ON (x.chat) x.chat, v_proj, substring(x.chat from length(ckp._identity(x.chat)) + 2), v_person, x.name, x.tool, x.first, x.last
    FROM (SELECT j->>'chat' AS chat, NULLIF(left(btrim(j->>'name'), 200), '') AS name, NULLIF(left(btrim(j->>'tool'), 60), '') AS tool,
                 'epoch'::timestamptz + (j->>'firstSeen')::bigint * interval '1 microsecond' AS first, 'epoch'::timestamptz + (j->>'lastSeen')::bigint * interval '1 microsecond' AS last
            FROM jsonb_array_elements(COALESCE(p_payload->'chats', '[]')) j
           WHERE j->>'chat' ~ '^local-[a-z0-9-]+_[A-Za-z0-9-]{1,200}$' AND j->>'firstSeen' ~ '^[0-9]{15,16}$' AND j->>'lastSeen' ~ '^[0-9]{15,16}$') x
   WHERE ckp._one_of_ours(ckp._participant(ckp._identity(x.chat)), v_proj, v_person) AND x.last <= clock_timestamp() + interval '5 minutes'
  ON CONFLICT (chat) DO UPDATE SET name = COALESCE(h.name, EXCLUDED.name), tool = COALESCE(h.tool, EXCLUDED.tool), first_seen = LEAST(h.first_seen, EXCLUDED.first_seen);

  IF cardinality(v_ids) > 0 THEN
    INSERT INTO ckp.outbox (seq, ledger_seq, subject, payload, headers)
    SELECT n.seq, (SELECT max(l.seq) FROM ckp.ledger l WHERE l.instance_id = ANY (v_ids)), format('event.kernel.%s.restored', v_proj),
           convert_to(jsonb_build_object('file', v_file, 'restored', v_n->'restored', 'raised', cardinality(v_up))::text, 'UTF8'),
           jsonb_build_object('Ck-Seq', n.seq::text, 'Content-Type', 'application/json', 'Nats-Msg-Id', format('restored-%s-%s', pg_current_xact_id(), n.seq), 'by', concat_ws('_', ckp._me(), ckp._session()))
      FROM (SELECT nextval('ckp.outbox_seq_seq') AS seq) n;
  END IF;

  RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'door', (SELECT c.v FROM ckp.config c WHERE c.k = 'door_id'), 'file', v_file) || v_n
    || jsonb_build_object('lowered', to_jsonb(v_low), 'raised', to_jsonb(v_up), 'refused', v_no,
         'inForceAgain', to_jsonb(v_did),
         'notInForce', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.iri, 'op', l.line->'op', 'about', l.line->'about')
                                 || COALESCE(v_late->substring(p.iri from '#(.*)$'), '{"why": "not-tried", "hint": "it is not among these records"}') ORDER BY p.nth), '[]')
                          FROM ckp._not_in_force(v_proj) p CROSS JOIN LATERAL (SELECT ckp._proposal_line(p.iri) AS line) l),
         -- until the words are back, ckp.verify() says no to these
         'withoutWords', (SELECT COALESCE(jsonb_agg(i.id ORDER BY i.id), '[]') FROM ckp.instances i
                           WHERE i.body->>'type' IN (C||'Decision', C||'Seat') AND i.body->>(C||'quoted') = 'true' AND i.body ? (C||'restoredFrom')
                             AND CASE i.body->>'type' WHEN C||'Seat' THEN i.body->>(C||'seatOf') = 'urn:ckp:'||v_proj||'/kernel' ELSE ckp._record_kernel(i.body) = v_proj END
                             AND NOT EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = i.id)),
         'waitsFor', COALESCE((SELECT jsonb_agg(jsonb_build_object('workspace', w.workspace, 'ids', w.ids) ORDER BY w.workspace)
                                 FROM (SELECT x->>'workspace' AS workspace, jsonb_agg(x->'id') AS ids FROM jsonb_array_elements(v_wait) x GROUP BY 1) w), '[]'))
    || COALESCE((SELECT jsonb_build_object('sameTopic', jsonb_agg(jsonb_build_object('id', a.iri, 'topic', a.topic, 'here', b.iri) ORDER BY a.nth))
                   FROM ckp._claims_of(v_proj) a JOIN ckp._claims_of(v_proj) b ON b.topic = a.topic AND b.way = a.way AND b.kernel = a.kernel AND b.iri <> a.iri AND b.state = 'settled'
                  WHERE a.id = ANY (v_ids) AND a.kernel = v_proj AND a.state = 'settled' HAVING count(*) > 0), '{}')
    || CASE WHEN v_diff = '{}' THEN '{}' ELSE jsonb_build_object('differs', v_diff) END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._wave(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',       i.body->>'@id',
      'name',     i.body->>'http://www.w3.org/2000/01/rdf-schema#label',
      'goal',     i.body->>(C||'goal'),
      -- 0.6.6: where its design file is, as somebody of the wave last said. The door never opens it.
      'design',   CASE WHEN i.body ? (C||'designPlace') THEN jsonb_build_object('place', i.body->(C||'designPlace'), 'digest', i.body->(C||'designDigest'),
                                                                                'by', ckp._chat_shown(i.body->>(C||'designBy')), 'at', i.body->(C||'designAt')) END,
      'state',    i.body->>(C||'waveState'),
      'from',     ckp._record_kernel(i.body),
      'at',       ckp._utc(i.ts_created),
      'closedAt', CASE WHEN i.body->>(C||'waveState') = 'closed' THEN ckp._utc(i.ts_updated) END,
      'reason',   i.body->>(C||'reason')))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave'
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._code_graphs(p_wave text, p_workspace text DEFAULT NULL, p_moment text DEFAULT NULL)
 RETURNS TABLE(iri text, shown jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT x.iri, x.shown FROM (
    SELECT DISTINCT ON (w.workspace, i.body->>(C||'graphMoment')) i.body->>'@id' AS iri, w.workspace, i.body->>(C||'graphMoment') AS moment,
           jsonb_build_object('id', i.body->'@id', 'workspace', w.workspace, 'moment', i.body->(C||'graphMoment'), 'commit', i.body->(C||'graphCommit'),
             'address', i.body->(C||'graphAddress'), 'digest', i.body->(C||'graphDigest'), 'by', ckp._chat_shown(i.body->>(C||'graphBy')),
             'at', ckp._utc((SELECT max(t) FROM unnest(ckp._times(i.id, i.body)) t))) AS shown
      FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
           JOIN ckp.instances i ON i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' = p_wave AND i.body->>'type' = k.C||'CodeGraph'
           CROSS JOIN LATERAL (SELECT ckp._record_kernel(i.body) AS workspace) w
     WHERE (p_workspace IS NULL OR w.workspace = p_workspace) AND (p_moment IS NULL OR i.body->>(k.C||'graphMoment') = p_moment)
     ORDER BY w.workspace, i.body->>(C||'graphMoment'), ckp._nth(i.id) DESC) x
   ORDER BY x.workspace, array_position(ARRAY['start', 'end', 'release'], x.moment);
$function$
;

CREATE OR REPLACE FUNCTION ckp._code_database()
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT NULLIF(btrim(current_setting('pgck.code_database', true)), '') $function$
;

CREATE OR REPLACE FUNCTION ckp._code_call(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := ckp._project();
  v_bad  text;
BEGIN
  IF ckp._code_database() IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '0A000', 'error', 'code_closed', 'hint', 'this door has no database for code graphs');
  END IF;
  IF v_proj IS NULL OR NOT EXISTS (SELECT 1 FROM ckp._voice(ckp._me(), v_proj) w WHERE w.role IN ('own-bot', 'person')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_proj,
      'hint', 'code graphs are for the agents of a workspace on this door and for its person, each through their own kernel');
  END IF;
  v_bad := CASE
    WHEN p_verb IN ('code.load', 'code.drop') AND COALESCE(jsonb_typeof(p_payload->'graph') <> 'string' OR length(p_payload->>'graph') > 500
           OR p_payload->>'graph' !~ '^(https?://|urn:)[^[:space:]"<>{}|\\^`]+$' OR p_payload->>'graph' ~ '^urn:(ckp|pgrdf):', true) THEN 'graph'
    WHEN p_verb = 'code.load' AND p_payload ? 'text' AND (jsonb_typeof(p_payload->'text') <> 'string' OR octet_length(p_payload->>'text') > 786432) THEN 'text'
    WHEN p_verb = 'code.load' AND p_payload ? 'done' AND (jsonb_typeof(p_payload->'done') <> 'number' OR p_payload->>'done' !~ '^[1-9][0-9]{0,11}$') THEN 'done'
    WHEN p_verb = 'code.load' AND NOT p_payload ?| ARRAY['text', 'done'] THEN 'text'
    WHEN p_verb = 'code.query' AND COALESCE(jsonb_typeof(p_payload->'query') <> 'string' OR btrim(p_payload->>'query') = '' OR length(p_payload->>'query') > 20000, true) THEN 'query'
    WHEN p_verb = 'code.query' AND p_payload ? 'limit' AND COALESCE(p_payload->>'limit' !~ '^([1-9][0-9]{0,2}|1000)$', true) THEN 'limit' END;
  IF v_bad IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_param', 'param', v_bad,
      'hint', CASE v_bad WHEN 'graph' THEN 'graph is the address of the graph, an IRI that begins with https:// or urn:, and not one of pgCK or pgRDF'
                         WHEN 'text'  THEN 'text is a part of the graph, N-Triples in whole lines, at most 768 kB. Send as many parts as it takes, and `done` with the last'
                         WHEN 'done'  THEN 'done is the number of statements the whole graph has'
                         WHEN 'query' THEN 'query is a SELECT or an ASK with GRAPH <address> { … }, at most 20000 characters' ELSE 'limit is a number from 1 to 1000' END);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_locks l JOIN pg_database d ON d.oid = l.database
                  WHERE d.datname = ckp._code_database() AND l.locktype = 'advisory' AND l.classid = 0 AND l.objid = 1668244581 AND l.objsubid = 1 AND l.granted) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '57P03', 'error', 'code_away', 'hint', 'the worker of the database for code graphs is not there at the moment. Nothing was done, so try again in a few seconds');
  END IF;
  RETURN jsonb_build_object('ok', true, 'handOn', jsonb_build_object('workspace', v_proj, 'by', concat_ws('_', ckp._me(), ckp._session())));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._seats(p_wave text, p_chat text)
 RETURNS TABLE(iri text, id text, wave text, chat text, workspace text, state text, inviter text, from_ text, nth numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave',
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat',
         substring(i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatOf' from '^urn:ckp:([a-z0-9-]+)/kernel$'),
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatState',
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#invitedBy',
         ckp._chat_shown(i.body->>'https://conceptkernel.org/ontology/v3.11/core#invitedBy')->>'workspace', ckp._nth(i.id)
    FROM (SELECT x.id, x.body FROM ckp.instances x
           WHERE p_wave IS NOT NULL AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' = p_wave
             AND x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat'
             AND (p_chat IS NULL OR x.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat' = p_chat)
          UNION ALL
          SELECT x.id, x.body FROM ckp.instances x
           WHERE p_wave IS NULL AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat' = p_chat
             AND x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat') i;
$function$
;

CREATE OR REPLACE FUNCTION ckp._times(p_id text, p_body jsonb)
 RETURNS timestamp with time zone[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ARRAY(SELECT x::timestamptz FROM jsonb_array_elements_text(COALESCE(p_body->'https://conceptkernel.org/ontology/v3.11/core#recordedAt', '[]')) x ORDER BY 1)
      || ARRAY(SELECT l.ts FROM ckp.ledger l WHERE l.instance_id = p_id AND l.stands IS NULL ORDER BY l.seq);
$function$
;

CREATE OR REPLACE FUNCTION ckp._seat(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',        i.body->>'@id',
      'state',     i.body->>(C||'seatState'),
      'workspace', s.workspace, 'chat', s.chat, 'name', c.name, 'tool', c.tool,
      'task',      (SELECT q.quote FROM ckp.quotes q WHERE q.decision = i.id||'#task'),
      'mine',      CASE WHEN i.body->>(C||'seatChat') = ckp._login() THEN true END,
      'basis',     i.body->>(C||'basis'),
      'quote',     CASE WHEN s.reads THEN w.words END,
      'quoted',    CASE WHEN NOT s.reads AND w.words IS NOT NULL THEN true END,
      'invitedBy', ckp._chat_shown(i.body->>(C||'invitedBy')),
      -- since when it is as it is, or was before it ended
      'at',        ckp._utc(h.times[cardinality(h.times) - CASE WHEN e.at IS NULL THEN 0 ELSE 1 END]),
      'lastSeen',  ckp._utc(c.last_seen),
      'reason',    i.body->>(C||'reason'),
      'endedAt',   ckp._utc(e.at),
      'endedBy',   ckp._chat_shown(i.body->>(C||'endedBy'))))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = C||'Seat'
         LEFT JOIN ckp.chats c ON c.chat = i.body->>(C||'seatChat')
         CROSS JOIN LATERAL (SELECT substring(i.body->>(C||'seatOf') from '^urn:ckp:([a-z0-9-]+)/kernel$') AS workspace) o
         CROSS JOIN LATERAL (SELECT o.workspace, substring(i.body->>(C||'seatChat') from '_([A-Za-z0-9-]+)$') AS chat,
                                    ckp._reads_quotes(o.workspace)
                                    OR ckp._reads_quotes(ckp._chat_shown(i.body->>(C||'invitedBy'))->>'workspace') AS reads) s
         CROSS JOIN LATERAL (SELECT (SELECT q.quote FROM ckp.quotes q WHERE q.decision = i.id) AS words) w
         CROSS JOIN LATERAL (SELECT CASE WHEN i.body->>(C||'seatState') IN ('left', 'ended') THEN i.ts_updated END AS at) e
         CROSS JOIN LATERAL (SELECT ckp._times(i.id, i.body) AS times) h
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_wave(p_wave text, p_what text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (seq, ledger_seq, subject, payload, headers)
  SELECT n.seq, w.ledger_seq, format('event.kernel.%s.wave', c.workspace),
         convert_to(jsonb_strip_nulls(jsonb_build_object('id', p_wave, 'what', p_what, 'chat', c.session, 'name', w.shown->'name',
             'wave', jsonb_build_object('id', p_wave, 'goal', w.shown->'goal', 'design', w.shown->'design')))::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', n.seq::text, 'Content-Type', 'application/json',
                            'Nats-Msg-Id', format('wave-%s-%s', pg_current_xact_id(), n.seq),
                            'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT ckp._wave(p_wave) AS shown,
                 (SELECT max(l.seq) FROM ckp.ledger l JOIN ckp.instances i ON i.id = l.instance_id WHERE i.body->>'@id' = p_wave) AS ledger_seq) w
         CROSS JOIN LATERAL (SELECT s.chat FROM ckp._seats(p_wave, NULL) s WHERE s.state = 'taken' AND s.chat <> ckp._login()) s
         JOIN ckp.chats c ON c.chat = s.chat
         CROSS JOIN LATERAL (SELECT nextval('ckp.outbox_seq_seq') AS seq WHERE c.chat IS NOT NULL) n;
$function$
;

CREATE OR REPLACE FUNCTION ckp.wave(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  WAVE      text := 'https://conceptkernel.org/ontology/v3.11/wave#Wave';
  v_proj    text := ckp._project();
  v_ref     text := NULLIF(btrim(p_payload->>'wave'), '');
  v_name    text := NULLIF(btrim(p_payload->>'name'), '');
  v_goal    text := NULLIF(btrim(p_payload->>'goal'), '');
  v_task    text := NULLIF(btrim(p_payload->>'task'), '');
  v_quote   text := NULLIF(btrim(p_payload->>'quote'), '');
  v_reason  text := NULLIF(btrim(p_payload->>'reason'), '');
  v_other   text := NULLIF(btrim(p_payload->>'chat'), '');        -- another chat, by its session or its name
  v_space   text := NULLIF(btrim(p_payload->>'workspace'), '');
  v_client  text := NULLIF(btrim(p_payload->>'client'), '');
  v_voice   text;
  v_role    text;
  v_person  text;
  v_chat    text;      -- the login of this chat, NULL when it is none
  v_wave    text;
  v_w       jsonb;     -- and how it is shown
  v_seat    record;
  v_mine    record;    -- the seat this chat has
  v_found   text[];
  v_id      text;
  v_iri     text;
  v_same    boolean;   -- the open invitation is this caller's own
  v_left    jsonb;     -- what a reply adds: the wave it left, a hint
  v_settled jsonb;
  v_design  jsonb := CASE WHEN p_verb IN ('wave.open', 'wave.update') THEN NULLIF(p_payload->'design', 'null') END;
  v_place   text;      -- where the design file is, always with its workspace in front
  v_good    boolean;
  v_says    jsonb;     -- what the wave is to say: its goal, its design file
  v_graph   jsonb := CASE WHEN p_verb = 'wave.update' THEN NULLIF(p_payload->'graph', 'null') END;
  v_noted   record;    -- the graph this workspace has noted for that moment
  v_res     jsonb;
BEGIN
  IF NOT ckp._law_declares_decisions() THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'law_without_decisions');
  END IF;
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_proj) w;
  IF v_role IS NULL OR v_role NOT IN ('own-bot', 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace',
                              'kernel', v_proj, 'you', v_voice);
  END IF;
  v_person := ckp._kernel_person(v_proj);
  IF v_person IS NULL OR NOT ckp._acts_for(v_person) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'no_person', 'kernel', v_proj,
      'hint', CASE WHEN v_person IS NULL THEN ckp._name_a_person(v_proj)
                   ELSE 'a wave belongs to the person its chats act for, and this login does not say that it acts for the person of this kernel' END);
  END IF;
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'too_long',
                            'field', x.field, 'limit', x.most, 'length', length(x.words)) INTO v_res
    FROM (VALUES ('name', v_name, 60), ('goal', v_goal, 200), ('task', v_task, 300)) x(field, words, most)
   WHERE length(x.words) > x.most LIMIT 1;
  IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  IF v_design IS NOT NULL THEN
    v_place := ckp._names(jsonb_build_array(v_design->'place'), 'file', 1)->>0;
    v_good  := CASE jsonb_typeof(v_design) WHEN 'object'
                 THEN v_place !~ '/$' AND v_design->>'digest' ~ '^sha256:[0-9a-f]{64}$' AND v_design - ARRAY['place', 'digest'] = '{}' END;
    IF v_good IS NOT TRUE THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_design', 'design', v_design,
        'hint', 'design is {"place": "file:<path in the repository>", "digest": "sha256:<its checksum, 64 characters>"}. A file in the repository of '
                'another workspace has that one in front: <workspace>/file:<path>. The text itself stays where it is');
    END IF;
    IF v_place !~ '^[a-z0-9-]+/file:' THEN v_place := v_proj||'/'||v_place; END IF;
    IF ckp._kernel_person(split_part(v_place, '/', 1)) IS DISTINCT FROM v_person THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace', 'workspace', split_part(v_place, '/', 1),
        'hint', 'the design file of a wave is in a workspace of your user');
    END IF;
  END IF;
  IF v_graph IS NOT NULL THEN
    v_good := CASE jsonb_typeof(v_graph) WHEN 'object'
                THEN v_graph->>'moment' IN ('start', 'end', 'release') AND v_graph->>'commit' ~ '^([0-9a-f]{40}|[0-9a-f]{64})$' AND v_graph->>'digest' ~ '^sha256:[0-9a-f]{64}$'
                     AND v_graph->>'address' ~ '^(https?://|urn:)[^[:space:]"<>{}|\\^`]+$' AND v_graph->>'address' !~ '^urn:ckp:' AND length(v_graph->>'address') <= 500
                     AND v_graph - ARRAY['moment', 'commit', 'address', 'digest'] = '{}' END;
    IF v_good IS NOT TRUE THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_graph', 'graph', v_graph,
        'hint', 'graph is {"moment": "start", "end" or "release", "commit": "<the whole hash>", "address": "<the IRI of the graph>", "digest": "sha256:<its checksum, '
                '64 characters>"}. The graph itself goes into the database for code graphs, with code.load');
    END IF;
  END IF;
  v_says := jsonb_strip_nulls(jsonb_build_object(C||'goal', v_goal, C||'designPlace', v_place, C||'designDigest', v_design->'digest'));
  SELECT jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'missing_param', 'param', x.param) INTO v_res
    FROM (VALUES ('wave.open', 'name', v_name), ('wave.update', 'design', COALESCE(v_goal, v_place, v_graph->>'moment')), ('wave.invite', 'wave', v_ref), ('wave.invite', 'chat', v_other),
                 ('wave.join', 'wave', v_ref), ('wave.close', 'wave', v_ref)) x(verb, param, given)
   WHERE x.verb = p_verb AND x.given IS NULL LIMIT 1;
  IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  IF p_verb IN ('wave.leave', 'wave.close') AND v_reason IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required');
  END IF;

  v_chat := CASE WHEN v_role = 'own-bot' AND ckp._session() IS NOT NULL THEN ckp._login() END;
  IF p_verb = 'wave.join' THEN PERFORM ckp._note_chat(p_payload->>'threadName', p_payload->>'tool', NULL); END IF;
  -- One act at a time in the waves of one person, so that a name and a seat are given once.
  IF p_verb <> 'wave.status' THEN PERFORM pg_advisory_xact_lock(hashtextextended('ckp.wave:'||v_person, 0)); END IF;
  SELECT s.* INTO v_mine FROM ckp._seats(NULL, COALESCE(v_chat, '')) s WHERE s.state = 'taken' LIMIT 1;
  v_wave := ckp._find_wave(v_person, CASE WHEN p_verb = 'wave.open' THEN v_name ELSE v_ref END);
  IF p_verb = 'wave.update' AND v_ref IS NULL THEN v_wave := v_mine.wave; END IF;
  v_w    := ckp._wave(v_wave);
  -- of what was sent, only what the wave does not say yet
  IF v_wave IS NOT NULL AND v_says <> '{}' THEN
    SELECT COALESCE(jsonb_object_agg(e.key, e.value), '{}'::jsonb) INTO v_says
      FROM ckp.instances i CROSS JOIN LATERAL jsonb_each(v_says) e
     WHERE i.body->>'@id' = v_wave AND i.body->>'type' = WAVE AND i.body->e.key IS DISTINCT FROM e.value;
  END IF;
  IF v_says ?| ARRAY[C||'designPlace', C||'designDigest'] THEN
    v_says := v_says || jsonb_build_object(C||'designBy', ckp._login(), C||'designAt', ckp._utc(clock_timestamp()));
  END IF;
  IF p_verb <> 'wave.open' AND v_ref IS NOT NULL AND v_wave IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'wave_unknown', 'wave', v_ref,
      'waves', (SELECT COALESCE(jsonb_agg(x.name ORDER BY x.ts_created DESC), '[]'::jsonb) FROM (
                  SELECT i.body->>'http://www.w3.org/2000/01/rdf-schema#label' AS name, i.ts_created FROM ckp.instances i
                   WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave' AND i.body->>(C||'waveState') = 'open'
                     AND ckp._kernel_person(ckp._record_kernel(i.body)) = v_person ORDER BY i.ts_created DESC LIMIT 10) x));
  END IF;

  IF p_verb = 'wave.open' THEN
    IF v_wave IS NOT NULL THEN
      IF v_w->>'state' = 'open' AND v_w->>'from' = v_proj THEN
        RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w)
          || CASE WHEN v_says = '{}' THEN '{}'::jsonb
                  ELSE '{"hint": "this wave was open already, and nothing of it was changed. A chat that has a seat in it changes its goal or its design file with wave.update"}' END;
      END IF;
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'wave_exists', 'wave', v_w,
        'hint', CASE v_w->>'state' WHEN 'open' THEN format('%s has opened this wave. Join it with wave.join, on your user''s word', v_w->>'from')
                                   ELSE 'a closed wave keeps its name. Take another one' END);
    END IF;
    v_id  := 'wave-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
    v_iri := 'ckp://Wave#'||v_id;
    PERFORM ckp._make_record(v_proj, v_id, jsonb_strip_nulls(jsonb_build_object('type', WAVE, '@id', v_iri,
      'http://www.w3.org/2000/01/rdf-schema#label', v_name, C||'waveState', 'open')) || v_says);
    RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_iri));

  ELSIF p_verb = 'wave.update' THEN
    IF v_role <> 'person' AND COALESCE(v_mine.wave <> v_wave, true) THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'no_seat', 'wave', v_w,
        'hint', CASE WHEN v_wave IS NULL THEN 'this chat is in no wave. It joins one with wave.join, on your user''s word'
                     ELSE 'the chats that have a seat in this wave change what it says. This one joins it with wave.join, on your user''s word' END);
    ELSIF v_wave IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'missing_param', 'param', 'wave');
    ELSIF v_w->>'state' = 'closed' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'wave_closed', 'wave', v_w);
    END IF;
    IF v_says <> '{}' THEN
      PERFORM ckp._move_record(v_wave, WAVE, v_says);
      PERFORM ckp._tell_wave(v_wave, CASE WHEN v_says ? (C||'designAt') THEN 'design' ELSE 'goal' END);
    END IF;
    IF v_graph IS NOT NULL THEN
      SELECT g.* INTO v_noted FROM ckp._code_graphs(v_wave, v_proj, v_graph->>'moment') g;
      IF v_noted.shown @> v_graph IS NOT TRUE THEN
        v_says := jsonb_build_object(C||'graphMoment', v_graph->'moment', C||'graphCommit', v_graph->'commit', C||'graphAddress', v_graph->'address',
                                     C||'graphDigest', v_graph->'digest', C||'graphBy', ckp._login());
        IF v_noted.iri IS NULL THEN
          v_id := 'codegraph-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
          PERFORM ckp._make_record(v_proj, v_id, jsonb_build_object('type', C||'CodeGraph', '@id', 'ckp://CodeGraph#'||v_id, C||'inWave', v_wave) || v_says);
        ELSE
          PERFORM ckp._move_record(v_noted.iri, C||'CodeGraph', v_says);
        END IF;
      END IF;
      v_left := (SELECT jsonb_build_object('graph', g.shown) FROM ckp._code_graphs(v_wave, v_proj, v_graph->>'moment') g);
    END IF;
    RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_wave)) || COALESCE(v_left, '{}')
      || CASE WHEN v_says = '{}' THEN '{"already": true}'::jsonb ELSE '{}'::jsonb END;

  ELSIF p_verb = 'wave.status' THEN
    v_wave := COALESCE(v_wave, v_mine.wave);
    IF v_wave IS NULL THEN
      RETURN jsonb_build_object('ok', true, 'waves', (
        SELECT COALESCE(jsonb_agg(ckp._wave(x.iri) || jsonb_build_object('seats',
                 (SELECT count(*) FROM ckp._seats(x.iri, NULL) s WHERE s.state = 'taken')) ORDER BY x.ts_created DESC), '[]'::jsonb)
          FROM (SELECT i.body->>'@id' AS iri, i.ts_created FROM ckp.instances i
                 WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave' AND i.body->>(C||'waveState') = 'open'
                   AND ckp._kernel_person(ckp._record_kernel(i.body)) = v_person) x));
    END IF;
    RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_wave),
      'seats', (WITH s AS MATERIALIZED (SELECT * FROM ckp._seats(v_wave, NULL)),
                     -- a chat whose seat has ended still finds it, with the reason
                     had AS (SELECT s.iri FROM s WHERE s.chat = v_chat AND s.state IN ('left', 'ended')
                                AND NOT EXISTS (SELECT 1 FROM s o WHERE o.chat = v_chat AND o.state IN ('offered', 'taken'))
                              ORDER BY s.nth DESC LIMIT 1)
                SELECT COALESCE(jsonb_agg(ckp._seat(s.iri) ORDER BY s.nth), '[]'::jsonb) FROM s
                 -- 0.6.2: once it is closed, everybody who had one, with the task: that is what remains of it
                 WHERE s.state IN ('offered', 'taken') OR s.iri IN (SELECT had.iri FROM had) OR ckp._wave(v_wave)->>'state' = 'closed'),
      'graphs', (SELECT COALESCE(jsonb_agg(g.shown ORDER BY g.n), '[]'::jsonb) FROM ckp._code_graphs(v_wave) WITH ORDINALITY g(iri, shown, n)),
      'claims', ckp._wave_knows(v_wave));

  ELSIF p_verb = 'wave.close' THEN
    IF v_w->>'from' <> v_proj THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_wave', 'wave', v_w,
        'hint', format('%s opened this wave and closes it. Ask it, or leave with wave.leave', v_w->>'from'));
    END IF;
    IF v_w->>'state' = 'closed' THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seats', '[]'::jsonb,
        'waiting', (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(v_wave, 'waiting') w));
    END IF;
    SELECT array_agg(s.iri ORDER BY s.nth) INTO v_found FROM ckp._seats(v_wave, NULL) s WHERE s.state IN ('offered', 'taken');
    PERFORM ckp._move_record(v_wave, WAVE, jsonb_build_object(C||'waveState', 'closed', C||'reason', v_reason));
    FOREACH v_iri IN ARRAY COALESCE(v_found, ARRAY[]::text[]) LOOP PERFORM ckp._give_up(v_iri, 'ended', v_reason); END LOOP;
    RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_wave),
      'seats', (SELECT COALESCE(jsonb_agg(ckp._seat(u.iri) ORDER BY u.n), '[]'::jsonb) FROM unnest(v_found) WITH ORDINALITY u(iri, n)),
      -- closing settles nothing: they still ask the same workspaces
      'waiting', (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(v_wave, 'waiting') w),
      'claims', ckp._wave_knows(v_wave));
  END IF;

  IF p_verb IN ('wave.invite', 'wave.join') AND v_w->>'state' = 'closed' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'wave_closed', 'wave', v_w);
  END IF;
  v_space := CASE WHEN v_space IS NULL THEN v_proj ELSE ckp._slug(v_space) END;
  -- a seat of a workspace that is retired, or somebody else's by now, can still be ended
  IF p_verb <> 'wave.leave' AND (ckp._kernel_person(v_space) IS DISTINCT FROM v_person OR NOT ckp._workspace_answers(v_space)) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace', 'workspace', v_space,
      'hint', CASE WHEN ckp._kernel_person(v_space) IS DISTINCT FROM v_person THEN 'the chats of a wave belong to workspaces of one person'
                   ELSE 'this workspace is retired' END);
  END IF;

  IF p_verb = 'wave.invite' THEN
    IF v_role <> 'person' AND v_quote IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'wave_needs_word', 'wave', v_w,
        'hint', 'a chat is invited on your user''s word. When they said so here, put their words in `quote`. Otherwise ask them');
    END IF;
    SELECT array_agg(c.chat) INTO v_found FROM ckp.chats c
     WHERE c.workspace = v_space AND c.person = v_person AND v_other IN (c.session, c.chat);
    IF v_found IS NULL THEN
      SELECT array_agg(c.chat) INTO v_found FROM ckp.chats c
       WHERE c.workspace = v_space AND c.person = v_person AND lower(c.name) = lower(v_other);
    END IF;
    IF v_found IS NULL OR cardinality(v_found) > 1 THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'workspace', v_space, 'chat', v_other,
        'error', CASE WHEN v_found IS NULL THEN 'chat_unknown' ELSE 'chat_ambiguous' END,
        'chats', (SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(ckp._chat_shown(x.chat) || jsonb_build_object('tool', x.tool, 'lastSeen', ckp._utc(x.last_seen)))
                                            ORDER BY x.last_seen DESC), '[]'::jsonb)
                    FROM (SELECT * FROM ckp.chats c WHERE c.workspace = v_space AND c.person = v_person
                             AND (v_found IS NULL OR c.chat = ANY (v_found)) ORDER BY c.last_seen DESC LIMIT 10) x));
    END IF;
    SELECT s.* INTO v_seat FROM ckp._seats(v_wave, v_found[1]) s WHERE s.state IN ('offered', 'taken') LIMIT 1;
    IF v_seat.state = 'taken' THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seat', ckp._seat(v_seat.iri),
        'hint', 'this chat is in the wave already, so nothing was changed and it was not told. Tell it with SendMessage: '
                'a new task is what it sends itself, with wave.join');
    ELSIF v_seat.state = 'offered' THEN
      -- An invitation has one author. Only who gave it changes what it says: the words are read
      -- by that workspace too, and these may have been said in another one.
      v_same := CASE WHEN v_seat.from_ IS NULL THEN v_role = 'person' ELSE v_seat.from_ = v_proj END;
      IF v_same THEN
        PERFORM ckp._keep_quote(v_seat.id, v_quote), ckp._keep_quote(v_seat.id||'#task', v_task);
      END IF;
      PERFORM ckp._move_record(i.body->>'@id', C||'Seat',
                  CASE WHEN v_same AND v_quote IS NOT NULL THEN jsonb_build_object(C||'quoted', true) ELSE '{}'::jsonb END
               || CASE WHEN v_role = 'person' THEN jsonb_build_object(C||'basis', 'user-confirmed') ELSE '{}'::jsonb END)
         FROM ckp.instances i WHERE i.id = v_seat.id AND ((v_same AND v_quote IS NOT NULL AND NOT i.body ? (C||'quoted'))
                                                          OR (v_role = 'person' AND i.body->>(C||'basis') <> 'user-confirmed'));
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seat', ckp._seat(v_seat.iri))
        || CASE WHEN v_same THEN '{}'::jsonb ELSE jsonb_build_object('hint',
             format('%s has invited this chat already. Its task and its words stand, and yours were not kept',
                    COALESCE(v_seat.from_, 'your user'))) END;
    END IF;
    v_iri := ckp._new_seat(v_w, v_found[1], v_space, 'offered', CASE WHEN v_role = 'person' THEN 'user-confirmed' ELSE 'user-reported' END,
                           v_quote, v_task, ckp._login(), v_client);
    PERFORM ckp._tell_chat(v_iri, v_found[1], false);
    RETURN jsonb_build_object('ok', true, 'wave', v_w, 'seat', ckp._seat(v_iri));

  ELSIF p_verb = 'wave.join' THEN
    IF v_chat IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'chat_unnamed',
        'hint', CASE v_role WHEN 'person' THEN 'a seat belongs to a chat. A person invites the chat with wave.invite, and it joins'
                            ELSE 'a seat belongs to a chat, and this login names none. A chat signs in as <workspace>_<session>' END);
    END IF;
    IF v_mine.wave = v_wave THEN
      PERFORM ckp._keep_quote(v_mine.id||'#task', v_task);
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seat', ckp._seat(v_mine.iri), 'claims', ckp._wave_knows(v_wave));
    END IF;
    SELECT s.* INTO v_seat FROM ckp._seats(v_wave, v_chat) s WHERE s.state = 'offered' LIMIT 1;
    IF v_seat.iri IS NULL AND v_quote IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'wave_needs_word', 'wave', v_w,
        'hint', 'nobody invited this chat. It joins on your user''s word: when they said so here, put their words in `quote`. Otherwise ask them');
    END IF;
    IF v_mine.iri IS NOT NULL THEN
      v_settled := ckp._give_up(v_mine.iri, 'left', 'joined '||(v_w->>'name'));
      v_left := jsonb_build_object('left', jsonb_build_object('wave', ckp._wave(v_mine.wave), 'seat', ckp._seat(v_mine.iri), 'settled', v_settled));
    END IF;
    IF v_seat.iri IS NULL THEN
      v_iri := ckp._new_seat(v_w, v_chat, v_proj, 'taken', 'user-reported', v_quote, v_task, NULL, v_client);
    ELSE
      v_iri := v_seat.iri;
      -- the workspace that invited it reads the words of the seat, so words said here stay here
      IF v_quote IS NOT NULL AND v_seat.from_ <> v_proj THEN
        v_quote := NULL;
        v_left := COALESCE(v_left, '{}'::jsonb) || jsonb_build_object('hint', format(
          'it joined on the invitation of %s, and that says on whose word. Your `quote` was not kept: %s could read it', v_seat.from_, v_seat.from_));
      END IF;
      PERFORM ckp._keep_quote(v_seat.id, v_quote), ckp._keep_quote(v_seat.id||'#task', v_task);
      PERFORM ckp._move_record(v_iri, C||'Seat', jsonb_build_object(C||'seatState', 'taken')
        || CASE WHEN v_quote IS NOT NULL THEN jsonb_build_object(C||'quoted', true) ELSE '{}'::jsonb END
        || CASE WHEN v_client IS NOT NULL THEN jsonb_build_object(C||'client', v_client) ELSE '{}'::jsonb END);
      PERFORM ckp._tell_chat(v_iri, v_seat.inviter, true);
    END IF;
    RETURN jsonb_build_object('ok', true, 'wave', v_w, 'seat', ckp._seat(v_iri), 'claims', ckp._wave_knows(v_wave)) || COALESCE(v_left, '{}'::jsonb);
  END IF;

  -- wave.leave
  IF v_other IS NULL THEN
    IF v_chat IS NULL OR v_space <> v_proj THEN
      RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'missing_param', 'param', 'chat');
    END IF;
    SELECT array_agg(s.iri) INTO v_found FROM ckp._seats(v_wave, v_chat) s
     WHERE s.state = 'taken' OR (s.state = 'offered' AND v_wave IS NOT NULL);
  ELSE
    SELECT array_agg(s.iri) INTO v_found FROM ckp.chats c CROSS JOIN LATERAL ckp._seats(v_wave, c.chat) s
     WHERE c.workspace = v_space AND c.person = v_person
       AND (v_other IN (c.session, c.chat) OR lower(c.name) = lower(v_other))
       AND (s.state = 'taken' OR (s.state = 'offered' AND v_wave IS NOT NULL));
  END IF;
  IF v_found IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'no_seat',
      'hint', CASE WHEN v_wave IS NULL THEN 'this chat is in no wave. To decline an invitation, name its wave in `wave`'
                   ELSE 'this chat has no seat in that wave' END);
  ELSIF cardinality(v_found) > 1 THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'chat_ambiguous', 'workspace', v_space, 'chat', v_other,
      'chats', (SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('workspace', t->'workspace', 'chat', t->'chat', 'name', t->'name', 'lastSeen', t->'lastSeen')))
                  FROM unnest(v_found) u(iri) CROSS JOIN LATERAL (SELECT ckp._seat(u.iri) AS t) x));
  END IF;
  SELECT s.* INTO v_seat FROM ckp.instances i CROSS JOIN LATERAL ckp._seats(i.body->>(C||'inWave'), NULL) s
   WHERE i.body->>'@id' = v_found[1] AND s.iri = v_found[1];
  IF v_role <> 'person' AND v_seat.workspace <> v_proj AND NOT (v_seat.state = 'offered' AND v_seat.from_ IS NOT DISTINCT FROM v_proj) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_seat', 'seat', ckp._seat(v_seat.iri),
      'hint', format('this seat belongs to a chat of %s. Ask it, or your user', v_seat.workspace));
  END IF;
  v_settled := ckp._give_up(v_seat.iri, 'left', v_reason);
  RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_seat.wave), 'seat', ckp._seat(v_seat.iri), 'settled', v_settled);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.reach(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.path_max_depth TO '1024'
 SET pgrdf.on_path_truncation TO 'error'
AS $function$
DECLARE
  v_from     text := p_payload->>'from';
  v_from_iri text;
  v_via      text := p_payload->>'via';
  v_proj     text := ckp._project();
  v_iri_re   text := '^[A-Za-z][A-Za-z0-9+.:#/_-]*$';
  v_max      int  := COALESCE(NULLIF(current_setting('pgrdf.path_max_depth', true),'')::int, 0);
  v_declared jsonb;
  v_reached  jsonb;
BEGIN
  IF v_from IS NULL OR btrim(v_from) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_from', 'sqlstate', '22023', 'from', v_from);
  END IF;
  -- id-form: a bare instance id resolves to its @id IRI (the form link/materialize_edge wrote);
  -- an absolute IRI passes through. An unresolvable bare id has nothing to reach FROM.
  v_from_iri := ckp._resolve_ref(v_from);
  IF v_from_iri IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'from', v_from, 'resolved', NULL, 'via', v_via,
                              'max_depth', v_max, 'reached', '[]'::jsonb);
  END IF;
  IF v_from_iri !~ v_iri_re THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_from', 'sqlstate', '22023', 'from', v_from, 'resolved', v_from_iri);
  END IF;
  -- injection-safe IRI gate on `via` (always).
  IF v_via IS NULL OR v_via !~ v_iri_re THEN
    RETURN jsonb_build_object('ok', false, 'error', 'undeclared_predicate', 'sqlstate', '42704', 'via', v_via);
  END IF;
  -- T2: `via` MUST be in the kernel's DECLARED predicate set; a kernel that declares none falls
  -- back to the namespace allowlist (back-compat).
  v_declared := ckp.declared_predicates(v_proj);
  IF jsonb_array_length(v_declared) > 0 THEN
    IF NOT (v_declared @> to_jsonb(v_via)) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'undeclared_predicate', 'sqlstate', '42704', 'via', v_via, 'declared', v_declared);
    END IF;
  ELSIF NOT (v_via LIKE 'https://conceptkernel.org/%' OR v_via LIKE 'urn:ckp:%') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'undeclared_predicate', 'sqlstate', '42704', 'via', v_via);
  END IF;
  -- bounded transitive traversal over the materialized link quads — `+` engine-capped.
  -- First the graphs where it begins: with GRAPH ?g on the path itself, pgRDF walks from every node of every graph, and a
  -- chain that has nothing to do with this one would make it too large. A graph from outside links nothing here.
  BEGIN
    SELECT jsonb_agg(DISTINCT w.j->>'r') INTO v_reached
    FROM (SELECT DISTINCT b.j->>'g' AS g FROM pgrdf.sparql(format('SELECT ?g WHERE { GRAPH ?g { <%s> <%s> ?o } }', v_from_iri, v_via)) b(j)
           WHERE b.j->>'g' ~ '^urn:ckp:[^<>"{}|^`\\[:space:]]+$' OFFSET 0) a
    CROSS JOIN LATERAL pgrdf.sparql(format('SELECT ?r WHERE { GRAPH <%s> { <%s> <%s>+ ?r } }', a.g, v_from_iri, v_via)) w(j);
  EXCEPTION WHEN program_limit_exceeded THEN
    RETURN jsonb_build_object('ok', false, 'error', 'question_too_large', 'sqlstate', '54000', 'from', v_from, 'via', v_via);
  END;
  RETURN jsonb_build_object('ok', true, 'from', v_from, 'resolved', v_from_iri, 'via', v_via,
                            'max_depth', v_max, 'reached', COALESCE(v_reached, '[]'::jsonb))
         || ckp._read_verdict(COALESCE(jsonb_array_length(v_reached), 0));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.registry_refresh()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  r          record;
  v_kernel   text;
  v_verb     text;
  v_epoch    integer;
  v_delegate boolean;
  v_count    integer := 0;
BEGIN
  FOR r IN
    SELECT j->>'a'  AS iri,
           j->>'it' AS in_topic,
           j->>'ot' AS out_topic,
           j->>'is' AS in_shape,
           j->>'pl' AS plane,
           j->>'ep' AS epoch,
           j->>'dg' AS delegate
    FROM pgrdf.sparql($q$
      PREFIX ckp: <https://conceptkernel.org/ontology/v3.11/core#>
      SELECT ?g ?a ?it ?ot ?is ?pl ?ep ?dg WHERE {
        GRAPH ?g {
          ?a a ckp:Affordance ; ckp:inTopic ?it .
          OPTIONAL { ?a ckp:outTopic ?ot }
          OPTIONAL { ?a ckp:inShape  ?is }
          OPTIONAL { ?a ckp:plane    ?pl }
          OPTIONAL { ?a ckp:epoch    ?ep }
          OPTIONAL { ?a ckp:delegate ?dg }
        } }
    $q$) AS j
    WHERE j->>'g' LIKE 'urn:ckp:%'   -- 0.6.6: a graph from outside declares no command of the door
  LOOP
    -- derive kernel + verb from inTopic: input.kernel.<Kernel>.action.<verb>
    v_kernel := substring(r.in_topic FROM '^input\.kernel\.([^.]+)\.action\.');
    v_verb   := regexp_replace(r.in_topic, '^input\.kernel\.[^.]+\.action\.', '');
    CONTINUE WHEN v_kernel IS NULL OR v_verb IS NULL OR v_verb = r.in_topic OR v_verb = '';
    CONTINUE WHEN ckp._verb_refusal(v_kernel, v_verb) IS NOT NULL;   -- 0.6.0: the record of a replaced one may still be there

    -- typed-literal-safe parses (strip any ^^<datatype> suffix the engine may carry)
    v_epoch    := COALESCE(NULLIF(split_part(COALESCE(r.epoch,    ''), '^', 1), '')::integer, 1);
    v_delegate := COALESCE(NULLIF(split_part(COALESCE(r.delegate, ''), '^', 1), '')::boolean, false);

    INSERT INTO ckp.affordance_registry
      (kernel, verb, affordance_iri, in_topic, out_topic, in_shape, plane, epoch, delegate, refreshed_at)
    VALUES
      (v_kernel, v_verb, r.iri, r.in_topic, r.out_topic, r.in_shape,
       COALESCE(NULLIF(split_part(COALESCE(r.plane,''),'^',1),''), 'instance'),
       v_epoch, v_delegate, now())
    ON CONFLICT (kernel, verb) DO UPDATE SET
      affordance_iri = EXCLUDED.affordance_iri,
      in_topic   = EXCLUDED.in_topic,
      out_topic  = EXCLUDED.out_topic,
      in_shape   = EXCLUDED.in_shape,
      plane      = EXCLUDED.plane,
      epoch      = EXCLUDED.epoch,
      delegate   = EXCLUDED.delegate,
      refreshed_at = EXCLUDED.refreshed_at;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.retire(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_id     text := p_payload->>'id';
  v_reason text := p_payload->>'reason';
  v_proj   text := ckp._project();
  v_epoch  int;
  v_body   jsonb;
  v_type   text;
  v_was    text;
BEGIN
  IF v_reason IS NULL OR length(btrim(v_reason)) < 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'reason_required', 'sqlstate', '22004', 'id', v_id);
  END IF;
  v_id := ckp._resolve_id(v_id);   -- 0.5.3: the id a reply shows works here too
  SELECT body INTO v_body FROM ckp.instances WHERE id = v_id;
  IF v_body IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704', 'id', v_id);
  END IF;
  v_type := v_body->>'type';
  -- Only a DECLARED retirement blocks a second one. A row carrying the bare
  -- pre-0.4.55 `retired` key and no ckp:retiredAtEpoch was never retired in any
  -- way another kernel can read, so letting the sanctioned verb finish the act is
  -- COMPLETING it, not repeating it and not backfilling it — nothing is invented,
  -- the declared property is simply moved to where the private key already said
  -- it was. This is what lets F15's two observed rows close instead of standing
  -- as scars that every reader has to be told about.
  IF v_body ? (C||'retiredAtEpoch') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'already_retired', 'sqlstate', '55000', 'id', v_id,
      'reason', COALESCE(v_body->>(C||'reason'), v_body->>'retired_reason'));
  END IF;
  -- 0.4.55 — RETIREMENT NOW MOVES THE DECLARED PROPERTY, AND STOPS MINTING KEYS.
  --
  -- This wrote bare `retired` and `retired_reason` — not IRIs at all, so they
  -- entered the body as undeclared predicates, which is the E3/R2 fail-open this
  -- substrate exists to end, committed by the retraction path itself. Worse, the
  -- DECLARED state never moved: a retired Proposal kept ckp:proposalState
  -- "pending" forever, so every other kernel reading the gated property saw
  -- outstanding work that no longer existed.
  --
  -- A client found it from outside, and its reasoning is the
  -- correct one: it counted those proposals as pending "because the declared
  -- property is the only one another kernel can rely on". A retraction that only
  -- a private key records is not a retraction — it is a note.
  --
  -- 0.5.8 — what ends a wave or a seat is a verb of its own, because others are told of it.
  IF v_body->>'type' = C||'Seat' OR (v_body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave' AND v_body ? (C||'waveState')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', 'a wave is closed with wave.close, and a seat is given up with wave.leave');
  END IF;
  IF v_body->>'type' = C||'CodeGraph' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', 'what a wave notes about a graph stays. A wrong one is put right with wave.update and the same moment');
  END IF;
  IF v_body->>'type' IN (C||'Objection', C||'Answer') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', 'an objection is taken back with decision.concede, by the chat that raised it, and what was said to one stays');
  END IF;
  -- 0.6.1 — an adoption ends in one way, so that there is one place to look. Retired it stayed in force.
  IF v_type IN (C||'Adoption', C||'Supersession') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', CASE WHEN v_type = C||'Adoption' THEN format('an adoption ends when its module is removed or replaced: kernel.propose_change {op: drop_module} or {op: adopt_module}, or a Supersession with supersedes %s where the agent decides alone', v_body->>'@id')
                   ELSE 'what was replaced stays so. Adopt the module again if it is to belong to the rules once more' END);
  END IF;
  -- Declared vocabulary only, from here:
  --   ckp:retiredAtEpoch  integer, already honoured by ckp.affordances_of
  --   ckp:reason          string, the same property FailedMaterialization carries
  --   ckp:proposalState   for a Proposal, moved to 'rejected' — the enum is
  --                       (pending applied rejected) and it is sh:in-GATED, so if
  --                       this value were wrong the seal would refuse and say so.
  --
  -- The retraction stays a sealed fact: body' carries it, the seal appends ledger
  -- + proof, every prior body stays in the chain. Nothing is ever unsealed.
  v_epoch := COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = v_proj), 0);
  v_was   := v_body->>(C||'proposalState');
  -- A decision keeps its own reason; why it was withdrawn stands beside it.
  v_body  := v_body || jsonb_build_object(
               C||'retiredAtEpoch', to_jsonb(v_epoch),
               C||CASE WHEN v_type = C||'Decision' THEN 'stateReason' ELSE 'reason' END, btrim(v_reason));
  IF v_type = C||'Proposal' THEN
    v_body := v_body || jsonb_build_object(C||'proposalState', 'rejected');
  END IF;
  -- 0.5.2 — retiring is a decision too. Where a rule is in force, a proposal is withdrawn by
  -- the voice that made it or by the kernel's person, a kernel is retired by its person or,
  -- under 'bot', by its own bot, and a vote is never withdrawn, only cast again.
  DECLARE
    v_kernel text := CASE v_type
        WHEN C||'Kernel'   THEN substring(v_body->>'@id' from '^urn:ckp:([a-z0-9-]+)/kernel$')
        WHEN C||'Project'  THEN substring(v_body->>'@id' from '^urn:ckp:project:([a-z0-9-]+)$')
        WHEN C||'Proposal' THEN substring(v_body->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/')
        WHEN C||'Decision' THEN substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/')
        WHEN C||'Vote'     THEN (SELECT substring(p.body->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/')
                                   FROM ckp.instances p WHERE p.body->>'@id' = v_body->>(C||'about')
                                    AND p.body->>'type' = C||'Proposal' LIMIT 1) END;
    v_rule   text;
    v_voice  text;
    v_role   text;
    v_may    boolean;
  BEGIN
    v_rule := ckp._agreement_rule(v_kernel);
    IF v_type = C||'Decision' THEN
      v_was  := v_body->>(C||'decisionState');
      v_rule := COALESCE(v_rule, 'bot');
      v_body := v_body || jsonb_build_object(C||'decisionState', 'withdrawn');
    END IF;
    IF v_rule IS NOT NULL THEN
      SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_kernel) w;
      v_may := CASE v_type
           WHEN C||'Proposal' THEN v_was IN ('pending', 'draft') AND (v_role = 'person'
                OR v_voice = (SELECT w.voice FROM ckp._voice(v_body->>(C||'createdBy'), v_kernel) w))
           WHEN C||'Vote' THEN false
           -- what a person confirmed, only that person takes back
           WHEN C||'Decision' THEN v_was IN ('waiting', 'settled') AND (v_role = 'person'
                OR (v_body->>(C||'basis') <> 'user-confirmed'
                    AND v_voice = (SELECT w.voice FROM ckp._voice(v_body->>(C||'createdBy'), v_kernel) w)))
           ELSE v_role = 'person' OR (v_role = 'own-bot' AND v_rule = 'bot') END;
      IF v_may IS NOT TRUE THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record',
          'id', v_id, 'hint', CASE v_type
            WHEN C||'Proposal' THEN 'an open proposal is withdrawn by whoever made it or by the kernel''s person; an applied one is changed by a new proposal'
            WHEN C||'Vote' THEN 'vote again instead: the latest vote of each voice counts'
            WHEN C||'Decision' THEN CASE WHEN v_was IN ('waiting', 'settled')
              THEN 'a decision is withdrawn by the workspace that made it or by its person, and one the person confirmed only by them. A workspace it is shared with records another one that replaces it'
              ELSE format('this decision is already %s', v_was) END
            ELSE format('kernel %s has the rule %s, so its person retires it', v_kernel, v_rule)
              || CASE WHEN ckp._kernel_person(v_kernel) IS NULL THEN '. '||ckp._name_a_person(v_kernel) ELSE '' END END);
      END IF;
    END IF;
    IF v_kernel IS NOT NULL THEN PERFORM set_config('ckp.governed_act', 'on', true);
    ELSIF ckp._record_refusal(v_id, v_body, ckp._me()) IS NOT NULL THEN
      RETURN ckp._record_refusal(v_id, v_body, ckp._me()); END IF;
    IF v_type = C||'Decision' THEN
      -- it stays in the memory it belongs to, wherever it was withdrawn from
      PERFORM set_config('ckp.project', v_kernel, true);
    END IF;
    PERFORM set_config('ckp.unjudged', '', true), set_config('ckp.retiring', 'on', true);
    PERFORM ckp.seal(v_id, v_body);
    PERFORM set_config('ckp.governed_act', '', true), set_config('ckp.retiring', '', true);
    PERFORM set_config('ckp.project', v_proj, true);
    IF v_type = C||'Decision' THEN
      PERFORM ckp._end_objections(v_body->>'@id', 'the claim was withdrawn');
      PERFORM ckp._tell_workspaces(v_body->>'@id');
    END IF;
    IF v_type = C||'Proposal' AND v_was = 'pending' THEN PERFORM ckp._tell_proposal(v_body->>'@id'); END IF;   -- 0.6.3: whoever was asked is not asked any more
  END;
  RETURN jsonb_build_object('ok', true, 'id', v_id,
    'retiredAtEpoch', v_epoch,
    'declaredStateMoved', (v_type = C||'Proposal'),
    'reason', btrim(v_reason), 'verified', ckp.verify(v_id)) || ckp._stamped(v_id)
    || CASE WHEN current_setting('ckp.unjudged', true) = 'on'
            THEN jsonb_build_object('note', 'the rules of today would refuse this record, so nothing judged it now. It keeps the stamps it had') ELSE '{}' END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.run_query_affordance(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.path_max_depth TO '1024'
 SET pgrdf.on_path_truncation TO 'error'
AS $function$
DECLARE
  -- The plan is keyed by (kernel, verb, epoch). Reading it under a hard-coded
  -- kernel while register_*_affordance writes under p_project splits the pair:
  -- the write lands under the calling project and the read never finds it.
  -- Both sides now resolve the SAME way dispatch does.
  v_proj   text := ckp._project();
  v_plan   jsonb;
  v_stmt   text;
  v_params jsonb;
  v_val_re text := '^[A-Za-z0-9 ._:#/-]*$';   -- param VALUE gate: no quote/brace/backslash/?-var
  v_name   text;
  v_val    text;
  v_rows   jsonb;
BEGIN
  -- latest-epoch plan for this governed verb (a stale epoch is simply superseded).
  -- PLAN RESOLUTION = your own first, then the substrate floor. A plan the
  -- calling project registered wins; otherwise fall back to the one seeded at
  -- install, which belongs to no kernel because install runs before any kernel
  -- exists. Reading ONLY the floor made every project share one kernel's plans;
  -- reading ONLY v_proj made the seeded substrate verbs unreachable for
  -- everyone (smoke-s4 s32). Both halves are needed until the seed itself stops
  -- naming a kernel.
  SELECT plan INTO v_plan FROM ckp.plans
   WHERE kernel IN (v_proj, 'pgck') AND verb = p_verb
   ORDER BY (kernel = v_proj) DESC, epoch DESC LIMIT 1;
  IF v_plan IS NULL OR v_plan->>'kind' <> 'sparql' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_query_affordance', 'sqlstate', '42704', 'verb', p_verb); END IF;

  v_stmt   := v_plan->>'statement';
  v_params := COALESCE(v_plan->'params', '[]'::jsonb);

  -- bind each declared param: the caller supplies a VALUE only; validate it, then substitute
  -- into the author's `$name$` placeholder (placed in string-literal positions by the query).
  FOR v_name IN SELECT jsonb_array_elements_text(v_params) LOOP
    v_val := p_payload->>v_name;
    IF v_val IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'missing_param', 'sqlstate', '22004', 'param', v_name); END IF;
    IF v_val !~ v_val_re THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_param', 'sqlstate', '22023', 'param', v_name); END IF;
    v_stmt := replace(v_stmt, '$' || v_name || '$', v_val);
  END LOOP;

  -- and it asks: a plan of an older version may hold an update
  IF ckp._query_refusal(v_stmt) IS NOT NULL THEN
    RETURN ckp._query_refusal(v_stmt) || jsonb_build_object('verb', p_verb); END IF;

  -- run the GOVERNED query — the text is a sealed kernel fact; only validated values were bound.
  SELECT jsonb_agg(j) INTO v_rows FROM pgrdf.sparql(v_stmt) j;
  RETURN jsonb_build_object('ok', true, 'verb', p_verb,
                            'count', COALESCE(jsonb_array_length(v_rows), 0),
                            'rows', COALESCE(v_rows, '[]'::jsonb));
EXCEPTION WHEN program_limit_exceeded THEN
  RETURN jsonb_build_object('ok', false, 'error', 'question_too_large', 'sqlstate', '54000', 'verb', p_verb);
WHEN feature_not_supported THEN   -- 0A000 as it comes would say that there is no such command
  RETURN jsonb_build_object('ok', false, 'error', 'unsupported_question', 'sqlstate', '22023', 'verb', p_verb, 'found', 'a form the engine cannot answer', 'engine', SQLERRM);
WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._only_retires(p_was jsonb, p_is jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_was->>'type' NOT LIKE C||'%' AND NOT p_was ? (C||'retiredAtEpoch') AND p_is ? (C||'retiredAtEpoch') AND p_was - own = p_is - own, false)
    FROM (SELECT C, ARRAY(SELECT C||w FROM unnest(ARRAY['retiredAtEpoch', 'reason', 'participant', 'producedBy', 'createdBy', 'sealedAtEpoch', 'conformsToShape', 'onBehalfOf', 'session', 'changedBy', 'restoredFrom', 'recordedAt', 'recordedDigest', 'recordedBasis', 'recordedBy']) w) AS own
            FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) c) x
$function$
;

CREATE OR REPLACE FUNCTION ckp.seal(p_instance_id text, p_body jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_core   INT := (SELECT v::int FROM ckp.config WHERE k='core_graph_id');
  v_kgraph INT := (SELECT v::int FROM ckp.config WHERE k='kernel_graph_id');
  v_identity_key TEXT := COALESCE(
    NULLIF(current_setting('ckp.identity_key', true), ''),
    (SELECT v FROM ckp.config WHERE k='identity_key')
  );
  v_project TEXT := ckp._project();
  v_type   TEXT := p_body->>'type';
  v_missing TEXT;
  v_prev   BIGINT;
  v_now    TIMESTAMPTZ := now();
  v_entry  JSONB;             -- the ledger entry and the proofs, see ckp._entry
  v_ops    TEXT[];            -- both as Turtle
  v_held   BOOLEAN := false;  -- they were judged together with the record
  v_sub    TEXT;
  v_req    TEXT;
  v_display TEXT;
  v_email  TEXT;
  v_participant TEXT;
  N        TEXT := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_stamps JSONB := '{}'::jsonb;
  v_oblig  JSONB := '{}'::jsonb;
  v_before JSONB;             -- the record as it was
  v_ends   BOOLEAN;           -- all this says is that the record is over
  v_fits   BOOLEAN := true;   -- today's rules have nothing against it
  -- 0.6.6: a record that comes back from a file says itself who made it and when, see ckp.restore_records
  v_given  JSONB := CASE WHEN current_setting('ckp.restoring', true) = 'on' THEN p_body END;
  v_times  TIMESTAMPTZ[] := ARRAY(SELECT x::timestamptz FROM jsonb_array_elements_text(COALESCE(v_given->'https://conceptkernel.org/ontology/v3.11/core#recordedAt', '[]')) x ORDER BY 1);
BEGIN
  PERFORM ckp._store_first();
  IF v_type IS NULL THEN
    RAISE EXCEPTION 'ckp.seal: body has no "type"';
  END IF;
  IF v_identity_key IS NULL OR v_identity_key = '' THEN
    RAISE EXCEPTION 'ckp.seal: no identity key configured';
  END IF;

  -- 0. RESOLVE participant identity (CKF-3). Map an optional "participant"
  -- claims object {sub, preferred_username, email} to the canonical IRI
  -- urn:ckp:participant:<normalised-sub>; mint urn:ckp:participant:anon:<nonce>
  -- when absent or sub is empty. Display claims (preferred_username, email)
  -- are carried as non-authoritative attributes per NOTIFIES.pgCK §D.
  -- This MUST run before the body SHA (step 2) so the stored body, the ledger
  -- digest, and ckp.verify()'s recompute all hash the same canonical body.
  --
  -- IDENTITY HAS ONE SOURCE. `ckp.requester` is set transaction-locally by the
  -- relay from the callout-verified connection; the payload's participant.sub
  -- is whatever the client typed. Reading the payload here while germination
  -- read the GUC gave one seal two identities: a Project ownedBy a verified
  -- participant and createdBy anon:<nonce> -- "owned by someone, created by
  -- nobody" -- and it made createdBy client-assertable, which is the whole
  -- thing the four stamps exist to prevent. The verified connection WINS; a
  -- conflicting payload sub is ignored, not merged. The payload arm survives
  -- only for callers with no verified connection at all (direct SQL, tests).
  v_req     := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  v_sub     := p_body->'participant'->>'sub';
  v_display := NULLIF(trim(COALESCE(p_body->'participant'->>'preferred_username','')), '');
  v_email   := NULLIF(trim(COALESCE(p_body->'participant'->>'email','')), '');
  IF v_req IS NOT NULL THEN
    v_participant := 'urn:ckp:participant:' || ckp.urn_normalise(v_req);
  ELSIF p_body ? 'participant' AND v_sub IS NOT NULL AND length(trim(v_sub)) > 0 THEN
    v_participant := 'urn:ckp:participant:' || ckp.urn_normalise(v_sub);
  ELSE
    -- 0.4.64 — REFUSE, do not mint. This minted anon:<fresh-uuid> per call, so
    -- every unattributed write became a permanent fact belonging to nobody and
    -- N naked-path seals presented as N distinct participants (quorum
    -- was closed at 0.4.62, and THIS closes
    -- unattributability itself). The door is unaffected: its anonymous tier is
    -- subscribe-only and never reaches seal; a verified connection always sets
    -- ckp.requester. Only the naked path (psql / pgRDF-side SPI) lands here,
    -- and the naked path must NAME an identity — a declared service identity
    -- is acceptable, an absent one is not. The 39 historical anon seals stand
    -- as fenced history; no new one can be created.
    RAISE EXCEPTION 'ckp.seal: unattributed write refused — no verified identity on this call. Name one explicitly: SELECT set_config(''ckp.requester'', ''<your declared identity, e.g. svc:smoke-suite>'', true) before sealing. The substrate no longer mints anon:<uuid> participants: a fact belonging to nobody is permanent, and fresh uuids let one caller impersonate many distinct parties.';
    v_display := NULL;
    v_email := NULL;
  END IF;
  -- Replace the raw claims object with the resolved canonical IRI; carry the
  -- display fields only when they were supplied alongside an identified sub.
  p_body := (p_body - 'participant')
    || jsonb_build_object(
      'https://conceptkernel.org/ontology/v3.11/core#participant', v_participant);
  IF v_display IS NOT NULL THEN
    p_body := jsonb_set(p_body, '{participant_display_name}', to_jsonb(v_display), true);
  END IF;
  IF v_email IS NOT NULL THEN
    p_body := jsonb_set(p_body, '{participant_email}', to_jsonb(v_email), true);
  END IF;

  -- 0b. #59: STRIP any caller-asserted substrate stamp. All four are maxCount 1
  -- in ckp:InstanceShape, so a body carrying its own createdBy was projected
  -- alongside the derived one and refused on MaxCountConstraintComponent — a
  -- denial any client could trigger, reading as a shape defect rather than as a
  -- rejected claim. §4.3 says these are server-derived and claim-ignoring;
  -- removing them here is what makes that structural instead of conventional.
  p_body := p_body - ARRAY[
    N||'producedBy', N||'createdBy', N||'sealedAtEpoch', N||'conformsToShape',
    -- 0.4.107 (C-7): onBehalfOf joins the strip — it is the FIFTH server-derived
    -- stamp, and a client that could assert it would forge the agent/direct
    -- distinction the property exists to carry. Absence is the signal, so a
    -- stripped claim leaves exactly the honest state: acted directly.
    N||'onBehalfOf',
    N||'session',
    N||'changedBy',
    N||'restoredFrom', N||'recordedAt', N||'recordedDigest', N||'recordedBasis', N||'recordedBy'
  ];

  -- 0.4.107 (C-6) — MEMBERSHIPS ARE OWNER-SETTABLE. A Membership is the
  -- binding that makes a Role bite (Role and Grant instances bind nothing by
  -- themselves), so whoever can seal one legislates who may act in the
  -- project. That is the owner's pen: where the target project declares an
  -- owner, only the owner writes Memberships — the E-4 rule at the authority
  -- layer. An unowned project imposes nothing, as everywhere else.
  IF p_body->>'type' = N||'Membership' THEN
    DECLARE
      v_mo    text := p_body->>(N||'memberOf');
      v_mown  text;
    BEGIN
      IF v_mo IS NOT NULL THEN
        SELECT i.body->>(N||'ownedBy') INTO v_mown FROM ckp.instances i
         WHERE i.body->>'@id' = v_mo AND i.body->>'type' = N||'Project'
         ORDER BY i.ts_created DESC LIMIT 1;
        IF v_mown IS NOT NULL AND NOT ckp._acts_for_owner(v_participant, substring(v_mo from '^urn:ckp:project:(.*)$'))
           AND v_mown IS DISTINCT FROM v_participant THEN
          RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = format('ckp.seal: not_owner — a Membership in %s is the owner''s to seal (owner: %s). Roles narrow a project on its owner''s declaration; a stranger who could bind roles could bind themselves in.', v_mo, v_mown);
        END IF;
      END IF;
    END;
  END IF;

  -- 0.5.2 — what governs a kernel is written only by the verbs that govern it.
  PERFORM ckp._protect_governed(p_instance_id, p_body);
  -- 0.5.6 — and a record only by the workspace that made it, or by everybody when its type says
  -- so. It stays in the kernel it was made in, and that kernel's shapes judge it.
  IF current_setting('ckp.governed_act', true) IS DISTINCT FROM 'on' THEN
    DECLARE v_old jsonb; v_no jsonb;
    BEGIN
      SELECT i.body INTO v_old FROM ckp.instances i WHERE i.id = p_instance_id;
      IF v_old IS NOT NULL THEN
        v_no := ckp._record_refusal(p_instance_id, v_old, v_participant);
        IF v_no IS NOT NULL THEN
          PERFORM ckp._refuse_seal(v_no); END IF;
        v_project := COALESCE(ckp._record_kernel(v_old), v_project);
      END IF;
    END;
  END IF;

  -- 0.6.1 — which modules belong to a kernel's rules is said by that kernel, and 0.6.2 by its
  -- agreement. What was agreed on is sealed by whoever gave the last yes, for the kernel.
  IF p_body->>'type' IN (N||'Adoption', N||'Supersession') AND current_setting('ckp.governed_act', true) IS DISTINCT FROM 'on' THEN
    DECLARE v_no jsonb := ckp._adoption_refusal(p_body, v_participant, p_instance_id);
    BEGIN
      IF v_no IS NOT NULL THEN
        PERFORM ckp._refuse_seal(v_no); END IF;
    END;
  END IF;

  -- 1. VALIDATE the payload against the COMPOSED shapes graph (P0-B, pgCK#25).
  --
  -- Was: a hand-rolled SPARQL scan for sh:minCount against the KERNEL graph only.
  -- That saw no core shape (the kernel graph holds only the kernel's own), and it
  -- read past every other SHACL component the engine enforces. Measured on the
  -- bench, same malformed body, two shapes graphs: kernel -> conforms TRUE,
  -- composed -> conforms FALSE. Twelve Core components are measured enforcing.
  --
  -- Now: project the body to RDF, stamp the declared type's ancestors so
  -- InstanceShape and friends target it (pgrdf.validate does NOT entail, and
  -- entailment is per-graph — either gap silently returns conforms=true), and
  -- validate against core UNION kernel.
  DECLARE
    v_comp    int;
    v_cand    text;
    v_report  jsonb;
    v_excl    text := NULL;
  BEGIN
    -- 0.4.73 — deadlock escape, derived never claimed: when the candidate IS a
    -- core#Supersession, the graph named by its target Adoption's adopts value
    -- is excluded from the fail-closed composition — the cure must not be
    -- gated by the poison it removes. Derived from the SEALED target, so a
    -- caller cannot exclude arbitrary graphs by asserting supersedes at random:
    -- a supersedes that names no sealed Adoption excludes nothing.
    -- 0.6.2: the same for the proposal to remove it and the votes on it, see ckp._leaving.
    v_excl := ckp._leaving(p_body, v_project);
    v_comp := ckp._composed_shapes(v_project, v_excl);
    -- P0-D mechanism 2 (pgCK#27): fail closed on the UNDECLARED TYPE, BEFORE
    -- validation runs. This is the half that produced the live defect — an
    -- invented type URN is targeted by no shape, so SHACL never runs and the
    -- body seals verified:true. The lookup refuses it; a declared type (class
    -- or shape target) passes on to the measured-enforcing gate below.
    --
    -- 0.6.3 — WHAT NO LONGER FITS CAN STILL BE RETIRED. A rule that came later locked the records
    -- it does not fit: they could not be changed, and not even be put away. A retirement says nothing
    -- new about the record, so nothing has to be judged. It keeps what was stamped when it was.
    SELECT i.body INTO v_before FROM ckp.instances i WHERE i.id = p_instance_id AND i.body->>'type' = v_type;
    IF v_type NOT LIKE N||'%' AND current_setting('ckp.retiring', true) IS DISTINCT FROM 'on' AND p_body->(N||'retiredAtEpoch') IS DISTINCT FROM v_before->(N||'retiredAtEpoch') THEN
      PERFORM ckp._refuse_seal(jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', p_instance_id,
        'hint', 'a record is retired with instance.retire {id, reason}. When that was is said by the door')); END IF;
    v_ends := current_setting('ckp.retiring', true) = 'on' AND ckp._only_retires(v_before, p_body);
    v_fits := ckp._type_admitted(v_type, v_project, v_comp);
    IF NOT v_fits AND NOT v_ends THEN
      RAISE EXCEPTION 'ckp.seal: type % is not admitted — no shape targets it and it is declared by no class in the composed surface (undeclared types cannot seal; SHACL would validate them vacuously)', COALESCE(v_type, '<null>');
    END IF;
    -- pgCK#41: the four substrate-derived properties (producedBy, createdBy,
    -- sealedAtEpoch, conformsToShape) are demanded by ckp:InstanceShape with
    -- minCount 1, but were derived AFTER this gate — so on the v3.11 root every
    -- Instance-classed seal failed by construction. Derive them INTO the
    -- candidate the gate validates: what is checked is what will be stamped.
    --
    -- #59: derive ONCE, here, and keep the jsonb. The Turtle below and the
    -- stored body in step 2 are two renderings of this single value, so the
    -- gate and the store cannot disagree about what was stamped.
    v_stamps := ckp._derived_stamps(p_instance_id, v_type, v_project, v_participant, v_comp);
    -- 0.5.6: A RECORD KEEPS ITS CREATOR. Neither the verbs that govern a record nor anyone who
    -- updates it become its author. `changedBy` names who wrote it last when that is somebody
    -- else: an update, or a retirement. An answer that moves a proposal or a decision is no
    -- change by that person, the votes say who answered.
    DECLARE
      v_old jsonb := v_before;
      v_by  text;
    BEGIN
      IF v_given IS NOT NULL THEN
        v_stamps := (v_stamps - ARRAY[N||'onBehalfOf', N||'session']) || (SELECT jsonb_object_agg(g.key, g.value) FROM jsonb_each(v_given) g
          WHERE g.key IN (N||'createdBy', N||'onBehalfOf', N||'session', N||'changedBy', N||'sealedAtEpoch', N||'restoredFrom', N||'recordedAt', N||'recordedDigest', N||'recordedBasis', N||'recordedBy'));
        p_body := p_body || jsonb_strip_nulls(jsonb_build_object(N||'participant', v_given->(N||'participant')));
      ELSIF v_old ? (N||'createdBy') THEN
        v_by := CASE WHEN COALESCE(current_setting('ckp.governed_act', true), '') = 'on'
                      AND v_old->(N||'retiredAtEpoch') IS NOT DISTINCT FROM p_body->(N||'retiredAtEpoch')
                     THEN v_old->>(N||'changedBy') ELSE NULLIF(v_participant, v_old->>(N||'createdBy')) END;
        v_stamps := (v_stamps - ARRAY[N||'onBehalfOf', N||'session']) || jsonb_strip_nulls(jsonb_build_object(
          N||'createdBy', v_old->(N||'createdBy'), N||'onBehalfOf', v_old->(N||'onBehalfOf'),
          N||'session', v_old->(N||'session'), N||'changedBy', v_by,
          N||'restoredFrom', v_old->(N||'restoredFrom'), N||'recordedAt', v_old->(N||'recordedAt'), N||'recordedDigest', v_old->(N||'recordedDigest'),
          N||'recordedBasis', v_old->(N||'recordedBasis'), N||'recordedBy', v_old->(N||'recordedBy')));
        p_body := p_body || jsonb_strip_nulls(jsonb_build_object(N||'participant', v_old->(N||'participant')));
      END IF;
    END;
    -- 0.5.6: what retiring writes is pgCK's own. A type that is closed does not list it, and
    -- none of its records could be retired.
    IF v_fits THEN
      v_cand := ckp._body_to_ttl(ckp._as_judged(p_body, v_project), p_instance_id, v_comp)
                || ckp._parent_closure_ttl(v_type, p_instance_id, v_comp)
                || ckp._stamps_to_ttl(p_instance_id, v_stamps);
      -- 0.6.4 — ONE CHECK FOR THE RECORD AND WHAT IS WRITTEN ABOUT IT. On a full door each check costs the
      -- engine some 50 ms, whatever is in it. The joined rules have the law in them, so they judge the ledger
      -- entry and the proof too. Only where neither text can change what is said about the other: the rules look
      -- nowhere but forward from a record, and it names no such entry. An obligation leaves a proof of its own,
      -- and is asked after this.
      -- 0.6.5: what is found about the record is what the record alone would get, unless a rule is about whatever is
      -- spoken of (sh:targetObjectsOf): the entry speaks of it. Then, and when anything is found elsewhere, the
      -- record is checked alone, and that is what counts.
      SELECT max(seq) INTO v_prev FROM ckp.ledger;
      IF v_cand !~ 'urn:ckp:(led|prf):' AND ckp._only_forward(v_comp) AND NOT EXISTS (SELECT 1 FROM ckp.proof_obligations o WHERE o.active AND o.target_type = v_type) THEN
        v_entry := ckp._entry(p_instance_id, p_body || v_stamps, v_identity_key, v_prev, v_now, NULL);
        BEGIN
          v_report := ckp.validate_report(concat_ws(E'\n', v_cand, v_entry->'ops'->>0, v_entry->'ops'->>1, v_entry->'ops'->>2, v_entry->'ops'->>3), v_comp);
          v_held   := (v_report->>'conforms' = 'true' OR v_report->'violations' <> '[]')
                      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_report->'violations') r WHERE COALESCE(r->>'focusNode' ~ 'urn:ckp:(led|prf):', true));
        EXCEPTION WHEN OTHERS THEN
          -- a rule of a module about proofs can be one that the engine stops at. Alone they were never asked of it.
          v_report := NULL; v_held := false;
          IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
        END;
      END IF;
      IF v_report IS NULL OR NOT v_held OR (v_report->>'conforms' <> 'true' OR v_report->'violations' <> '[]')
           AND (SELECT bool_or(r.about IN ('object', 'whole')) FROM ckp.rule_parts r WHERE r.graph_id = v_comp) IS DISTINCT FROM false THEN
        v_report := ckp.validate_report(v_cand, v_comp);
      END IF;
    ELSE
      SELECT max(seq) INTO v_prev FROM ckp.ledger;
    END IF;
    -- 0.4.72 — THE GATE LEARNS SEVERITY (guidance-as-validation, vision §2.0).
    -- Results at sh:Violation — or with no severity, SHACL's default — REFUSE
    -- exactly as before: every pre-existing shape carries no explicit severity,
    -- so nothing weakens (the negative control). Results a shape deliberately
    -- authored at sh:Warning/sh:Info SEAL AND SURFACE: they ride a txn-local
    -- GUC to the reply's `warnings`, so guidance reaches the caller at zero
    -- marginal cost — the validation already ran. "Valid core looks like this;
    -- you get warnings" — and the no-warnings obligation (§2.0a) is the
    -- governed ratchet that turns them into refusals for kernels that adopt it.
    PERFORM set_config('ckp.last_warnings', '', true);
    DECLARE
      v_viol jsonb; v_warn jsonb;
    BEGIN
      SELECT COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IS DISTINCT FROM 'sh:Warning'
                                             AND r->>'resultSeverity' IS DISTINCT FROM 'sh:Info'), '[]'::jsonb),
             COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IN ('sh:Warning','sh:Info')), '[]'::jsonb)
        INTO v_viol, v_warn
        FROM jsonb_array_elements(COALESCE(v_report->'violations', '[]'::jsonb)) r;
      -- a rule about the reason itself still holds, so the record as it was has to be what does not fit
      IF jsonb_array_length(v_viol) > 0 AND v_ends AND ckp._unmet(ARRAY[p_instance_id], v_project, v_comp) <> '{}' THEN v_fits := false;
      ELSIF jsonb_array_length(v_viol) > 0 THEN
        RAISE EXCEPTION 'ckp.seal: payload fails the composed shape gate: %',
          COALESCE(ckp._report_summary(jsonb_build_object('conforms','false','violations',v_viol)), v_viol::text)
          USING DETAIL = jsonb_build_object('pgck', jsonb_build_object('violations', v_viol))::text;
      END IF;
      IF jsonb_array_length(v_warn) > 0 AND v_fits THEN
        PERFORM set_config('ckp.last_warnings', v_warn::text, true);
      END IF;
    END;
    IF NOT v_fits THEN
      v_stamps := (SELECT COALESCE(jsonb_object_agg(b.key, b.value), '{}') FROM jsonb_each(v_before) b
                    WHERE b.key IN (N||'producedBy', N||'createdBy', N||'sealedAtEpoch', N||'conformsToShape', N||'onBehalfOf', N||'session'))
                  || jsonb_strip_nulls(jsonb_build_object(N||'changedBy', NULLIF(v_participant, v_before->>(N||'createdBy'))));
      PERFORM set_config('ckp.unjudged', 'on', true);
    END IF;
  END;

  -- 1b. PROOF OBLIGATIONS (0.4.65, §5b) — the seal's exit, extensible by
  -- agreement. The shape gate above judges FORM; obligations judge whatever the
  -- registered check judges (the debut, digest-match, judges REFERENCE: a cited
  -- surfaceDigest must be one an Epoch sealed). Every ACTIVE obligation this
  -- kernel registered for this exact type runs; one refusal refuses the seal.
  -- Satisfactions become proof rows at step 4b — the agreement leaves a mark on
  -- every fact it guarded, so "which checks did this seal pass" is a read.
  IF v_fits THEN v_oblig := ckp._run_proof_obligations(p_instance_id, v_type, p_body, v_project); END IF;
  IF v_oblig ? 'refused' AND v_ends THEN v_oblig := '{}';   -- 0.6.3: a check that came later does not hold it either
  ELSIF v_oblig ? 'refused' THEN
    RAISE EXCEPTION 'ckp.seal: proof obligation % refused this candidate — %',
      v_oblig->>'refused', v_oblig->>'reason';
  END IF;

  -- 2. MATERIALIZE durable instance.
  --
  -- #59: the stamps join the body BEFORE the digest. Merged last so they win
  -- over anything of the same name (nothing can, after 0b) and so v_sha — and
  -- therefore the HMAC, the ledger, the proof and ckp.verify()'s recompute —
  -- covers the provenance. Before this the attestation said "this body was
  -- sealed"; it now says "by this participant, under this shape, at this epoch".
  p_body := p_body || v_stamps;
  INSERT INTO ckp.instances AS i (id, body, ts_created, ts_updated)
  VALUES (p_instance_id, p_body, COALESCE(v_times[1], v_now), COALESCE(v_times[cardinality(v_times)], v_now))
  ON CONFLICT (id) DO UPDATE SET body = EXCLUDED.body, ts_updated = CASE WHEN v_given IS NULL THEN v_now ELSE i.ts_updated END;

  -- 3. THE PROTOCOL'S OWN LEDGER ENTRY AND PROOFS, judged by the core, then written.
  --
  -- 0.6.0: judged in one go. The law is read anew for each check, so one entry cost as much as
  -- all of them together. When the answer is no they are judged one by one, in this order, and
  -- the refusal names the one that failed.
  -- 0.6.4: and mostly this is done already, with the record, see step 1.
  IF v_entry IS NULL OR NOT v_fits OR jsonb_array_length(COALESCE(v_oblig->'satisfied', '[]')) > 0 THEN
    v_entry := ckp._entry(p_instance_id, p_body, v_identity_key, v_prev, v_now, v_oblig->'satisfied');
    v_held  := false;
  END IF;
  v_ops := ARRAY(SELECT jsonb_array_elements_text(v_entry->'ops'));

  -- 0.6.4: these texts name every type they have, and no rule about types, so nothing follows from them that
  -- would have to be concluded before.
  IF NOT v_held AND NOT (ckp.validate_report(array_to_string(v_ops, E'\n'), v_core)->>'conforms')::boolean THEN
    FOR i IN 1..cardinality(v_ops) LOOP
      IF NOT (ckp.validate_report(v_ops[i], v_core)->>'conforms')::boolean THEN
        RAISE EXCEPTION 'ckp.seal: % (core governance)', v_entry->'says'->>(i - 1);
      END IF;
    END LOOP;
    RAISE EXCEPTION 'ckp.seal: ledger entry and proofs fail the core''s shapes together (core governance)';
  END IF;
  INSERT INTO ckp.ledger(instance_id, body_sha256, sig, prev_seq)
  VALUES (p_instance_id, v_entry->>'sha', v_entry->>'sig', v_prev);
  INSERT INTO ckp.proof(about, method, digest) SELECT p_instance_id, x->>'method', x->>'digest' FROM jsonb_array_elements(v_entry->'proofs') WITH ORDINALITY e(x, place) ORDER BY place;

  -- 5. PROJECT link triples for Task/Goal instances into the project board graph (CKB-5).
  PERFORM ckp.project_links(v_project, p_instance_id, p_body);

  -- 6. PROJECT THE SPINE (0.4.59, pgRDF §4.4): the sealed body — stamps included,
  -- since they merged at step 2 — becomes quads in <project>/instances, so the
  -- fence census and every oracle signal are SPARQL, adoptable by any kernel.
  PERFORM ckp._project_instance_spine(p_instance_id, p_body, v_project);

  -- 7. 0.5.3 — AN ADOPTION TAKES EFFECT AT ONCE. The surface in step 1 was composed before
  -- this record existed, so the new terms were missing from the stored copy. A create that
  -- used them failed and rolled its own recomposition back, so it stayed that way until some
  -- other seal went through. A module that is absent is left for the next seal to refuse.
  -- 0.6.1: in the kernel it names, whichever way that is written and wherever this was said. The
  -- fingerprint is taken here too, and taken later it would be of what the module says by then.
  IF v_type = N||'Supersession' THEN
    -- of several that go together, the last one makes it whole. ckp._enact joins them then.
    IF current_setting('ckp.removing', true) IS DISTINCT FROM 'on' THEN PERFORM ckp._composed_shapes(v_project); END IF;
  ELSIF v_type = N||'Adoption' AND pgrdf.graph_id('urn:ckp:'||ckp._project_of(p_body->>(N||'intoProject'))||'/kernel/ck') IS NOT NULL
        AND EXISTS (SELECT 1 FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } } LIMIT 1', p_body->>(N||'adopts')))) THEN
    PERFORM ckp._composed_shapes(ckp._project_of(p_body->>(N||'intoProject')));
  END IF;

  RETURN v_entry->>'sha';
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.stage_ttl(p_ttl text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_iri       text := 'urn:ckp:stage:'||pg_backend_pid();
  v_scratch   int;
  v_quads     bigint;
  v_forbidden jsonb;
BEGIN
  -- 1. STAGE — parse the caller's TTL via the engine into a scratch graph. Never concatenated
  --    into SQL; a malformed payload fails in the parser, not in our code.
  PERFORM ckp._store_first();
  v_scratch := pgrdf.add_graph(v_iri);   -- get-or-create BY IRI (stable id; no fixed-id collision)
  PERFORM ckp._clear(v_scratch);
  BEGIN
    v_quads := pgrdf.parse_turtle(p_ttl, v_scratch, 'urn:ckp:stage#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM ckp._clear(v_scratch);
    RETURN jsonb_build_object('ok', false, 'error', 'parse_error', 'sqlstate', '42601', 'detail', SQLERRM);
  END;

  -- 2. META-FENCE — admit only ontology-meta predicates (rdf/rdfs/owl/sh). Any other predicate
  --    (instance data uses ckp:* data predicates; foreign triples use other namespaces) is a
  --    fence violation. The caller may EXTEND the type ontology, never inject data.
  SELECT jsonb_agg(DISTINCT j->>'p') INTO v_forbidden
  FROM pgrdf.sparql(format($q$
    SELECT ?p WHERE { GRAPH <%s> { ?s ?p ?o }
      FILTER( !STRSTARTS(STR(?p), "http://www.w3.org/1999/02/22-rdf-syntax-ns#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/2000/01/rdf-schema#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/2002/07/owl#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/ns/shacl#") ) }
  $q$, v_iri)) j;

  PERFORM ckp._clear(v_scratch);

  IF v_forbidden IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'fence_violation', 'sqlstate', '42501',
                              'forbidden_predicates', v_forbidden, 'staged_quads', v_quads);
  END IF;
  RETURN jsonb_build_object('ok', true, 'staged_quads', v_quads, 'fenced', 'ontology-meta-only');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.validate(ttl text, shapes_graph_id integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  scratch_id BIGINT := pgrdf.add_graph('urn:ckp:validate-scratch:'||pg_backend_pid());   -- by its name, see ckp._judge
  report jsonb;
BEGIN
  PERFORM ckp._store_first();
  PERFORM ckp._reap();
  -- Bench-proven form (2026-08-08): the graph
  -- is materialized BEFORE validation. pgrdf.validate does not entail and
  -- entailment is per-graph, so without this the candidate's rdf:type closure
  -- is invisible to targetClass resolution and a malformed entry can conform
  -- vacuously — the PASS-10/PASS-17 failure shape, at the innermost gate.
  PERFORM ckp._clear(scratch_id);
  PERFORM pgrdf.parse_turtle(ttl, scratch_id, 'urn:ckp:scratch#');
  PERFORM pgrdf.materialize(scratch_id);
  report := ckp._validate(scratch_id::int, shapes_graph_id);
  PERFORM ckp._clear(scratch_id);
  RETURN COALESCE((report->>'conforms')::boolean, false);
END;
$function$
;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
