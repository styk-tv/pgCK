-- pgck 0.6.1 -> 0.6.2
--
-- A module joins or leaves the rules of a kernel by the same agreement as any other change. Where
-- the agent decides alone, nothing changes. What was adopted before stays in force.

DROP FUNCTION IF EXISTS ckp._adoption_refusal(jsonb, text);




INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('op_has_no_projector',      '22023', 'a proposal changes shapes, verbs, policies or the modules of a kernel, and this op is none of these. A module joins the rules with adopt_module {adopts} and leaves them with drop_module {adopts}. Where the agent decides alone, a core#Adoption through instance.create does the same: its declared keys are in surface.declared, its sourceDigest in adoption.check (sourceRecorded). A verb is registered with add_affordance'),
  ('unknown_module',           '42704', 'no module is here under this name. Its graph has this very name, and is loaded into the store before it is adopted'),
  ('not_adopted',              '42704', 'this kernel has not adopted that module, so there is nothing to remove. adoption.check lists what it has'),
  ('digest_mismatch',          '22023', 'the module that is here is another one than the one with this digest. Look at it, and leave the digest out to adopt what is here'),
  ('already_adopted',          '55000', 'this kernel has adopted that module as it is, so there is nothing to agree on'),
  ('module_changed',           '55000', 'the module has changed since the proposal, so what was agreed on is not what is here. Look at it and propose it again'),
  ('module_apply_refused',     '55000', 'the kernel did not take the module: `detail` says which check refused it'),
  ('needs_agreement',          '42501', 'the agent does not decide this alone in that kernel. Send `op` and `detail` of this reply with kernel.propose_change')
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

CREATE OR REPLACE FUNCTION ckp._graph_marks(p_iris text[])
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_iri  text;
  v_id   bigint;
  v_mark text;
  v_all  text := concat_ws(' ', ckp.version(), pgrdf.version(),
                           (SELECT string_agg(extversion, ' ' ORDER BY extname) FROM pg_extension WHERE extname IN ('pgck', 'pgrdf')));
BEGIN
  -- One graph at a time, by its number. Asked for several at once, PostgreSQL opens every graph
  -- of the door: 530 ms with 2,000 of them, instead of 1. So does a plan that is kept for any graph,
  -- and a number that is NULL: then nothing says any more which graph is meant. -1 is no graph.
  FOR v_iri IN SELECT DISTINCT unnest(p_iris) ORDER BY 1 LOOP
    SELECT graph_id INTO v_id FROM pgrdf._pgrdf_graphs WHERE iri = v_iri;
    SELECT count(*)||' '||COALESCE(sum(hash_record_extended((q.subject_id, q.predicate_id, q.object_id, q.is_inferred), 0)), 0)
      INTO v_mark FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(v_id, -1);
    v_all := v_all||E'\n'||v_iri||' '||v_mark;
  END LOOP;
  RETURN v_all;
END;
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
                                  canonical_digest, methods, types, nodeshapes, properties, asserted)
    VALUES (v_id, v_iri, ckp._surface_digest(v_mod), ckp._structural_digest(v_mod),
      CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
           THEN pgrdf.graph_digest(v_mod) ELSE NULL END,
      jsonb_build_object(
        'graph_digest',     'ckp-copy-sha256',
        'structural_digest','pgrdf-fd1-sha256',
        'canonical_digest', CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
                                 THEN 'rdfc-1.0-sha256' ELSE NULL END),
      ckp._types_in(v_mod),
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
  -- Entailment is per-graph and pgrdf.validate does not entail, so the closure
  -- is computed HERE, once, rather than depended on at validate time.
  PERFORM pgrdf.materialize(v_comp);
  -- What the parts said BEFORE they were copied. If one of them grew meanwhile, this is no longer
  -- true, and the next call joins them again.
  INSERT INTO ckp.composed AS c (project, made_of) VALUES (v_key, v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]))
  ON CONFLICT (project) DO UPDATE SET made_of = EXCLUDED.made_of;
  RETURN v_comp;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.adoption_check(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := ckp._project();
  v_iri  text;
  v_rows jsonb := '[]'::jsonb;
  v_pin  text; v_now text; v_drift boolean := false;
  -- 0.4.71 — pgRDF#118 CONSUMED: since engine 0.6.31 the loader records the
  -- exact input bytes' sha256 on _pgrdf_graphs (turtle funnel; staged/bulk/
  -- nquads do not yet — the boundary their PR states). When the column exists,
  -- the sealed Adoption's file-byte sourceDigest stops being decorative: it is
  -- COMPARED against what the loader measured. Guarded: on an older engine
  -- the fields read null and verifiable stays false with the old reason.
  v_has_src boolean := EXISTS (SELECT 1 FROM information_schema.columns
    WHERE table_schema='pgrdf' AND table_name='_pgrdf_graphs' AND column_name='source_sha256');
  v_src text; v_loads int; v_sealed_src text;
  v_g   bigint; v_moved boolean;
  v_id  text; v_said jsonb;   -- 0.6.1: the adoption that is in force here, and what was noted for it
