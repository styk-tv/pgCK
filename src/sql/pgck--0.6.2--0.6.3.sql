-- pgck 0.6.2 -> 0.6.3
--
-- Whoever has to agree to a change sees what it does, and a change of a type takes effect as it was
-- said. Everything that was recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;

DROP FUNCTION IF EXISTS ckp._op_to_ttl(jsonb);
DROP FUNCTION IF EXISTS ckp._change_refusal(jsonb, text);


CREATE TABLE IF NOT EXISTS ckp.shown (
  proposal text PRIMARY KEY,
  shows    jsonb NOT NULL,
  base     jsonb
);


INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','proposal.recall',      'input.kernel.pgck.action.proposal.recall',      'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('law_weakened',             '42501', 'a module adds rules. It does not switch off or weaken one of the law, which every kernel shares and which changes with a release of pgCK, and it does not say what the words mean that rules are written in. The reply''s `hint` names the statement'),
  ('modules_missing',          '55000', 'the content of other modules of this kernel is gone too, and one of them is enough to keep it from recording anything. Name all of them: drop_module {adopts: [...]}'),
  ('rules_changed',            '55000', 'what the proposal would change is not what it was when it was proposed, so what was agreed on is not what would happen. Look at it and propose it again'),
  ('invalid_state',              '22023', 'there is no such state. decision.recall takes waiting, settled, replaced, rejected, withdrawn or all, proposal.recall pending, applied, rejected or all')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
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
    prev_seq BIGINT, ts TIMESTAMPTZ NOT NULL DEFAULT now()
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

CREATE OR REPLACE FUNCTION ckp._body_to_ttl(p_body jsonb, p_subj text, p_shapes_graph integer)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT ckp._body_to_ttl(p_body, p_subj, p_shapes_graph, ckp._datatypes_of(ckp._datatypes(p_shapes_graph), p_body->>'type', p_shapes_graph)) $function$
;