BEGIN
  -- 0.6.1 — one field, `adopts`: the module that is asked about. Any other is refused by name,
  -- because an answer about every module looks like an answer about the one somebody named. What the
  -- client library and the door put into every message is none of the caller's fields.
  IF jsonb_typeof(p_payload) = 'object' THEN
    SELECT k INTO v_iri FROM jsonb_object_keys(p_payload) k WHERE k NOT IN ('adopts', 'action', 'timestamp', 'req') ORDER BY 1 LIMIT 1;
    IF v_iri IS NULL AND jsonb_typeof(COALESCE(p_payload->'adopts', '""')) <> 'string' THEN v_iri := 'adopts'; END IF;
    IF v_iri IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'error', 'invalid_param', 'sqlstate', '22023', 'param', v_iri,
        'hint', 'adoption.check takes one field, adopts: the IRI of one module, as a text. Without it every adopted module is answered'); END IF;
    IF p_payload ? 'adopts' AND ckp._is_iri(p_payload->>'adopts') IS NOT TRUE THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'error', 'not_an_iri', 'sqlstate', '22023', 'param', 'adopts', 'value', p_payload->>'adopts',
        'hint', 'adopts is the IRI of a module, e.g. urn:ckp:module:wave'); END IF;
  END IF;
  FOR v_iri, v_id, v_sealed_src IN SELECT m.module, m.adoption, m.source_digest FROM ckp._modules(v_proj) m
                                    WHERE m.module = COALESCE(p_payload->>'adopts', m.module) ORDER BY m.place LOOP
    v_said := (SELECT to_jsonb(p) FROM ckp.adoption_pins p WHERE p.adoption = v_id);
    v_pin  := v_said->>'graph_digest';
    -- 0.6.1 — a module whose graph is gone is not unchanged, and asking does not make it again
    v_g     := pgrdf.graph_id(v_iri);
    v_now   := CASE WHEN v_g IS NOT NULL THEN ckp._surface_digest(v_g) END;
    v_moved := CASE WHEN v_pin IS NOT NULL THEN v_now IS DISTINCT FROM v_pin WHEN v_g IS NOT NULL THEN false END;
    v_drift := v_drift OR v_moved;
    v_src := NULL; v_loads := NULL;
    IF v_has_src THEN
      SELECT g.source_sha256, g.source_loads INTO v_src, v_loads
        FROM pgrdf._pgrdf_graphs g WHERE g.iri = v_iri;
    END IF;
    v_rows := v_rows || jsonb_build_object(
      'module', v_iri,
      'exists', v_g IS NOT NULL,
      'graphDigestNow', v_now,
      'graphDigestPinned', v_pin,
      'drifted', v_moved,
      -- 0.4.67: the structural plane, reported beside the copy plane. This is
      -- the value a party on ANOTHER store compares (before it,
      -- no consumer read path exposed a composed module's digest — this is that
      -- path, both planes, counts included). NULL structural pin = pinned
      -- before the structural plane existed; re-pins at next fresh composition.
      'structuralDigestNow', CASE WHEN v_g IS NOT NULL THEN ckp._structural_digest(v_g) END,
      'structuralDigestPinned', v_said->'structural_digest',
      'counts', CASE WHEN v_said IS NOT NULL THEN jsonb_build_object('nodeshapes', v_said->'nodeshapes', 'properties', v_said->'properties', 'asserted', v_said->'asserted') END,
      'adoption', v_id,
      'sourceDigest', v_sealed_src,
      'sourceRecorded',  v_src,
      'sourceLoads',     v_loads,
      'sourceDigestVerifiable', (v_src IS NOT NULL),
      'sourceDigestMatch', CASE WHEN v_src IS NULL OR v_sealed_src IS NULL THEN NULL
                                ELSE (v_src = v_sealed_src) END,
      -- 0.4.72: the why names ROW-state separately from ENGINE-capability —
      -- 0.4.71's two-branch text blamed the engine for a null that only meant
      -- "this graph predates recording or took an unrecorded path" (measured
      -- live: verdict said recording exists while row-why said it did not).
      'why', CASE WHEN v_g IS NULL
        THEN 'the graph of this module is not in this store. Every record of this kernel is refused until it is loaded again or the adoption is replaced.'
        WHEN v_src IS NOT NULL
        THEN 'the LOADER measured these bytes (pgRDF#118, engine >= 0.6.31): sourceRecorded is the sha256 of the exact input the parser consumed, sourceLoads > 1 self-reports that whole-graph byte identity no longer holds. sourceDigestMatch compares the sealed Adoption claim against the loader record — false is a finding, null means one side is absent.'
        WHEN v_has_src
        THEN 'this ENGINE records loader-side digests (pgRDF#118), but THIS graph has no record — loaded before recording existed, or via an unrecorded path (staged/bulk/nquads, the pgRDF#120 coverage boundary). A re-load through the turtle funnel would record. The null is the row''s history, not the engine''s capability.'
        ELSE 'sourceDigest is a FILE-BYTE sha256; a graph cannot recompute file bytes, and this engine does not record loader-side digests (pgRDF#118 lands at 0.6.31). The substrate''s halves: the COPY pin detects in-store drift; the STRUCTURAL pin survives reload. Equal structural digests are evidence, not proof; unequal ARE proof of difference.' END);
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj,
    'modules', v_rows, 'drifted', v_drift,
    'completeness', jsonb_build_object(
      'verdict', CASE WHEN v_has_src THEN 'complete for recorded loads'
                      ELSE 'UNKNOWN — engine predates loader-side recording' END,
      'counters', ckp._engine_counters()),
    'note', 'drifted:true means an adopted module''s graph no longer matches its first-composition pin — the module was swapped, edited or removed under an unsuperseded Adoption. null means nothing was there to compare. kernel.propose_change {op: adopt_module} agrees to the module as it is now, and re-pins.');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.fleet_adoptions(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_rows  jsonb := '[]';
  v_bad   int := 0;
  v_orph  int := 0;
  v_sizes jsonb := '{}';   -- a module that many kernels adopted is counted once
  v_names jsonb;
  v_g     bigint;
  v_n     bigint;
  v_lost  boolean;
  a       record;
BEGIN
  -- 0.6.1: a graph is asked for by its number, one at a time. Joined in one query, all graphs of the
  -- store were opened three times for each adoption: 43 s for seven of them with 4,000 graphs.
  SELECT COALESCE(jsonb_object_agg(DISTINCT substring(g.iri from '^urn:ckp:([^/]+)/'), true), '{}') INTO v_names
    FROM pgrdf._pgrdf_graphs g WHERE g.iri ~ '^urn:ckp:[^/]+/';
  FOR a IN
    SELECT i.id, i.body->>(N||'intoProject') AS into_project, i.body->>(N||'adopts') AS adopts, i.body->>(N||'createdBy') AS sealed_by,
           (SELECT p.structural_digest FROM ckp.adoption_pins p WHERE p.adoption = i.id) AS pin
      FROM ckp.instances i
     WHERE i.body->>'type' = N||'Adoption'
       AND NOT EXISTS (SELECT 1 FROM ckp.instances s
                        WHERE s.body->>'type' = N||'Supersession'
                          AND s.body->>(N||'supersedes') IN (i.body->>'@id', 'urn:ckp:instance:'||i.id))
     ORDER BY 2, 3, i.ts_created
  LOOP
    v_n := (v_sizes->>a.adopts)::bigint;
    IF v_n IS NULL THEN
      v_g := pgrdf.graph_id(a.adopts);
      SELECT count(*) INTO v_n FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(v_g, -1) AND NOT q.is_inferred;
      IF a.adopts IS NOT NULL THEN v_sizes := v_sizes || jsonb_build_object(a.adopts, v_n); END IF;
    END IF;
    -- 0.4.111: the OTHER half of malformed. The adopts IRI can name a real
    -- module while intoProject names a project with NO graphs at all — the
    -- adoption is then sealed, judged, stamped, and reachable by nobody.
    -- All four intoProject spellings reduce to the same bare segment.
    v_lost := COALESCE(NOT v_names ? ckp._project_of(a.into_project), true);
    v_bad  := v_bad  + (v_n = 0)::int;
    v_orph := v_orph + v_lost::int;
    v_rows := v_rows || jsonb_build_object('adoption', a.id, 'intoProject', a.into_project, 'adopts', a.adopts, 'sealedBy', a.sealed_by,
      'graphQuads', v_n, 'malformed', v_n = 0, 'orphaned', v_lost, 'structuralPin', a.pin);
  END LOOP;
  RETURN jsonb_build_object('ok', true,
    'adoptions', v_rows,
    'malformedCount', v_bad,
    'orphanedCount', v_orph,
    'note', 'malformed:true = the adopts IRI names NO non-empty graph in this store — a judged Adoption composing NOTHING (module-IRI-is-graph-IRI; the namespace-instead-of-graph and blank-adopts classes). The cure is Supersession + a fresh Adoption naming the module GRAPH IRI. Per-kernel enforcement of this exists as the adopts-resolves obligation, adopted by agreement. orphaned:true = the MODULE resolves but the intoProject names a project with NO graphs in this store — the module is loaded and the adoption is unreachable by any composed surface, so the kernel that was configured cannot use the law that was shipped. Neither flag gates a seal (B4: a report may be wrong cheaply, a gate may not); both are the census telling the truth about an install.',
    'completeness', jsonb_build_object(
      'verdict', 'complete for sealed, unsuperseded Adoptions in this store',
      'counters', ckp._engine_counters()));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._op_to_ttl(p_prop jsonb)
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
  v_class    text;
  v_path     text;
  v_min      int;
  v_dtype    text;
  v_dt_line  text := '';
  v_map      jsonb;
  v_fs       text;
  v_ts       text;
  v_ttl      text;
  -- 0.4.67 — NAMED SHAPES, NEVER BRACKETS. The `[ a sh:NodeShape … ]` form
  -- minted an anonymous NodeShape into the KERNEL graph — a blank node in the
  -- doctrine. That breaks two things at once: the doctrine stops being
  -- byte-pinnable (existential-free is the fleet rule, measured 22/22 ground
  -- on this kernel), and a shape nobody can name can never be superseded by
  -- name. Caught by the rule BEFORE any governed add_class ever fired on a
  -- live kernel — the first prevented defect of the alignment. The shape IRI
  -- is deterministic (project + local names + an 8-hex discriminator over the
  -- full IRIs), so re-applying the same op re-emits the same subject.
  -- Project segment from the SEALED producedBy — server-derived, never parsed
  -- from a caller field.
  v_seg      text := (regexp_match(COALESCE(p_prop->>(C||'producedBy'),''), '^urn:ckp:([^/]+)/kernel'))[1];
  v_shape    text;
  v_shared   text := '';
  v_word     text;
BEGIN
  IF v_op = 'add_property' THEN
    v_class := v_detail->>'targetClass';
    v_path  := v_detail->>'path';
    IF v_class IS NULL OR v_class !~ v_iri_re THEN
      RAISE EXCEPTION 'add_property: targetClass must be an IRI, got %', v_class; END IF;
    IF v_path IS NULL OR v_path !~ v_iri_re THEN
      RAISE EXCEPTION 'add_property: path must be an IRI, got %', v_path; END IF;
    BEGIN
      v_min := COALESCE((v_detail->>'minCount')::int, 1);
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'add_property: minCount must be an integer, got %', v_detail->>'minCount'; END;
    v_dtype := v_detail->>'datatype';
    IF v_dtype IS NOT NULL THEN
      IF v_dtype !~ v_iri_re THEN RAISE EXCEPTION 'add_property: datatype must be an IRI, got %', v_dtype; END IF;
      v_dt_line := ' ; sh:datatype <'||v_dtype||'>';
    END IF;
    IF v_seg IS NULL THEN
      RAISE EXCEPTION 'add_property: cannot derive the project segment from the proposal''s producedBy — a shape must be NAMED into a kernel graph, never anonymous'; END IF;
    v_shape := format('urn:ckp:%s/shape/%s--%s--%s', v_seg,
                      ckp._slug(regexp_replace(v_class,'^.*[/#:]','')),
                      ckp._slug(regexp_replace(v_path,'^.*[/#:]','')),
                      left(md5(v_class||'|'||v_path),8));
    -- the PROPERTY shape is named too — `sh:property [ … ]` would put the
    -- blank node right back into the doctrine through the inner bracket.
    RETURN '@prefix sh: <http://www.w3.org/ns/shacl#> .'||chr(10)||
           '<'||v_shape||'> a sh:NodeShape ; sh:targetClass <'||v_class||'> ; '||
           'sh:property <'||v_shape||'/p> .'||chr(10)||
           '<'||v_shape||'/p> sh:path <'||v_path||'> ; sh:minCount '||v_min::text||v_dt_line||' .';

  ELSIF v_op = 'add_class' THEN
    v_class := COALESCE(v_detail->>'class', v_detail->>'targetClass', p_prop->>(C||'about'));
    -- 0.5.3: `about` is the kernel in most proposals, so a misspelled field declared the
    -- kernel itself as a class and answered "applied".
    IF v_class IS NULL OR v_class ~ '^urn:ckp:[^/]+/kernel(/ck)?$' THEN
      RAISE EXCEPTION 'add_class: detail.class is required and names the new class'; END IF;
    IF v_class !~ v_iri_re THEN
      RAISE EXCEPTION 'add_class: class must be an IRI, got %', v_class; END IF;
    -- 0.5.6: every workspace may update its records, not only the one that made them
    IF v_detail->>'shared' = 'true' THEN
      v_shared := chr(10)||'<'||v_class||'> <'||C||'sharedRecords> true .';
    ELSIF v_detail->>'shared' IS NOT NULL THEN
      RAISE EXCEPTION 'add_class: shared can only be true. Without it the records of a type are changed by the workspace that made them'; END IF;
    -- 0.6.2: the name and the description were kept in the proposal and never reached the type
    FOREACH v_word IN ARRAY ARRAY['label', 'comment'] LOOP
      CONTINUE WHEN COALESCE(jsonb_typeof(v_detail->v_word), 'null') = 'null';
      IF jsonb_typeof(v_detail->v_word) <> 'string' OR btrim(v_detail->>v_word) = '' THEN
        RAISE EXCEPTION 'add_class: % is a text, or left out', v_word; END IF;
      v_shared := v_shared||chr(10)||format('<%s> <http://www.w3.org/2000/01/rdf-schema#%s> %s .', v_class, v_word, ckp._ttl_string(v_detail->>v_word));
    END LOOP;
    -- detail.properties[] WAS ACCEPTED AND SILENTLY DROPPED. The op emitted one
    -- quad (<class> a owl:Class) and reported graph_changed:true, so a caller
    -- who declared constraints got a class carrying none and no complaint --
    -- the same family as detail/proposalDetail and the inert epoch. Reported by
    -- a client: two property shapes sent, one quad applied, nothing validatable.
    --
    -- Emit the NodeShape too, with the same per-property gate add_property uses.
    -- A malformed property is REFUSED here, never dropped: silently narrowing a
    -- shape is un-enforcement nobody sees.
    IF v_seg IS NULL THEN
      RAISE EXCEPTION 'add_class: cannot derive the project segment from the proposal''s producedBy — a shape must be NAMED into a kernel graph, never anonymous'; END IF;
    v_shape := format('urn:ckp:%s/shape/%s--%s', v_seg,
                      ckp._slug(regexp_replace(v_class,'^.*[/#:]','')),
                      left(md5(v_class),8));
    v_ts := ''; v_ttl := '';
    IF jsonb_typeof(v_detail->'properties') = 'array' THEN
      FOR v_map IN SELECT jsonb_array_elements(v_detail->'properties') LOOP
        v_path := v_map->>'path';
        IF v_path IS NULL OR v_path !~ v_iri_re THEN
          RAISE EXCEPTION 'add_class: property path must be an IRI, got %', v_path; END IF;
        BEGIN
          v_min := COALESCE((v_map->>'minCount')::int, 1);
        EXCEPTION WHEN OTHERS THEN
          RAISE EXCEPTION 'add_class: property minCount must be an integer, got %', v_map->>'minCount'; END;
        v_dtype := v_map->>'datatype';
        v_dt_line := '';
        IF v_dtype IS NOT NULL THEN
          IF v_dtype !~ v_iri_re THEN
            RAISE EXCEPTION 'add_class: property datatype must be an IRI, got %', v_dtype; END IF;
          v_dt_line := ' ; sh:datatype <'||v_dtype||'>';
        END IF;
        -- named property shapes (…/p0, /p1, …): the inner bracket was the
        -- other half of the bnode emission — see the DECLARE note.
        v_fs := v_shape||'/p'||left(md5(v_path),8);
        v_ts := v_ts||' ; sh:property <'||v_fs||'>';
        v_ttl := v_ttl||'<'||v_fs||'> sh:path <'||v_path||'> ; sh:minCount '||v_min::text||v_dt_line||' .'||chr(10);
      END LOOP;
    END IF;
    IF v_ts = '' THEN
      -- bare declaration: a building block for a following add_property. NOTE it
      -- is admitted the moment it lands (_type_admitted accepts `a owl:Class`),
      -- so until a shape targets it an instance of this type validates
      -- VACUOUSLY. That window is a doctrine question, not a projector bug.
      RETURN '@prefix owl: <http://www.w3.org/2002/07/owl#> .'||chr(10)||
             '<'||v_class||'> a owl:Class .'||v_shared;
    END IF;
    -- 0.4.71 — A SHAPE CAN BE LOCKED AND ENFORCED: detail.closed = true emits
    -- sh:closed with sh:ignoredProperties, so an undeclared key REFUSES at the
    -- gate instead of minting into the type namespace. The default ignore list
    -- is the substrate envelope — rdf:type, the four server stamps,
    -- participant, and the board timestamps — because those are derived onto
    -- every candidate and a closed shape that forgets them refuses EVERYTHING
    -- (the total-write-outage-presenting-as-bad-data class). Callers extend it
    -- via detail.ignoredProperties (IRIs, gated). Closing a FLEET type demands
    -- the same care through governance: enumerate its client-stamped envelope
    -- first, or the close is a denial of service dressed as rigor.
    IF COALESCE(v_detail->>'closed','false') = 'true' THEN
      v_fs := ' <http://www.w3.org/1999/02/22-rdf-syntax-ns#type>'
            ||' <'||C||'createdBy> <'||C||'producedBy> <'||C||'sealedAtEpoch>'
            ||' <'||C||'conformsToShape> <'||C||'participant>'
            ||' <'||C||'onBehalfOf> <'||C||'session> <'||C||'changedBy>'
            ||' <urn:ckp:board/created_at> <urn:ckp:board/created_by>';
      IF jsonb_typeof(v_detail->'ignoredProperties') = 'array' THEN
        FOR v_path IN SELECT jsonb_array_elements_text(v_detail->'ignoredProperties') LOOP
          IF v_path !~ v_iri_re THEN
            RAISE EXCEPTION 'add_class: ignoredProperties entry must be an IRI, got %', v_path; END IF;
          v_fs := v_fs||' <'||v_path||'>';
        END LOOP;
      END IF;
      v_ts := v_ts||' ; sh:closed true ; sh:ignoredProperties ('||v_fs||' )';
    END IF;
    RETURN '@prefix owl: <http://www.w3.org/2002/07/owl#> .'||chr(10)||
           '@prefix sh: <http://www.w3.org/ns/shacl#> .'||chr(10)||
           '<'||v_class||'> a owl:Class .'||chr(10)||
           '<'||v_shape||'> a sh:NodeShape ; sh:targetClass <'||v_class||'>'||v_ts||' .'||chr(10)||
           v_ttl||v_shared;

  ELSIF v_op = 'set_transition_map' THEN
    v_class := v_detail->>'targetClass';
    v_map   := v_detail->'map';
    IF v_class IS NULL OR v_class !~ v_iri_re THEN
      RAISE EXCEPTION 'set_transition_map: targetClass must be an IRI, got %', v_class; END IF;
    IF v_map IS NULL OR jsonb_typeof(v_map) <> 'object' THEN
      RAISE EXCEPTION 'set_transition_map: map must be an object {from:[to,…]}'; END IF;
    v_ttl := '@prefix ckp: <'||C||'> .'||chr(10);
    FOR v_fs IN SELECT jsonb_object_keys(v_map) LOOP
      IF v_fs !~ v_state_re THEN RAISE EXCEPTION 'set_transition_map: bad from-state %', v_fs; END IF;
      IF jsonb_typeof(v_map->v_fs) <> 'array' THEN
        RAISE EXCEPTION 'set_transition_map: map[%] must be an array of to-states', v_fs; END IF;
      FOR v_ts IN SELECT jsonb_array_elements_text(v_map->v_fs) LOOP
        IF v_ts !~ v_state_re THEN RAISE EXCEPTION 'set_transition_map: bad to-state %', v_ts; END IF;
        v_ttl := v_ttl || '<'||v_class||'> ckp:allowsTransition '||
                 '[ ckp:fromState "'||v_fs||'" ; ckp:toState "'||v_ts||'" ] .'||chr(10);
      END LOOP;
    END LOOP;
    RETURN v_ttl;

  END IF;
  -- Ops without a shape projection yet (modify_shape_constraint, set_quorum,
  -- set_materialize_policy) leave the graph unchanged here; add_affordance with a query
  -- is handled by ckp.apply's register step. Translators land as each is built.
  RETURN NULL;
END;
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
           'law', CASE WHEN y.iri LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' THEN true END)) ORDER BY y.records DESC NULLS LAST, y.iri), '[]')
    FROM (SELECT t.iri, n.records,
                 (SELECT left(l.lexical_value, 200) FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary l ON l.id = q.object_id
                   WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#label'
                     AND q.subject_id = (SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = t.iri AND d.term_type = 1 LIMIT 1)
                   ORDER BY COALESCE(l.language_tag, 'en') NOT LIKE 'en%', l.lexical_value LIMIT 1) AS label
            FROM unnest(p_types) t(iri)
                 LEFT JOIN LATERAL (SELECT count(*) AS records FROM ckp.instances i WHERE i.body->>'type' = t.iri AND ckp._record_kernel(i.body) = p_kernel) n ON p_kernel IS NOT NULL
           ORDER BY n.records DESC NULLS LAST, t.iri LIMIT 20) y
$function$
;

CREATE OR REPLACE FUNCTION ckp._types_leaving(p_kernel text, p_goes text, p_comes text DEFAULT NULL)
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_types text[] := CASE WHEN p_comes = p_goes THEN '{}' ELSE ckp._types_in(pgrdf.graph_id(p_goes)) END;
  v_iri   text;
BEGIN
  IF v_types = '{}' THEN
    v_types := (SELECT p.types FROM ckp._modules(p_kernel) m JOIN ckp.adoption_pins p ON p.adoption = m.adoption WHERE m.module = p_goes);
    IF v_types IS NULL THEN RETURN CASE WHEN p_comes = p_goes THEN NULL ELSE '{}'::text[] END; END IF;
  END IF;
  FOR v_iri IN SELECT x FROM (SELECT 'urn:ckp:core' UNION SELECT format('urn:ckp:%s/kernel/ck', p_kernel) UNION SELECT unnest(ckp._adopted_graphs(p_kernel))) u(x) WHERE x <> p_goes
               UNION SELECT p_comes WHERE p_comes IS NOT NULL LOOP
    v_types := ARRAY(SELECT unnest(v_types) EXCEPT SELECT unnest(ckp._types_in(pgrdf.graph_id(v_iri))) ORDER BY 1);
  END LOOP;
  RETURN v_types;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._types_in(p_graph bigint)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT COALESCE(array_agg(DISTINCT CASE p.lexical_value WHEN 'http://www.w3.org/ns/shacl#targetClass' THEN o.lexical_value ELSE s.lexical_value END), '{}')
    FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
         JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
     AND ((p.lexical_value = 'http://www.w3.org/ns/shacl#targetClass' AND o.term_type = 1)
          OR (p.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' AND s.term_type = 1
              AND o.lexical_value IN ('http://www.w3.org/2002/07/owl#Class', 'http://www.w3.org/2000/01/rdf-schema#Class')))
$function$
;

CREATE OR REPLACE FUNCTION ckp._module_now(p_iri text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE v_graph bigint := pgrdf.graph_id(p_iri);
BEGIN
  IF v_graph IS NULL OR NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_graph AND NOT q.is_inferred) THEN RETURN NULL; END IF;
  RETURN jsonb_strip_nulls(jsonb_build_object('structuralDigest', ckp._structural_digest(v_graph),
    'sourceDigest', (SELECT to_jsonb(g)->>'source_sha256' FROM pgrdf._pgrdf_graphs g WHERE g.graph_id = v_graph)));
END;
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
BEGIN
  IF jsonb_typeof(p_detail) <> 'object' THEN
    RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', 'detail', 'hint', 'detail is an object: {"adopts": "<IRI of the module>"}'); END IF;
  SELECT k INTO v_key FROM jsonb_object_keys(p_detail) k
   WHERE NOT k = ANY (CASE p_op WHEN 'adopt_module' THEN ARRAY['adopts', 'sourceDigest', 'replaces', 'structuralDigest', 'module'] ELSE ARRAY['adopts', 'module'] END) ORDER BY 1 LIMIT 1;
  IF v_key IS NOT NULL THEN
    RETURN v_no || jsonb_build_object('error', 'invalid_param', 'param', v_key, 'hint', CASE p_op
      WHEN 'adopt_module' THEN 'the detail of adopt_module has adopts, and sourceDigest and replaces when needed. The kernel is the one the proposal is about'
      ELSE 'the detail of drop_module has adopts, the module. Every adoption of it in this kernel ends' END); END IF;
  IF COALESCE(btrim(v_iri), '') = '' THEN
    RETURN v_no || jsonb_build_object('error', 'missing_param', 'sqlstate', '22004', 'param', 'adopts', 'hint', 'adopts is the IRI of the module, e.g. urn:ckp:module:wave'); END IF;
  IF jsonb_typeof(p_detail->'adopts') <> 'string' OR ckp._is_iri(v_iri) IS NOT TRUE THEN
    RETURN v_no || jsonb_build_object('error', 'not_an_iri', 'param', 'adopts', 'value', p_detail->'adopts', 'hint', 'adopts is the IRI of the module, e.g. urn:ckp:module:wave'); END IF;
  SELECT m.adoption, m.source_digest, p.structural_digest, p.types INTO v_in FROM ckp._modules(p_project) m LEFT JOIN ckp.adoption_pins p ON p.adoption = m.adoption WHERE m.module = v_iri;

  IF p_op = 'drop_module' THEN
    IF v_in.adoption IS NULL THEN
      RETURN v_no || jsonb_build_object('error', 'not_adopted', 'sqlstate', '42704', 'kernel', p_project, 'module', v_iri,
        'hint', format('%s has not adopted %s, so there is nothing to remove. adoption.check lists what it has', p_project, v_iri)); END IF;
    RETURN jsonb_build_object('ok', true, 'detail', jsonb_build_object('adopts', v_iri, 'module', ckp._module_card(v_iri, p_project) || '{"adopted": true}'));
  END IF;

  v_now := ckp._module_now(v_iri);
  IF v_now IS NULL THEN
    RETURN v_no || jsonb_build_object('error', 'unknown_module', 'sqlstate', '42704', 'module', v_iri,
      'hint', format('no module is here under %s. Its graph has this very name, and is loaded into the store before it is adopted', v_iri)); END IF;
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
      WHEN 'drop_module'  THEN v_iri := v_prop->'proposalDetail'->>'adopts';
      WHEN 'adopt_module' THEN v_old := v_prop->'proposalDetail'->>'replaces';
      ELSE NULL; END CASE;
  END IF;
  IF v_old IS NOT NULL THEN
    SELECT i.body->>(C||'adopts') INTO v_iri FROM ckp.instances i WHERE v_old IN (i.body->>'@id', 'urn:ckp:instance:'||i.id) AND i.body->>'type' = C||'Adoption' LIMIT 1; END IF;
  RETURN CASE WHEN v_iri IS NOT NULL AND (p_body->>'type' = C||'Supersession' OR v_prop->>(C||'proposalOp') = 'drop_module') THEN '*' ELSE v_iri END;
END;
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
  IF v_op = 'drop_module' AND NOT EXISTS (SELECT 1 FROM ckp._adoptions(p_project) a WHERE a.adopts = v_iri) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'not_adopted', 'kernel', p_project, 'module', v_iri,
      'hint', format('%s was removed from the rules of %s since this was proposed. There is nothing left to do', v_iri, p_project));
  ELSIF v_op = 'adopt_module' THEN
    v_now := ckp._module_now(v_iri);
    IF v_now->>'structuralDigest' IS DISTINCT FROM v_detail->>'structuralDigest' OR v_now->>'sourceDigest' <> v_detail->>'sourceDigest' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'module_changed', 'kernel', p_project, 'module', v_iri,
        'hint', format('%s %s since this was proposed, so nothing was changed in %s. Look at it and propose it again', v_iri, CASE WHEN v_now IS NULL THEN 'is gone' ELSE 'has changed' END, p_project));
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
  v_other  text;      -- the module that goes, when it has another name
  v_ended  text[] := '{}';
  v_name   text;
  v_id     text;
  v_no     jsonb := ckp._module_moved(p_prop, p_project);
  a        record;
BEGIN
  IF v_no IS NOT NULL THEN RETURN v_no; END IF;
  SELECT i.body->>(C||'adopts') INTO v_other FROM ckp.instances i WHERE v_detail->>'replaces' IN (i.body->>'@id', 'urn:ckp:instance:'||i.id) AND i.body->>'type' = C||'Adoption' LIMIT 1;
  FOR a IN SELECT x.id, COALESCE(i.body->>'@id', 'urn:ckp:instance:'||x.id) AS iri FROM ckp._adoptions(p_project) x JOIN ckp.instances i ON i.id = x.id
            WHERE x.adopts IN (v_iri, v_other) ORDER BY x.made, x.id LOOP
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

CREATE OR REPLACE FUNCTION ckp._changed_modules(p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_graph bigint;
  v_list  jsonb := '[]';
  m       record;
BEGIN
  IF p_project IS NULL OR to_regclass('ckp.adoption_pins') IS NULL THEN RETURN v_list; END IF;   -- ckp.boot() has not run yet
  FOR m IN SELECT x.module, x.adoption, p.graph_digest, p.structural_digest FROM ckp._modules(p_project) x LEFT JOIN ckp.adoption_pins p ON p.adoption = x.adoption ORDER BY x.place LOOP
    v_graph := pgrdf.graph_id(m.module);
    CONTINUE WHEN v_graph IS NOT NULL AND (m.structural_digest IS NULL OR m.structural_digest = ckp._structural_digest(v_graph));
    v_list := v_list || jsonb_build_array((ckp._module_card(m.module, NULL, false) - 'comment') || jsonb_build_object('adoption', m.adoption));
  END LOOP;
  RETURN v_list;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_adopters(p_iri text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (ledger_seq, subject, payload, headers)
  SELECT l.seq, format('event.kernel.%s.module', k.kernel),
         convert_to(jsonb_build_object('module', ckp._module_card(p_iri, NULL, false) - 'comment', 'change', 'changed', 'adoption', m.adoption)::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', l.seq::text, 'Content-Type', 'application/json',
           'Nats-Msg-Id', format('module-%s-%s', pg_current_xact_id(), k.kernel), 'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT DISTINCT ckp._project_of(i.body->>'https://conceptkernel.org/ontology/v3.11/core#intoProject') AS kernel FROM ckp.instances i
           WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#adopts' = p_iri) k
         CROSS JOIN LATERAL ckp._modules(k.kernel) m
         CROSS JOIN LATERAL (SELECT max(g.seq) AS seq FROM ckp.ledger g) l
   WHERE m.module = p_iri AND p_iri IS DISTINCT FROM format('urn:ckp:%s/kernel/ck', k.kernel)
$function$
;

CREATE OR REPLACE FUNCTION ckp._change_refusal(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_op     text  := p_prop->>(C||'proposalOp');
  v_detail jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  v_error  text  := CASE v_op WHEN 'add_affordance' THEN 'affordance_register_failed'
                              WHEN 'add_proof_obligation' THEN 'obligation_register_failed'
                              WHEN 'set_kernel_policy' THEN 'policy_apply_refused' ELSE 'module_apply_refused' END;
  v_res    jsonb := ckp._type_refusal(p_prop, p_project);
  v_told   text;
BEGIN
  IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  BEGIN
    PERFORM ckp._op_to_ttl(p_prop);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_translate_failed', 'sqlstate', '22023', 'detail', SQLERRM);
  END;
  IF v_op NOT IN ('set_kernel_policy', 'add_affordance', 'add_proof_obligation', 'adopt_module', 'drop_module') THEN
    RETURN NULL;
  END IF;

  BEGIN
    PERFORM set_config('ckp.project', p_project, true);
    v_res := '{"ok": true}';
    IF v_op = 'set_kernel_policy' THEN
      v_res := ckp._set_kernel_policy(p_prop, p_project);
    ELSIF v_op = 'add_proof_obligation' THEN
      PERFORM ckp.register_proof_obligation(p_prop, p_project, 0);
    ELSIF v_op IN ('adopt_module', 'drop_module') THEN
      v_res := ckp._change_modules(p_prop, p_project);
      IF v_res->>'ok' = 'true' THEN PERFORM ckp._move_record(p_prop->>'@id', C||'Proposal', jsonb_build_object(C||'proposalState', 'applied')); END IF;   -- judged by the module as well
    ELSIF COALESCE((v_detail->>'delegate')::boolean, false) THEN
      PERFORM ckp.register_delegate_affordance(p_prop, p_project, 0);
    ELSE
      PERFORM ckp.register_query_affordance(p_prop, p_project, 0);
    END IF;
    RAISE EXCEPTION 'tried out' USING ERRCODE = 'CK002', DETAIL = v_res::text;
  EXCEPTION
    WHEN SQLSTATE 'CK002' THEN
      GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
      v_res := v_told::jsonb;
    WHEN OTHERS THEN
      v_res := jsonb_build_object('ok', false, 'error', v_error, 'sqlstate', '55000', 'detail', SQLERRM);
  END;
  -- terms first seen inside an undone block are poisoned in the engine's cache (0.4.71)
  IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
  RETURN CASE WHEN v_res->>'ok' = 'true' THEN NULL ELSE v_res END;
END;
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
BEGIN
  SELECT id, body INTO v_pid, v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Proposal';
  v_op := v_prop->>(C||'proposalOp');
  v_ga := ckp._type_refusal(v_prop, v_proj);
  IF v_ga IS NOT NULL THEN RETURN v_ga; END IF;
  -- 0.6.2: the epoch and the rest too, see ckp._leaving. When this fails, ckp._settle takes it back.
  IF v_op = 'drop_module' THEN PERFORM set_config('ckp.removing', 'on', true); END IF;

  -- 4a. GRAPH APPLY (shape ops) — translate the op into the kernel graph (the §5.2 EFFECT).
  BEGIN
    v_ttl := ckp._op_to_ttl(v_prop);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_translate_failed', 'sqlstate', '22023', 'detail', SQLERRM);
  END;
  IF v_ttl IS NOT NULL THEN
    v_ga := ckp.apply_shape_ttl(v_ttl, v_proj);
    IF (v_ga->>'ok') IS DISTINCT FROM 'true' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'graph_apply_failed', 'sqlstate', '55000', 'detail', v_ga);
    END IF;
    v_applied := jsonb_build_object('graph_changed', (v_ga->>'applied_quads')::bigint > 0, 'applied_quads', v_ga->'applied_quads');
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
  IF (v_applied->>'applied_quads')::bigint > 0 THEN PERFORM ckp._tell_adopters(format('urn:ckp:%s/kernel/ck', v_proj)); END IF;

  RETURN jsonb_build_object('ok', true, 'proposal', v_about, 'state', 'applied', 'epoch', v_epoch,
                            'op', v_op, 'approvals', v_approvals, 'quorum', v_quorum,
                            'applied', v_applied,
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

CREATE OR REPLACE FUNCTION ckp.apply_shape_ttl(p_ttl text, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  C             text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_scratch_iri text := 'urn:ckp:apply:'||pg_backend_pid();
  v_scratch     int;
  v_kernel      int;
  v_quads       bigint;
  v_forbidden   jsonb;
BEGIN
  v_scratch := pgrdf.add_graph(v_scratch_iri);
  PERFORM pgrdf.clear_graph(v_scratch);
  BEGIN
    PERFORM pgrdf.parse_turtle(p_ttl, v_scratch, 'urn:ckp:apply#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM pgrdf.clear_graph(v_scratch);
    RETURN jsonb_build_object('ok', false, 'error', 'parse_error', 'sqlstate', '42601', 'detail', SQLERRM);
  END;

  -- META-FENCE — admit ontology-meta predicates (rdf/rdfs/owl/sh) PLUS the three sealed
  -- governance transition predicates (allowsTransition/fromState/toState) and the mark of a
  -- type whose records everybody may update (sharedRecords). Every other
  -- predicate (instance data, foreign triples) is fence-rejected. The op TTL is pgCK-built
  -- and field-validated; this fence is the defence-in-depth backstop.
  SELECT jsonb_agg(DISTINCT j->>'p') INTO v_forbidden
  FROM pgrdf.sparql(format($q$
    SELECT ?p WHERE { GRAPH <%s> { ?s ?p ?o }
      FILTER( !STRSTARTS(STR(?p), "http://www.w3.org/1999/02/22-rdf-syntax-ns#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/2000/01/rdf-schema#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/2002/07/owl#")
           && !STRSTARTS(STR(?p), "http://www.w3.org/ns/shacl#")
           && STR(?p) != "%sallowsTransition"
           && STR(?p) != "%sfromState"
           && STR(?p) != "%stoState"
           && STR(?p) != "%ssharedRecords" ) }
  $q$, v_scratch_iri, C, C, C, C)) j;
  IF v_forbidden IS NOT NULL THEN
    PERFORM pgrdf.clear_graph(v_scratch);
    RETURN jsonb_build_object('ok', false, 'error', 'fence_violation', 'sqlstate', '42501', 'forbidden_predicates', v_forbidden);
  END IF;

  v_kernel := pgrdf.add_graph(format('urn:ckp:%s/kernel/ck', p_project));
  -- 0.6.2: what is new, not what was said. A type that was there already was reported as a change.
  SELECT count(*) INTO v_quads FROM pgrdf._pgrdf_quads q
   WHERE q.graph_id = v_scratch AND NOT q.is_inferred
     AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads k WHERE k.graph_id = v_kernel AND NOT k.is_inferred
                        AND k.subject_id = q.subject_id AND k.predicate_id = q.predicate_id AND k.object_id = q.object_id);
  PERFORM ckp._graph_apply(v_scratch, v_kernel);
  PERFORM pgrdf.materialize(v_kernel);
  PERFORM pgrdf.clear_graph(v_scratch);
  RETURN jsonb_build_object('ok', true, 'applied_quads', v_quads, 'kernel_graph', v_kernel);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.surface_check(p_project text DEFAULT NULL, p_per_kernel boolean DEFAULT false, p_roster boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj   text := COALESCE(p_project, ckp._project());
  v_kiri   text;
  v_epoch  int;
  v_ep_iri text;
  v_pin_surf text;
  v_pin_src  text;
  v_comp   int;
  v_act_surf text;
  v_act_src  text;
  v_kquads int;
  v_shapes int;
  v_mods   jsonb := '[]'::jsonb;
  v_iri    text;
  v_id     text;   -- the adoption that counts for it
  v_n      int;
  v_find   jsonb := '[]'::jsonb;
  v_state  text;
  v_law    text := (SELECT v FROM ckp.config WHERE k = 'core_digest');   -- NULL: loaded before 0.5.5
  v_pin    text;
  v_known  boolean;   -- every part of the surface has a record of its own
  v_moved  jsonb;     -- the modules that are not what was adopted
BEGIN
  -- 0.4.81 — CORE-ONLY SHORT-CIRCUIT. With no kernel named there is no kernel
  -- graph to name, and building 'urn:ckp:'||NULL||'/kernel/ck' produced a NULL
  -- IRI that reached pgrdf.sparql as a parse error — the check crashed on
  -- exactly the state it was taught to call healthy. (Caught by s72, which is
  -- the argument for writing the gate with the change rather than after it.)
  IF v_proj IS NULL THEN
    v_comp := ckp._composed_shapes(NULL);          -- the surface IS core
    RETURN jsonb_build_object(
      'ok', true, 'kernel', NULL, 'state', 'core-only', 'epoch', 0,
      'epoch_resource', NULL,
      'surface', jsonb_build_object('pinned', NULL, 'actual', ckp._surface_digest(v_comp), 'match', NULL),
      'source',  jsonb_build_object('pinned', NULL, 'actual', NULL, 'match', NULL),
      'kernel_graph', NULL,
      'composed_nodeshapes', (SELECT count(*) FROM pgrdf.sparql(format(
         'PREFIX sh: <http://www.w3.org/ns/shacl#> SELECT ?s WHERE { GRAPH <%s> { ?s a sh:NodeShape } }',
         pgrdf.graph_iri(v_comp)))),
      'modules', '[]'::jsonb, 'changedModules', '[]'::jsonb,
      'roster', ckp._roster(p_roster),          -- 0.4.90 Q-1
      'storage', ckp._storage(p_per_kernel),   -- 0.4.91
      'engineIdentity', ckp.identity_triple(),   -- 0.4.103 C-17
      'findings', '[]'::jsonb,
      'note', 'no kernel named: the law is loaded and readable (surface.declared, surface.typecheck, instance.validate all answer), and sealing refuses on M2. A complete state, not a fault.',
      'healthy', true);
  END IF;

  v_kiri  := 'urn:ckp:'||v_proj||'/kernel/ck';
  v_epoch := COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = v_proj), 0);

  -- What the ledger says the surface was, at the epoch in force.
  SELECT i.body->>'@id', i.body->>(N||'surfaceDigest')
    INTO v_ep_iri, v_pin_surf
  FROM ckp.instances i
  WHERE i.body->>'type' = N||'Epoch'
    AND i.body->>(N||'producedBy') = v_kiri
    AND (i.body->>(N||'epoch'))::int = v_epoch
  ORDER BY i.ts_created DESC LIMIT 1;

  SELECT i.body->>(N||'sourceDigest') INTO v_pin_src
  FROM ckp.instances i
  WHERE i.body->>'type' = N||'Materialization'
    AND i.body->>(N||'producesEpoch') = v_ep_iri
  ORDER BY i.ts_created DESC LIMIT 1;

  -- What it is now.
  v_comp     := ckp._composed_shapes(v_proj);
  v_act_surf := ckp._surface_digest(v_comp);
  v_act_src  := CASE WHEN pgrdf.graph_id(v_kiri) IS NOT NULL THEN ckp._surface_digest(pgrdf.graph_id(v_kiri)) END;

  SELECT count(*) INTO v_kquads
    FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } }', v_kiri));
  SELECT count(*) INTO v_shapes
    FROM pgrdf.sparql(format('PREFIX sh:<http://www.w3.org/ns/shacl#> SELECT ?s WHERE { GRAPH <%s> { ?s a sh:NodeShape } }',
                             (SELECT iri FROM pgrdf._pgrdf_graphs WHERE graph_id = v_comp)));

  v_known := v_law IS NOT NULL AND v_pin_src IS NOT NULL;
  v_moved := ckp._changed_modules(v_proj);

  -- Every adopted module: present, non-empty and as adopted, or named.
  FOR v_iri, v_id IN SELECT m.module, m.adoption FROM ckp._modules(v_proj) m ORDER BY m.place LOOP
    SELECT count(*) INTO v_n
      FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } }', v_iri));
    v_mods := v_mods || jsonb_build_array(jsonb_build_object('iri', v_iri, 'quads', v_n, 'present', v_n > 0));
    IF v_n = 0 THEN
      v_find := v_find || jsonb_build_array('adopted module is ABSENT or EMPTY: '||v_iri);
      CONTINUE;
    END IF;
    v_pin := (SELECT p.structural_digest FROM ckp.adoption_pins p WHERE p.adoption = v_id);
    IF v_pin IS NULL THEN
      v_known := false;
    ELSIF v_moved @> jsonb_build_array(jsonb_build_object('iri', v_iri)) THEN
      v_find := v_find || jsonb_build_array(format(
        'MODULE DRIFT: %s is not what it was when it was adopted. kernel.propose_change {op: adopt_module} agrees to it as it is now.', v_iri));
    END IF;
  END LOOP;

  -- Findings. Each names what was measured, never a guess at the cause.
  -- 0.4.81 — STATE IS NOT HEALTH, and an empty kernel graph means different
  -- things in each state. A brand-new install reported `healthy:false` with a
  -- "wipe signature" on a machine where nothing had ever happened: the check
  -- could not tell NEVER EXISTED from WAS DESTROYED, and a diagnostic that is
  -- false on every correct day-one install is the twin of one that can never
  -- fail — nobody trusts it, so it cannot do its job.
  --
  --   core-only   no kernel named. The surface IS core. Complete and correct:
  --               the law is readable, sealing refuses on M2. NOT a fault.
  --   named       a project resolves but no ckp:Kernel is sealed. Germination
  --               is the open next act.
  --   germinated  a Kernel is sealed. NOW an empty graph is a real wipe.
  IF v_proj IS NULL THEN
    v_state := 'core-only';
  ELSIF EXISTS (SELECT 1 FROM ckp.instances
                 WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel'
                   AND body->>'@id'  = 'urn:ckp:'||v_proj||'/kernel') THEN
    v_state := 'germinated';
  ELSE
    v_state := 'named';
  END IF;

  IF v_kquads = 0 AND v_state = 'germinated' THEN
    v_find := v_find || jsonb_build_array(
      'kernel graph '||v_kiri||' is EMPTY while a ckp:Kernel IS sealed for this project — '||
      'the enforcement surface is composed WITHOUT the kernel''s own shapes. This is the '||
      '2026-08-10 wipe signature: something that existed is gone.');
  END IF;
  IF v_shapes = 0 THEN
    v_find := v_find || jsonb_build_array(
      'composed surface carries ZERO NodeShapes — every gate is vacuous; refuse to trust any conformance result');
  END IF;
  -- 0.4.89 — NEVER-PINNED IS NOT DRIFT, AND A FINDING IS NEVER NULL.
  -- 0.4.81 guarded the FIRST branch with `v_epoch > 0` and left the ELSIF
  -- unguarded, so the case it deliberately excluded fell straight through:
  -- with v_pin_surf NULL, `NULL IS DISTINCT FROM <digest>` is TRUE, the drift
  -- message concatenated `left(NULL,12)`, and in SQL one NULL operand makes
  -- the WHOLE string NULL. jsonb_build_array(NULL) is `[null]`, so a freshly
  -- germinated kernel at epoch 0 accused itself with a finding nobody could
  -- read. Two independent routes agree on this root cause: the mechanical
  -- trace above, and SPORE §5.3's measurement — "findings:[null] appears
  -- specifically in the NEVER-PINNED case, not generally."
  --
  -- The three states are now explicit and mutually exclusive, so no branch can
  -- be reached by falling out of another:
  --   never pinned, epoch 0   -> pre-governance. A STATE. Not a finding.
  --   never pinned, epoch > 0 -> a real fault: an apply advanced without sealing.
  --   pinned, and differs     -> real drift, both digests named.
  --
  -- 0.5.5 — EACH PART IS COMPARED WITH ITS OWN RECORD. The surface is the law, the kernel's own
  -- graph and its modules. A new law or an adoption changes it without the kernel, and every
  -- kernel of the door then reported damage nobody had done. So the law is compared with what
  -- ckp.boot() loaded, a module with what was adopted, and the kernel's graph with what its
  -- Materialization sealed. When all three are as recorded, a different whole is no finding; when
  -- one has no record, it still is.
  IF v_pin_surf IS NULL AND v_state = 'germinated' AND v_epoch > 0 THEN
    v_find := v_find || jsonb_build_array(format(
      'epoch %s is in force but no ckp:Epoch seals its digest — an apply advanced the epoch without recording the surface, so drift is undetectable',
      v_epoch));
  ELSIF NOT v_known AND v_pin_surf IS NOT NULL AND v_pin_surf IS DISTINCT FROM v_act_surf THEN
    -- format(), never `||`: format renders a NULL argument as the empty string,
    -- so a missing digest degrades the message rather than annihilating it.
    v_find := v_find || jsonb_build_array(format(
      'SURFACE DRIFT: the composed surface differs from the digest epoch %s sealed. '
      'Either the surface changed outside a governed apply (adoption, a direct graph write, or a wipe), '
      'or an apply failed to reseal. Pinned %s… actual %s…',
      v_epoch, left(v_pin_surf,12), COALESCE(left(v_act_surf,12),'(none)')));
  END IF;
  IF v_law <> ckp._structural_digest(pgrdf.graph_id('urn:ckp:core')) THEN
    v_find := v_find || jsonb_build_array(
      'LAW DRIFT: the shared law is not what ckp.boot() loaded. Something wrote to its graph directly; CALL ckp.boot() loads it again.');
  END IF;
  IF v_pin_src IS NOT NULL AND v_pin_src IS DISTINCT FROM v_act_src THEN
    v_find := v_find || jsonb_build_array(format(
      'SOURCE DRIFT: the kernel graph differs from the sourceDigest its Materialization sealed. '
      'Pinned %s… actual %s…',
      left(v_pin_src,12), COALESCE(left(v_act_src,12),'(none)')));
  END IF;

  -- 0.4.89 — THE FLOOR UNDER ALL OF THE ABOVE. Every finding is built by
  -- concatenation somewhere in this function and in integrity_check, and any
  -- NULL operand silently produces a JSON null. A check that reports a fault
  -- it cannot NAME is worse than no check: it is unfalsifiable by the reader.
  -- Rather than trust every call site forever, strip nulls here and, if one
  -- ever occurs, say so LOUDLY as a pgCK defect rather than as a substrate
  -- condition — the two must never be confused.
  IF v_find @> 'null'::jsonb THEN
    v_find := (SELECT COALESCE(jsonb_agg(e), '[]'::jsonb)
                 FROM jsonb_array_elements(v_find) e
                WHERE jsonb_typeof(e) <> 'null')
              || jsonb_build_array(
                 'INTERNAL DEFECT (pgck): a finding was constructed NULL and has been '
                 'dropped. This is a bug in surface_check, NOT a condition of this '
                 'kernel. Report it — the substrate must never emit findings:[null].');
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'kernel', v_proj,
    'state', v_state,
    'epoch', v_epoch,
    'epoch_resource', v_ep_iri,
    'surface', jsonb_build_object('pinned', v_pin_surf, 'actual', v_act_surf,
                                  'match', v_pin_surf IS NOT DISTINCT FROM v_act_surf),
    'source',  jsonb_build_object('pinned', v_pin_src,  'actual', v_act_src,
                                  'match', v_pin_src IS NOT DISTINCT FROM v_act_src),
    'kernel_graph', jsonb_build_object('iri', v_kiri, 'quads', v_kquads, 'empty', v_kquads = 0),
    'composed_nodeshapes', v_shapes,
    'modules', v_mods, 'changedModules', v_moved,
    'roster', ckp._roster(p_roster),            -- 0.4.90 Q-1
    'storage', ckp._storage(p_per_kernel),     -- 0.4.91
    'engineIdentity', ckp.identity_triple(),     -- 0.4.103 C-17
    'findings', v_find,
    'note', CASE v_state
      WHEN 'core-only'  THEN 'no kernel named: the law is loaded and readable, sealing refuses on M2. A complete state, not a fault.'
      WHEN 'named'      THEN 'a project resolves but no ckp:Kernel is sealed — germination is the open next act.'
      ELSE 'a ckp:Kernel is sealed for this project.'
        || CASE WHEN v_pin_surf <> v_act_surf AND v_find = '[]'::jsonb
                THEN format(' Since its epoch %s the shared law was updated or a module was adopted; its own types are as sealed.', v_epoch)
                ELSE '' END END,
    'healthy', jsonb_array_length(v_find) = 0);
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
           || jsonb_build_object('memory', ckp._memory(v_proj), 'changedModules', ckp._changed_modules(v_proj)) || ckp._my_wave();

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
      IF cur IS NULL THEN res := jsonb_build_object('ok',false,'error','instance not found');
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