CREATE OR REPLACE FUNCTION ckp._datatypes(p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT jsonb_build_object('of', COALESCE(jsonb_object_agg(f.path, f.dt) FILTER (WHERE f.dt IS NOT NULL), '{}'), 'two', COALESCE(jsonb_agg(f.path) FILTER (WHERE f.n > 1), '[]'))
    FROM (SELECT x.path, max(x.dt) AS dt, count(DISTINCT COALESCE(x.dt, '')) AS n
            FROM (SELECT max(o.lexical_value) FILTER (WHERE p.lexical_value = 'http://www.w3.org/ns/shacl#path' AND o.term_type = 1) AS path, max(o.lexical_value) FILTER (WHERE p.lexical_value = 'http://www.w3.org/ns/shacl#datatype') AS dt
                    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
                   WHERE q.graph_id = COALESCE(p_shapes_graph, -1) AND p.lexical_value IN ('http://www.w3.org/ns/shacl#path', 'http://www.w3.org/ns/shacl#datatype') GROUP BY q.subject_id) x
           WHERE x.path IS NOT NULL GROUP BY x.path) f
$function$
;

CREATE OR REPLACE FUNCTION ckp._datatypes_of(p_datatypes jsonb, p_type text, p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_two text[] := ARRAY(SELECT jsonb_array_elements_text(p_datatypes->'two'));
  v_of  jsonb  := COALESCE(p_datatypes->'of', '{}');
  v_own jsonb;
BEGIN
  IF v_two = '{}' OR p_type IS NULL THEN RETURN v_of; END IF;
  WITH RECURSIVE q AS MATERIALIZED (
    SELECT q.subject_id AS s, substring(p.lexical_value from '[^#]*$') AS p, q.object_id AS o, o.term_type AS ot, o.lexical_value AS ov
      FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
     WHERE q.graph_id = COALESCE(p_shapes_graph, -1)
       AND p.lexical_value = ANY (ARRAY(SELECT 'http://www.w3.org/ns/shacl#'||w FROM unnest(ARRAY['targetClass', 'targetSubjectsOf', 'property', 'path', 'datatype', 'node', 'and', 'or', 'xone', 'not']) w)
             || ARRAY['http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest', 'http://www.w3.org/2000/01/rdf-schema#subClassOf'])
  ), up AS (            -- the type, and those above it
    SELECT d.id AS t, 0 AS far FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = p_type AND d.term_type = 1
    UNION SELECT q.o, 1 FROM up JOIN q ON q.s = up.t AND q.p = 'subClassOf' AND q.ot = 1
  ), rule AS (          -- the shapes that judge it, and what they consist of
    SELECT x.s, x.far FROM (SELECT q.s, up.far FROM up JOIN q ON q.o = up.t AND q.p = 'targetClass' UNION SELECT up.t, up.far FROM up UNION SELECT q.s, 2 FROM q WHERE q.p = 'targetSubjectsOf') x
    UNION SELECT q.o, r.far FROM rule r JOIN q ON q.s = r.s AND q.p IN ('node', 'and', 'or', 'xone', 'not', 'first', 'rest')
  ), part AS MATERIALIZED (SELECT q.o AS ps, min(r.far) AS far FROM rule r JOIN q ON q.s = r.s AND q.p = 'property' GROUP BY q.o
  ), said AS MATERIALIZED (SELECT q.s AS ps, max(q.ov) FILTER (WHERE q.p = 'path' AND q.ot = 1) AS path, max(q.ov) FILTER (WHERE q.p = 'datatype') AS dt FROM q WHERE q.p IN ('path', 'datatype') GROUP BY q.s)
  SELECT jsonb_object_agg(y.path, y.dt) INTO v_own FROM (SELECT s.path, (array_agg(s.dt ORDER BY p.far, s.dt DESC) FILTER (WHERE s.dt IS NOT NULL))[1] AS dt
    FROM part p JOIN said s ON s.ps = p.ps WHERE s.path = ANY (v_two) GROUP BY s.path) y;
  RETURN jsonb_strip_nulls(v_of || COALESCE(v_own, '{}'));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._body_to_ttl(p_body jsonb, p_subj text, p_shapes_graph integer, p_datatypes jsonb)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_type text := p_body->>'type';
  v_ttl text; v_key text; v_val jsonb; v_obj text; s text;
  v_dt jsonb := COALESCE(p_datatypes, '{}'); v_d text;
BEGIN
  -- 0.6.0: the names in it are IRIs, or there is no record. Values that are none are texts.
  SELECT x.what||' "'||left(x.said, 80)||'"' INTO s FROM (
      SELECT 0 n, 'the record' what, p_subj said WHERE p_subj ~ '[[:space:][:cntrl:]"<>{}|\\^`]'
      UNION ALL SELECT 1, 'the @id', p_body->>'@id' WHERE p_body->>'@id' ~ '[[:space:][:cntrl:]"<>{}|\\^`]'
      UNION ALL SELECT 2, 'the type', v_type WHERE v_type ~ '[[:space:][:cntrl:]"<>{}|\\^`]'
      UNION ALL SELECT 3, 'the property', k FROM jsonb_object_keys(p_body) k WHERE position(':' in k) > 0 AND NOT ckp._is_iri(k)) x
   ORDER BY x.n LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'ckp.seal: not_an_iri — '||s; END IF;

  v_ttl := '<'||p_subj||'> a <'||COALESCE(v_type,'urn:ckp:Unknown')||'> .'||chr(10);
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(p_body)
  LOOP
    CONTINUE WHEN v_key IN ('type','@id','participant','participant_display_name','participant_email');
    CONTINUE WHEN position(':' in v_key) = 0;
    v_d := v_dt->>v_key;
    IF    jsonb_typeof(v_val) = 'number'  THEN v_obj := v_val::text;
    ELSIF jsonb_typeof(v_val) = 'boolean' THEN v_obj := v_val::text;
    ELSIF jsonb_typeof(v_val) = 'string'  THEN
      s := v_val #>> '{}';
      IF s ~ '^[a-z][a-z0-9+.-]*:' AND ckp._is_iri(s) AND (v_d IS NULL OR v_d = '') THEN
        v_obj := '<'||s||'>';
      ELSE
        v_obj := '"'||replace(replace(replace(replace(s,'\','\\'),'"','\"'),chr(10),'\n'),chr(13),'\r')||'"';
        -- declared datatype wins; xsd:string is the default and needs no tag
        IF v_d IS NOT NULL AND v_d <> 'http://www.w3.org/2001/XMLSchema#string' THEN
          v_obj := v_obj||'^^<'||v_d||'>';
        END IF;
      END IF;
    ELSIF jsonb_typeof(v_val) = 'array' THEN
      -- A multi-valued property emits one triple per element. Without this arm
      -- arrays were silently dropped, so no sealed instance could carry a
      -- repeated property -- which made ckp:Kernel unsealable, since it
      -- requires three organs: germinate refused with hasOrgan MinCount(3)
      -- while the body carried all three. Same value rules as the scalar arm,
      -- applied per element. NOTE this is the 3-arg overload, the one ckp.seal
      -- actually calls; fixing only the 2-arg sibling changes nothing.
      FOR s IN SELECT jsonb_array_elements_text(v_val) LOOP
        IF s ~ '^[a-z][a-z0-9+.-]*:' AND ckp._is_iri(s) AND (v_d IS NULL OR v_d = '') THEN
          v_ttl := v_ttl || '<'||p_subj||'> <'||v_key||'> <'||s||'> .'||chr(10);
        ELSE
          v_obj := '"'||replace(replace(replace(replace(s,'\','\\'),'"','\"'),chr(10),'\n'),chr(13),'\r')||'"';
          IF v_d IS NOT NULL AND v_d <> 'http://www.w3.org/2001/XMLSchema#string' THEN
            v_obj := v_obj||'^^<'||v_d||'>';
          END IF;
          v_ttl := v_ttl || '<'||p_subj||'> <'||v_key||'> '||v_obj||' .'||chr(10);
        END IF;
      END LOOP;
      CONTINUE;
    ELSE CONTINUE;
    END IF;
    v_ttl := v_ttl || '<'||p_subj||'> <'||v_key||'> '||v_obj||' .'||chr(10);
  END LOOP;
  RETURN v_ttl;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._adoption_refusal(p_body jsonb, p_participant text, p_id text DEFAULT NULL, p_op text DEFAULT 'adopt_module')
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_target text := p_body->>(C||'supersedes');
  v_into   text := p_body->>(C||'intoProject');
  v_kernel text := ckp._project_of(v_into);
  v_old    ckp.instances;
  v_found  boolean := false;
  v_no     jsonb;
  v_door   boolean := EXISTS (SELECT 1 FROM ckp.arrivals a WHERE a.participant = p_participant);
  v_loaded bigint;
  v_rule   text;
BEGIN
  IF p_body->>'type' = C||'Supersession' THEN
    IF v_target IS NULL THEN RETURN NULL; END IF;   -- the shape asks for it
    -- every record that answers to the name, not the first one
    FOR v_old IN SELECT * FROM ckp.instances i WHERE i.body->>'@id' = v_target OR i.id = substring(v_target from '^urn:ckp:instance:(.*)$') LOOP
      v_found := true;
      v_no := CASE WHEN v_old.body->>'type' = C||'Adoption' THEN ckp._adoption_refusal(v_old.body, p_participant, v_old.id, 'drop_module')
                   ELSE ckp._record_refusal(v_old.id, v_old.body, p_participant) END;
      IF v_no->>'error' <> 'unknown_kernel' THEN RETURN v_no; END IF;
    END LOOP;
    IF v_found OR NOT v_door THEN RETURN NULL; END IF;
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_instance', 'id', v_target,
      'hint', format('no record is named %s. supersedes takes the @id of the record that is replaced', v_target));
  END IF;
  IF v_into IS NULL THEN RETURN NULL; END IF;       -- the shape asks for it
  IF NOT v_door AND ckp._kernel_owner(v_kernel) IS NULL THEN RETURN NULL; END IF;
  -- one that was loaded, and never made here, is there as well
  v_loaded := pgrdf.graph_id('urn:ckp:'||v_kernel||'/kernel/ck');
  IF v_kernel IS NULL OR (ckp._agreement_rule(v_kernel) IS NULL AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(v_loaded, -1))) THEN
    RETURN jsonb_strip_nulls(jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_kernel', 'kernel', v_kernel,
      'hint', format('intoProject names no kernel that is here: %s. Write urn:ckp:project:<kernel>. A kernel is there once its workspace has connected, or with kernel.germinate', v_into)));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM ckp._voice(p_participant, v_kernel) w WHERE w.role IN ('own-bot', 'person')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_kernel,
      'hint', format('which modules belong to %s is said by that workspace or its person. Ask it to adopt the module, or to replace the adoption', v_kernel));
  END IF;
  -- 0.6.3: whoever may adopt, no module weakens the law, and every rule is about one field
  IF p_op = 'adopt_module' AND NOT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.id = p_id AND i.body->>(C||'adopts') = p_body->>(C||'adopts')) THEN
    v_no := COALESCE(ckp._weakens_law(p_body->>(C||'adopts')), ckp._speaks_ahead(p_body->>(C||'adopts'), v_kernel), ckp._two_paths(p_body->>(C||'adopts'), v_kernel));
    IF v_no IS NOT NULL THEN RETURN v_no; END IF;
  END IF;
  v_rule := ckp._agreement_rule(v_kernel);
  IF NOT v_door OR v_rule IS NULL OR v_rule = 'bot'
     OR (CASE p_op WHEN 'drop_module' THEN NOT EXISTS (SELECT 1 FROM ckp._adoptions(v_kernel) a WHERE a.id = p_id)   -- ended already
                  ELSE EXISTS (SELECT 1 FROM ckp.instances i WHERE i.id = p_id AND i.body->>(C||'sourceDigest') = p_body->>(C||'sourceDigest')) END) THEN
    RETURN NULL;
  END IF;
  RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'needs_agreement', 'kernel', v_kernel, 'agreement', v_rule, 'op', p_op,
    'detail', jsonb_strip_nulls(jsonb_build_object('adopts', p_body->>(C||'adopts'), 'sourceDigest', CASE WHEN p_op = 'adopt_module' THEN p_body->>(C||'sourceDigest') END)),
    'hint', format('%s is a change of the rules of %s, and there %s. Send this op and this detail with kernel.propose_change',
      CASE p_op WHEN 'adopt_module' THEN 'adopting a module' ELSE 'removing a module' END, v_kernel,
      CASE v_rule WHEN 'bot+bot' THEN 'another workspace has to agree' WHEN 'bot+human' THEN 'its person has to agree as well' ELSE 'its person decides' END));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._weakening(p_graph bigint, p_law bigint, p_own bigint DEFAULT NULL)
 RETURNS TABLE(subject bigint, predicate bigint, object bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT q.subject_id, q.predicate_id, q.object_id FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
   WHERE q.graph_id = COALESCE(p_graph, -1) AND q.subject_id IN (SELECT l.subject_id FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_law, -1))
     AND (p.lexical_value IN ('https://conceptkernel.org/ontology/v3.11/core#sharedRecords', 'https://conceptkernel.org/ontology/v3.11/core#allowsTransition')
          OR (p.lexical_value LIKE 'http://www.w3.org/ns/shacl#%' AND substr(p.lexical_value, 28) <> ALL (ARRAY['property', 'node', 'and', 'or', 'xone', 'not', 'sparql', 'class', 'nodeKind',
                                   'targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'targetNode'])))
     AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads l WHERE l.graph_id IN (COALESCE(p_law, -1), COALESCE(p_own, -1)) AND l.subject_id = q.subject_id AND l.predicate_id = q.predicate_id AND l.object_id = q.object_id)
$function$
;

CREATE OR REPLACE FUNCTION ckp._redefining(p_graph bigint, p_law bigint)
 RETURNS TABLE(subject bigint, predicate bigint, object bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET join_collapse_limit TO 8
 SET from_collapse_limit TO 8
AS $function$
  SELECT q.subject_id, q.predicate_id, q.object_id
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
     AND CASE
       WHEN s.term_type = 2 AND q.subject_id IN (SELECT l.subject_id FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_law, -1)) THEN true
       WHEN s.term_type = 1 AND s.lexical_value ~ '^http://www[.]w3[.]org/(ns/shacl|1999/02/22-rdf-syntax-ns|2000/01/rdf-schema|2002/07/owl)#.'
         THEN p.lexical_value NOT IN ('http://www.w3.org/2000/01/rdf-schema#label', 'http://www.w3.org/2000/01/rdf-schema#comment', 'http://www.w3.org/2000/01/rdf-schema#seeAlso', 'http://www.w3.org/2000/01/rdf-schema#isDefinedBy')
              AND NOT (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND o.lexical_value IN ('http://www.w3.org/2002/07/owl#Class', 'http://www.w3.org/2002/07/owl#ObjectProperty', 'http://www.w3.org/2002/07/owl#DatatypeProperty',
                       'http://www.w3.org/2002/07/owl#AnnotationProperty', 'http://www.w3.org/2002/07/owl#NamedIndividual', 'http://www.w3.org/2000/01/rdf-schema#Class', 'http://www.w3.org/2000/01/rdf-schema#Datatype', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#Property'))
       WHEN o.term_type = 1 AND o.lexical_value = 'http://www.w3.org/2002/07/owl#InverseFunctionalProperty' THEN true
       WHEN o.term_type = 1 AND o.lexical_value LIKE 'http://www.w3.org/ns/shacl#_%'
         THEN p.lexical_value NOT LIKE 'http://www.w3.org/ns/shacl#%' AND p.lexical_value NOT IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#type', 'http://www.w3.org/2000/01/rdf-schema#domain', 'http://www.w3.org/2000/01/rdf-schema#range',
                       'http://www.w3.org/2000/01/rdf-schema#subClassOf', 'http://www.w3.org/2000/01/rdf-schema#seeAlso', 'http://www.w3.org/2000/01/rdf-schema#isDefinedBy')
       WHEN p.lexical_value = 'http://www.w3.org/2002/07/owl#sameAs'
         THEN EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_law, -1) AND l.subject_id IN (q.subject_id, q.object_id))
       ELSE false END
     AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_law, -1) AND l.subject_id = q.subject_id AND l.predicate_id = q.predicate_id AND l.object_id = q.object_id)
$function$
;

CREATE OR REPLACE FUNCTION ckp._keep_said(p_graph bigint, p_predicate bigint, p_not_s bigint[] DEFAULT '{}', p_not_o bigint[] DEFAULT '{}')
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_said bigint[] := ARRAY(SELECT ARRAY[q.subject_id, q.object_id] FROM pgrdf._pgrdf_quads q WHERE q.graph_id = p_graph AND q.predicate_id = p_predicate AND NOT q.is_inferred
                              AND NOT EXISTS (SELECT 1 FROM unnest(p_not_s, p_not_o) x(s, o) WHERE x.s = q.subject_id AND x.o = q.object_id));
  v_what text := (SELECT format('?s <%s> ?o', d.lexical_value) FROM pgrdf._pgrdf_dictionary d WHERE d.id = p_predicate);
BEGIN
  PERFORM ckp._unsaid(p_graph, v_what, v_what);
  PERFORM pgrdf.put_quad(v_said[n][1], p_predicate, v_said[n][2], p_graph) FROM generate_series(1, COALESCE(array_length(v_said, 1), 0)) n;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._law_stays_on(p_graph bigint, p_law bigint, p_own bigint, p_concluded boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT w.predicate AS id, array_agg(w.subject) AS s, array_agg(w.object) AS o
             FROM (SELECT * FROM ckp._weakening(p_graph, p_law, p_own) UNION SELECT * FROM ckp._redefining(p_graph, p_law) WHERE NOT p_concluded) w
            WHERE NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_own, -1) AND l.subject_id = w.subject AND l.predicate_id = w.predicate AND l.object_id = w.object) GROUP BY 1 LOOP
    PERFORM ckp._keep_said(p_graph, r.id, r.s, r.o);
  END LOOP;
  -- What makes a rule is said, never concluded. With a property of its own a module could make two values the same,
  -- and then the one of the module stood in the lists of the law.
  FOR r IN SELECT DISTINCT q.predicate_id AS id FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
            WHERE p_concluded AND q.graph_id = p_graph AND q.is_inferred
              AND (p.lexical_value LIKE 'http://www.w3.org/ns/shacl#%' OR p.lexical_value IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest')) LOOP
    PERFORM ckp._keep_said(p_graph, r.id);
  END LOOP;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._short(p_iri text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT n.short||substr(p_iri, length(n.iri) + 1) FROM (VALUES ('sh:', 'http://www.w3.org/ns/shacl#'), ('rdf:', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#'), ('rdfs:', 'http://www.w3.org/2000/01/rdf-schema#'),
           ('owl:', 'http://www.w3.org/2002/07/owl#'), ('ckp:', 'https://conceptkernel.org/ontology/v3.11/core#')) n(short, iri) WHERE starts_with(p_iri, n.iri)), p_iri)
$function$
;

CREATE OR REPLACE FUNCTION ckp._subjects(p_graph bigint, p_begins text)
 RETURNS TABLE(id bigint, name text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT DISTINCT d.id, d.lexical_value FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary d ON d.id = q.subject_id
   WHERE q.graph_id = COALESCE(p_graph, -1) AND d.term_type = 1 AND starts_with(d.lexical_value, p_begins)
$function$
;

CREATE OR REPLACE FUNCTION ckp._speaks_ahead(p_iri text, p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'module_apply_refused', 'module', p_iri, 'shape', s.name,
           'detail', format('%s has no rule %s', p_project, s.name),
           'hint', format('%s says something about %s. Rules of the own types of %s are called like this, and there is no such rule. Take it out of the module, or use a name of your own', p_iri, s.name, p_project))
    FROM ckp._subjects(pgrdf.graph_id(p_iri), format('urn:ckp:%s/shape/', p_project)) s
   WHERE NOT ckp._says_of(pgrdf.graph_id(format('urn:ckp:%s/kernel/ck', p_project)), s.id) ORDER BY s.name LIMIT 1
$function$
;

CREATE OR REPLACE FUNCTION ckp._two_paths(p_iri text, p_project text, p_instead text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_this bigint   := COALESCE(pgrdf.graph_id(p_iri), -1);
  v_all  bigint[] := ARRAY(SELECT DISTINCT COALESCE(pgrdf.graph_id(g), -1) FROM unnest(ARRAY[p_iri, 'urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || ckp._adopted_graphs(p_project)) g WHERE g = p_iri OR g IS DISTINCT FROM p_instead);
  v_path bigint   := COALESCE((SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = 'http://www.w3.org/ns/shacl#path' AND d.term_type = 1), -1);
BEGIN
  RETURN (SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'module_apply_refused', 'module', p_iri, 'shape', x.shape,
                   'detail', format('the rule %s would be about more than one field: %s', x.shape, x.fields),
                   'hint', format('with %s the rule %s has more than one sh:path: %s. A rule is about one field. Give the rule in the module a name of its own. A module that takes the place of another one is proposed with replaces', p_iri, x.shape, x.fields))
            FROM (SELECT CASE WHEN s.term_type = 1 THEN s.lexical_value ELSE '[]' END AS shape, string_agg(DISTINCT w.field, ', ') AS fields
                    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
                         -- a path without a name is known by what is said of it
                         CROSS JOIN LATERAL (SELECT CASE WHEN o.term_type = 1 THEN o.lexical_value ELSE (SELECT '[ '||string_agg(DISTINCT ckp._short(ip.lexical_value)||' '||CASE WHEN io.term_type = 2 THEN '[]' ELSE io.lexical_value END, ' ; ')||' ]'
                           FROM pgrdf._pgrdf_quads i JOIN pgrdf._pgrdf_dictionary ip ON ip.id = i.predicate_id JOIN pgrdf._pgrdf_dictionary io ON io.id = i.object_id WHERE i.graph_id = ANY (v_all) AND i.subject_id = q.object_id) END AS field) w
                   WHERE q.graph_id = ANY (v_all) AND q.predicate_id = v_path AND NOT q.is_inferred
                     AND q.subject_id IN (SELECT m.subject_id FROM pgrdf._pgrdf_quads m WHERE m.graph_id = v_this AND m.predicate_id = v_path)
                   GROUP BY q.subject_id, s.term_type, s.lexical_value HAVING count(DISTINCT w.field) > 1
                   ORDER BY 1 LIMIT 1) x);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._says_of(p_graph bigint, p_subject bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_graph, -1) AND q.subject_id = p_subject)
$function$
;

CREATE OR REPLACE FUNCTION ckp._weakens_law(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'law_weakened', 'module', p_iri, 'shape', x.s,
           'hint', CASE
             WHEN x.part THEN format('%s says something about a part of a rule of the law that has no name of its own: %s %s. A name that begins with _: stands for the same thing in every file, so this would change the rule for every kernel. Take it out of the module, and write [ ] or a name of your own', p_iri, ckp._short(x.p), ckp._short(x.o))
             WHEN x.p LIKE '%#sharedRecords' THEN format('%s says that everybody may change the records of %s. That is a type of the law, and only the law or the kernel itself says that of it. Take this statement out of the module', p_iri, ckp._short(x.s))
             WHEN x.p LIKE '%#allowsTransition' THEN format('%s says which state of %s leads where. That is a type of the law, and only the law or the kernel itself says that of it. Take this statement out of the module', p_iri, ckp._short(x.s))
             WHEN x.kind = 1 THEN format('%s says %s about %s. That is a rule of the law, which every kernel shares. A module can add to it with sh:property, but not change it or switch it off. Take this statement out of the module, and give a type of your own the rules you need', p_iri, ckp._short(x.p), ckp._short(x.s))
             WHEN x.o LIKE '%#InverseFunctionalProperty' THEN format('%s says that %s is an owl:InverseFunctionalProperty. The engine then takes everything that has this property for one and the same thing, whatever the value is (pgRDF#203). Take this statement out of the module until that is mended', p_iri, ckp._short(x.s))
             ELSE format('%s says: %s %s %s. All rules are written in these words or belong to the law, and with a statement about them a module could change every rule. Take it out of the module, and use a name of your own', p_iri, ckp._short(x.s), ckp._short(x.p), ckp._short(x.o)) END)
    FROM (SELECT w.kind, CASE WHEN s.term_type = 1 THEN s.lexical_value ELSE '[]' END AS s, p.lexical_value AS p, CASE WHEN o.term_type = 2 THEN '[]' ELSE left(o.lexical_value, 200) END AS o,
                 s.term_type = 2 AND ckp._says_of(pgrdf.graph_id('urn:ckp:core'), w.subject) AS part
            FROM (SELECT 1 AS kind, w.* FROM ckp._weakening(pgrdf.graph_id(p_iri), pgrdf.graph_id('urn:ckp:core')) w
                  UNION ALL SELECT 2, w.* FROM ckp._redefining(pgrdf.graph_id(p_iri), pgrdf.graph_id('urn:ckp:core')) w) w
                 JOIN pgrdf._pgrdf_dictionary s ON s.id = w.subject JOIN pgrdf._pgrdf_dictionary p ON p.id = w.predicate JOIN pgrdf._pgrdf_dictionary o ON o.id = w.object) x
   ORDER BY x.kind, x.s = '[]', x.s, x.p, x.o LIMIT 1
$function$
;

CREATE OR REPLACE FUNCTION ckp._composed_shapes(p_project text, p_exclude text DEFAULT NULL)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_core int; v_kernel int; v_comp int; v_mod int;
  v_iri  text;
  v_id   text;
  v_cnt  int;
  -- 0.6.2: what judges a removal is joined in a place of its own. The stored rules of a kernel are read
  -- by everything that has to know a field or a type, and they were left without the modules.
  v_self text := format('urn:ckp:%s/shapes/%s', p_project, CASE WHEN p_exclude IS NULL THEN 'composed' ELSE 'removal' END);
  v_key  text := p_project||CASE WHEN p_exclude IS NULL THEN '' ELSE '/removal' END;
  v_mods text[];   -- the modules that belong to it
  v_ids  text[];   -- and the adoption that counts for each
  v_from text;     -- what the parts say
BEGIN
  -- 0.4.79 -- CORE-ONLY IS A REAL STATE. Composition is the act of unioning a
  -- kernel's own graph and its sealed Adoptions INTO core. With no kernel there
  -- is nothing to union, so the surface simply IS core -- returned directly
  -- rather than copied into an invented urn:ckp:<somebody>/shapes/composed.
  -- Reads and validation work here; sealing refuses in _derived_stamps.
  IF p_project IS NULL OR btrim(p_project) = '' THEN
    RETURN pgrdf.add_graph('urn:ckp:core');
  END IF;
  PERFORM ckp._store_first();
  -- Made once, and again when a part or the result says something else than it did then.
  SELECT COALESCE(array_agg(m.module ORDER BY m.place), '{}'), COALESCE(array_agg(m.adoption ORDER BY m.place), '{}') INTO v_mods, v_ids
    FROM ckp._modules(p_project) m WHERE p_exclude IS NULL OR (p_exclude <> '*' AND m.module <> p_exclude);   -- '*': the law and the kernel's own rules only
  v_kernel := pgrdf.graph_id(format('urn:ckp:%s/kernel/ck', p_project));
  -- 0.6.1 — a kernel with no rules of its own and no module is judged by the law, and a question
  -- about it makes no graph. It made two, and the name was in the list of kernels from then on.
  IF v_kernel IS NULL AND cardinality(v_mods) = 0 AND pgrdf.graph_id(v_self) IS NULL THEN
    RETURN pgrdf.graph_id('urn:ckp:core');
  END IF;
  v_from := ckp._graph_marks(ARRAY['urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || v_mods)||E'\n'||array_to_string(v_ids, ' ');
  SELECT g.graph_id INTO v_comp FROM ckp.composed c JOIN pgrdf._pgrdf_graphs g ON g.iri = v_self
   WHERE c.project = v_key AND c.made_of = v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]);
  IF FOUND THEN RETURN v_comp; END IF;
  v_core   := pgrdf.add_graph('urn:ckp:core');
  v_comp   := pgrdf.add_graph(v_self);
  PERFORM pgrdf.clear_graph(v_comp);
  PERFORM pgrdf.copy_graph(v_core,   v_comp);
  IF v_kernel IS NOT NULL THEN PERFORM pgrdf.copy_graph(v_kernel, v_comp); END IF;
  -- A2: every graph a sealed unsuperseded Adoption names joins the surface.
  -- Module-IRI-is-graph-IRI: the adopts value IS the graph. Fail CLOSED on a
  -- dangling or empty reference — a vanished module silently narrowing the
  -- gate is un-enforcement nobody would see.
  FOREACH v_iri IN ARRAY v_mods LOOP
    -- 0.4.73 — THE CURE IS EXEMPT FROM THE POISON IT REMOVES. p_exclude names
    -- the ONE graph a core#Supersession being sealed right now is about to
    -- un-adopt (derived by ckp.seal from the candidate itself, never caller-
    -- supplied). Without this, a dangling adoption DEADLOCKS its project: every
    -- seal composes, composition raises on the dangling graph, and the raise's
    -- own remedy — "seal a Supersession" — is itself a seal. Measured live:
    -- ontosys, poisoned within hours of germinating, could not reach its cure;
    -- s68's victim project proves both halves. The exclusion is content-honest:
    -- skipping a graph the Supersession removes narrows nothing the resulting
    -- surface should still carry — and for the dangling case the graph is
    -- empty anyway. Fail-closed stands for every other seal.
    -- (0.6.0: it is taken out of v_mods above.)
    v_mod := pgrdf.graph_id(v_iri);
    SELECT count(*) INTO v_cnt
      FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } } LIMIT 1', v_iri));
    IF v_mod IS NULL OR v_cnt = 0 THEN
      RAISE EXCEPTION 'ckp._composed_shapes: adopted module graph % is absent or empty — a sealed Adoption names it, so composing without it would silently narrow the enforcement surface. Load the module graph or seal a Supersession (the Supersession seal itself is exempt from this check for the graph it removes).', v_iri;
    END IF;
    -- 0.4.61: pin the graph's canonical digest at FIRST composition. Verification
    -- happens in adoption.check / the oracle, never here — B4's rule: a report
    -- may be wrong cheaply, a gate may not, and a false drift-positive in the
    -- hot path would refuse every seal for the project. Detection, declared.
    -- 0.4.67: the pin carries BOTH planes plus the structural counts. The copy
    -- digest detects in-store drift; the structural digest is what a party on
    -- ANOTHER store verifies against (three loads of one module share it); the
    -- counts (NodeShapes/properties/asserted) are the blank-node-immune third
    -- instrument — the 27+11+4=42 arithmetic, per module.
    -- 0.4.68: pin counts are ASSERTED-ONLY, distinct, and use the two named
    -- methods (F3): nodeshapes = asserted sh:NodeShape typing (11 wave, 4
    -- lexicon); properties = declared vocabulary properties (33, 17) — the
    -- fleet's 27+11+4 / 80+33+17 arithmetic, per module. The first cut read
    -- sh:path rows through SPARQL, which counts the inferred closure too.
    --
    -- 0.4.69 — DIGESTS AT THE DOOR, NEVER IN THE LOOP. This runs on EVERY seal
    -- (ckp.seal composes the surface it judges against), and ON CONFLICT DO
    -- NOTHING evaluates the VALUES first — so 0.4.67 silently computed both
    -- digests and two counts of every adopted module per seal and threw them
    -- away. The fleet's boundary rule ("if anyone proposes a fingerprint
    -- inside a hot step, that's the smell — admission happens once") caught
    -- its second defect in two days, this one in pgck's own day-old code. The
    -- pin is trust-on-FIRST-sight by definition: compute only when absent.
    -- (0.6.1: at the first sight of each adoption, not of the module.)
    v_id := v_ids[array_position(v_mods, v_iri)];
    IF EXISTS (SELECT 1 FROM ckp.adoption_pins ap WHERE ap.adoption = v_id) THEN
      PERFORM pgrdf.copy_graph(v_mod, v_comp);
      CONTINUE;
    END IF;
    -- 0.4.94 (D-1): every plane stored WITH its method, plus the canonical
    -- plane, which is the only one two parties can compare. The copy plane is
    -- retained because bench-local drift detection is a real job — it is simply
    -- not the job its column name implied.
    INSERT INTO ckp.adoption_pins(adoption, graph_iri, graph_digest, structural_digest,
                                  canonical_digest, methods, types, rules, nodeshapes, properties, asserted)
    VALUES (v_id, v_iri, ckp._surface_digest(v_mod), ckp._structural_digest(v_mod),
      CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
           THEN pgrdf.graph_digest(v_mod) ELSE NULL END,
      jsonb_build_object(
        'graph_digest',     'ckp-copy-sha256',
        'structural_digest','pgrdf-fd1-sha256',
        'canonical_digest', CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
                                 THEN 'rdfc-1.0-sha256' ELSE NULL END),
      ckp._types_in(v_mod), ckp._book(v_mod),
      (SELECT count(DISTINCT q4.subject_id) FROM pgrdf._pgrdf_quads q4
         JOIN pgrdf._pgrdf_dictionary p4 ON p4.id = q4.predicate_id
         JOIN pgrdf._pgrdf_dictionary o4 ON o4.id = q4.object_id
        WHERE q4.graph_id = v_mod AND NOT q4.is_inferred
          AND p4.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
          AND o4.lexical_value = 'http://www.w3.org/ns/shacl#NodeShape'),
      (SELECT count(DISTINCT q6.subject_id) FROM pgrdf._pgrdf_quads q6
         JOIN pgrdf._pgrdf_dictionary p6 ON p6.id = q6.predicate_id
         JOIN pgrdf._pgrdf_dictionary o6 ON o6.id = q6.object_id
        WHERE q6.graph_id = v_mod AND NOT q6.is_inferred
          AND p6.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
          AND o6.lexical_value IN ('http://www.w3.org/2002/07/owl#DatatypeProperty',
                                   'http://www.w3.org/2002/07/owl#ObjectProperty',
                                   'http://www.w3.org/2002/07/owl#AnnotationProperty',
                                   'http://www.w3.org/1999/02/22-rdf-syntax-ns#Property')),
      (SELECT count(*) FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_mod AND NOT q.is_inferred))
    ON CONFLICT (adoption) DO NOTHING;
    PERFORM pgrdf.copy_graph(v_mod, v_comp);
  END LOOP;
  -- 0.6.3 — THE LAW STAYS ON. A module could switch off a rule of it, or make it a warning, and one
  -- that was adopted could learn to do so later. Whoever says that about a shape of the law, it stays out.
  PERFORM ckp._law_stays_on(v_comp, v_core, v_kernel, false);
  -- Entailment is per-graph and pgrdf.validate does not entail, so the closure
  -- is computed HERE, once, rather than depended on at validate time.
  PERFORM pgrdf.materialize(v_comp);
  PERFORM ckp._law_stays_on(v_comp, v_core, v_kernel, true);
  -- What the parts said BEFORE they were copied. If one of them grew meanwhile, this is no longer
  -- true, and the next call joins them again.
  INSERT INTO ckp.composed AS c (project, made_of) VALUES (v_key, v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]))
  ON CONFLICT (project) DO UPDATE SET made_of = EXCLUDED.made_of;
  RETURN v_comp;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._own_fields(p_type text, p_graph bigint)
 RETURNS TABLE(shape bigint, field bigint, name text, path text, datatype text, others boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  WITH q AS MATERIALIZED (
    SELECT q.subject_id AS s, s.lexical_value AS sv, substring(p.lexical_value from '[^#]*$') AS p, q.object_id AS o, o.term_type AS ot, o.lexical_value AS ov
      FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id
     WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
       AND p.lexical_value = ANY (ARRAY(SELECT 'http://www.w3.org/ns/shacl#'||w FROM unnest(ARRAY['targetClass', 'property', 'path', 'datatype']) w))
  ), mine AS (SELECT s FROM q WHERE p = 'targetClass' AND ov = p_type UNION SELECT s FROM q WHERE p = 'property' AND sv = p_type)
  SELECT m.s, f.o, CASE WHEN f.ot = 1 THEN f.ov END, (SELECT h.ov FROM q h WHERE h.s = f.o AND h.p = 'path' AND h.ot = 1 LIMIT 1), (SELECT d.ov FROM q d WHERE d.s = f.o AND d.p = 'datatype' LIMIT 1),
         EXISTS (SELECT 1 FROM q x WHERE x.s = m.s AND x.p = 'targetClass' AND x.ov <> p_type) OR EXISTS (SELECT 1 FROM q x WHERE x.o = f.o AND x.p = 'property' AND x.s NOT IN (SELECT s FROM mine))
    FROM mine m LEFT JOIN q f ON f.s = m.s AND f.p = 'property'
$function$
;

CREATE OR REPLACE FUNCTION ckp._own_closed(p_type text, p_graph bigint)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  WITH RECURSIVE own AS MATERIALIZED (SELECT DISTINCT f.shape FROM ckp._own_fields(p_type, p_graph) f),
  q AS MATERIALIZED (
    SELECT q.subject_id AS s, substring(p.lexical_value from '[^#]*$') AS p, q.object_id AS o, o.lexical_value AS ov FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
     WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred AND p.lexical_value IN ('http://www.w3.org/ns/shacl#closed', 'http://www.w3.org/ns/shacl#ignoredProperties',
           'http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest')
  ), l AS (SELECT q.o AS at, 1 AS n FROM q JOIN own ON own.shape = q.s WHERE q.p = 'ignoredProperties' UNION ALL SELECT r.o, l.n + 1 FROM l JOIN q r ON r.s = l.at AND r.p = 'rest' WHERE l.n < 1000)
  SELECT CASE WHEN EXISTS (SELECT 1 FROM q JOIN own ON own.shape = q.s WHERE q.p = 'closed' AND q.ov = 'true')
              THEN ARRAY(SELECT DISTINCT f.ov FROM l JOIN q f ON f.s = l.at AND f.p = 'first' ORDER BY 1) END
$function$
;

CREATE OR REPLACE FUNCTION ckp._detail_refusal(p_op text, p_detail jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  FIELD text[] := ARRAY['path', 'label', 'minCount', 'maxCount', 'datatype', 'nodeKind', 'in', 'pattern', 'minLength', 'message', 'severity'];
  v_all text[] := CASE p_op WHEN 'add_class' THEN ARRAY['class', 'targetClass', 'label', 'comment', 'shared', 'closed', 'ignoredProperties', 'properties']
                            WHEN 'add_property' THEN 'targetClass'::text || FIELD WHEN 'set_transition_map' THEN ARRAY['targetClass', 'map'] END;
  v_key text;
  v_one jsonb;
BEGIN
  IF v_all IS NULL OR jsonb_typeof(p_detail) <> 'object' THEN RETURN NULL; END IF;
  IF NOT p_detail ? 'targetClass' AND NOT (p_op = 'add_class' AND p_detail ? 'class') THEN RETURN NULL; END IF;   -- what is missing is said first
  SELECT k INTO v_key FROM jsonb_object_keys(p_detail) k WHERE k <> ALL (v_all) ORDER BY 1 LIMIT 1;
  IF v_key IS NULL AND p_op = 'add_class' AND jsonb_typeof(p_detail->'properties') = 'array' THEN
    FOR v_one IN SELECT jsonb_array_elements(p_detail->'properties') LOOP
      CONTINUE WHEN jsonb_typeof(v_one) <> 'object';
      SELECT k INTO v_key FROM jsonb_object_keys(v_one) k WHERE k <> ALL (FIELD) ORDER BY 1 LIMIT 1;
      IF v_key IS NOT NULL THEN v_all := FIELD; EXIT; END IF;
    END LOOP;
  END IF;
  IF v_key IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_param', 'op', p_op, 'param', v_key, 'allowed', to_jsonb(v_all),
    'hint', format('%s knows no %s, so it would have no effect. It takes: %s', CASE WHEN v_all = FIELD THEN 'a field' ELSE p_op END, v_key, array_to_string(v_all, ', ')));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._field_ttl(p_say text, p_field jsonb, p_node text, p_new boolean, p_datatype text)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  SH       text  := 'http://www.w3.org/ns/shacl#';
  v_says   text  := '';
  v_more   text  := '';
  v_dt     text  := CASE WHEN p_field ? 'datatype' THEN p_field->>'datatype' ELSE p_datatype END;
  v_values jsonb := p_field->'in';
  v_word   text;
  v_said   text;
  v_n      int;
BEGIN
  FOREACH v_word IN ARRAY ARRAY['minCount', 'maxCount', 'minLength'] LOOP
    v_said := p_field->>v_word;
    IF v_said IS NULL THEN
      IF v_word = 'minCount' AND p_new AND NOT p_field ? v_word THEN v_says := v_says||' ; sh:minCount 1'; END IF;
      CONTINUE;
    END IF;
    IF v_said !~ '^[0-9]{1,9}$' THEN RAISE EXCEPTION '% % must be an integer, got %', p_say, v_word, v_said; END IF;
    v_says := v_says||format(' ; sh:%s %s', v_word, v_said::int);
  END LOOP;
  IF (p_field->>'minCount')::int > (p_field->>'maxCount')::int THEN
    RAISE EXCEPTION '% minCount is more than maxCount, so no record could meet it', p_say; END IF;
  IF p_field->>'datatype' IS NOT NULL THEN
    IF p_field->>'datatype' !~ '^[A-Za-z][A-Za-z0-9+.-]*:[A-Za-z0-9+.:#/_-]+$' THEN RAISE EXCEPTION '% datatype must be an IRI, got %', p_say, p_field->>'datatype'; END IF;
    v_says := v_says||' ; sh:datatype <'||(p_field->>'datatype')||'>';
  END IF;
  v_said := replace(p_field->>'nodeKind', SH, '');
  IF v_said IS NOT NULL THEN
    IF v_said NOT IN ('IRI', 'Literal') THEN RAISE EXCEPTION '% nodeKind is IRI or Literal, got %', p_say, v_said; END IF;
    v_says := v_says||' ; sh:nodeKind sh:'||v_said;
  END IF;
  FOREACH v_word IN ARRAY ARRAY['label', 'pattern', 'message'] LOOP
    CONTINUE WHEN COALESCE(jsonb_typeof(p_field->v_word), 'null') = 'null';
    IF jsonb_typeof(p_field->v_word) <> 'string' OR btrim(p_field->>v_word) = '' THEN RAISE EXCEPTION '% % is a text, or left out', p_say, v_word; END IF;
    v_says := v_says||format(' ; sh:%s %s', CASE v_word WHEN 'label' THEN 'name' ELSE v_word END, ckp._ttl_string(p_field->>v_word));
  END LOOP;
  v_said := lower(replace(p_field->>'severity', SH, ''));
  IF v_said IS NOT NULL THEN
    IF v_said NOT IN ('violation', 'warning', 'info') THEN RAISE EXCEPTION '% severity is violation, warning or info, got %', p_say, p_field->>'severity'; END IF;
    IF v_said <> 'violation' THEN v_says := v_says||' ; sh:severity sh:'||initcap(v_said); END IF;
  END IF;
  IF COALESCE(jsonb_typeof(v_values), 'null') <> 'null' THEN
    IF jsonb_typeof(v_values) <> 'array' OR jsonb_array_length(v_values) NOT BETWEEN 1 AND 200 OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_values) e WHERE jsonb_typeof(e) NOT IN ('string', 'number', 'boolean')) THEN
      RAISE EXCEPTION '% in is a list of 1 to 200 values', p_say; END IF;
    -- the parts of the list have names, so that the same list twice is the same list
    v_n := jsonb_array_length(v_values);
    v_says := v_says||format(' ; sh:in <%s/in/1>', p_node);
    -- each value the way ckp._body_to_ttl writes it for a record
    SELECT string_agg(format('<%s/in/%s> rdf:first %s ; rdf:rest %s .', p_node, x.n, CASE WHEN jsonb_typeof(x.v) <> 'string' THEN x.v::text
               WHEN COALESCE(v_dt, '') = '' AND x.v #>> '{}' ~ '^[a-z][a-z0-9+.-]*:' AND ckp._is_iri(x.v #>> '{}') THEN '<'||(x.v #>> '{}')||'>'
               ELSE ckp._ttl_string(x.v #>> '{}')||CASE WHEN COALESCE(v_dt, '') IN ('', 'http://www.w3.org/2001/XMLSchema#string') THEN '' ELSE '^^<'||v_dt||'>' END END,
             CASE WHEN x.n = v_n THEN 'rdf:nil' ELSE format('<%s/in/%s>', p_node, x.n + 1) END), chr(10)) INTO v_more
      FROM jsonb_array_elements(v_values) WITH ORDINALITY x(v, n);
  END IF;
  RETURN v_says||' .'||chr(10)||v_more||chr(10);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._op_to_ttl(p_prop jsonb, p_graph bigint DEFAULT NULL)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C          text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_iri_re   text := '^[A-Za-z][A-Za-z0-9+.-]*:[A-Za-z0-9+.:#/_-]+$';
  v_state_re text := '^[A-Za-z][A-Za-z0-9_-]*$';            -- state names (no quote/space)
  v_op       text := p_prop->>(C||'proposalOp');
  v_detail   jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  -- the kernel whose rules change, from the sealed proposal and never from a field of the caller
  v_seg      text := COALESCE(substring(p_prop->>(C||'about') from '^urn:ckp:([^/:]+)/kernel'), substring(p_prop->>(C||'producedBy') from '^urn:ckp:([^/]+)/kernel'));
  v_class    text;
  v_path     text;
  v_fields   jsonb := '[]';
  v_field    jsonb;
  v_own      jsonb := '[]';
  v_known    jsonb;          -- what is there already for a field
  v_shape    text;
  v_node     text;
  v_say      text := v_op||': property';
  v_ttl      text := '@prefix sh: <http://www.w3.org/ns/shacl#> .'||chr(10)||'@prefix owl: <http://www.w3.org/2002/07/owl#> .'||chr(10)||'@prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> .'||chr(10);
  v_word     text;
  v_passes   text[];         -- what a closed type lets pass, as it is
  v_closed   boolean;
  v_closes   boolean;        -- this change says anew what it lets pass
  v_seen     text[] := '{}';
  v_map      jsonb;
  v_from     text;
  v_to       text;
BEGIN
  IF v_op IS NULL OR v_op NOT IN ('add_class', 'add_property', 'set_transition_map') THEN RETURN NULL; END IF;
  v_class := CASE v_op WHEN 'add_class' THEN COALESCE(v_detail->>'class', v_detail->>'targetClass', p_prop->>(C||'about')) ELSE v_detail->>'targetClass' END;
  -- 0.5.3: `about` is the kernel in most proposals, so a misspelled field declared the
  -- kernel itself as a class and answered "applied".
  IF v_op = 'add_class' AND (v_class IS NULL OR v_class ~ '^urn:ckp:[^/]+/kernel(/ck)?$') THEN
    RAISE EXCEPTION 'add_class: detail.class is required and names the new class'; END IF;
  IF v_class IS NULL OR v_class !~ v_iri_re THEN
    RAISE EXCEPTION '%: % must be an IRI, got %', v_op, CASE v_op WHEN 'add_class' THEN 'class' ELSE 'targetClass' END, v_class; END IF;
  IF v_seg IS NULL THEN
    RAISE EXCEPTION '%: cannot derive the project segment from the proposal''s producedBy — a shape must be NAMED into a kernel graph, never anonymous', v_op; END IF;
  v_shape := format('urn:ckp:%s/shape/%s--%s', v_seg, ckp._slug(regexp_replace(v_class, '^.*[/#:]', '')), left(md5(v_class), 8));

  IF v_op = 'set_transition_map' THEN
    v_map := v_detail->'map';
    IF v_map IS NULL OR jsonb_typeof(v_map) <> 'object' THEN
      RAISE EXCEPTION 'set_transition_map: map must be an object {from:[to,…]}'; END IF;
    IF v_map = '{}' THEN RAISE EXCEPTION 'set_transition_map: map names no state, so it would change nothing'; END IF;
    FOR v_from IN SELECT jsonb_object_keys(v_map) LOOP
      IF v_from !~ v_state_re THEN RAISE EXCEPTION 'set_transition_map: bad from-state %', v_from; END IF;
      IF jsonb_typeof(v_map->v_from) <> 'array' THEN
        RAISE EXCEPTION 'set_transition_map: map[%] must be an array of to-states', v_from; END IF;
      -- a state that leads nowhere is said too. Without it the type has no map, and the one for all types counts.
      v_ttl := v_ttl||format('<%1$s> <%2$sallowsTransition> <%3$s/state/%4$s> . <%3$s/state/%4$s> <%2$sfromState> "%4$s" .', v_class, C, v_shape, v_from)||chr(10);
      FOR v_to IN SELECT jsonb_array_elements_text(v_map->v_from) LOOP
        IF v_to !~ v_state_re THEN RAISE EXCEPTION 'set_transition_map: bad to-state %', v_to; END IF;
        v_ttl := v_ttl||format('<%s/state/%s> <%stoState> "%s" .', v_shape, v_from, C, v_to)||chr(10);
      END LOOP;
    END LOOP;
    RETURN v_ttl;
  END IF;

  IF v_op = 'add_class' THEN
    v_ttl := v_ttl||'<'||v_class||'> a owl:Class .'||chr(10);
    -- 0.5.6: every workspace may update its records, not only the one that made them
    IF v_detail->>'shared' = 'true' THEN
      v_ttl := v_ttl||'<'||v_class||'> <'||C||'sharedRecords> true .'||chr(10);
    ELSIF v_detail->>'shared' IS NOT NULL THEN
      RAISE EXCEPTION 'add_class: shared can only be true. Without it the records of a type are changed by the workspace that made them'; END IF;
    -- 0.6.2: the name and the description were kept in the proposal and never reached the type
    FOREACH v_word IN ARRAY ARRAY['label', 'comment'] LOOP
      CONTINUE WHEN COALESCE(jsonb_typeof(v_detail->v_word), 'null') = 'null';
      IF jsonb_typeof(v_detail->v_word) <> 'string' OR btrim(v_detail->>v_word) = '' THEN
        RAISE EXCEPTION 'add_class: % is a text, or left out', v_word; END IF;
      v_ttl := v_ttl||format('<%s> <http://www.w3.org/2000/01/rdf-schema#%s> %s .', v_class, v_word, ckp._ttl_string(v_detail->>v_word))||chr(10);
    END LOOP;
    IF COALESCE(jsonb_typeof(v_detail->'properties'), 'null') NOT IN ('null', 'array') THEN RAISE EXCEPTION 'add_class: properties is a list of fields'; END IF;
    IF jsonb_typeof(v_detail->'properties') = 'array' THEN v_fields := v_detail->'properties'; END IF;
    IF COALESCE(v_detail->>'closed', 'false') NOT IN ('true', 'false') THEN RAISE EXCEPTION 'add_class: closed is true or false, got %', v_detail->>'closed'; END IF;
  ELSE
    v_fields := jsonb_build_array(v_detail - 'targetClass');
    v_say    := 'add_property:';
  END IF;

  IF p_graph IS NOT NULL THEN
    SELECT COALESCE(jsonb_agg(to_jsonb(f)), '[]') INTO v_own FROM ckp._own_fields(v_class, p_graph) f;
    v_passes := ckp._own_closed(v_class, p_graph);
  END IF;
  -- a closed type refuses every field it does not name, so a new one is let in with it
  v_closed := CASE WHEN v_detail ? 'closed' THEN COALESCE((v_detail->>'closed')::boolean, false) ELSE v_passes IS NOT NULL END;

  FOR v_field IN SELECT jsonb_array_elements(v_fields) LOOP
    v_path := v_field->>'path';
    IF v_path IS NULL OR v_path !~ v_iri_re THEN
      RAISE EXCEPTION '% path must be an IRI, got %', v_say, v_path; END IF;
    IF v_path = ANY (v_seen) THEN RAISE EXCEPTION '% path % is there twice', v_say, v_path; END IF;
    v_seen  := v_seen || v_path;
    v_known := (SELECT jsonb_build_object('name', min(f->>'name'), 'datatype', min(f->>'datatype'), 'others', bool_or((f->>'others')::boolean)) FROM jsonb_array_elements(v_own) f WHERE f->>'path' = v_path HAVING count(*) > 0);
    IF v_known->>'others' = 'true' THEN
      RAISE EXCEPTION '% % is written in a rule that serves other types too, by hand. It is changed where it is written', v_say, v_path; END IF;
    v_node := COALESCE(v_known->>'name', v_shape||'/p'||left(md5(v_path), 8));
    IF v_known->>'name' IS NULL THEN v_ttl := v_ttl||'<'||v_shape||'> sh:property <'||v_node||'> .'||chr(10); END IF;
    v_ttl := v_ttl||'<'||v_node||'> sh:path <'||v_path||'>'||ckp._field_ttl(v_say, v_field, v_node, v_known IS NULL, v_known->>'datatype');
  END LOOP;

  -- 0.4.71 — A CLOSED TYPE takes only the fields it names. What the door itself puts on every record passes
  -- as well, or it would refuse everything. More of that is named in ignoredProperties.
  IF COALESCE(jsonb_typeof(v_detail->'ignoredProperties'), 'null') <> 'null' THEN
    IF jsonb_typeof(v_detail->'ignoredProperties') <> 'array' THEN RAISE EXCEPTION 'add_class: ignoredProperties is a list of IRIs'; END IF;
    FOR v_path IN SELECT jsonb_array_elements_text(v_detail->'ignoredProperties') LOOP
      IF v_path IS NULL OR v_path !~ v_iri_re THEN
        RAISE EXCEPTION 'add_class: ignoredProperties entry must be an IRI, got %', v_path; END IF;
    END LOOP;
    IF NOT v_closed AND jsonb_array_length(v_detail->'ignoredProperties') > 0 THEN RAISE EXCEPTION 'add_class: ignoredProperties says something only for a closed type'; END IF;
  END IF;
  v_closes := v_detail ? 'closed' OR v_detail ? 'ignoredProperties' OR cardinality(v_seen) > 0;
  IF v_closes AND (v_closed OR v_passes IS NOT NULL) AND EXISTS (SELECT 1 FROM jsonb_array_elements(v_own) f WHERE f->>'others' = 'true') THEN
    RAISE EXCEPTION '%: % is closed by a rule that serves other types too, by hand. It is changed where it is written', v_op, v_class; END IF;
  IF v_closed AND v_closes THEN
    -- every field it has is one of its own shape
    SELECT v_ttl||COALESCE(string_agg('<'||v_shape||'> sh:property <'||n.name||'> .'||chr(10), '' ORDER BY n.name), '') INTO v_ttl FROM (SELECT DISTINCT f->>'name' AS name FROM jsonb_array_elements(v_own) f WHERE f->>'name' IS NOT NULL) n;
    v_passes := ARRAY(
      SELECT 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' UNION SELECT C||w FROM unnest(ARRAY['createdBy', 'producedBy', 'sealedAtEpoch', 'conformsToShape', 'participant', 'onBehalfOf', 'session', 'changedBy']) w
      UNION SELECT 'urn:ckp:board/created_at' UNION SELECT 'urn:ckp:board/created_by'
      UNION SELECT unnest(CASE WHEN v_detail ? 'ignoredProperties' THEN ARRAY(SELECT jsonb_array_elements_text(NULLIF(v_detail->'ignoredProperties', 'null'))) ELSE v_passes END)
      UNION SELECT f->>'path' FROM jsonb_array_elements(v_own) f WHERE f->>'name' IS NULL AND f->>'path' IS NOT NULL ORDER BY 1);
    v_ttl := v_ttl||format('<%1$s> sh:closed true ; sh:ignoredProperties <%1$s/passes/1> .', v_shape)||chr(10)
      ||(SELECT string_agg(format('<%s/passes/%s> rdf:first <%s> ; rdf:rest %s .', v_shape, x.n, x.iri, CASE WHEN x.n = cardinality(v_passes) THEN 'rdf:nil' ELSE format('<%s/passes/%s>', v_shape, x.n + 1) END), chr(10) ORDER BY x.n)
           FROM unnest(v_passes) WITH ORDINALITY x(iri, n))||chr(10);
  END IF;
  IF position('<'||v_shape||'> sh:' in v_ttl) > 0 THEN v_ttl := v_ttl||'<'||v_shape||'> a sh:NodeShape ; sh:targetClass <'||v_class||'> .'||chr(10); END IF;
  RETURN v_ttl;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._unsay(p_prop jsonb, p_graph bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET join_collapse_limit TO '8'
 SET from_collapse_limit TO '8'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_op     text  := p_prop->>(C||'proposalOp');
  v_detail jsonb := COALESCE(p_prop->'proposalDetail', '{}');
  v_class  text  := COALESCE(CASE v_op WHEN 'add_class' THEN v_detail->>'class' END, v_detail->>'targetClass', p_prop->>(C||'about'));
  v_fields jsonb := CASE WHEN v_op = 'add_property' THEN jsonb_build_array(v_detail) WHEN jsonb_typeof(v_detail->'properties') = 'array' THEN v_detail->'properties' ELSE '[]' END;
  v_words  text[];
  v_field  jsonb;
  v_rule   text;           -- a rule on this type: one that names it, or the type itself when it is its own rule
  v_aim    text;
BEGIN
  IF v_op = 'set_transition_map' THEN
    v_aim := format('<%s> c:allowsTransition ?n . ?n c:fromState ?from . FILTER(?from IN (%s))', v_class, (SELECT string_agg(format('"%s"', k), ', ') FROM jsonb_object_keys(v_detail->'map') k));
    PERFORM ckp._unsaid(p_graph, format('?n ?p ?o . <%s> c:allowsTransition ?n', v_class), v_aim||' ?n ?p ?o');
    RETURN;
  END IF;
  v_words := ARRAY(SELECT 'rdfs:'||w FROM unnest(ARRAY['label', 'comment']) w WHERE v_op = 'add_class' AND v_detail ? w);
  IF v_words <> '{}' THEN PERFORM ckp._unsaid(p_graph, format('<%s> ?p ?o', v_class), format('<%s> ?p ?o . FILTER(?p IN (%s))', v_class, array_to_string(v_words, ', '))); END IF;

  FOR v_rule IN SELECT DISTINCT CASE WHEN d.lexical_value = v_class THEN '<'||v_class||'>' ELSE '?s' END FROM ckp._own_fields(v_class, p_graph) f JOIN pgrdf._pgrdf_dictionary d ON d.id = f.shape LOOP
    v_aim := CASE v_rule WHEN '?s' THEN format('?s sh:targetClass <%s> . ', v_class) ELSE '' END||v_rule;
    -- closed is said again for the whole type as soon as a field comes to it
    IF v_detail ? 'closed' OR v_detail ? 'ignoredProperties' OR (jsonb_array_length(v_fields) > 0 AND ckp._own_closed(v_class, p_graph) IS NOT NULL) THEN
      PERFORM ckp._unsaid(p_graph, '?l ?p ?o', v_aim||' sh:ignoredProperties ?h . ?h rdf:rest* ?l . ?l ?p ?o'),
              ckp._unsaid(p_graph, v_rule||' ?p ?o', v_aim||' ?p ?o . FILTER(?p IN (sh:closed, sh:ignoredProperties))'); END IF;
    FOR v_field IN SELECT f FROM jsonb_array_elements(v_fields) f WHERE f->>'path' IN (SELECT o.path FROM ckp._own_fields(v_class, p_graph) o) LOOP
      v_words := ARRAY(SELECT 'sh:'||CASE w WHEN 'label' THEN 'name' ELSE w END FROM unnest(ARRAY['label', 'minCount', 'maxCount', 'datatype', 'nodeKind', 'in', 'pattern', 'minLength', 'message', 'severity']) w WHERE v_field ? w);
      CONTINUE WHEN v_words = '{}';
      IF v_field ? 'in' THEN
        PERFORM ckp._unsaid(p_graph, '?l ?p ?o', format('%s sh:property ?f . ?f sh:path <%s> . ?f sh:in ?h . ?h rdf:rest* ?l . ?l ?p ?o', v_aim, v_field->>'path')); END IF;
      PERFORM ckp._unsaid(p_graph, '?f ?p ?o', format('%s sh:property ?f . ?f sh:path <%s> . ?f ?p ?o . FILTER(?p IN (%s))', v_aim, v_field->>'path', array_to_string(v_words, ', ')));
    END LOOP;
  END LOOP;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._unsaid(p_graph bigint, p_what text, p_where text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET join_collapse_limit TO '8'
 SET from_collapse_limit TO '8'
AS $function$
  SELECT pgrdf.sparql(format('PREFIX sh: <http://www.w3.org/ns/shacl#> PREFIX rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#> '
           'PREFIX c: <https://conceptkernel.org/ontology/v3.11/core#> DELETE { GRAPH <%1$s> { %2$s } } WHERE { GRAPH <%1$s> { %3$s } }', pgrdf.graph_iri(p_graph), p_what, p_where))
$function$
;

CREATE OR REPLACE FUNCTION ckp._said_in(p_graph bigint)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT ARRAY(SELECT concat_ws(' ', q.subject_id, q.predicate_id, q.object_id) FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred)
$function$
;

CREATE OR REPLACE FUNCTION ckp._module_card(p_iri text, p_leaves text DEFAULT NULL, p_types boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  OWL      text := 'http://www.w3.org/2002/07/owl#';
  RDFS     text := 'http://www.w3.org/2000/01/rdf-schema#';
  SH       text := 'http://www.w3.org/ns/shacl#';
  v_graph  bigint := COALESCE(pgrdf.graph_id(p_iri), -1);   -- NULL would open every graph, see _graph_marks
  v_about  bigint;     -- who speaks for it: its header, its own name, or the kernel whose rules it holds
  v_head   jsonb;
  v_types  text[];
  v_rules  bigint;
  v_any    boolean;    -- a rule for records whatever their type is
BEGIN
  SELECT q.subject_id INTO v_about
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
         JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = v_graph AND NOT q.is_inferred
     AND (s.lexical_value = p_iri OR (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND o.lexical_value IN (OWL||'Ontology', C||'Kernel')))
   ORDER BY o.lexical_value = OWL||'Ontology' DESC, s.lexical_value = p_iri DESC, s.lexical_value LIMIT 1;
  SELECT jsonb_object_agg(x.word, x.said) INTO v_head
    FROM (SELECT DISTINCT ON (word) CASE p.lexical_value WHEN RDFS||'label' THEN 'label' ELSE 'comment' END AS word,
                 left(o.lexical_value, CASE p.lexical_value WHEN RDFS||'label' THEN 200 ELSE 600 END) AS said
            FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
           WHERE q.graph_id = v_graph AND q.subject_id = COALESCE(v_about, -1) AND NOT q.is_inferred AND p.lexical_value IN (RDFS||'label', RDFS||'comment')
           ORDER BY word, COALESCE(o.language_tag, 'en') NOT LIKE 'en%', o.lexical_value) x;
  v_head := COALESCE(v_head, '{}') || jsonb_strip_nulls(jsonb_build_object('iri', p_iri, 'from', substring(p_iri from '^urn:ckp:([a-z0-9-]+)/kernel/ck$')));
  IF NOT p_types THEN RETURN v_head; END IF;

  v_types := CASE WHEN p_leaves IS NULL THEN ckp._types_in(v_graph) ELSE ckp._types_leaving(p_leaves, p_iri) END;
  -- 0.6.3: of one whose content is gone, the names are still in the rules that were joined last
  IF p_leaves IS NOT NULL AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_graph AND NOT q.is_inferred) THEN
    v_graph := COALESCE(pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', p_leaves)), -1);
    RETURN v_head || jsonb_strip_nulls(jsonb_build_object('label', ckp._called(p_iri, v_graph))) || jsonb_build_object('missing', true, 'types', ckp._type_cards(v_types, v_graph, p_leaves), 'typeCount', cardinality(v_types)); END IF;
  SELECT count(DISTINCT q.subject_id), COALESCE(bool_or(p.lexical_value IN (SH||'targetSubjectsOf', SH||'targetObjectsOf', SH||'targetNode', SH||'target')), false) INTO v_rules, v_any
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = v_graph AND NOT q.is_inferred
     AND (p.lexical_value LIKE SH||'target%' OR (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND o.lexical_value = SH||'NodeShape'));
  RETURN v_head || jsonb_build_object('types', ckp._type_cards(v_types, v_graph, p_leaves), 'typeCount', cardinality(v_types), 'rules', v_rules)
    || CASE WHEN v_any THEN '{"anyType": true}' ELSE '{}' END::jsonb;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._type_cards(p_types text[], p_graph bigint, p_kernel text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('type', y.iri, 'label', y.label, 'records', y.records,
           'law', CASE WHEN y.iri = ANY (w.types) THEN true END)) ORDER BY y.records DESC NULLS LAST, y.iri), '[]')
    FROM (SELECT t.iri, n.records,
                 ckp._called(t.iri, CASE WHEN t.iri LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' THEN pgrdf.graph_id('urn:ckp:core') ELSE p_graph END) AS label
            FROM unnest(p_types) t(iri)
                 LEFT JOIN LATERAL (SELECT count(*) AS records FROM ckp.instances i WHERE i.body->>'type' = t.iri AND NOT i.body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch' AND ckp._record_kernel(i.body) = p_kernel) n ON p_kernel IS NOT NULL
           ORDER BY n.records DESC NULLS LAST, t.iri LIMIT 20) y CROSS JOIN (SELECT ckp._types_in(pgrdf.graph_id('urn:ckp:core')) AS types) w
$function$
;

CREATE OR REPLACE FUNCTION ckp._module_detail(p_op text, p_detail jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_no    jsonb := jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'op', p_op);
  v_iri   text := p_detail->>'adopts';
  v_said  text := p_detail->>'sourceDigest';
  v_key   text;
  v_now   jsonb;
  v_card  jsonb;
  v_in    record;    -- the adoption that is in force
  v_old   jsonb;     -- the one that is to be replaced
  v_goes  text[];    -- the types this kernel would no longer have
  v_comes text[];
  v_iris  text[] := ckp._adopts(p_detail);
  v_cards jsonb := '[]';
BEGIN
  IF jsonb_typeof(p_detail) <> 'object' THEN
    RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', 'detail', 'hint', 'detail is an object: {"adopts": "<IRI of the module>"}'); END IF;
  SELECT k INTO v_key FROM jsonb_object_keys(p_detail) k
   WHERE NOT k = ANY (CASE p_op WHEN 'adopt_module' THEN ARRAY['adopts', 'sourceDigest', 'replaces', 'structuralDigest', 'module'] ELSE ARRAY['adopts', 'module', 'modules'] END) ORDER BY 1 LIMIT 1;
  IF v_key IS NOT NULL THEN
    RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', v_key, 'hint', CASE p_op
      WHEN 'adopt_module' THEN 'the detail of adopt_module has adopts, and sourceDigest and replaces when needed. The kernel is the one the proposal is about'
      ELSE 'the detail of drop_module has adopts, the module or a list of them. Every adoption of it in this kernel ends' END); END IF;
  -- 0.6.3: several go together or not at all
  IF p_op = 'drop_module' AND jsonb_typeof(p_detail->'adopts') = 'array' THEN
    IF cardinality(v_iris) NOT BETWEEN 1 AND 20 OR cardinality(v_iris) <> jsonb_array_length(p_detail->'adopts') OR EXISTS (SELECT 1 FROM unnest(v_iris) u WHERE ckp._is_iri(u) IS NOT TRUE) THEN
      RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', 'adopts', 'hint', 'adopts is the IRI of a module, or a list of 1 to 20 of them, each once'); END IF;
  ELSE  IF COALESCE(btrim(v_iri), '') = '' THEN
    RETURN v_no || jsonb_build_object('error', 'missing_param', 'sqlstate', '22004', 'param', 'adopts', 'hint', 'adopts is the IRI of the module, e.g. urn:ckp:module:wave'); END IF;
  IF jsonb_typeof(p_detail->'adopts') <> 'string' OR ckp._is_iri(v_iri) IS NOT TRUE THEN
    RETURN v_no || jsonb_build_object('error', 'not_an_iri', 'param', 'adopts', 'value', p_detail->'adopts', 'hint', 'adopts is the IRI of the module, e.g. urn:ckp:module:wave'); END IF;
  END IF;
  SELECT m.adoption, m.source_digest, p.structural_digest, p.types INTO v_in FROM ckp._modules(p_project) m LEFT JOIN ckp.adoption_pins p ON p.adoption = m.adoption WHERE m.module = v_iri;

  IF p_op = 'drop_module' THEN
    v_key := (SELECT u FROM unnest(v_iris) u WHERE u <> ALL (ckp._adopted_graphs(p_project)) LIMIT 1);
    IF v_key IS NOT NULL THEN
      RETURN v_no || jsonb_build_object('error', 'not_adopted', 'sqlstate', '42704', 'kernel', p_project, 'module', v_key,
        'hint', format('%s has not adopted %s, so there is nothing to remove. adoption.check lists what it has', p_project, v_key)); END IF;
    v_goes := ARRAY(SELECT u FROM unnest(ckp._gone_modules(p_project)) u WHERE u <> ALL (v_iris) ORDER BY 1);
    IF v_goes <> '{}' THEN
      RETURN v_no || jsonb_build_object('error', 'modules_missing', 'sqlstate', '55000', 'kernel', p_project, 'also', to_jsonb(v_goes),
        'hint', format('the content of %s is gone as well, and as long as one of them stays, %s can record nothing. Remove them together: adopts: %s', array_to_string(v_goes, ', '), p_project, to_jsonb(v_iris || v_goes))); END IF;
    SELECT jsonb_agg(ckp._module_card(u.iri, p_project) || jsonb_build_object('adopted', true, 'adoptedAt', (SELECT ckp._utc(max(a.made)) FROM ckp._adoptions(p_project) a WHERE a.adopts = u.iri)) ORDER BY u.n) INTO v_cards
      FROM unnest(v_iris) WITH ORDINALITY u(iri, n);
    RETURN jsonb_build_object('ok', true, 'detail', jsonb_build_object('adopts', p_detail->'adopts') || CASE jsonb_typeof(p_detail->'adopts') WHEN 'array' THEN jsonb_build_object('modules', v_cards) ELSE jsonb_build_object('module', v_cards->0) END);
  END IF;

  v_now := ckp._module_now(v_iri);
  IF v_now IS NULL THEN
    RETURN v_no || jsonb_build_object('error', 'unknown_module', 'sqlstate', '42704', 'module', v_iri,
      'hint', format('no module is here under %s. Its graph has this very name, and is loaded into the store before it is adopted', v_iri)); END IF;
  IF ckp._weakens_law(v_iri) IS NOT NULL THEN RETURN ckp._weakens_law(v_iri) || jsonb_build_object('op', p_op); END IF;
  IF p_detail ? 'sourceDigest' AND COALESCE(v_said !~ '^[0-9a-f]{64}$', true) THEN
    RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', 'sourceDigest', 'hint', 'sourceDigest is the SHA-256 of the file of the module, 64 characters 0-9 a-f. Leave it out, and the one that was noted at loading is taken'); END IF;
  SELECT k INTO v_key FROM unnest(ARRAY['sourceDigest', 'structuralDigest']) k WHERE p_detail ? k AND v_now ? k AND p_detail->>k IS DISTINCT FROM v_now->>k LIMIT 1;
  IF v_key IS NOT NULL THEN
    RETURN v_no || jsonb_build_object('error', 'digest_mismatch', 'module', v_iri, 'param', v_key, 'given', p_detail->v_key, 'here', v_now->v_key,
      'hint', format('the module that is here under %s is another one: its %s is not the one you gave. Look at it with surface.grounding, and leave the digest out to adopt what is here', v_iri, v_key)); END IF;
  v_now := v_now || jsonb_build_object('sourceDigest', COALESCE(v_now->>'sourceDigest', v_said));
  IF v_now->>'sourceDigest' IS NULL THEN
    RETURN v_no || jsonb_build_object('error', 'missing_param', 'sqlstate', '22004', 'param', 'sourceDigest',
      'hint', format('nothing was noted when %s was loaded, so give the SHA-256 of its file in sourceDigest', v_iri)); END IF;
  IF COALESCE(v_in.structural_digest, v_now->>'structuralDigest') = v_now->>'structuralDigest' AND v_in.source_digest = v_now->>'sourceDigest' THEN
    RETURN v_no || jsonb_build_object('error', 'already_adopted', 'sqlstate', '55000', 'kernel', p_project, 'module', v_iri, 'adoption', v_in.adoption,
      'hint', format('%s has adopted %s as it is, there is nothing to agree on', p_project, v_iri)); END IF;
  v_card := ckp._module_card(v_iri);
  IF v_in.adoption IS NOT NULL THEN
    v_card := v_card || '{"adopted": true}';
    v_goes := ckp._types_leaving(p_project, v_iri, v_iri);
    IF v_goes IS NOT NULL THEN
      v_comes := ARRAY(SELECT unnest(ckp._types_in(pgrdf.graph_id(v_iri))) EXCEPT SELECT unnest(v_in.types));
      v_card := v_card || jsonb_build_object('changes', jsonb_build_object('added', ckp._type_cards(v_comes, pgrdf.graph_id(v_iri)), 'addedCount', cardinality(v_comes),
        'removed', ckp._type_cards(v_goes, NULL, p_project), 'removedCount', cardinality(v_goes))); END IF;
  END IF;
  IF p_detail ? 'replaces' THEN
    SELECT jsonb_build_object('iri', COALESCE(i.body->>'@id', 'urn:ckp:instance:'||i.id), 'adopts', a.adopts) INTO v_old FROM ckp._adoptions(p_project) a JOIN ckp.instances i ON i.id = a.id
     WHERE p_detail->>'replaces' IN (i.body->>'@id', 'urn:ckp:instance:'||i.id, i.id) LIMIT 1;
    IF v_old IS NULL THEN
      RETURN v_no || jsonb_build_object('error', 'unknown_instance', 'sqlstate', '42704', 'id', p_detail->'replaces',
        'hint', format('replaces names an adoption that is in force in %s, by its @id. adoption.check lists them. An earlier adoption of the same module is replaced without it', p_project)); END IF;
    IF v_old->>'adopts' <> v_iri THEN
      v_goes := ckp._types_leaving(p_project, v_old->>'adopts', v_iri);
      v_card := v_card || jsonb_build_object('replaces', (ckp._module_card(v_old->>'adopts', NULL, false) - 'comment')
        || jsonb_build_object('types', ckp._type_cards(v_goes, pgrdf.graph_id(v_old->>'adopts'), p_project), 'typeCount', cardinality(v_goes))); END IF;
  END IF;
  v_now := v_now || jsonb_build_object('no', COALESCE(ckp._speaks_ahead(v_iri, p_project), ckp._two_paths(v_iri, p_project, v_old->>'adopts')));
  IF v_now->'no' <> 'null' THEN RETURN v_now->'no' || jsonb_build_object('op', p_op); END IF;
  RETURN jsonb_build_object('ok', true, 'detail', jsonb_strip_nulls(jsonb_build_object('adopts', v_iri, 'sourceDigest', v_now->'sourceDigest', 'structuralDigest', v_now->'structuralDigest',
    'replaces', v_old->'iri')) || jsonb_build_object('module', v_card));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._leaving(p_body jsonb, p_project text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_prop jsonb := p_body;
  v_old  text;
  v_iri  text;
BEGIN
  IF current_setting('ckp.removing', true) = 'on' THEN RETURN '*'; END IF;   -- what ckp._enact writes while it does that
  IF p_body->>'type' = C||'Supersession' THEN
    v_old := p_body->>(C||'supersedes');
  ELSIF p_body->>'type' IN (C||'Proposal', C||'Vote') THEN
    IF p_body->>'type' = C||'Vote' THEN
      SELECT i.body INTO v_prop FROM ckp.instances i WHERE i.body->>'@id' = p_body->>(C||'about') AND i.body->>'type' = C||'Proposal' LIMIT 1; END IF;
    IF substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/') IS DISTINCT FROM p_project THEN RETURN NULL; END IF;   -- a vote from another kernel is judged there
    CASE v_prop->>(C||'proposalOp')
      WHEN 'drop_module'  THEN v_iri := (ckp._adopts(v_prop->'proposalDetail'))[1];
      WHEN 'adopt_module' THEN v_old := v_prop->'proposalDetail'->>'replaces';
      ELSE NULL; END CASE;
  END IF;
  IF v_old IS NOT NULL THEN
    SELECT i.body->>(C||'adopts') INTO v_iri FROM ckp.instances i WHERE v_old IN (i.body->>'@id', 'urn:ckp:instance:'||i.id) AND i.body->>'type' = C||'Adoption' LIMIT 1; END IF;
  RETURN CASE WHEN v_iri IS NOT NULL AND (p_body->>'type' = C||'Supersession' OR v_prop->>(C||'proposalOp') = 'drop_module') THEN '*' ELSE v_iri END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._adopts(p_detail jsonb)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE jsonb_typeof(p_detail->'adopts') WHEN 'array' THEN ARRAY(SELECT x.iri FROM (SELECT e #>> '{}' AS iri, min(n) AS n FROM jsonb_array_elements(p_detail->'adopts') WITH ORDINALITY j(e, n) WHERE jsonb_typeof(e) = 'string' GROUP BY 1) x ORDER BY x.n)
              WHEN 'string' THEN ARRAY[p_detail->>'adopts'] ELSE '{}' END
$function$
;

CREATE OR REPLACE FUNCTION ckp._module_moved(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_op     text  := p_prop->>'https://conceptkernel.org/ontology/v3.11/core#proposalOp';
  v_detail jsonb := p_prop->'proposalDetail';
  v_iri    text  := v_detail->>'adopts';
  v_now    jsonb;
BEGIN
  IF v_op = 'drop_module' THEN v_iri := (SELECT u FROM unnest(ckp._adopts(v_detail)) u WHERE NOT EXISTS (SELECT 1 FROM ckp._adoptions(p_project) a WHERE a.adopts = u) LIMIT 1); END IF;
  IF v_op = 'drop_module' AND v_iri IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'not_adopted', 'kernel', p_project, 'module', v_iri,
      'hint', format('%s was removed from the rules of %s since this was proposed. There is nothing left to do', v_iri, p_project));
  ELSIF v_op = 'adopt_module' THEN
    v_now := ckp._module_now(v_iri);
    IF v_now->>'structuralDigest' IS DISTINCT FROM v_detail->>'structuralDigest' OR v_now->>'sourceDigest' <> v_detail->>'sourceDigest' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'module_changed', 'kernel', p_project, 'module', v_iri,
        'hint', format('%s %s since this was proposed, so it does not take effect in %s. Look at it and propose it again', v_iri, CASE WHEN v_now IS NULL THEN 'is gone' ELSE 'has changed' END, p_project));
    END IF;
  END IF;
  RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._change_modules(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_detail jsonb := p_prop->'proposalDetail';
  v_iri    text  := v_detail->>'adopts';
  v_iris   text[] := ckp._adopts(v_detail);
  v_other  text;      -- the module that goes, when it has another name
  v_ended  text[] := '{}';
  v_name   text;
  v_id     text;
  v_no     jsonb := ckp._module_moved(p_prop, p_project);
  a        record;
BEGIN
  IF v_no IS NOT NULL THEN RETURN v_no; END IF;
  SELECT i.body->>(C||'adopts') INTO v_other FROM ckp.instances i WHERE v_detail->>'replaces' IN (i.body->>'@id', 'urn:ckp:instance:'||i.id) AND i.body->>'type' = C||'Adoption' LIMIT 1;
  -- 0.6.3: another module may have brought a second field for one of its rules since it was proposed
  IF p_prop->>(C||'proposalOp') = 'adopt_module' AND COALESCE(ckp._speaks_ahead(v_iri, p_project), ckp._two_paths(v_iri, p_project, v_other)) IS NOT NULL THEN RETURN ckp._rules_changed(p_project); END IF;
  FOR a IN SELECT x.id, COALESCE(i.body->>'@id', 'urn:ckp:instance:'||x.id) AS iri FROM ckp._adoptions(p_project) x JOIN ckp.instances i ON i.id = x.id
            WHERE x.adopts = ANY (v_iris || v_other) ORDER BY x.made, x.id LOOP
    v_name := 'supersession-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
    PERFORM ckp._seal_own(v_name, jsonb_build_object('type', C||'Supersession', '@id', 'ckp://Supersession#'||v_name, C||'supersedes', a.iri, C||'intoProject', 'urn:ckp:project:'||p_project));
    v_ended := v_ended || a.id;
  END LOOP;
  IF p_prop->>(C||'proposalOp') = 'drop_module' THEN RETURN jsonb_build_object('ok', true, 'dropped', to_jsonb(v_ended)); END IF;

  v_id := 'adoption-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  PERFORM ckp._seal_own(v_id, jsonb_build_object('type', C||'Adoption', '@id', 'ckp://Adoption#'||v_id, C||'adopts', v_iri, C||'intoProject', 'urn:ckp:project:'||p_project,
    C||'sourceDigest', v_detail->>'sourceDigest', C||'intoEpoch', COALESCE((SELECT e.epoch FROM ckp.kernel_epoch e WHERE e.kernel = p_project), 0) + 1));
  -- it was joined to the rules just now, and may have changed since it was looked at above
  IF EXISTS (SELECT 1 FROM ckp.adoption_pins p WHERE p.adoption = v_id AND p.structural_digest <> v_detail->>'structuralDigest') THEN
    RETURN ckp._module_moved(jsonb_set(p_prop, '{proposalDetail,structuralDigest}', '""'), p_project); END IF;
  RETURN jsonb_build_object('ok', true, 'adoption', v_id, 'replaced', to_jsonb(v_ended));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._law_names(p_law bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT COALESCE(jsonb_object_agg(x.name, x.label), '{}') FROM (SELECT s.lexical_value AS name, left(min(o.lexical_value), 200) AS label
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = COALESCE(p_law, -1) AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#label' AND s.lexical_value LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' GROUP BY 1) x
$function$
;

CREATE OR REPLACE FUNCTION ckp._rules(p_graph bigint)
 RETURNS TABLE(kind text, field text, severity text, says jsonb, mark text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET join_collapse_limit TO 8
 SET from_collapse_limit TO 8
AS $function$
  WITH RECURSIVE q AS MATERIALIZED (   -- the statements that make rules, with short names
    SELECT q.subject_id AS s, q.object_id AS o, o.term_type AS ot, o.lexical_value AS ov, o.datatype_iri_id AS dt,
           CASE WHEN p.lexical_value LIKE 'http://www.w3.org/ns/shacl#%' THEN substr(p.lexical_value, 28)
                ELSE regexp_replace(p.lexical_value, '^.*[#]', ':') END AS p
      FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
     WHERE q.graph_id = COALESCE(p_graph, -1)
       AND (p.lexical_value LIKE 'http://www.w3.org/ns/shacl#%'
            OR (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND o.lexical_value IN ('http://www.w3.org/ns/shacl#NodeShape', 'http://www.w3.org/2000/01/rdf-schema#Class'))
            OR (NOT q.is_inferred AND p.lexical_value IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest', 'http://www.w3.org/2000/01/rdf-schema#label')))
  ), off AS MATERIALIZED (SELECT s FROM q WHERE p = 'deactivated' AND ov = 'true'
  ), ajar AS MATERIALIZED (SELECT q.s FROM q WHERE q.p = 'closed' GROUP BY q.s HAVING count(DISTINCT q.ov) > 1   -- closed and not closed
  ), aim AS MATERIALIZED (             -- which shape judges which type
    SELECT q.s, q.ov AS kind FROM q WHERE q.p = 'targetClass' AND q.ot = 1 AND q.s NOT IN (SELECT s FROM off)
    UNION SELECT b.s, d.lexical_value FROM (SELECT q.s FROM q WHERE q.p = ':type' GROUP BY q.s HAVING bool_or(q.ov = 'http://www.w3.org/ns/shacl#NodeShape')
             AND bool_or(q.ov = 'http://www.w3.org/2000/01/rdf-schema#Class')) b JOIN pgrdf._pgrdf_dictionary d ON d.id = b.s
     WHERE d.term_type = 1 AND b.s NOT IN (SELECT s FROM off)
    UNION SELECT q.s, NULL FROM q WHERE q.p IN ('targetSubjectsOf', 'targetObjectsOf', 'targetNode', 'target') AND q.s NOT IN (SELECT s FROM off)
  ), path AS MATERIALIZED (            -- a shape with a field of its own judges the values of that, and not the record
    SELECT q.s, count(DISTINCT q.o) AS n FROM q WHERE q.p = 'path' GROUP BY q.s
  ), part AS MATERIALIZED (            -- the fields of it, and with ps = NULL the type as a whole
    SELECT a.kind, a.s AS ns, p.o AS ps FROM aim a JOIN q p ON p.s = a.s AND p.p = 'property' AND p.o NOT IN (SELECT s FROM off) WHERE a.s NOT IN (SELECT s FROM path)
    UNION ALL SELECT a.kind, a.s, NULL FROM aim a
  ), member AS (                       -- lists, in their order
    SELECT q.s AS list, q.s AS at, 1 AS n FROM q WHERE q.p = 'first' OR q.p = ':first'
     AND q.s IN (SELECT o FROM q l WHERE l.p IN ('in', 'ignoredProperties'))
    UNION ALL SELECT m.list, r.o, m.n + 1 FROM member m JOIN q r ON r.s = m.at AND r.p = ':rest' WHERE m.n < 1000
  ), list AS MATERIALIZED (
    SELECT m.list, jsonb_agg(CASE WHEN f.ot = 1 THEN to_jsonb(f.ov) WHEN d.lexical_value ~ '#(integer|decimal|double)$' AND f.ov ~ '^-?[0-9]+([.][0-9]+)?$' THEN to_jsonb(f.ov::numeric)
             WHEN d.lexical_value LIKE '%#boolean' THEN to_jsonb(f.ov = 'true') ELSE to_jsonb(f.ov) END ORDER BY m.n) AS values
      FROM member m JOIN q f ON f.s = m.at AND f.p = ':first' LEFT JOIN pgrdf._pgrdf_dictionary d ON d.id = f.dt GROUP BY m.list
  ), say AS MATERIALIZED (             -- every statement about a part of a rule
    SELECT x.kind, x.ns, x.ps, q.p, q.o, q.ot, q.ov,
           CASE WHEN x.ps IS NULL THEN q.p NOT IN ('targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'targetNode', 'property', 'closed', 'ignoredProperties', 'message', 'name', 'description', 'severity', 'order')
                  OR (q.p = 'property' AND x.ns IN (SELECT s FROM path)) OR (q.p = 'closed' AND x.ns IN (SELECT s FROM ajar))
                ELSE q.p NOT IN ('path', 'minCount', 'maxCount', 'datatype', 'nodeKind', 'class', 'in', 'pattern', 'minLength', 'message', 'severity', 'name', 'description', 'order', 'group', 'deactivated', 'defaultValue')
                  OR (q.p = 'path' AND (q.ot <> 1 OR q.s IN (SELECT s FROM path WHERE n > 1)))
                  -- what is no number, and a list with nothing in it
                  OR (q.p IN ('minCount', 'maxCount', 'minLength') AND q.ov !~ '^[0-9]+$') OR (q.p = 'in' AND q.ov = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#nil') END AS more
      FROM part x JOIN q ON q.s = COALESCE(x.ps, x.ns) AND q.p NOT LIKE ':%' AND q.p <> 'deactivated'
  ), deep AS (                         -- what stands under a statement that no row can say
    SELECT s.ns, s.ps, s.o AS node, s.p||' '||CASE WHEN s.ot = 2 THEN '' ELSE s.ov END AS said, 1 AS n, s.ot, s.p IN ('node', 'property', 'not', 'qualifiedValueShape') AS ref FROM say s WHERE s.more
    UNION ALL SELECT d.ns, d.ps, q.o, q.p||' '||CASE WHEN q.ot = 2 THEN '' ELSE q.ov END, d.n + 1, q.ot, q.p IN ('node', 'property', 'not', 'qualifiedValueShape', ':first') FROM deep d JOIN q ON q.s = d.node AND d.ot = 2 WHERE d.n < 40
  ), reach AS (                        -- a shape that is meant by its name, and every other one it means. Each once, they can go in a circle
    SELECT d.node AS root, d.node FROM deep d WHERE d.ot = 1 AND d.ref
    UNION SELECT r.root, q.o FROM reach r JOIN q ON q.s = r.node AND (q.ot = 2 OR (q.ot = 1 AND q.p IN ('node', 'property', 'not', 'qualifiedValueShape', ':first')))
  ), named AS MATERIALIZED (SELECT x.root, string_agg(x.said, E'\n' ORDER BY x.said) AS said FROM (SELECT DISTINCT r.root, q.p||' '||CASE WHEN q.ot = 2 THEN '' ELSE q.ov END AS said
      FROM reach r JOIN q ON q.s = r.node AND (q.p NOT LIKE ':%' OR q.p = ':first')) x GROUP BY x.root
  ), marks AS MATERIALIZED (SELECT d.ns, COALESCE(d.ps, 0) AS pk, string_agg(d.said||COALESCE(E'\n'||n.said, ''), E'\n' ORDER BY d.n, d.said, n.said) AS said FROM deep d LEFT JOIN named n ON n.root = d.node AND d.ref AND d.ot = 1 GROUP BY d.ns, d.ps
  ), whom AS MATERIALIZED (            -- a rule for any type says otherwise which records it is for
    SELECT q.s, string_agg(q.p||' '||q.ov, ' ' ORDER BY q.p, q.ov) AS said FROM q WHERE q.p IN ('targetSubjectsOf', 'targetObjectsOf', 'targetNode') GROUP BY q.s
  ), each AS MATERIALIZED (            -- with the field and the severity of the part it is about
    SELECT s.*, COALESCE(s.ps, 0) AS pk, max(s.ov) FILTER (WHERE s.p = 'path' AND s.ot = 1) OVER w AS field,
           COALESCE(max(lower(substr(s.ov, 28))) FILTER (WHERE s.p = 'severity') OVER w, 'violation') AS severity
      FROM say s WINDOW w AS (PARTITION BY s.kind, s.ns, s.ps)
  ), one AS (
    SELECT s.kind, s.field, s.severity, s.ps IS NULL AS whole,
           max(s.ov::numeric) FILTER (WHERE s.p = 'minCount' AND s.ov ~ '^[0-9]+$') AS minc, min(s.ov::numeric) FILTER (WHERE s.p = 'maxCount' AND s.ov ~ '^[0-9]+$') AS maxc,
           max(s.ov::numeric) FILTER (WHERE s.p = 'minLength' AND s.ov ~ '^[0-9]+$') AS minl,
           array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'datatype') AS dt, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'class') AS cl,
           array_agg(DISTINCT substr(s.ov, 28)) FILTER (WHERE s.p = 'nodeKind') AS nk, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'pattern') AS pt,
           array_agg(DISTINCT l.values) FILTER (WHERE s.p = 'in' AND s.ps IS NOT NULL) AS vals,
           min(s.ov) FILTER (WHERE s.p = 'message') AS message, min(s.ov) FILTER (WHERE s.p = 'name' AND s.ps IS NOT NULL) AS name,
           COALESCE(bool_or(s.p = 'closed' AND s.ov = 'true'), false) AS closed,
           COALESCE(bool_or(s.more), false) AS more,
           concat_ws(E'\n', string_agg(DISTINCT m.said, E'\n' ORDER BY m.said), string_agg(DISTINCT l.values::text, ' ') FILTER (WHERE s.p = 'ignoredProperties'), string_agg(DISTINCT w.said, ' ')) AS mark
      FROM each s LEFT JOIN list l ON l.list = s.o AND s.p IN ('in', 'ignoredProperties')
           LEFT JOIN marks m ON m.ns = s.ns AND m.pk = s.pk LEFT JOIN whom w ON w.s = s.ns AND s.kind IS NULL
     GROUP BY s.kind, s.field, s.severity, s.ps IS NULL
  ), names AS MATERIALIZED (SELECT COALESCE(jsonb_object_agg(d.lexical_value, l.label), '{}') || ckp._law_names(pgrdf.graph_id('urn:ckp:core')) AS of FROM (SELECT q.s, left(min(q.ov), 200) AS label FROM q WHERE q.p = ':label' GROUP BY q.s) l
           JOIN pgrdf._pgrdf_dictionary d ON d.id = l.s WHERE d.lexical_value NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%'   -- these only the law calls something
  ), law AS MATERIALIZED (SELECT ckp._types_in(pgrdf.graph_id('urn:ckp:core')) AS types)
  SELECT o.kind, o.field, CASE WHEN o.whole THEN 'type' ELSE o.severity END, jsonb_strip_nulls(jsonb_build_object('type', o.kind, 'typeLabel', (SELECT n.of FROM names n)->>o.kind, 'anyType', CASE WHEN o.kind IS NULL THEN true END,
           'law', CASE WHEN o.kind = ANY (w.types) THEN true END, 'path', o.field, 'label', COALESCE(CASE WHEN o.field NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' THEN o.name END, (SELECT n.of FROM names n)->>o.field),
           'minCount', o.minc, 'maxCount', o.maxc, 'datatype', CASE cardinality(o.dt) WHEN 1 THEN o.dt[1] END, 'nodeKind', CASE cardinality(o.nk) WHEN 1 THEN o.nk[1] END,
           'class', CASE cardinality(o.cl) WHEN 1 THEN o.cl[1] END, 'in', CASE cardinality(o.vals) WHEN 1 THEN o.vals[1] END, 'pattern', CASE cardinality(o.pt) WHEN 1 THEN o.pt[1] END,
           'minLength', o.minl, 'message', o.message, 'severity', NULLIF(o.severity, 'violation'), 'closed', NULLIF(o.closed, false),
           'other', CASE WHEN o.more OR (NOT o.whole AND o.field IS NULL) OR GREATEST(cardinality(o.dt), cardinality(o.nk), cardinality(o.cl), cardinality(o.vals), cardinality(o.pt)) > 1 THEN true END)),
         COALESCE(o.mark, '')||COALESCE(array_to_string(o.dt||o.nk||o.cl||o.pt, ' '), '')
    FROM one o CROSS JOIN law w
   WHERE NOT o.whole OR o.closed OR o.more
  UNION ALL
  SELECT c.lexical_value, NULL, 'inherits '||a.lexical_value, jsonb_strip_nulls(jsonb_build_object('type', c.lexical_value, 'typeLabel', (SELECT n.of FROM names n)->>c.lexical_value,
           'law', CASE WHEN c.lexical_value = ANY (w.types) THEN true END, 'inherits', a.lexical_value)), ''
    FROM (SELECT DISTINCT q.subject_id, q.object_id FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
           WHERE q.graph_id = COALESCE(p_graph, -1) AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#subClassOf' AND q.subject_id <> q.object_id) e
         JOIN pgrdf._pgrdf_dictionary c ON c.id = e.subject_id AND c.term_type = 1 JOIN pgrdf._pgrdf_dictionary a ON a.id = e.object_id CROSS JOIN law w
   WHERE a.lexical_value IN (SELECT aim.kind FROM aim WHERE aim.kind IS NOT NULL)
  UNION ALL
  SELECT t.lexical_value, NULL, 'shared', jsonb_strip_nulls(jsonb_build_object('type', t.lexical_value, 'typeLabel', (SELECT n.of FROM names n)->>t.lexical_value,
           'law', CASE WHEN t.lexical_value = ANY (w.types) THEN true END, 'shared', true)), ''
    FROM (SELECT DISTINCT q.subject_id FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
           WHERE q.graph_id = COALESCE(p_graph, -1) AND p.lexical_value = 'https://conceptkernel.org/ontology/v3.11/core#sharedRecords' AND o.lexical_value = 'true') e
         JOIN pgrdf._pgrdf_dictionary t ON t.id = e.subject_id AND t.term_type = 1 CROSS JOIN law w
$function$
;

CREATE OR REPLACE FUNCTION ckp._book(p_graph bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(jsonb_object_agg(concat_ws(' ', COALESCE(r.kind, '*'), COALESCE(r.field, '*'), r.severity), jsonb_build_array(r.says, r.mark)), '{}') FROM ckp._rules(p_graph) r
$function$
;

CREATE OR REPLACE FUNCTION ckp._rule_core(p_rule jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN jsonb_typeof(p_rule) = 'array' THEN jsonb_build_array((p_rule->0) - 'typeLabel' - CASE WHEN p_rule->0->>'minCount' = '0' THEN 'minCount' ELSE '' END, p_rule->1) ELSE 'null' END
$function$
;

CREATE OR REPLACE FUNCTION ckp._rule_mark(p_rule jsonb)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN c.v = 'null' THEN '-' ELSE left(md5(jsonb_build_array((c.v->0) - 'label', c.v->1)::text), 16) END FROM (SELECT ckp._rule_core(p_rule) AS v) c
$function$
;

CREATE OR REPLACE FUNCTION ckp._book_change(p_was jsonb, p_is jsonb, p_had text[] DEFAULT NULL, p_has text[] DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH d AS MATERIALIZED (
    SELECT key, a.value->0 AS was, b.value->0 AS now, ckp._rule_mark(b.value) AS does, COALESCE(b.value, a.value)->0 AS says, ckp._rule_core(a.value) AS core
      FROM jsonb_each(COALESCE(p_was, '{}')) a FULL JOIN jsonb_each(p_is) b USING (key)
     WHERE ckp._rule_core(a.value) IS DISTINCT FROM ckp._rule_core(b.value)
       AND NOT (COALESCE(b.value, a.value)->0 ? 'inherits' AND (CASE WHEN a.key IS NULL THEN p_had ELSE p_has END) IS NOT NULL
                AND NOT COALESCE(b.value, a.value)->0->>'type' = ANY (CASE WHEN a.key IS NULL THEN p_had ELSE p_has END))
  ), n AS (SELECT d.*, s.brings, s.ends, row_number() OVER (PARTITION BY d.now IS NULL ORDER BY s.brings, s.o, says->>'type', says->>'path', key) AS comes,
                  row_number() OVER (PARTITION BY d.was IS NULL ORDER BY s.ends, s.o, says->>'type', says->>'path', key) AS goes
             -- a rule of a type that comes or goes with the change stands behind those of the types that stay
             FROM d CROSS JOIN LATERAL (SELECT CASE WHEN says ? 'law' THEN 0 WHEN says ? 'anyType' THEN 1 ELSE 2 END AS o,
                    COALESCE(NOT says->>'type' = ANY (p_had), false) AS brings, COALESCE(NOT says->>'type' = ANY (p_has), false) AS ends) s)
  SELECT jsonb_build_object(
    'rules', jsonb_build_object('added', COALESCE(jsonb_agg(now || CASE WHEN brings THEN '{"comes": true}' ELSE '{}' END::jsonb ORDER BY comes) FILTER (WHERE now IS NOT NULL AND comes <= 20), '[]'), 'addedCount', count(now))
      || CASE WHEN p_was IS NULL THEN '{}' ELSE jsonb_build_object('removed', COALESCE(jsonb_agg(was || CASE WHEN ends THEN '{"goes": true}' ELSE '{}' END::jsonb ORDER BY goes) FILTER (WHERE was IS NOT NULL AND goes <= 20), '[]'), 'removedCount', count(was)) END,
    'kinds', COALESCE(jsonb_agg(DISTINCT COALESCE(says->>'type', '*')), '[]'),
    'base', COALESCE(jsonb_object_agg(key, core), '{}'), 'does', COALESCE(jsonb_object_agg(key, does), '{}')) FROM n
$function$
;

CREATE OR REPLACE FUNCTION ckp._speaks_of(p_graph bigint, p_others text[])
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_kinds text[] := ckp._types_in(p_graph);
  v_other text;
  v_graph bigint;
  v_refs  bigint[] := ARRAY(SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value IN ('http://www.w3.org/ns/shacl#node', 'http://www.w3.org/ns/shacl#property', 'http://www.w3.org/ns/shacl#not',
                            'http://www.w3.org/ns/shacl#qualifiedValueShape', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#first'));
BEGIN
  SELECT v_kinds || COALESCE(array_agg(DISTINCT k), '{}') INTO v_kinds
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
         CROSS JOIN LATERAL unnest(CASE WHEN p.lexical_value ~ '#(subClassOf|intersectionOf|sharedRecords|allowsTransition)$' THEN ARRAY[s.lexical_value] WHEN p.lexical_value LIKE '%#equivalentClass' THEN ARRAY[s.lexical_value, o.lexical_value] ELSE ARRAY['*'] END) k
   WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
     AND (p.lexical_value ~ '^http://www[.]w3[.]org/ns/shacl#target(SubjectsOf|ObjectsOf|Node)?$' OR p.lexical_value ~ '^https://conceptkernel[.]org/ontology/v3[.]11/core#(sharedRecords|allowsTransition)$'
          -- everything of rdfs: and owl: that more can follow from
          OR (p.lexical_value ~ '^http://www[.]w3[.]org/(2000/01/rdf-schema|2002/07/owl)#.'
              AND p.lexical_value !~ '#(label|comment|seeAlso|isDefinedBy|domain|range|versionInfo|versionIRI|imports|priorVersion|backwardCompatibleWith|incompatibleWith|deprecated|disjointWith|differentFrom|members|distinctMembers)$')
          OR (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND o.lexical_value LIKE 'http://www.w3.org/2002/07/owl#_%'
              AND o.lexical_value !~ '#(Class|ObjectProperty|DatatypeProperty|AnnotationProperty|OntologyProperty|NamedIndividual|Ontology|Restriction|AllDisjointClasses|AllDisjointProperties|AllDifferent)$'));
  FOREACH v_other IN ARRAY p_others LOOP
    EXIT WHEN '*' = ANY (v_kinds);
    v_graph := COALESCE(pgrdf.graph_id(v_other), -1);
    IF EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
                  AND q.subject_id IN (SELECT x.subject_id FROM pgrdf._pgrdf_quads x WHERE x.graph_id = v_graph
                                       UNION ALL SELECT x.object_id FROM pgrdf._pgrdf_quads x WHERE x.graph_id = v_graph AND x.predicate_id = ANY (v_refs))) THEN v_kinds := v_kinds || '*'::text; END IF;
  END LOOP;
  RETURN v_kinds;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._and_below(p_kinds text[], p_graph bigint)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT ARRAY(SELECT unnest(p_kinds) UNION
    SELECT s.lexical_value FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
     WHERE q.graph_id = COALESCE(p_graph, -1) AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#subClassOf' AND o.lexical_value = ANY (p_kinds) ORDER BY 1)
$function$
;

CREATE OR REPLACE FUNCTION ckp._called(p_iri text, p_graph bigint)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT left(l.lexical_value, 200) FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary l ON l.id = q.object_id
   WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#label'
     AND q.subject_id = (SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = p_iri AND d.term_type = 1 LIMIT 1)
   ORDER BY COALESCE(l.language_tag, 'en') NOT LIKE 'en%', l.lexical_value LIMIT 1
$function$
;

CREATE OR REPLACE FUNCTION ckp._gone_modules(p_project text)
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_iri   text;
  v_graph bigint;          -- looked up first: a number the plan does not know opens every graph
  v_gone  text[] := '{}';
BEGIN
  FOREACH v_iri IN ARRAY ckp._adopted_graphs(p_project) LOOP
    v_graph := COALESCE(pgrdf.graph_id(v_iri), -1);
    IF NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_graph AND NOT q.is_inferred) THEN v_gone := v_gone || v_iri; END IF;
  END LOOP;
  RETURN v_gone;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._unmet(p_ids text[], p_project text, p_shapes integer)
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_dt    jsonb;
  v_dts   jsonb := '{}';    -- the same for each type
  v_ttl   text[] := '{}';
  v_no    text[] := '{}';
  v_above jsonb := '{}';    -- what each type inherits from, NULL for a type nobody declares
  v_viol  jsonb;
  v_vals  text[];           -- values that are refused, and not the record that has them
  v_at    text[];           -- the fields whose values are judged
  r       record;
BEGIN
  IF COALESCE(cardinality(p_ids), 0) = 0 THEN RETURN '{}'; END IF;
  v_dt := ckp._datatypes(p_shapes);
  FOR r IN SELECT i.id, i.body, i.body->>'type' AS kind, 'urn:ckp:try:'||x.n AS name FROM unnest(p_ids) WITH ORDINALITY x(id, n) JOIN ckp.instances i ON i.id = x.id ORDER BY x.n LOOP
    IF NOT v_above ? r.kind THEN
      v_above := v_above || jsonb_build_object(r.kind, CASE WHEN ckp._type_admitted(r.kind, p_project, p_shapes) THEN ckp._parent_closure_ttl(r.kind, '@', p_shapes) END);
      v_dts := v_dts || jsonb_build_object(r.kind, ckp._datatypes_of(v_dt, r.kind, p_shapes)); END IF;
    IF v_above->>r.kind IS NULL THEN v_no := v_no || r.id; CONTINUE; END IF;
    BEGIN
      v_ttl := v_ttl || (ckp._body_to_ttl(ckp._as_judged(r.body, p_project), r.name, p_shapes, v_dts->r.kind) || replace(v_above->>r.kind, '<@>', '<'||r.name||'>'));
    EXCEPTION WHEN OTHERS THEN v_no := v_no || r.id;   -- a name in it is no IRI, so it could not be recorded today either
    END;
  END LOOP;
  IF cardinality(v_ttl) = 0 THEN RETURN v_no; END IF;
  SELECT COALESCE(jsonb_agg(v), '[]') INTO v_viol FROM jsonb_array_elements(ckp.validate_report(array_to_string(v_ttl, ''), p_shapes)->'violations') v
   WHERE v->>'resultSeverity' IS DISTINCT FROM 'sh:Warning' AND v->>'resultSeverity' IS DISTINCT FROM 'sh:Info';
  v_no := v_no || ARRAY(SELECT p_ids[substring(v->>'focusNode' from '^urn:ckp:try:([0-9]+)$')::int] FROM jsonb_array_elements(v_viol) v WHERE v->>'focusNode' ~ '^urn:ckp:try:[0-9]+$');
  -- A rule can be about the values of a field, and then a value breaks it: the records that have it there are refused.
  -- When none has it, the rule is about something else, and it refuses whatever is recorded.
  v_vals := ARRAY(SELECT DISTINCT COALESCE(substring(v->>'focusNode' from '^"(.*)"(?:\^\^<[^<>"]*>|@[A-Za-z0-9-]+)?$'), v->>'focusNode', '') FROM jsonb_array_elements(v_viol) v WHERE v->>'focusNode' ~ '^urn:ckp:try:[0-9]+$' IS NOT TRUE);
  IF v_vals <> '{}' THEN
    v_at := ARRAY(SELECT DISTINCT o.lexical_value FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
                   WHERE q.graph_id = p_shapes AND p.lexical_value = 'http://www.w3.org/ns/shacl#targetObjectsOf');
    WITH held AS MATERIALIZED (
      SELECT i.id, e.value FROM unnest(p_ids) x(id) JOIN ckp.instances i ON i.id = x.id CROSS JOIN unnest(v_at) f(field)
             CROSS JOIN LATERAL jsonb_array_elements_text(CASE jsonb_typeof(i.body->f.field) WHEN 'array' THEN i.body->f.field ELSE jsonb_build_array(i.body->f.field) END) e(value)
       WHERE i.body ? f.field AND e.value = ANY (v_vals))
    SELECT v_no || COALESCE(array_agg(h.id), '{}') || CASE WHEN v_vals <@ COALESCE(array_agg(h.value), '{}') THEN '{}' ELSE p_ids END INTO v_no FROM held h;
  END IF;
  RETURN ARRAY(SELECT DISTINCT unnest(v_no));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._state_map(p_type text, p_graph bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  WITH q AS MATERIALIZED (
    SELECT q.subject_id AS s, substring(p.lexical_value from '[^#]*$') AS p, q.object_id AS o, o.lexical_value AS ov
      FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
     WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
       AND p.lexical_value = ANY (ARRAY(SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||w FROM unnest(ARRAY['allowsTransition', 'fromState', 'toState']) w)))
  SELECT jsonb_object_agg(x.f, x.t) FROM (
    SELECT f.ov AS f, COALESCE(jsonb_agg(DISTINCT t.ov) FILTER (WHERE t.ov IS NOT NULL), '[]') AS t
      FROM q a JOIN pgrdf._pgrdf_dictionary d ON d.id = a.s AND d.lexical_value = p_type JOIN q f ON f.s = a.o AND f.p = 'fromState' LEFT JOIN q t ON t.s = a.o AND t.p = 'toState'
     WHERE a.p = 'allowsTransition' GROUP BY f.ov) x
$function$
;

CREATE OR REPLACE FUNCTION ckp._today(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN x.op = 'set_transition_map' THEN COALESCE(ckp._state_map(x.detail->>'targetClass',
                     COALESCE(pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', p_project)), pgrdf.graph_id('urn:ckp:core'))), (SELECT v::jsonb FROM ckp.config WHERE k = 'transition_map'))
              WHEN x.op <> 'set_kernel_policy' THEN NULL
              WHEN x.detail->>'field' = 'owner' THEN to_jsonb(ckp._kernel_owner(p_project))
              WHEN x.detail->>'field' = 'agreement' THEN to_jsonb(ckp._agreement_rule(p_project))
              ELSE (SELECT i.body->(C||(x.detail->>'field')) FROM ckp.instances i WHERE i.body->>'@id' = format('urn:ckp:%s/kernel', p_project) AND i.body->>'type' = C||'Kernel' LIMIT 1) END
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C, p_prop->>'https://conceptkernel.org/ontology/v3.11/core#proposalOp' AS op, p_prop->'proposalDetail' AS detail) x
$function$
;

CREATE OR REPLACE FUNCTION ckp._concerned(p_project text, p_kinds text[])
 RETURNS TABLE(id text, kind text, ts_created timestamptz)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT i.id, i.body->>'type', i.ts_created FROM ckp.instances i
   WHERE ('*' = ANY (p_kinds) OR i.body->>'type' = ANY (p_kinds)) AND NOT i.body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch'
     AND i.body->>'type' <> ALL (ARRAY(SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||w FROM unnest(ARRAY['Vote', 'Proposal', 'Epoch', 'Materialization', 'FailedMaterialization', 'Adoption', 'Supersession']) w))
     AND ckp._record_kernel(i.body) = p_project
$function$
;

CREATE OR REPLACE FUNCTION ckp._look_before(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_op     text  := p_prop->>(C||'proposalOp');
  v_detail jsonb := COALESCE(p_prop->'proposalDetail', '{}');
  v_look   jsonb := jsonb_build_object('at', ckp._utc(clock_timestamp()));
  v_comp   bigint;
  v_kinds  text[];
  v_parts  text[];
  v_ids    text[];
  v_iri    text;
  v_pin    record;
BEGIN
  IF v_op IN ('set_kernel_policy', 'set_transition_map') THEN
    IF v_op = 'set_transition_map' THEN PERFORM ckp._composed_shapes(p_project); END IF;
    RETURN v_look || jsonb_build_object('today', ckp._today(p_prop, p_project));
  ELSIF v_op = 'add_affordance' THEN
    RETURN v_look || jsonb_build_object('new', NOT EXISTS (SELECT 1 FROM ckp.affordance_registry a WHERE a.kernel IN (p_project, 'pgck') AND a.verb = v_detail->>'verb'));
  ELSIF v_op = 'add_proof_obligation' THEN
    RETURN v_look || jsonb_build_object('new', NOT EXISTS (SELECT 1 FROM ckp.proof_obligations o WHERE o.project = p_project AND o.obligation = v_detail->>'obligation'));
  END IF;
  -- without the content of a module nothing can be joined, and what was joined last is what counts
  v_comp := CASE WHEN ckp._gone_modules(p_project) = '{}' THEN ckp._composed_shapes(p_project) ELSE COALESCE(pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', p_project)), pgrdf.graph_id('urn:ckp:core')) END;
  IF v_op IN ('adopt_module', 'drop_module') THEN
    v_kinds := '{}';
    v_parts := ckp._adopts(v_detail) || ARRAY(SELECT i.body->>(C||'adopts') FROM ckp.instances i WHERE v_detail->>'replaces' IN (i.body->>'@id', 'urn:ckp:instance:'||i.id) AND i.body->>'type' = C||'Adoption');
    FOREACH v_iri IN ARRAY v_parts LOOP
      v_kinds := v_kinds || ckp._speaks_of(pgrdf.graph_id(v_iri), array_remove(ARRAY['urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || ckp._adopted_graphs(p_project), v_iri));
      SELECT m.adoption, p.types, p.rules INTO v_pin FROM ckp._modules(p_project) m LEFT JOIN ckp.adoption_pins p ON p.adoption = m.adoption WHERE m.module = v_iri;
      v_kinds := v_kinds || COALESCE(v_pin.types, '{}');
      -- the rules of an adopted module are in force as they are now, so the news is against what was agreed on
      IF v_op = 'adopt_module' AND v_iri = v_detail->>'adopts' AND v_pin.adoption IS NOT NULL THEN v_look := v_look || jsonb_build_object('agreed', v_pin.rules); END IF;
    END LOOP;
  ELSE
    v_kinds := ARRAY[COALESCE(v_detail->>'class', v_detail->>'targetClass', p_prop->>(C||'about'))];
  END IF;
  v_kinds := ckp._and_below(v_kinds, v_comp);
  -- the newest 200, and of every type some
  SELECT COALESCE(array_agg(x.id ORDER BY x.ts_created DESC, x.id DESC), '{}') INTO v_ids
    FROM (SELECT y.id, y.ts_created FROM (SELECT c.id, c.ts_created, row_number() OVER (PARTITION BY c.kind ORDER BY c.ts_created DESC, c.id DESC) AS n FROM ckp._concerned(p_project, v_kinds) c) y ORDER BY y.n, y.ts_created DESC, y.id DESC LIMIT 200) x;
  RETURN v_look || jsonb_build_object('book', ckp._book(v_comp), 'had', to_jsonb(ckp._types_in(v_comp)), 'ids', to_jsonb(v_ids), 'unmet', to_jsonb(ckp._unmet(v_ids, p_project, v_comp::int)),
    'counts', CASE WHEN cardinality(v_ids) = 0 THEN '{}' ELSE (SELECT jsonb_object_agg(n.kind, n.n) FROM (SELECT c.kind, count(*) AS n FROM ckp._concerned(p_project, v_kinds) c GROUP BY 1) n) END);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._about_what(p_prop jsonb, p_graph bigint, p_new boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(CASE
      WHEN x.op = 'set_kernel_policy'    THEN jsonb_build_object('kind', 'policy', 'label', x.detail->'field')
      WHEN x.op = 'add_affordance'       THEN jsonb_build_object('kind', 'verb', 'label', x.detail->'verb')
      WHEN x.op = 'add_proof_obligation' THEN jsonb_build_object('kind', 'check', 'label', x.detail->'obligation')
      WHEN x.op LIKE '%module' AND jsonb_array_length(x.detail->'modules') > 1 THEN jsonb_build_object('kind', 'module', 'count', jsonb_array_length(x.detail->'modules'))
      WHEN x.op LIKE '%module'           THEN jsonb_build_object('kind', 'module', 'iri', m->'iri', 'label', m->'label')
      ELSE jsonb_build_object('kind', 'type', 'iri', t.iri, 'label', COALESCE(NULLIF(x.detail->>'label', ''), ckp._called(t.iri, CASE WHEN starts_with(t.iri, x.C) THEN pgrdf.graph_id('urn:ckp:core') ELSE p_graph END))) END
    || CASE WHEN p_new THEN '{"new": true}' ELSE '{}' END::jsonb)
    FROM (SELECT p_prop->>(C||'proposalOp') AS op, COALESCE(p_prop->'proposalDetail', '{}') AS detail, C FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) c) x
         CROSS JOIN LATERAL (SELECT COALESCE(x.detail->'module', x.detail->'modules'->0) AS m) m
         CROSS JOIN LATERAL (SELECT COALESCE(x.detail->>'class', x.detail->>'targetClass', p_prop->>(x.C||'about')) AS iri) t
$function$
;

CREATE OR REPLACE FUNCTION ckp._rules_changed(p_project text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'rules_changed', 'kernel', p_project,
    'hint', format('what this changes in %s is not what it was when it was proposed, so it does not take effect. Look at it and propose it again', p_project))
$function$
;

CREATE OR REPLACE FUNCTION ckp._look_after(p_prop jsonb, p_project text, p_was jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_op     text  := p_prop->>(C||'proposalOp');
  v_detail jsonb := COALESCE(p_prop->'proposalDetail', '{}');
  v_shows  jsonb := jsonb_build_object('at', p_was->'at');
  v_comp   int;
  v_is     jsonb;
  v_has    text[];
  v_change jsonb;
  v_book   jsonb;
  v_shown  jsonb := (SELECT s.base->'does' FROM ckp.shown s WHERE s.proposal = p_prop->>'@id');
  v_kinds  text[];
  v_ids    text[];
  v_no     text[];
  v_before text[] := ARRAY(SELECT jsonb_array_elements_text(p_was->'unmet'));
  v_count  bigint;
  v_type   text;
BEGIN
  IF v_op IN ('add_affordance', 'add_proof_obligation') THEN RETURN v_shows || jsonb_build_object('about', ckp._about_what(p_prop, NULL, (p_was->>'new')::boolean)); END IF;
  v_comp := ckp._composed_shapes(p_project);
  IF v_op IN ('set_kernel_policy', 'set_transition_map') THEN
    v_is := ckp._today(p_prop, p_project);
    v_shows := v_shows || jsonb_build_object('about', ckp._about_what(p_prop, v_comp, false), 'base', jsonb_build_object('today', p_was->'today'))
      || CASE WHEN p_was->'today' = 'null' THEN '{}' ELSE jsonb_build_object('before', p_was->'today') END || CASE WHEN v_is IS NULL THEN '{}' ELSE jsonb_build_object('after', v_is) END;
    IF v_op = 'set_kernel_policy' THEN RETURN v_shows; END IF;
    -- a record in a state the map does not know can not go anywhere
    RETURN v_shows || (SELECT jsonb_build_object('records', jsonb_build_object('count', count(*), 'unmet', count(*) FILTER (WHERE r.lost), 'unmetBefore', count(*) FILTER (WHERE r.lost AND r.was),
        'examples', COALESCE((jsonb_agg(ckp._example(r.id, r.body) ORDER BY r.ts_created DESC, r.id DESC) FILTER (WHERE r.lost AND NOT r.was)) #- '{3}', '[]')))
      FROM (SELECT i.id, i.body, i.ts_created, NOT ckp._knows_state(v_is, s.state) AS lost, NOT ckp._knows_state(p_was->'today', s.state) AS was
              FROM ckp.instances i CROSS JOIN LATERAL (SELECT COALESCE(i.body->>'urn:ckp:board/lifecycle_state', i.body->>'state', i.body->>(C||'lifecycle_state'), 'planned') AS state) s
             WHERE i.body->>'type' = v_detail->>'targetClass' AND NOT i.body ? (C||'retiredAtEpoch') AND ckp._record_kernel(i.body) = p_project) r);
  END IF;

  v_has := ckp._types_in(v_comp);
  IF p_was ? 'agreed' THEN
    v_book := ckp._book(pgrdf.graph_id(v_detail->>'adopts'));
    v_change := ckp._book_change(NULLIF(p_was->'agreed', 'null'), v_book, NULL, v_has);
  ELSE
    v_book := ckp._book(v_comp);
    v_change := ckp._book_change(p_was->'book', v_book, ARRAY(SELECT jsonb_array_elements_text(p_was->'had')), v_has);
  END IF;
  v_kinds := ckp._and_below(ARRAY(SELECT jsonb_array_elements_text(v_change->'kinds') UNION (SELECT jsonb_array_elements_text(p_was->'had') EXCEPT SELECT unnest(v_has))), v_comp);
  SELECT COALESCE(sum(n.value::bigint), 0) INTO v_count FROM jsonb_each_text(p_was->'counts') n WHERE '*' = ANY (v_kinds) OR n.key = ANY (v_kinds);
  SELECT COALESCE(array_agg(x.id ORDER BY x.n), '{}') INTO v_ids FROM jsonb_array_elements_text(p_was->'ids') WITH ORDINALITY x(id, n) JOIN ckp.instances i ON i.id = x.id WHERE '*' = ANY (v_kinds) OR i.body->>'type' = ANY (v_kinds);
  v_no := ckp._unmet(v_ids, p_project, v_comp);
  v_type := CASE WHEN v_op LIKE 'add%' THEN COALESCE(v_detail->>'class', v_detail->>'targetClass', p_prop->>(C||'about')) END;
  RETURN v_shows || jsonb_build_object(
      'about', ckp._about_what(p_prop, v_comp, CASE WHEN v_type IS NULL THEN v_op = 'adopt_module' AND NOT p_was ? 'agreed' ELSE NOT p_was->'had' ? v_type END),
      'rules', v_change->'rules',
      'records', jsonb_build_object('count', v_count, 'unmet', cardinality(v_no), 'unmetBefore', (SELECT count(*) FROM unnest(v_no) n WHERE n = ANY (v_before)),
          'examples', COALESCE((SELECT jsonb_agg(ckp._example(i.id, i.body) ORDER BY x.n) FROM (SELECT u.id, u.n FROM unnest(v_ids) WITH ORDINALITY u(id, n) WHERE u.id = ANY (v_no) AND NOT u.id = ANY (v_before) ORDER BY u.n LIMIT 3) x JOIN ckp.instances i ON i.id = x.id), '[]'))
        || CASE WHEN v_count > cardinality(v_ids) THEN jsonb_build_object('checked', cardinality(v_ids)) ELSE '{}' END)
    || CASE WHEN v_type IS NOT NULL AND v_change->'base' <> '{}' THEN ckp._used_by(p_project, v_kinds) ELSE '{}' END
    -- a module that changed is found by its digest. Of its rules only what they change is looked at again.
    || jsonb_build_object('base', jsonb_build_object('does', v_change->'does')
      || CASE v_op WHEN 'drop_module' THEN '{}' WHEN 'adopt_module' THEN CASE WHEN p_was ? 'agreed' THEN '{}' ELSE jsonb_build_object('rules', (SELECT COALESCE(jsonb_object_agg(b.key, b.value), '{}') FROM jsonb_each(v_change->'base') b WHERE b.value <> 'null')) END
         ELSE jsonb_build_object('rules', v_change->'base') END
      -- everything that was shown is so, and nothing else has changed
      || CASE WHEN EXISTS (SELECT 1 FROM jsonb_each_text(v_shown) s WHERE s.value <> ckp._rule_mark(v_book->s.key)) OR EXISTS (SELECT 1 FROM jsonb_object_keys(v_change->'does') k WHERE NOT v_shown ? k) THEN '{"differs": true}' ELSE '{}' END::jsonb);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._knows_state(p_map jsonb, p_state text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_typeof(p_map) = 'object' AND (p_map ? p_state OR EXISTS (SELECT 1 FROM jsonb_each(p_map) m WHERE m.value ? p_state))
$function$
;

CREATE OR REPLACE FUNCTION ckp._example(p_id text, p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object('id', COALESCE(p_body->>'@id', p_id), 'label', left(COALESCE(p_body->>'http://www.w3.org/2000/01/rdf-schema#label', p_body->>'label',
    (SELECT b.value #>> '{}' FROM jsonb_each(p_body) b WHERE b.key ~ '[/#:](name|title|label)$' AND jsonb_typeof(b.value) = 'string' ORDER BY b.key LIMIT 1)), 120)))
$function$
;

CREATE OR REPLACE FUNCTION ckp._used_by(p_project text, p_kinds text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH k AS MATERIALIZED (
    SELECT n.kernel, (SELECT count(*) FROM ckp.instances i WHERE i.body->>'type' = ANY (p_kinds) AND NOT i.body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch' AND ckp._record_kernel(i.body) = n.kernel) AS records
      FROM (SELECT DISTINCT ckp._project_of(i.body->>'https://conceptkernel.org/ontology/v3.11/core#intoProject') AS kernel FROM ckp.instances i
             WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#adopts' = format('urn:ckp:%s/kernel/ck', p_project)) n
     WHERE n.kernel <> p_project AND format('urn:ckp:%s/kernel/ck', p_project) = ANY (ckp._adopted_graphs(n.kernel)))
  SELECT CASE WHEN count(*) = 0 THEN '{}' ELSE jsonb_build_object('usedBy', jsonb_build_object('count', count(*),
           'kernels', (SELECT jsonb_agg(jsonb_build_object('name', x.kernel, 'records', x.records) ORDER BY x.records DESC, x.kernel) FROM (SELECT * FROM k ORDER BY k.records DESC, k.kernel LIMIT 5) x))) END FROM k
$function$
;

CREATE OR REPLACE FUNCTION ckp._keep_shown(p_about text, p_res jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
BEGIN
  IF p_res->'shows' IS NULL THEN RETURN p_res; END IF;
  INSERT INTO ckp.shown AS s (proposal, shows, base) VALUES (p_about, (p_res->'shows') - 'base', p_res->'shows'->'base')
  ON CONFLICT (proposal) DO UPDATE SET shows = EXCLUDED.shows, base = EXCLUDED.base;
  RETURN p_res #- '{shows,base}';
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._outdated(p_prop jsonb, p_project text, p_now jsonb DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_no   jsonb := ckp._module_moved(p_prop, p_project);
  v_base jsonb;
  v_now  jsonb := p_now;
BEGIN
  IF v_no IS NOT NULL THEN RETURN v_no; END IF;
  SELECT s.base INTO v_base FROM ckp.shown s WHERE s.proposal = p_prop->>'@id';
  IF COALESCE(v_base->'rules', '{}') <> '{}' AND v_now IS NULL THEN
    v_now := ckp._book(COALESCE(pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', p_project)), pgrdf.graph_id('urn:ckp:core'))); END IF;
  IF (v_base ? 'today' AND v_base->'today' IS DISTINCT FROM COALESCE(ckp._today(p_prop, p_project), 'null'))
     OR EXISTS (SELECT 1 FROM jsonb_each(v_base->'rules') b WHERE b.value IS DISTINCT FROM ckp._rule_core(v_now->b.key)) THEN
    RETURN ckp._rules_changed(p_project);
  END IF;
  RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._unreadable_rule(p_op text, p_said text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_said LIKE 'validate: shapes compile failed%' THEN jsonb_build_object('ok', false, 'refused', true) || CASE WHEN p_op LIKE '%module' THEN '{"error": "module_apply_refused", "sqlstate": "55000"}' ELSE '{"error": "op_translate_failed", "sqlstate": "22023"}' END::jsonb
    || jsonb_build_object('detail', regexp_replace(p_said, '^validate: shapes compile failed: *', 'a rule can not be read: ')) END
$function$
;

CREATE OR REPLACE FUNCTION ckp._try_out(p_about text, p_op text, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_res  jsonb;
  v_told text;
BEGIN
  BEGIN
    PERFORM set_config('ckp.project', p_project, true);
    v_res := ckp._enact(p_about, p_project, 0, 0);
    RAISE EXCEPTION 'tried out' USING ERRCODE = 'CK002', DETAIL = v_res::text;
  EXCEPTION
    WHEN SQLSTATE 'CK002' THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      v_res := v_told::jsonb;
    WHEN OTHERS THEN
      v_res := COALESCE(ckp._unreadable_rule(p_op, SQLERRM), jsonb_build_object('ok', false, 'sqlstate', '55000', 'error', CASE p_op WHEN 'add_affordance' THEN 'affordance_register_failed' WHEN 'add_proof_obligation' THEN 'obligation_register_failed'
        WHEN 'set_kernel_policy' THEN 'policy_apply_refused' WHEN 'adopt_module' THEN 'module_apply_refused' WHEN 'drop_module' THEN 'module_apply_refused' ELSE 'graph_apply_failed' END, 'detail', SQLERRM));
  END;
  -- terms first seen inside an undone block are poisoned in the engine's cache (0.4.71)
  IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
  RETURN v_res;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_proposal(p_about text, p_vote jsonb DEFAULT NULL)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (ledger_seq, subject, payload, headers)
  SELECT l.seq, format('event.kernel.%s.proposal', p->>'kernel'), convert_to((p - 'agreement' || jsonb_build_object('waitingFor', p->'agreement'->'waitingFor')
           || CASE WHEN p_vote IS NULL THEN '{}' ELSE jsonb_build_object('vote', jsonb_strip_nulls(p_vote - 'id')) END)::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', l.seq::text, 'Content-Type', 'application/json',
           'Nats-Msg-Id', format('proposal-%s-%s', pg_current_xact_id(), substring(p_about from '[0-9]+$')), 'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM ckp._proposal_line(p_about) p
         -- a client takes a second message with the same Ck-Seq on one subject for a repeat
         CROSS JOIN LATERAL (SELECT max(g.seq) AS seq FROM ckp.ledger g WHERE g.instance_id IN (p_vote->>'id', substring(p_about from '[^#]*$'))) l
$function$
;

CREATE OR REPLACE FUNCTION ckp._proposal_line(p_about text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('id', p_about, 'op', i.body->(C||'proposalOp'), 'about', COALESCE((SELECT s.shows->'about' FROM ckp.shown s WHERE s.proposal = p_about), ckp._about_what(i.body, NULL, false)),
           'kernel', substring(i.body->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/'), 'state', i.body->(C||'proposalState'),
           'by', ckp._chat_shown(concat_ws('_', substring(i.body->>(C||'createdBy') from '^urn:ckp:participant:(.*)$'), i.body->>(C||'session'))), 'agreement', ckp._agreement(p_about))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) c JOIN ckp.instances i ON i.body->>'@id' = p_about AND i.body->>'type' = C||'Proposal'
   LIMIT 1
$function$
;

CREATE OR REPLACE FUNCTION ckp._proposal(p_about text, p_now jsonb DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT l.line - 'about' - 'agreement' || jsonb_strip_nulls(jsonb_build_object('at', ckp._utc(i.ts_created),
           'reason', (SELECT s.reason FROM ckp._said(p_about) s WHERE s.by = i.body->>(C||'createdBy') ORDER BY s.nth LIMIT 1),
           'stateReason', CASE WHEN l.line->>'state' = 'rejected' THEN COALESCE(i.body->>(C||'reason'), (SELECT string_agg(n->>'reason', ' · ') FROM jsonb_array_elements(l.line->'agreement'->'rejectedBy') n)) END,
           'outdated', (SELECT jsonb_build_object('hint', o->'hint', 'code', o->'error') FROM ckp._outdated(i.body, l.line->>'kernel', p_now) o WHERE l.line->>'state' = 'pending' AND o IS NOT NULL)))
         || jsonb_build_object('agreement', l.line->'agreement', 'detail', i.body->'proposalDetail')
         || COALESCE((SELECT jsonb_build_object('shows', s.shows) FROM ckp.shown s WHERE s.proposal = p_about), '{}')
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) c JOIN ckp.instances i ON i.body->>'@id' = p_about AND i.body->>'type' = C||'Proposal'
         CROSS JOIN LATERAL (SELECT ckp._proposal_line(p_about) AS line) l
   LIMIT 1
$function$
;

CREATE OR REPLACE FUNCTION ckp._proposals_of(p_project text, p_state text)
 RETURNS TABLE(iri text, nth bigint)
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

CREATE OR REPLACE FUNCTION ckp.recall_proposals(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text   := 'https://conceptkernel.org/ontology/v3.11/core#';
  STATES  text[] := ARRAY['pending', 'applied', 'rejected', 'all'];
  v_proj  text   := ckp._project();
  v_id    text   := NULLIF(btrim(p_payload->>'id'), '');
  v_state text   := COALESCE(NULLIF(btrim(p_payload->>'state'), ''), 'pending');
  v_limit int    := CASE WHEN p_payload->>'limit' ~ '^[0-9]{1,6}$' THEN LEAST(GREATEST((p_payload->>'limit')::int, 1), 50) ELSE 10 END;
  v_res   jsonb;
  v_iris  text[];
  v_now   jsonb;
  v_total bigint;
BEGIN
  IF v_state <> ALL (STATES) THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_state', 'state', v_state, 'allowed', to_jsonb(STATES), 'hint', 'state is pending, applied, rejected or all'); END IF;
  v_res := jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', (SELECT jsonb_build_object('pending', count(*), 'needsPerson', count(*) FILTER (WHERE ckp._agreement(o.iri)->'waitingFor' ?| ARRAY['person', 'named-person', 'owner']))
             FROM ckp._proposals_of(v_proj, 'pending') o));
  IF v_id IS NOT NULL THEN
    SELECT i.body->>'@id' INTO v_id FROM ckp.instances i WHERE (i.body->>'@id' = v_id OR i.id = v_id) AND i.body->>'type' = C||'Proposal';
    IF v_id IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_proposal', 'id', p_payload->'id', 'hint', 'no proposal has this id. proposal.recall without `id` lists those about this kernel'); END IF;
    RETURN v_res || jsonb_build_object('proposals', jsonb_build_array(ckp._proposal(v_id)), 'more', 0);
  END IF;
  SELECT count(*), (array_agg(o.iri ORDER BY o.nth DESC))[1:v_limit] INTO v_total, v_iris FROM ckp._proposals_of(v_proj, v_state) o;
  -- the rules of the kernel are read once for all of them
  IF EXISTS (SELECT 1 FROM ckp.shown s WHERE s.proposal = ANY (v_iris) AND s.base ? 'rules') THEN
    v_now := ckp._book(COALESCE(pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', v_proj)), pgrdf.graph_id('urn:ckp:core'))); END IF;
  RETURN v_res || jsonb_build_object('proposals', COALESCE((SELECT jsonb_agg(ckp._proposal(u.iri, v_now) ORDER BY u.n) FROM unnest(v_iris) WITH ORDINALITY u(iri, n)), '[]'), 'more', v_total - COALESCE(cardinality(v_iris), 0));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._proposals_waiting(p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH w AS MATERIALIZED (SELECT o.iri, o.nth, ckp._proposal_line(o.iri) AS line FROM ckp._proposals_of(p_project, 'pending') o),
       v AS MATERIALIZED (SELECT w.*, NOT EXISTS (SELECT 1 FROM ckp.instances i CROSS JOIN LATERAL ckp._voice(i.body->>'https://conceptkernel.org/ontology/v3.11/core#createdBy', p_project) s
                             WHERE i.body->>'@id' = w.iri AND s.role IN ('own-bot', 'person')) AS theirs FROM w WHERE line->'agreement'->'waitingFor' ?| ARRAY['person', 'named-person', 'owner', 'own-bot']),
       y AS (SELECT * FROM v ORDER BY theirs, nth DESC LIMIT 3)
  SELECT jsonb_build_object('pending', (SELECT count(*) FROM w), 'needsYou', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(y.line - 'agreement' - 'kernel' - 'state' || jsonb_build_object(
           'reason', (SELECT s.reason FROM ckp._said(y.iri) s ORDER BY s.nth LIMIT 1), 'waitingFor', y.line->'agreement'->'waitingFor')) ORDER BY y.theirs, y.nth DESC) FROM y), '[]'))
$function$
;

CREATE OR REPLACE FUNCTION ckp._enact(p_about text, p_project text, p_approvals integer, p_quorum integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C           text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_about     text := p_about;
  v_proj      text := p_project;
  v_approvals int  := p_approvals;
  v_quorum    int  := p_quorum;
  v_prop      jsonb;
  v_pid       text;
  v_op        text;
  v_epoch     int;
  v_new_body  jsonb;
  v_ttl       text;
  v_ga        jsonb;
  v_applied   jsonb := jsonb_build_object('graph_changed', false);
  v_was       jsonb;      -- how things were before
  v_kgraph    int;
  v_said      text[];
  v_says      text[];
BEGIN
  SELECT id, body INTO v_pid, v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Proposal';
  v_op := v_prop->>(C||'proposalOp');
  v_ga := ckp._type_refusal(v_prop, v_proj);
  IF v_ga IS NOT NULL THEN RETURN v_ga; END IF;
  -- 0.6.2: the epoch and the rest too, see ckp._leaving. When this fails, ckp._settle takes it back.
  IF v_op = 'drop_module' THEN PERFORM set_config('ckp.removing', 'on', true); END IF;
  v_was := ckp._look_before(v_prop, v_proj);

  -- 4a. GRAPH APPLY (shape ops) — translate the op into the kernel graph (the §5.2 EFFECT).
  BEGIN
    v_kgraph := pgrdf.graph_id(format('urn:ckp:%s/kernel/ck', v_proj));
    v_ttl := ckp._op_to_ttl(v_prop, v_kgraph);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_translate_failed', 'sqlstate', '22023', 'detail', SQLERRM);
  END;
  IF v_ttl IS NOT NULL THEN
    v_said := ckp._said_in(v_kgraph);
    IF v_kgraph IS NOT NULL THEN PERFORM ckp._unsay(v_prop, v_kgraph); END IF;
    v_ga := ckp.apply_shape_ttl(v_ttl, v_proj);
    IF (v_ga->>'ok') IS DISTINCT FROM 'true' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'graph_apply_failed', 'sqlstate', '55000', 'detail', v_ga);
    END IF;
    -- 0.6.3: what is really new, and what is gone. Said again in the same words, it is neither.
    v_says := ckp._said_in((v_ga->>'kernel_graph')::bigint);
    v_applied := (SELECT jsonb_build_object('graph_changed', x.new + x.gone > 0, 'applied_quads', x.new, 'removed_quads', x.gone)
      FROM (SELECT (SELECT count(*) FROM (SELECT unnest(v_says) EXCEPT SELECT unnest(v_said)) n) AS new, (SELECT count(*) FROM (SELECT unnest(v_said) EXCEPT SELECT unnest(v_says)) g) AS gone) x);
  END IF;

  -- 4a-bis. KERNEL POLICY — see ckp._set_kernel_policy. No shape projection: _op_to_ttl
  -- returns NULL for this op and the graph is untouched.
  IF v_op = 'set_kernel_policy' THEN
    v_ga := ckp._set_kernel_policy(v_prop, v_proj);
    IF (v_ga->>'ok') IS DISTINCT FROM 'true' THEN
      RETURN v_ga;
    END IF;
    v_applied := v_applied || jsonb_build_object('policy', v_ga->'policy');
  END IF;

  -- 4a-ter. MODULES (0.6.2) — see ckp._change_modules. Before the epoch, whose digests then are those
  -- of the rules with the module, or without it.
  IF v_op IN ('adopt_module', 'drop_module') THEN
    BEGIN
      v_ga := ckp._change_modules(v_prop, v_proj);
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'module_apply_refused', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
    IF (v_ga->>'ok') IS DISTINCT FROM 'true' THEN RETURN v_ga; END IF;
    v_applied := v_applied || (v_ga - 'ok');
  END IF;

  -- 4b. CASCADE — epoch advance, and it MUST produce a sealed Materialization
  --     (P0-E, pgCK#28). The epoch is not a counter: the bump recompiles the
  --     plan surface (compile_plans + plan_cache_clear inside bump_epoch), and
  --     the rebuild is SEALED as a first-class ckp:Materialization that
  --     produces a ckp:Epoch carrying the surface digest. All in THIS txn: if
  --     the Materialization or Epoch fails its shape gate, the whole apply
  --     rolls back — a bumped epoch with no valid Materialization cannot
  --     commit. "Show me the Materialization that produced this epoch, and
  --     re-derive the surface at that epoch" is answerable from the seals.
  DECLARE
    -- this project's epoch, not a fixed kernel's: reading one kernel's epoch
    -- while bumping another's makes every other kernel restart from 1.
    -- 0.4.90 (§2): was COALESCE(...,1) while all six read sites use 0 — the two
    -- planes rendered the SAME absent row as different numbers. One convention now.
    v_from   int := COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = v_proj), 0);
    v_comp_e int;
    v_srcd   text;
    v_surfd  text;
    v_kiri   text := format('urn:ckp:%s/kernel/ck', v_proj);
    v_eiri   text;
    v_miri   text;
  BEGIN
    -- bump THIS project's epoch. Hard-coded, it advanced one kernel's epoch on
    -- every apply by anyone, so every other kernel's epoch never moved and its
    -- plans were recompiled under a name it does not own.
    v_epoch := ckp.bump_epoch(v_proj);           -- recompiles plans + clears cache (same txn)
    v_comp_e := ckp._composed_shapes(v_proj);    -- rebuild the enforcement surface from the new shapes
    v_srcd  := ckp._surface_digest(pgrdf.add_graph(v_kiri));   -- the governed source shapes
    v_surfd := ckp._surface_digest(v_comp_e);                  -- the enforcement surface produced
    v_eiri  := format('urn:ckp:%s/epoch/%s', v_proj, v_epoch);
    v_miri  := format('urn:ckp:%s/materialization/%s', v_proj, v_epoch);
    -- the Epoch resource: the position, named by the digest of its surface.
    -- 0.4.67: TWO digest planes, each named for what it pins. surfaceDigest is
    -- the COPY plane — this store's bytes, what surface.check compares in-store
    -- and what the digest-match obligation consults; it moves on reload and is
    -- never cross-bench identity. structuralDigest is the plane that survives
    -- reload (first-degree bnode-signature algorithm, fleet-shared) — the one a
    -- third party CAN recompute from the published modules, and the one a
    -- cross-store verifier cites. Nobody minted early: this key ships in the
    -- same act as the code that derives it.
    PERFORM ckp.seal('epoch-'||v_proj||'-'||v_epoch, jsonb_build_object(
      'type', C||'Epoch', '@id', v_eiri,
      C||'epoch', to_jsonb(v_epoch),
      C||'surfaceDigest', v_surfd,
      C||'structuralDigest', ckp._structural_digest(v_comp_e)));
    -- 0.4.97 (E-1): the live epoch row records the surface it ran under, from the
    -- SAME v_surfd that was just sealed into the Epoch. One computation, three
    -- writers — the table cannot drift from the seal, which is the whole failure
    -- D-1 was about one layer over.
    UPDATE ckp.kernel_epoch SET surface_digest = v_surfd WHERE kernel = v_proj;

    -- the Materialization: the sealed rebuild that produced that epoch.
    PERFORM ckp.seal('mat-'||v_proj||'-'||v_epoch, jsonb_build_object(
      'type', C||'Materialization', '@id', v_miri,
      C||'materializes', v_kiri,
      C||'fromEpoch', to_jsonb(v_from),
      C||'toEpoch', to_jsonb(v_epoch),
      C||'sourceDigest', v_srcd,
      C||'surfaceDigest', v_surfd,
      C||'producesEpoch', v_eiri));
  END;

  -- 4c. QUERY AFFORDANCE (Tier 2 3/3b) — an add_affordance carrying query text is compiled into
  --     ckp.plans + registered plane='query', keyed to the new epoch (governed, sealed).
  IF v_op = 'add_affordance' AND (v_prop->'proposalDetail' ? 'query') THEN
    BEGIN
      PERFORM ckp.register_query_affordance(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('query_affordance', v_prop->'proposalDetail'->>'verb');
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'affordance_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  -- 4c-bis. DELEGATE AFFORDANCE (0.4.113) — an
  --     add_affordance with delegate:true projects a ROUTE: the registry row
  --     (delegate=true, the declared topics) that ckp._dispatch_route resolves
  --     to the 0A000 seam, and the sealed ckp:Affordance that declares it —
  --     both halves in one act, the 0.4.85/0.4.105 rule. No plan is compiled:
  --     the tool tier computes. Until this branch existed the door could
  --     describe a delegated verb and never route one.
  IF v_op = 'add_affordance' AND COALESCE((v_prop->'proposalDetail'->>'delegate')::boolean, false) THEN
    BEGIN
      PERFORM ckp.register_delegate_affordance(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('delegate_affordance', v_prop->'proposalDetail'->>'verb');
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'affordance_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  -- 4d. PROOF OBLIGATION (0.4.65, §5b) — the seal-exit dual of 4c: where
  --     add_affordance opens a dispatch entry, add_proof_obligation closes the
  --     seal's exit with a check every future seal of the target type must
  --     satisfy. The registry row is the projected change (P0-E honoured);
  --     removal travels the same governed road with detail.active=false.
  IF v_op = 'add_proof_obligation' THEN
    BEGIN
      PERFORM ckp.register_proof_obligation(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('proof_obligation', v_prop->'proposalDetail'->>'obligation',
                                                   'obligation_active', COALESCE(v_prop->'proposalDetail'->>'active','true'));
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'obligation_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  v_new_body := v_prop || jsonb_build_object(C||'proposalState', 'applied', C||'appliedEpoch', v_epoch::text);
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_pid, v_new_body);
  PERFORM set_config('ckp.governed_act', '', true);
  IF v_op = 'drop_module' THEN PERFORM set_config('ckp.removing', '', true); END IF;
  IF v_applied->>'graph_changed' = 'true' THEN PERFORM ckp._tell_adopters(format('urn:ckp:%s/kernel/ck', v_proj)); END IF;

  RETURN jsonb_build_object('ok', true, 'proposal', v_about, 'state', 'applied', 'epoch', v_epoch,
                            'op', v_op, 'approvals', v_approvals, 'quorum', v_quorum,
                            'applied', v_applied, 'shows', ckp._look_after(v_prop, v_proj, v_was),
                            'verified', ckp.verify(v_pid));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.apply(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_about text := p_payload->>'about';
  v_prop  jsonb;
  v_res   jsonb;
BEGIN
  IF v_about IS NULL OR v_about !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_about', 'sqlstate', '22023', 'about', v_about);
  END IF;
  SELECT body INTO v_prop FROM ckp.instances
   WHERE body->>'@id' = v_about AND body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Proposal';
  IF v_prop IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_proposal', 'sqlstate', '42704', 'about', v_about);
  END IF;
  IF ckp._agreement(v_about) IS NULL THEN RETURN ckp._no_kernel(v_prop); END IF;
  v_res := ckp._settle(v_about);
  IF v_res->>'state' IN ('applied', 'rejected') AND v_prop->>'https://conceptkernel.org/ontology/v3.11/core#proposalState' = 'pending' THEN PERFORM ckp._tell_proposal(v_about); END IF;
  IF v_res->>'state' = 'pending' AND (v_res->>'ok')::boolean THEN
    RETURN v_res || jsonb_build_object('ok', false, 'refused', true, 'error', 'quorum_not_met', 'sqlstate', '55000');
  END IF;
  -- 0.6.2: who voted has voted, but who asks for it to be done is told that it was not
  IF v_res ? 'refusal' THEN
    RETURN (v_res - 'refusal') || jsonb_build_object('ok', false, 'refused', true, 'sqlstate', v_res->'refusal'->'sqlstate', 'error', v_res->'refusal'->'code', 'hint', v_res->'refusal'->'hint'); END IF;
  RETURN v_res;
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
  ELSIF p_verb = 'proposal.recall' THEN
    RETURN ckp.recall_proposals(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb IN ('wave.open', 'wave.invite', 'wave.join', 'wave.leave', 'wave.close', 'wave.status') THEN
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

  WHEN 'authority.mine' THEN
    PERFORM ckp._note_chat(p_payload->>'threadName', p_payload->>'tool', p_payload->>'was');
    res := ckp.authority_of(NULL) || ckp._arrival_report(v_proj)
           || jsonb_build_object('memory', ckp._memory(v_proj), 'proposals', ckp._proposals_waiting(v_proj), 'changedModules', ckp._changed_modules(v_proj)) || ckp._my_wave();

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
    'adoption.check', 'affordances', 'authority.mine', 'concept.match', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.query', 'instance.reach', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'proposal.recall', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp._settle(p_about text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_pid     text;
  v_prop    jsonb;
  v_a       jsonb := ckp._agreement(p_about);
  v_n       int   := jsonb_array_length(v_a->'approvedBy');
  v_q       int;
  v_project text;
  v_was     text  := current_setting('ckp.project', true);
  v_res     jsonb;
  v_no      jsonb;
  v_detail  text;
BEGIN
  SELECT id, body INTO v_pid, v_prop FROM ckp.instances
   WHERE body->>'@id' = p_about AND body->>'type' = C||'Proposal';
  v_project := substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/');
  v_q := COALESCE((v_prop->>(C||'requiresQuorum'))::int, 1);
  v_res := jsonb_build_object('ok', true, 'proposal', p_about, 'approvals', v_n, 'quorum', v_q, 'agreement', v_a);

  IF v_prop->>(C||'proposalState') = 'applied' THEN
    RETURN v_res || jsonb_build_object('state', 'applied', 'already', true,
                                       'epoch', (v_prop->>(C||'appliedEpoch'))::int);
  ELSIF v_prop->>(C||'proposalState') IN ('rejected', 'draft') THEN
    RETURN v_res || jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000',
      'error', 'proposal_not_pending', 'state', v_prop->>(C||'proposalState'));
  END IF;

  IF v_a->>'state' = 'rejected' THEN
    PERFORM ckp._make_record(v_project, v_pid, v_prop || jsonb_build_object(C||'proposalState', 'rejected'));   -- 0.6.2: it stays in its kernel, whoever said no
    RETURN v_res || jsonb_build_object('state', 'rejected');
  END IF;
  -- 0.6.2: looked at with every vote, so that nobody is asked any longer about what is not there.
  -- 0.6.3: and about what is not as it was shown.
  IF v_prop->>(C||'proposalOp') IN ('add_class', 'add_property', 'set_transition_map') AND ckp._gone_modules(v_project) = '{}' THEN PERFORM ckp._composed_shapes(v_project); END IF;
  v_no := ckp._outdated(v_prop, v_project);
  IF v_no IS NOT NULL THEN RETURN v_res || ckp._turned_down(v_pid, v_prop, v_no); END IF;
  IF v_a->>'state' <> 'settled' THEN
    RETURN v_res || jsonb_build_object('state', 'pending');
  END IF;

  BEGIN
    -- The change lands in the kernel it is about, whichever kernel the last voice spoke to.
    PERFORM set_config('ckp.project', v_project, true);
    v_res := ckp._enact(p_about, v_project, v_n, v_q);
    IF v_res->'shows'->'base' ? 'differs' THEN v_res := ckp._rules_changed(v_project); END IF;   -- 0.6.3
    IF (v_res->>'ok') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'enactment refused' USING ERRCODE = 'CK001', DETAIL = v_res::text;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    -- terms first seen inside an aborted block are poisoned in the engine's cache (0.4.71)
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    v_res := CASE WHEN SQLSTATE = 'CK001' THEN v_detail::jsonb
                  ELSE COALESCE(ckp._unreadable_rule(v_prop->>(C||'proposalOp'), SQLERRM), jsonb_build_object('ok', false, 'refused', true, 'error', SQLERRM, 'sqlstate', SQLSTATE)) END;
    IF v_res->>'error' IN ('module_changed', 'rules_changed') THEN   -- in the very moment it was to take effect
      RETURN jsonb_build_object('ok', true, 'proposal', p_about, 'approvals', v_n, 'quorum', v_q) || ckp._turned_down(v_pid, v_prop, v_res); END IF;
    RETURN v_res || jsonb_build_object('proposal', p_about, 'state', 'pending', 'agreement', v_a);
  END;
  PERFORM set_config('ckp.project', COALESCE(v_was, ''), true);
  RETURN ckp._keep_shown(p_about, v_res #- '{shows,base}') || jsonb_build_object('agreement', ckp._agreement(p_about));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._shared_type(p_type text, p_project text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_g text;
BEGIN
  IF p_type IS NULL OR p_type !~ '^[A-Za-z][A-Za-z0-9+.-]*:[A-Za-z0-9+.:#/_-]+$' THEN RETURN false; END IF;
  -- 0.6.3: a type of the law is opened by the law or by the kernel itself, not by a module
  FOR v_g IN SELECT 'urn:ckp:core' UNION SELECT 'urn:ckp:'||p_project||'/kernel/ck' UNION SELECT u FROM unnest(ckp._adopted_graphs(p_project)) u WHERE p_type NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' LOOP
    IF (SELECT COALESCE(j->>'_ask', j->>'boolean') FROM pgrdf.sparql(format(
          'PREFIX ckp: <https://conceptkernel.org/ontology/v3.11/core#> ASK WHERE { GRAPH <%s> { <%s> ckp:sharedRecords true } }',
          v_g, p_type)) j LIMIT 1) = 'true' THEN RETURN true; END IF;
  END LOOP;
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.propose_change(p_kernel_urn text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_core   int  := (SELECT v::int FROM ckp.config WHERE k='core_graph_id');
  -- P0-E (pgCK#28): NO GOVERNED OP WITHOUT A PROJECTOR. An op that cannot
  -- project a change is refused HERE, at propose — never sealed as an inert
  -- "applied" that bumps the epoch and changes nothing. These four have a
  -- projector today: add_class / add_property / set_transition_map translate
  -- via ckp._op_to_ttl; add_affordance registers a query/derived plan at apply.
  -- modify_shape_constraint / set_quorum / set_materialize_policy have none yet
  -- (they would seal and do nothing) — refused until a projector exists,
  -- default-deny per I2. Widening this set requires implementing the projector,
  -- not editing the list. 0.4.65 adds add_proof_obligation (§5b): its projector
  -- is ckp.register_proof_obligation at apply — the obligation registry is the
  -- change it projects, the seal-exit dual of add_affordance's dispatch entry.
  -- 0.4.95 (C-4) — set_kernel_policy joins the closed op set. The law declares
  -- seven Kernel policy properties (weights, decay, thresholds) and states that
  -- each is "an OVERRIDE, sealed only through propose->vote->apply". No projector
  -- could write a Kernel property, so the route the law mandates did not exist and
  -- all seven were unreachable. This is that route.
  -- 0.6.2 — adopt_module and drop_module: ckp._change_modules makes the Adoption, or the Supersession.
  v_ops    text[] := ARRAY['add_class','add_property','set_transition_map','add_affordance','add_proof_obligation','set_kernel_policy','adopt_module','drop_module'];
  v_op     text := p_payload->>'op';
  -- ckp.dispatch calls this with v_proj -- the bare project SEGMENT ('pgck'),
  -- not a URN, despite the parameter name. Defaulting `about` to it produced a
  -- literal where ProposalShape demands sh:IRI, so EVERY proposal that omitted
  -- `about` was refused. Build the kernel IRI when a bare segment arrives.
  v_about  text := COALESCE(p_payload->>'about',
                            CASE WHEN position(':' in p_kernel_urn) > 0 THEN p_kernel_urn
                                 ELSE 'urn:ckp:'||p_kernel_urn||'/kernel/ck' END);
  v_detail jsonb;
  v_quorum int;
  v_pid    text;
  v_body   jsonb;
  v_ttl    text;
  v_report jsonb;
  -- 0.5.2: the kernel this change is about
  v_target text := substring(v_about from '^urn:ckp:([a-z0-9-]+)/');
  v_res    jsonb;
  v_detail_text text;
  v_shown  jsonb := '{}';    -- what the reply says of the detail
  v_try    jsonb;
  v_note   text := 'The change could not take effect, so nothing was recorded. Correct it and propose again.';
BEGIN
  -- 1. INJECTION-SAFE FIELD GATE (mirrors ProposalShape; makes step 2's TTL construction safe).
  -- P0-E, SECOND HALF. That the OP has a projector is not enough: the DETAIL must
  -- carry something to project. add_affordance with an empty detail sealed as
  -- `applied`, bumped the epoch, registered nothing, and returned ok:true with
  -- graph_changed:false and no error anywhere -- measured on pgck, epoch 5 is
  -- exactly that inert applied. Refuse at propose, which is what P0-E promised.
  IF v_op = 'add_affordance' THEN
    v_detail := COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb);
    IF ckp._verb_refusal(COALESCE(v_target, ckp._project()), v_detail->>'verb') IS NOT NULL THEN
      RETURN ckp._verb_refusal(COALESCE(v_target, ckp._project()), v_detail->>'verb') || jsonb_build_object('op', v_op); END IF;
    -- 0.4.113 — A DELEGATE PROJECTS A ROUTE, NOT A QUERY.
    -- The door carried a vocabulary for delegated verbs (delegate, inTopic,
    -- outTopic, the 0A000 seam) and no path that could register one: this gate
    -- demanded detail.query, so the governed route was closed, and a declaration
    -- sealed via instance.create is a fact, never a route (the registry is the
    -- sole routing authority — s94 (a) keeps that). What a delegate projects is
    -- the registry row itself, at apply (ckp.register_delegate_affordance):
    -- that IS a change, so P0-E is honoured. A delegate carrying a query is
    -- refused by name — the tool tier computes; the substrate holds no body.
    IF COALESCE((v_detail->>'delegate')::boolean, false) THEN
      IF NOT (v_detail ? 'verb') THEN
        RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
          'hint', 'a delegate add_affordance needs detail.verb (delegate:true, no query); the apply registers the route and seals its declaration',
          'got', v_detail);
      END IF;
      IF (v_detail ? 'query') OR (v_detail ? 'formula') THEN
        RETURN jsonb_build_object('ok', false, 'error', 'delegate_carries_no_query', 'sqlstate', '22023', 'op', v_op,
          'got', v_detail);
      END IF;
    ELSIF NOT (v_detail ? 'verb') OR NOT (v_detail ? 'query') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
        'hint', 'add_affordance needs detail.verb and detail.query (or detail.verb with delegate:true for a tool-tier verb); without them apply bumps the epoch and registers nothing (P0-E)',
        'got', v_detail);
    ELSIF ckp._query_refusal(v_detail->>'query', v_detail->'params') IS NOT NULL THEN
      RETURN ckp._query_refusal(v_detail->>'query', v_detail->'params') || jsonb_build_object('op', v_op);
    END IF;
  END IF;
  -- add_proof_obligation, same P0-E half: an activation must name the obligation,
  -- its target type AND a check from the fixed registry; a deactivation
  -- ({active:false}) needs only the obligation name. The strict parse (IRI
  -- shape, check-in-registry) lives in ckp.register_proof_obligation — refused
  -- again at apply if it fails there; this gate refuses the detail that could
  -- not project anything at all.
  IF v_op = 'add_proof_obligation' THEN
    v_detail := COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb);
    IF NOT (v_detail ? 'obligation')
       OR (COALESCE(v_detail->>'active','true') <> 'false'
           AND (NOT (v_detail ? 'targetType') OR NOT (v_detail ? 'check'))) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
        'hint', 'add_proof_obligation needs detail.obligation + detail.targetType + detail.check (or detail.obligation + active:false to deactivate); without them apply bumps the epoch and registers nothing (P0-E)',
        'got', v_detail);
    END IF;
  END IF;
  IF v_op IS NULL OR NOT (v_op = ANY(v_ops)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_has_no_projector', 'sqlstate', '22023', 'op', v_op,
                              -- 0.4.112 (rule 19): a refusal that closes a route must OPEN the intended one.
                              'hint', 'a governed op is refused at propose unless it can project a change (P0-E, pgCK#28). To make a module part of the rules use adopt_module {adopts: <module IRI>}, to take one out drop_module {adopts}. Where the agent decides alone, a core#Adoption through instance.create does the same (its declared keys are in surface.declared, instance.validate tries it out)',
                              'allowed', to_jsonb(v_ops));
  END IF;
  IF v_about IS NULL OR v_about !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_about', 'sqlstate', '22023', 'about', v_about);
  END IF;
  IF ckp._agreement_rule(v_target) IS NULL THEN
    RETURN ckp._no_kernel(jsonb_build_object(C||'about', v_about)) || jsonb_build_object('op', v_op);
  END IF;
  BEGIN
    v_quorum := COALESCE((p_payload->>'requires_quorum')::int, 1);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_requires_quorum', 'sqlstate', '22023',
                              'value', p_payload->>'requires_quorum');
  END;
  IF v_quorum < 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_requires_quorum', 'sqlstate', '22023', 'value', v_quorum);
  END IF;
  -- 0.4.107 (C-6): a project that sealed Memberships narrows who may propose.
  DECLARE
    v_tgt text := substring(v_about from '^urn:ckp:([a-z0-9-]+)/');
    v_me  text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  BEGIN
    IF v_tgt IS NOT NULL AND NOT ckp._role_permits(v_tgt, 'urn:ckp:participant:'||ckp.urn_normalise(COALESCE(v_me,'')), 'propose') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
        'error', 'role_required', 'action', 'propose', 'project', v_tgt,
        'hint', 'this project seals Memberships, and yours (if any) holds no Role whose Grant carries permAction ''propose''. Roles narrow: ask the owner for a Membership, or propose against a project that has not narrowed itself.');
    END IF;
  END;

  -- 0.6.2: what a module is, is looked up here and goes into the proposal
  v_detail := COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb);
  IF ckp._detail_refusal(v_op, v_detail) IS NOT NULL THEN RETURN ckp._detail_refusal(v_op, v_detail) || jsonb_build_object('note', v_note); END IF;
  IF v_op IN ('adopt_module', 'drop_module') THEN
    v_res := ckp._module_detail(v_op, v_detail, v_target);
    IF v_res->>'ok' <> 'true' THEN RETURN v_res; END IF;
    v_detail := v_res->'detail';
    v_shown  := jsonb_build_object('detail', v_detail);
  END IF;

  v_pid := 'proposal-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;

  -- 2. AUTHORITATIVE SHACL GATE — validate against ProposalShape (core graph). Values are
  --    field-validated above, so this string build cannot inject a triple.
  v_ttl := '@prefix ckp: <'||C||'> .'||chr(10)||
           '@prefix xsd: <http://www.w3.org/2001/XMLSchema#> .'||chr(10)||
           '<ckp://Proposal#'||v_pid||'> a ckp:Proposal ; ckp:about <'||v_about||'> ; '||
           'ckp:proposalState "pending" ; ckp:requiresQuorum "'||v_quorum::text||'"^^xsd:integer ; '||
           'ckp:proposalOp "'||v_op||'" .';
  v_report := ckp.validate_report(v_ttl, v_core);
  IF (v_report->>'conforms') IS DISTINCT FROM 'true' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'shape_violation', 'sqlstate', '23514', 'violations', v_report->'violations');
  END IF;

  -- 3. SEAL the Proposal{pending} — DATA about the type, not yet the type. ckp.seal writes the
  --    instance + ledger + proof HMAC chain.
  v_body := jsonb_build_object(
    'type',              C||'Proposal',
    '@id',               'ckp://Proposal#'||v_pid,
    C||'about',          v_about,
    C||'proposalState',  'pending',
    C||'proposalOp',     v_op,
    C||'requiresQuorum', v_quorum::text,
    -- accept BOTH spellings: the door historically took 'detail' while the
    -- sealed key is 'proposalDetail', so a caller using the name it reads back
    -- silently got {}.
    'proposalDetail',    v_detail
  );
  -- 0.5.5 — what can never be agreed here is answered before anything is written.
  v_res := ckp._type_refusal(v_body, v_target);
  IF v_res IS NOT NULL THEN
    RETURN v_res || jsonb_build_object('op', v_op, 'note', v_note);
  END IF;

  -- 0.5.2 — proposing is agreeing, and a change that settles at once takes
  -- effect in this call. If it cannot take effect, nothing is recorded: a proposal that
  -- everyone needed has approved and that can never land would only be litter.
  BEGIN
    PERFORM ckp._seal_own(v_pid, v_body);
    PERFORM ckp._cast_vote('ckp://Proposal#'||v_pid, 'approve', NULLIF(btrim(p_payload->>'reason'), ''), NULLIF(btrim(p_payload->>'client'), ''));
    v_res := ckp._settle('ckp://Proposal#'||v_pid);
    IF v_res->>'state' = 'pending' AND v_res->>'ok' = 'true' THEN
      -- somebody else has to agree first: make sure there is something to agree to, and say what it is
      v_try := ckp._try_out('ckp://Proposal#'||v_pid, v_op, v_target);
      IF v_try->>'ok' = 'true' THEN
        v_res := v_res || ckp._keep_shown('ckp://Proposal#'||v_pid, jsonb_build_object('shows', v_try->'shows'));
        PERFORM ckp._tell_proposal('ckp://Proposal#'||v_pid);
      ELSE v_res := v_try || '{"refused": true}'; END IF;
    END IF;
    IF v_res ? 'refusal' THEN v_res := (v_res - 'refusal') || jsonb_build_object('ok', false, 'refused', true, 'sqlstate', v_res->'refusal'->'sqlstate', 'error', v_res->'refusal'->'code', 'hint', v_res->'refusal'->'hint'); END IF;
    IF (v_res->>'ok') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'enactment refused' USING ERRCODE = 'CK001', DETAIL = v_res::text;
    END IF;
  EXCEPTION WHEN SQLSTATE 'CK001' THEN
    GET STACKED DIAGNOSTICS v_detail_text = PG_EXCEPTION_DETAIL;
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    RETURN (v_detail_text::jsonb - 'proposal' - 'state' - 'agreement')
        || jsonb_build_object('op', v_op, 'note', v_note);
  END;
  RETURN v_res || v_shown || jsonb_build_object('proposal', v_pid, 'proposal_iri', 'ckp://Proposal#'||v_pid,
                                     'op', v_op, 'verified', ckp.verify(v_pid));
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
    IF v_type = C||'Decision' THEN PERFORM ckp._tell_workspaces(v_body->>'@id'); END IF;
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

CREATE OR REPLACE FUNCTION ckp._as_judged(p_body jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch' AND p_body->>'type' NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%'
              THEN p_body - 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch'
                   - CASE WHEN ckp._propmap(p_body->>'type', p_project) ? 'reason' THEN '' ELSE 'https://conceptkernel.org/ontology/v3.11/core#reason' END
              ELSE p_body END
$function$
;

CREATE OR REPLACE FUNCTION ckp._only_retires(p_was jsonb, p_is jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_was->>'type' NOT LIKE C||'%' AND NOT p_was ? (C||'retiredAtEpoch') AND p_is ? (C||'retiredAtEpoch') AND p_was - own = p_is - own, false)
    FROM (SELECT C, ARRAY(SELECT C||w FROM unnest(ARRAY['retiredAtEpoch', 'reason', 'participant', 'producedBy', 'createdBy', 'sealedAtEpoch', 'conformsToShape', 'onBehalfOf', 'session', 'changedBy']) w) AS own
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
  v_sha    TEXT;
  v_sig    TEXT;
  v_prev   BIGINT;
  v_now    TIMESTAMPTZ := now();
  v_ops    TEXT[];   -- the ledger entry and the proofs as Turtle
  v_says   TEXT[];   -- what is said when one of them fails
  v_proofs JSONB;
  v_proof  JSONB;
  v_sub    TEXT;
  v_req    TEXT;
  v_display TEXT;
  v_email  TEXT;
  v_participant TEXT;
  N        TEXT := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_stamps JSONB := '{}'::jsonb;
  v_oblig  JSONB := '{}'::jsonb;
  v_ob     TEXT;
  v_res    TEXT;
  v_gref   TEXT;
  v_before JSONB;             -- the record as it was
  v_ends   BOOLEAN;           -- all this says is that the record is over
  v_fits   BOOLEAN := true;   -- today's rules have nothing against it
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
    N||'changedBy'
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
      IF v_old ? (N||'createdBy') THEN
        v_by := CASE WHEN COALESCE(current_setting('ckp.governed_act', true), '') = 'on'
                      AND v_old->(N||'retiredAtEpoch') IS NOT DISTINCT FROM p_body->(N||'retiredAtEpoch')
                     THEN v_old->>(N||'changedBy') ELSE NULLIF(v_participant, v_old->>(N||'createdBy')) END;
        v_stamps := (v_stamps - ARRAY[N||'onBehalfOf', N||'session']) || jsonb_strip_nulls(jsonb_build_object(
          N||'createdBy', v_old->(N||'createdBy'), N||'onBehalfOf', v_old->(N||'onBehalfOf'),
          N||'session', v_old->(N||'session'), N||'changedBy', v_by));
        p_body := p_body || jsonb_strip_nulls(jsonb_build_object(N||'participant', v_old->(N||'participant')));
      END IF;
    END;
    -- 0.5.6: what retiring writes is pgCK's own. A type that is closed does not list it, and
    -- none of its records could be retired.
    IF v_fits THEN
      v_cand := ckp._body_to_ttl(ckp._as_judged(p_body, v_project), p_instance_id, v_comp)
                || ckp._parent_closure_ttl(v_type, p_instance_id, v_comp)
                || ckp._stamps_to_ttl(p_instance_id, v_stamps);
      v_report := ckp.validate_report(v_cand, v_comp);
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
  v_sha := encode(digest(convert_to(p_body::text,'UTF8'),'sha256'),'hex');
  v_sig := encode(hmac(v_sha, v_identity_key, 'sha256'),'hex');
  SELECT max(seq) INTO v_prev FROM ckp.ledger;
  INSERT INTO ckp.instances(id, body) VALUES (p_instance_id, p_body)
  ON CONFLICT (id) DO UPDATE SET body = EXCLUDED.body, ts_updated = v_now;

  -- 3. THE PROTOCOL'S OWN LEDGER ENTRY AND PROOFS, judged by the core, then written.
  --
  -- 0.6.0: judged in one go. The law is read anew for each check, so one entry cost as much as
  -- all of them together. When the answer is no they are judged one by one, in this order, and
  -- the refusal names the one that failed.
  v_ops := ARRAY[format($t$
    @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
    <urn:ckp:led:%s> a ckp:LedgerEntry ;
      ckp:about <%s> ; ckp:bodySha "%s" ; ckp:sig "%s" ;
      ckp:prev %s ;
      ckp:ts "%s"^^xsd:dateTime .$t$,
    p_instance_id, p_instance_id, v_sha, v_sig,
    -- v3.11 LedgerEntryShape demands ckp:prev (minCount 1, xsd:integer) — the
    -- chain position, which v3.8 left implicit in the relational prev_seq.
    -- Genesis encodes as 0: the column stays NULL (no referent), the protocol
    -- statement is "nothing precedes me", and a bare Turtle integer is
    -- xsd:integer, matching the declared datatype.
    COALESCE(v_prev, 0)::text, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'))];
  v_says := ARRAY['ledger entry fails ckp:LedgerEntryShape'];

  -- 4. THE PROOFS. The first one proves the bytes.
  v_proofs := jsonb_build_array(jsonb_build_object('at', '', 'method', 'hmac+sha256', 'digest', v_sha, 'says', 'proof'));

  -- 4b. One proof per SATISFIED obligation (0.4.65, §5b) — same digest,
  -- method naming the agreement ('obligation:<name>'). ckp.proof's absent
  -- uniqueness is the placed joint this stands on: the hmac row proves the
  -- bytes, each obligation row proves one agreed check held when they sealed.
  FOR v_ob IN SELECT jsonb_array_elements_text(COALESCE(v_oblig->'satisfied','[]'::jsonb))
  LOOP
    v_proofs := v_proofs || jsonb_build_object('at', ':'||v_ob, 'method', 'obligation:'||v_ob, 'digest', v_sha, 'says', 'obligation proof '||v_ob);
  END LOOP;

  -- 4c. IDENTITY EVIDENCE (0.4.70) — the sealed half of the identity
  -- contract with pgRDF. Two GUCs, relay-set on the channel clients
  -- cannot write, land as proof rows so verified-at-time becomes SEALABLE
  -- EVIDENCE riding the ledger into every future epoch, instead of the
  -- substrate's unrecorded word. The attach list is CLOSED at these two:
  -- anything beyond them is argued for on the wire, never slipped in.
  --
  --   token-residue   digest = the claims fingerprint itself (iss/kid/sub/exp
  --                   hash, 64-hex). NEVER the token: a raw JWT (eyJ…) fails
  --                   the pattern and REFUSES the seal — the never-the-token
  --                   rule is structural, not conventional. Absent GUC = no
  --                   row = honestly unattested (tests, raw plane).
  --   grant-ref       the acting voted Grant's URN rides in the METHOD
  --                   ('grant-ref:<urn>'), readable for resolve-never-believe
  --                   custody (pgRDF#122); digest = v_sha, consistent with
  --                   obligation rows (evidence about THIS sealed body).
  v_res := NULLIF(trim(COALESCE(current_setting('ckp.token_residue', true), '')), '');
  IF v_res IS NOT NULL THEN
    IF v_res !~ '^[0-9a-f]{64}$' THEN
      RAISE EXCEPTION 'ckp.seal: ckp.token_residue must be a 64-hex claims fingerprint (sha256 over iss/kid/sub/exp), NEVER the token itself — bearer tokens replay, and a raw credential in the evidence plane is permanent. Got a value of length %.', length(v_res);
    END IF;
    v_proofs := v_proofs || jsonb_build_object('at', ':tr', 'method', 'token-residue', 'digest', v_res, 'says', 'token-residue proof');
  END IF;
  v_gref := NULLIF(trim(COALESCE(current_setting('ckp.grant_ref', true), '')), '');
  IF v_gref IS NOT NULL THEN
    IF v_gref !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
      RAISE EXCEPTION 'ckp.seal: ckp.grant_ref must be the acting Grant''s URN/IRI, got %', v_gref;
    END IF;
    -- the URN character gate above makes this string build injection-safe.
    v_proofs := v_proofs || jsonb_build_object('at', ':gr', 'method', 'grant-ref:'||v_gref, 'digest', v_sha, 'says', 'grant-ref proof');
  END IF;

  FOR v_proof IN SELECT * FROM jsonb_array_elements(v_proofs) LOOP
    v_ops := v_ops || format($t$
    @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
    <urn:ckp:prf:%s%s> a ckp:Proof ;
      ckp:about <%s> ; ckp:method "%s" ; ckp:digest "%s" ;
      ckp:verifiedAt "%s"^^xsd:dateTime .$t$,
      p_instance_id, v_proof->>'at', p_instance_id, v_proof->>'method', v_proof->>'digest', to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    v_says := v_says || ((v_proof->>'says')||' fails ckp:ProofShape');
  END LOOP;

  IF NOT ckp.validate(array_to_string(v_ops, E'\n'), v_core) THEN
    FOR i IN 1..cardinality(v_ops) LOOP
      IF NOT ckp.validate(v_ops[i], v_core) THEN
        RAISE EXCEPTION 'ckp.seal: % (core governance)', v_says[i];
      END IF;
    END LOOP;
    RAISE EXCEPTION 'ckp.seal: ledger entry and proofs fail the core''s shapes together (core governance)';
  END IF;
  INSERT INTO ckp.ledger(instance_id, body_sha256, sig, prev_seq)
  VALUES (p_instance_id, v_sha, v_sig, v_prev);
  FOR v_proof IN SELECT * FROM jsonb_array_elements(v_proofs) LOOP
    INSERT INTO ckp.proof(about, method, digest) VALUES (p_instance_id, v_proof->>'method', v_proof->>'digest');
  END LOOP;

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

  RETURN v_sha;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.vote(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C           text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_core      int  := (SELECT v::int FROM ckp.config WHERE k='core_graph_id');
  v_about     text := p_payload->>'about';   -- the Proposal @id (IRI)
  -- VoteShape declares ckp:voteValue; this read only 'value', so a caller using
  -- the declared name got invalid_vote_value. Accept both.
  v_value     text := COALESCE(p_payload->>'value', p_payload->>'voteValue');
  v_reason    text := NULLIF(btrim(p_payload->>'reason'), '');
  v_client    text := NULLIF(btrim(p_payload->>'client'), '');
  v_prop      jsonb;
  v_vid       text;
  v_ttl       text;
  v_report    jsonb;
  v_res       jsonb;
  v_you       jsonb;     -- told to a person who is not the one the kernel names
  v_voice     text;
BEGIN
  -- 1. injection-safe field gate (mirrors VoteShape).
  IF v_value IS NULL OR v_value NOT IN ('approve','reject') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_vote_value', 'sqlstate', '22023', 'value', v_value);
  END IF;
  IF v_about IS NULL OR v_about !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_about', 'sqlstate', '22023', 'about', v_about);
  END IF;

  -- 0.5.3: a decision is answered the same way.
  SELECT body INTO v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Decision';
  IF v_prop IS NOT NULL THEN
    IF NOT ckp._role_permits(substring(v_prop->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/'), ckp._me(), 'vote') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'role_required', 'action', 'vote');
    END IF;
    v_you := ckp._not_its_person(substring(v_prop->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/'), ckp._circle(v_prop));
    RETURN ckp._answer_decision(v_about, v_value, v_reason, v_client) || COALESCE(v_you, '{}'::jsonb);
  END IF;

  -- 2. the Proposal must exist and still be pending.
  SELECT body INTO v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Proposal';
  IF v_prop IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_proposal', 'sqlstate', '42704', 'about', v_about);
  END IF;
  IF v_prop->>(C||'proposalState') <> 'pending' THEN
    -- 0.5.2: a proposal may settle before its proposer votes. Agreeing with what already
    -- took effect is not an error, and no vote is recorded for it.
    IF v_prop->>(C||'proposalState') = 'applied' AND v_value = 'approve' THEN
      RETURN ckp._settle(v_about) || jsonb_build_object('vote', NULL, 'value', v_value, 'quorum_met', true);
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'proposal_not_pending', 'sqlstate', '55000',
                              'state', v_prop->>(C||'proposalState'));
  END IF;
  IF ckp._agreement(v_about) IS NULL THEN RETURN ckp._no_kernel(v_prop); END IF;
  -- 0.4.107 (C-6): role narrowing on the vote, derived from the SEALED
  -- proposal's target project (never the caller's word).
  DECLARE
    v_tgt text := substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/');
    v_me  text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  BEGIN
    IF v_tgt IS NOT NULL AND NOT ckp._role_permits(v_tgt, 'urn:ckp:participant:'||ckp.urn_normalise(COALESCE(v_me,'')), 'vote') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
        'error', 'role_required', 'action', 'vote', 'project', v_tgt,
        'hint', 'this project seals Memberships, and yours (if any) holds no Role whose Grant carries permAction ''vote''.');
    END IF;
  END;

  -- 3. authoritative SHACL gate (VoteShape) — values field-validated, so the TTL is safe.
  v_ttl := '@prefix ckp: <'||C||'> .'||chr(10)||
           '<ckp://Vote#new> a ckp:Vote ; ckp:about <'||v_about||'> ; '||
           'ckp:voteValue "'||v_value||'" .';
  v_report := ckp.validate_report(v_ttl, v_core);
  IF (v_report->>'conforms') IS DISTINCT FROM 'true' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'shape_violation', 'sqlstate', '23514', 'violations', v_report->'violations');
  END IF;

  -- who they are is read before it counts: this vote may hand the kernel on
  v_you := ckp._not_its_person(substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/'));
  SELECT regexp_replace(w.voice, '^kernel:', '') INTO v_voice FROM ckp._voice(ckp._me(), substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/')) w;
  -- 4. seal the Vote (sealed by the session identity — a human approval is indistinguishable).
  v_vid := ckp._cast_vote(v_about, v_value, v_reason, v_client);

  -- 0.5.2 — this voice may be the one that settles it.
  v_res := ckp._settle(v_about);
  PERFORM ckp._tell_proposal(v_about, jsonb_build_object('id', v_vid, 'by', v_voice, 'value', v_value, 'reason', v_reason));
  RETURN v_res || jsonb_build_object('vote', v_vid, 'value', v_value,
                                     'quorum_met', v_res->'agreement'->>'state' = 'settled',
                                     'verified', ckp.verify(v_vid))
      || COALESCE(v_you, '{}'::jsonb);
END;
$function$
;

-- The rules of a module are noted when it is adopted, so that an update of it can say what is new. For
-- what was adopted before, where it still is the same.
DO $do$
DECLARE a record;
BEGIN
  IF to_regclass('ckp.adoption_pins') IS NULL THEN RETURN; END IF;   -- ckp.boot() has not run yet
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS rules JSONB;
  UPDATE ckp.composed SET made_of = '';   -- what the kernels are judged by is joined again, by the rules of this version
  FOR a IN SELECT p.adoption, p.structural_digest AS was, pgrdf.graph_id(p.graph_iri) AS graph FROM ckp.adoption_pins p WHERE p.rules IS NULL AND p.adoption IS NOT NULL LOOP
    CONTINUE WHEN a.graph IS NULL OR a.was IS DISTINCT FROM ckp._structural_digest(a.graph);
    UPDATE ckp.adoption_pins p SET rules = ckp._book(a.graph) WHERE p.adoption = a.adoption;
  END LOOP;
END $do$;

-- What a change was shown to do is data of the kernels, so a dump takes it along.
SELECT pg_catalog.pg_extension_config_dump('ckp.shown', '');

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