CREATE OR REPLACE FUNCTION ckp._turned_down(p_id text, p_prop jsonb, p_no jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE C text := 'https://conceptkernel.org/ontology/v3.11/core#';
BEGIN
  PERFORM ckp._make_record(substring(p_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/'), p_id, p_prop || jsonb_build_object(C||'proposalState', 'rejected', C||'reason', p_no->>'hint'));
  RETURN jsonb_build_object('state', 'rejected', 'agreement', ckp._agreement(p_prop->>'@id'), 'refusal', jsonb_build_object('sqlstate', p_no->'sqlstate', 'hint', p_no->'hint', 'code', p_no->'error'));
END;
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
  -- 0.6.2: looked at with every vote, so that nobody is asked any longer about what is not there
  v_no := ckp._module_moved(v_prop, v_project);
  IF v_no IS NOT NULL THEN RETURN v_res || ckp._turned_down(v_pid, v_prop, v_no); END IF;
  IF v_a->>'state' <> 'settled' THEN
    RETURN v_res || jsonb_build_object('state', 'pending');
  END IF;

  BEGIN
    -- The change lands in the kernel it is about, whichever kernel the last voice spoke to.
    PERFORM set_config('ckp.project', v_project, true);
    v_res := ckp._enact(p_about, v_project, v_n, v_q);
    IF (v_res->>'ok') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'enactment refused' USING ERRCODE = 'CK001', DETAIL = v_res::text;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_detail = PG_EXCEPTION_DETAIL;
    -- terms first seen inside an aborted block are poisoned in the engine's cache (0.4.71)
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    v_res := CASE WHEN SQLSTATE = 'CK001' THEN v_detail::jsonb
                  ELSE jsonb_build_object('ok', false, 'refused', true, 'error', SQLERRM, 'sqlstate', SQLSTATE) END;
    IF v_res->>'error' = 'module_changed' THEN   -- in the very moment it was to take effect
      RETURN jsonb_build_object('ok', true, 'proposal', p_about, 'approvals', v_n, 'quorum', v_q) || ckp._turned_down(v_pid, v_prop, v_res); END IF;
    RETURN v_res || jsonb_build_object('proposal', p_about, 'state', 'pending', 'agreement', v_a);
  END;
  PERFORM set_config('ckp.project', COALESCE(v_was, ''), true);
  RETURN v_res || jsonb_build_object('agreement', ckp._agreement(p_about));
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
  GOVERNED text[] := ARRAY[C||'Kernel', C||'Project', C||'Vote', C||'Proposal', C||'Decision', C||'Seat'];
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
    v_what := 'a wave is opened with wave.open and closed with wave.close';
  ELSIF v_type = C||'Seat' THEN
    v_what := 'a seat is offered with wave.invite, taken with wave.join and given up with wave.leave';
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
  SELECT jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'missing_param', 'param', x.param) INTO v_res
    FROM (VALUES ('wave.open', 'name', v_name), ('wave.invite', 'wave', v_ref), ('wave.invite', 'chat', v_other),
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
  v_w    := ckp._wave(v_wave);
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
        RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w);
      END IF;
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'wave_exists', 'wave', v_w,
        'hint', CASE v_w->>'state' WHEN 'open' THEN format('%s has opened this wave. Join it with wave.join, on your user''s word', v_w->>'from')
                                   ELSE 'a closed wave keeps its name. Take another one' END);
    END IF;
    v_id  := 'wave-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
    v_iri := 'ckp://Wave#'||v_id;
    PERFORM ckp._make_record(v_proj, v_id, jsonb_strip_nulls(jsonb_build_object('type', WAVE, '@id', v_iri,
      'http://www.w3.org/2000/01/rdf-schema#label', v_name, C||'goal', v_goal, C||'waveState', 'open')));
    RETURN jsonb_build_object('ok', true, 'wave', ckp._wave(v_iri));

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
      'claims', jsonb_build_object('settled', (SELECT count(*) FROM ckp._wave_claims(v_wave, 'settled')),
        'waiting', (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(v_wave, 'waiting') w)));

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
      'waiting', (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(v_wave, 'waiting') w));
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
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seat', ckp._seat(v_mine.iri));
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
    RETURN jsonb_build_object('ok', true, 'wave', v_w, 'seat', ckp._seat(v_iri)) || COALESCE(v_left, '{}'::jsonb);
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
      -- somebody else has to agree first: make sure there is something to agree to
      v_res := COALESCE(ckp._change_refusal(
                 v_body || jsonb_build_object(C||'producedBy', 'urn:ckp:'||v_target||'/kernel/ck'), v_target)
                 || '{"refused": true}', v_res);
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
    PERFORM ckp.seal(v_id, v_body);
    PERFORM set_config('ckp.governed_act', '', true);
    PERFORM set_config('ckp.project', v_proj, true);
    IF v_type = C||'Decision' THEN PERFORM ckp._tell_workspaces(v_body->>'@id'); END IF;
  END;
  RETURN jsonb_build_object('ok', true, 'id', v_id,
    'retiredAtEpoch', v_epoch,
    'declaredStateMoved', (v_type = C||'Proposal'),
    'reason', btrim(v_reason), 'verified', ckp.verify(v_id)) || ckp._stamped(v_id);
END;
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
    IF NOT ckp._type_admitted(v_type, v_project, v_comp) THEN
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
      v_old jsonb;
      v_by  text;
    BEGIN
      SELECT body INTO v_old FROM ckp.instances WHERE id = p_instance_id AND body->>'type' = v_type;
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
    v_cand := ckp._body_to_ttl(CASE WHEN p_body ? (N||'retiredAtEpoch') AND left(v_type, length(N)) <> N
                                 THEN p_body - (N||'retiredAtEpoch') - CASE WHEN ckp._propmap(v_type, v_project) ? 'reason' THEN '' ELSE N||'reason' END
                                 ELSE p_body END, p_instance_id, v_comp)
              || ckp._parent_closure_ttl(v_type, p_instance_id, v_comp)
              || ckp._stamps_to_ttl(p_instance_id, v_stamps);
    v_report := ckp.validate_report(v_cand, v_comp);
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
      IF jsonb_array_length(v_viol) > 0 THEN
        RAISE EXCEPTION 'ckp.seal: payload fails the composed shape gate: %',
          COALESCE(ckp._report_summary(jsonb_build_object('conforms','false','violations',v_viol)), v_viol::text)
          USING DETAIL = jsonb_build_object('pgck', jsonb_build_object('violations', v_viol))::text;
      END IF;
      IF jsonb_array_length(v_warn) > 0 THEN
        PERFORM set_config('ckp.last_warnings', v_warn::text, true);
      END IF;
    END;
  END;

  -- 1b. PROOF OBLIGATIONS (0.4.65, §5b) — the seal's exit, extensible by
  -- agreement. The shape gate above judges FORM; obligations judge whatever the
  -- registered check judges (the debut, digest-match, judges REFERENCE: a cited
  -- surfaceDigest must be one an Epoch sealed). Every ACTIVE obligation this
  -- kernel registered for this exact type runs; one refusal refuses the seal.
  -- Satisfactions become proof rows at step 4b — the agreement leaves a mark on
  -- every fact it guarded, so "which checks did this seal pass" is a read.
  v_oblig := ckp._run_proof_obligations(p_instance_id, v_type, p_body, v_project);
  IF v_oblig ? 'refused' THEN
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
    PERFORM ckp._composed_shapes(v_project);
  ELSIF v_type = N||'Adoption' AND pgrdf.graph_id('urn:ckp:'||ckp._project_of(p_body->>(N||'intoProject'))||'/kernel/ck') IS NOT NULL
        AND EXISTS (SELECT 1 FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } } LIMIT 1', p_body->>(N||'adopts')))) THEN
    PERFORM ckp._composed_shapes(ckp._project_of(p_body->>(N||'intoProject')));
  END IF;

  RETURN v_sha;
END;
$function$
;

-- The types of a module are noted when it is adopted. For what was adopted before, where it still is the same.
DO $do$
DECLARE a record;
BEGIN
  IF to_regclass('ckp.adoption_pins') IS NULL THEN RETURN; END IF;   -- ckp.boot() has not run yet
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS types TEXT[];
  FOR a IN SELECT p.adoption, p.structural_digest AS was, pgrdf.graph_id(p.graph_iri) AS graph FROM ckp.adoption_pins p WHERE p.types IS NULL AND p.adoption IS NOT NULL LOOP
    CONTINUE WHEN a.graph IS NULL OR a.was IS DISTINCT FROM ckp._structural_digest(a.graph);
    UPDATE ckp.adoption_pins p SET types = ckp._types_in(a.graph) WHERE p.adoption = a.adoption;
  END LOOP;
END $do$;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
