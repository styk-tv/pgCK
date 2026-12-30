-- pgck 0.6.0 -> 0.6.1
--
-- A refused record says what was wrong with it, a question makes no graph, and which modules belong
-- to the rules of a kernel is said by its own workspace. An adoption that somebody else made before
-- stays in force: fleet.adoptions names who made it in sealedBy.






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

CREATE OR REPLACE FUNCTION ckp._local_name(p_iri text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT regexp_replace(p_iri, CASE WHEN p_iri ~ '[/#]' THEN '^.*[/#]' ELSE '^.*:' END, '') $function$
;

CREATE OR REPLACE FUNCTION ckp._project_of(p_into text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(substring(p_into from '^urn:ckp:project[:/]([^/:]+)$'), substring(p_into from '^urn:ckp:([^/:]+)(?:/kernel/ck)?$'))
$function$
;

CREATE OR REPLACE FUNCTION ckp._adoptions(p_project text)
 RETURNS TABLE(id text, adopts text, source_digest text, made timestamptz)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT a.id, a.body->>'https://conceptkernel.org/ontology/v3.11/core#adopts', a.body->>'https://conceptkernel.org/ontology/v3.11/core#sourceDigest', a.ts_created
    FROM ckp.instances a
   WHERE a.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption'
     AND a.body->>'https://conceptkernel.org/ontology/v3.11/core#adopts' IS NOT NULL
     AND ckp._project_of(a.body->>'https://conceptkernel.org/ontology/v3.11/core#intoProject') = p_project
     AND NOT EXISTS (SELECT 1 FROM ckp.instances s
                      WHERE s.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Supersession'
                        AND s.body->>'https://conceptkernel.org/ontology/v3.11/core#supersedes' IN (a.body->>'@id', 'urn:ckp:instance:'||a.id))
   ORDER BY a.ts_created
$function$
;

CREATE OR REPLACE FUNCTION ckp._modules(p_project text)
 RETURNS TABLE(module text, adoption text, source_digest text, place bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT d.adopts, d.newest[1], d.newest[2], row_number() OVER (ORDER BY d.first, d.adopts)
    FROM (SELECT a.adopts, min(a.made) AS first, ARRAY[(array_agg(a.id ORDER BY a.made DESC, a.id DESC))[1], (array_agg(a.source_digest ORDER BY a.made DESC, a.id DESC))[1]] AS newest
            FROM ckp._adoptions(p_project) a GROUP BY a.adopts) d
$function$
;

CREATE OR REPLACE FUNCTION ckp._adopted_graphs(p_project text)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT array_agg(m.module ORDER BY m.place) FROM ckp._modules(p_project) m), ARRAY[]::text[])
$function$
;

CREATE OR REPLACE FUNCTION ckp._adoption_refusal(p_body jsonb, p_participant text)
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
BEGIN
  IF p_body->>'type' = C||'Supersession' THEN
    IF v_target IS NULL THEN RETURN NULL; END IF;   -- the shape asks for it
    -- every record that answers to the name, not the first one
    FOR v_old IN SELECT * FROM ckp.instances i WHERE i.body->>'@id' = v_target OR i.id = substring(v_target from '^urn:ckp:instance:(.*)$') LOOP
      v_found := true;
      v_no := CASE WHEN v_old.body->>'type' = C||'Adoption' THEN ckp._adoption_refusal(v_old.body, p_participant)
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
  IF v_kernel IS NULL OR (ckp._agreement_rule(v_kernel) IS NULL AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_loaded)) THEN
    RETURN jsonb_strip_nulls(jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_kernel', 'kernel', v_kernel,
      'hint', format('intoProject names no kernel that is here: %s. Write urn:ckp:project:<kernel>. A kernel is there once its workspace has connected, or with kernel.germinate', v_into)));
  END IF;
  IF EXISTS (SELECT 1 FROM ckp._voice(p_participant, v_kernel) w WHERE w.role IN ('own-bot', 'person')) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_kernel,
    'hint', format('which modules belong to %s is said by that workspace or its person. Ask it to adopt the module, or to replace the adoption', v_kernel));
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
  v_self text := format('urn:ckp:%s/shapes/composed', p_project);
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
    FROM ckp._modules(p_project) m WHERE m.module IS DISTINCT FROM p_exclude;
  v_kernel := pgrdf.graph_id(format('urn:ckp:%s/kernel/ck', p_project));
  -- 0.6.1 — a kernel with no rules of its own and no module is judged by the law, and a question
  -- about it makes no graph. It made two, and the name was in the list of kernels from then on.
  IF v_kernel IS NULL AND cardinality(v_mods) = 0 AND pgrdf.graph_id(v_self) IS NULL THEN
    RETURN pgrdf.graph_id('urn:ckp:core');
  END IF;
  v_from := ckp._graph_marks(ARRAY['urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || v_mods)||E'\n'||array_to_string(v_ids, ' ');
  SELECT g.graph_id INTO v_comp FROM ckp.composed c JOIN pgrdf._pgrdf_graphs g ON g.iri = v_self
   WHERE c.project = p_project AND c.made_of = v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]);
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
                                  canonical_digest, methods, nodeshapes, properties, asserted)
    VALUES (v_id, v_iri, ckp._surface_digest(v_mod), ckp._structural_digest(v_mod),
      CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
           THEN pgrdf.graph_digest(v_mod) ELSE NULL END,
      jsonb_build_object(
        'graph_digest',     'ckp-copy-sha256',
        'structural_digest','pgrdf-fd1-sha256',
        'canonical_digest', CASE WHEN to_regprocedure('pgrdf.graph_digest(bigint)') IS NOT NULL
                                 THEN 'rdfc-1.0-sha256' ELSE NULL END),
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
  INSERT INTO ckp.composed AS c (project, made_of) VALUES (p_project, v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]))
  ON CONFLICT (project) DO UPDATE SET made_of = EXCLUDED.made_of;
  RETURN v_comp;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._propmap(p_type text, p_project text, p_composed boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_map jsonb := '{}'::jsonb;
  v_g   text;
  v_gs  text[];
  -- 0.4.60 — ANCESTORS INCLUDED. The gate validates the candidate against
  -- shapes targeting the type AND its ancestors (the parent-closure stamp is
  -- exactly what makes ParticipantShape reach a wave#Component), but this map
  -- read only shapes targeting the type itself. So core#participantKind was
  -- REQUIRED by the gate and ABSENT from surface.declared — measured
  -- independently by pgrdf-mcp ("the declared map and the gate disagree about
  -- the contract", three refusals to learn it) and by pgRDF. The composed
  -- graph is materialized, so subClassOf closure is present as direct triples;
  -- both branches are self-contained (branch-local — the #114-safe form).
  v_q   text := $q$
    PREFIX sh:   <http://www.w3.org/ns/shacl#>
    PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
    SELECT ?path WHERE { GRAPH <%1$s> {
      { ?s sh:targetClass <%2$s> ; sh:property ?p . ?p sh:path ?path }
      UNION
      { <%2$s> rdfs:subClassOf ?anc . ?s sh:targetClass ?anc ; sh:property ?p . ?p sh:path ?path }
    } }
  $q$;
BEGIN
  IF ckp._is_iri(p_type) IS NOT TRUE THEN
    RETURN v_map;
  END IF;
  v_gs := CASE WHEN p_composed
               -- 0.6.1: without a surface of its own it is the law
               THEN ARRAY[CASE WHEN pgrdf.graph_id(format('urn:ckp:%s/shapes/composed', p_project)) IS NULL
                               THEN 'urn:ckp:core' ELSE format('urn:ckp:%s/shapes/composed', p_project) END,
                          format('urn:ckp:%s/kernel/ck', p_project)]
               ELSE ARRAY[format('urn:ckp:%s/kernel/ck', p_project)] END;
  FOREACH v_g IN ARRAY v_gs LOOP
    SELECT v_map || COALESCE(jsonb_object_agg(ckp._local_name(path), path), '{}'::jsonb)
      INTO v_map
    FROM (
      SELECT DISTINCT j->>'path' AS path
        FROM pgrdf.sparql(format(v_q, v_g, p_type)) AS j
       WHERE j->>'path' IS NOT NULL
    ) p;
  END LOOP;
  RETURN v_map;
  -- (ancestors included since 0.4.60 — see v_q above)
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.surface_typecheck(p_payload jsonb, p_project text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := COALESCE(p_project, ckp._project());
  v_type text := COALESCE(p_payload->>'type', p_payload->>'@type');
  v_comp int;
  v_ci   text; v_bi text; v_q text; v_a text;
  v_in_comp bool := false; v_in_board bool := false;
BEGIN
  IF v_type IS NULL OR btrim(v_type) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'surface.typecheck {"type": "<class IRI>"} — answers whether THIS kernel admits it, and by which graph');
  END IF;
  -- 0.4.81 — REFUSE A CURIE INSTEAD OF ANSWERING VACUOUSLY. `ckp:Project` is a
  -- prefixed name, not an IRI; the composed surface holds only absolute IRIs, so
  -- it matched nothing and this verb replied `declared: {}` / `admitted: false`
  -- — a confident answer that the type is unknown, about a type the gate judges
  -- every day. A caller learns a FALSE contract and cannot tell it from a real
  -- absence. An absolute IRI here carries :// or begins urn: ; anything else is
  -- a prefix this substrate never expands.
  IF position(':' in v_type) > 0 AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_is_a_curie', 'sqlstate', '22023', 'type', v_type,
      'hint', 'this looks like a prefixed name (CURIE), not an IRI. Nothing expands prefixes here — pass the absolute IRI, e.g. https://conceptkernel.org/ontology/v3.11/core#Project rather than ckp:Project.');
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;
  v_comp := ckp._composed_shapes(v_proj);
  v_ci := pgrdf.graph_iri(v_comp);
  v_bi := format('urn:ckp:%s/kernel/board', v_proj);
  v_q  := $q$
    PREFIX sh:   <http://www.w3.org/ns/shacl#>
    PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
    PREFIX owl:  <http://www.w3.org/2002/07/owl#>
    ASK WHERE { GRAPH <%1$s> {
      { ?s sh:targetClass <%2$s> } UNION { <%2$s> a rdfs:Class } UNION { <%2$s> a owl:Class }
    } }
  $q$;
  SELECT COALESCE(j->>'_ask', j->>'boolean') INTO v_a
    FROM pgrdf.sparql(format(v_q, v_ci, v_type)) j LIMIT 1;
  v_in_comp := COALESCE(v_a,'false') = 'true';
  SELECT COALESCE(j->>'_ask', j->>'boolean') INTO v_a
    FROM pgrdf.sparql(format(v_q, v_bi, v_type)) j LIMIT 1;
  v_in_board := COALESCE(v_a,'false') = 'true';
  RETURN jsonb_build_object(
    'ok', true,
    'kernel', v_proj,
    'type', v_type,
    -- the gate's OWN answer, not a re-implementation of it
    'admitted', ckp._type_admitted(v_type, v_proj, v_comp),
    'via', CASE WHEN v_in_comp THEN 'composed' WHEN v_in_board THEN 'board' ELSE null END,
    'shaped', (SELECT count(*) > 0 FROM pgrdf.sparql(format(
       'PREFIX sh: <http://www.w3.org/ns/shacl#> SELECT ?s WHERE { GRAPH <%s> { ?s sh:targetClass <%s> } }',
       v_ci, v_type))),
    'surface', v_ci,
    'surfaceDigest', ckp._surface_digest(v_comp),
    'epoch', COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = v_proj), 0),
    -- SHAPED is the half that decides whether a seal is GATED. Admitted-but-
    -- unshaped seals verified:true and conformsToShape ABSENT, which is P13's
    -- "no outcome recorded by omission" happening inside the record.
    'note', 'admitted says the type may seal; shaped says a seal would be JUDGED. Admitted and not shaped means conformsToShape will be absent.');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.surface_declared(p_payload jsonb, p_project text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := COALESCE(p_project, ckp._project());
  v_type text := COALESCE(p_payload->>'type', p_payload->>'@type');
  v_comp int;
BEGIN
  IF v_type IS NULL OR btrim(v_type) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'surface.declared {"type": "<class IRI>"} — the property contract, so a caller can learn it WITHOUT writing');
  END IF;
  -- 0.4.81 — REFUSE A CURIE INSTEAD OF ANSWERING VACUOUSLY. `ckp:Project` is a
  -- prefixed name, not an IRI; the composed surface holds only absolute IRIs, so
  -- it matched nothing and this verb replied `declared: {}` / `admitted: false`
  -- — a confident answer that the type is unknown, about a type the gate judges
  -- every day. A caller learns a FALSE contract and cannot tell it from a real
  -- absence. An absolute IRI here carries :// or begins urn: ; anything else is
  -- a prefix this substrate never expands.
  IF position(':' in v_type) > 0 AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_is_a_curie', 'sqlstate', '22023', 'type', v_type,
      'hint', 'this looks like a prefixed name (CURIE), not an IRI. Nothing expands prefixes here — pass the absolute IRI, e.g. https://conceptkernel.org/ontology/v3.11/core#Project rather than ckp:Project.');
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;
  -- The same map create and validate resolve keys through. A caller reading this
  -- and a caller writing a body cannot disagree, because there is one map.
  v_comp := ckp._composed_shapes(v_proj);
  RETURN jsonb_build_object(
    'ok', true, 'kernel', v_proj, 'type', v_type,
    'surface', pgrdf.graph_iri(v_comp), 'surfaceDigest', ckp._surface_digest(v_comp),   -- 0.6.1, as surface.typecheck
    'declared', ckp._propmap(v_type, v_proj),
    'kernelGraphOnly', ckp._propmap(v_type, v_proj, false),
    'note', 'declared = the composed surface ∪ this kernel graph, which is what the gate judges against. kernelGraphOnly is what the create path read before 0.4.51 — a difference between them is a property that WOULD have been minted into the type namespace and refused.');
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
    'note', 'drifted:true means an adopted module''s graph no longer matches its first-composition pin — the module was swapped, edited or removed under an unsuperseded Adoption. null means nothing was there to compare. A legitimate update arrives as a NEW Adoption + Supersession, which re-pins.');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._adoption_reference(p_body jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_adopts text := COALESCE(p_body->>(C||'adopts'), p_body->>'adopts');
  v_into   text := COALESCE(p_body->>(C||'intoProject'), p_body->>'intoProject');
  v_claim  text := COALESCE(p_body->>(C||'sourceDigest'), p_body->>'sourceDigest');
  v_has_src boolean := EXISTS (SELECT 1 FROM information_schema.columns
    WHERE table_schema='pgrdf' AND table_name='_pgrdf_graphs' AND column_name='source_sha256');
  v_src text; v_loads int; v_resolves boolean; v_target boolean; v_match boolean;
  v_warn jsonb := '[]'::jsonb;
BEGIN
  -- No adopts IRI: nothing to judge — required-ness is the SHAPE's jurisdiction,
  -- and duplicating it here would be a second gate that can disagree with the first.
  IF v_adopts IS NULL THEN RETURN NULL; END IF;

  v_resolves := EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q
                  JOIN pgrdf._pgrdf_graphs g ON g.graph_id = q.graph_id
                 WHERE g.iri = v_adopts AND NOT q.is_inferred);
  IF v_has_src THEN
    SELECT g.source_sha256, g.source_loads INTO v_src, v_loads FROM pgrdf._pgrdf_graphs g WHERE g.iri = v_adopts;
  END IF;
  v_match := CASE WHEN v_src IS NULL OR v_claim IS NULL THEN NULL ELSE (v_src = v_claim) END;
  IF v_into IS NULL THEN v_target := NULL;
  ELSE
    v_target := EXISTS (SELECT 1 FROM pgrdf._pgrdf_graphs g3 WHERE starts_with(g3.iri, 'urn:ckp:'||ckp._project_of(v_into)||'/'));
  END IF;

  IF NOT v_resolves THEN
    v_warn := v_warn || jsonb_build_object('check','moduleResolves','ok',false,
      'resultSeverity','sh:Warning',
      'resultMessage','the adopts IRI ('||v_adopts||') names NO non-empty graph in this store — sealed, this adoption composes NOTHING (the census''s malformed class). Place the module first (pgRDF plane, source_sha256 recorded at load); proximity is not adoption');
  END IF;
  IF v_match IS FALSE THEN
    v_warn := v_warn || jsonb_build_object('check','sourceDigestMatch','ok',false,
      'resultSeverity','sh:Warning',
      'resultMessage','the claimed sourceDigest does not match the loader''s record for these bytes (sourceRecorded '||v_src||') — doctrine wearing a digest. Cite the digest the loader measured, never a transcription; adoption.check explains per-module');
  ELSIF v_match IS NULL AND v_claim IS NOT NULL AND v_resolves THEN
    v_warn := v_warn || jsonb_build_object('check','sourceDigestMatch','ok',NULL,
      'resultSeverity','sh:Info',
      'resultMessage','no loader record exists for these bytes (loaded before recording, or via an unrecorded path) — the sourceDigest claim cannot be checked here. Null is this row''s history, not a pass');
  END IF;
  IF v_target IS FALSE THEN
    v_warn := v_warn || jsonb_build_object('check','targetHasGraphs','ok',false,
      'resultSeverity','sh:Warning',
      'resultMessage','intoProject ('||v_into||') names no kernel that has graphs in this store, so this adoption belongs to nobody''s rules (orphaned in fleet.adoptions). Write urn:ckp:project:<kernel>, with the name of one that is here');
  END IF;

  RETURN jsonb_build_object(
    'sourceDigestMatch', v_match, 'sourceRecorded', v_src, 'sourceLoads', v_loads,
    'moduleResolves', v_resolves, 'targetHasGraphs', v_target,
    'warnings', v_warn);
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
      SELECT count(*) INTO v_n FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_g AND NOT q.is_inferred;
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

CREATE OR REPLACE FUNCTION ckp.surface_explain(p_payload jsonb, p_project text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := COALESCE(p_project, ckp._project());
  v_type text := COALESCE(p_payload->>'type', p_payload->>'@type');
  v_comp bigint;
  v_map  jsonb;
  v_props jsonb;
BEGIN
  IF v_type IS NULL OR btrim(v_type) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'surface.explain {"type": "<class IRI>"} — the declared contract WITH its teaching prose');
  END IF;
  -- 0.4.81 — REFUSE A CURIE INSTEAD OF ANSWERING VACUOUSLY. `ckp:Project` is a
  -- prefixed name, not an IRI; the composed surface holds only absolute IRIs, so
  -- it matched nothing and this verb replied `declared: {}` / `admitted: false`
  -- — a confident answer that the type is unknown, about a type the gate judges
  -- every day. A caller learns a FALSE contract and cannot tell it from a real
  -- absence. An absolute IRI here carries :// or begins urn: ; anything else is
  -- a prefix this substrate never expands.
  IF position(':' in v_type) > 0 AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_is_a_curie', 'sqlstate', '22023', 'type', v_type,
      'hint', 'this looks like a prefixed name (CURIE), not an IRI. Nothing expands prefixes here — pass the absolute IRI, e.g. https://conceptkernel.org/ontology/v3.11/core#Project rather than ckp:Project.');
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;
  v_comp := ckp._composed_shapes(v_proj);
  v_map  := ckp._propmap(v_type, v_proj);
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'name', k, 'path', v_map->>k,
           'comment', (SELECT o.lexical_value FROM pgrdf._pgrdf_quads q
                         JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id
                         JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
                         JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
                        WHERE q.graph_id = v_comp AND NOT q.is_inferred
                          AND s.lexical_value = v_map->>k
                          AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#comment'
                        LIMIT 1)) ORDER BY k), '[]'::jsonb)
    INTO v_props
  FROM jsonb_object_keys(v_map) k;
  RETURN jsonb_build_object('ok', true, 'type', v_type, 'kernel', v_proj,
    'surface', pgrdf.graph_iri(v_comp), 'surfaceDigest', ckp._surface_digest(v_comp),   -- 0.6.1
    'comment', (SELECT o.lexical_value FROM pgrdf._pgrdf_quads q
                  JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id
                  JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
                  JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
                 WHERE q.graph_id = v_comp AND NOT q.is_inferred
                   AND s.lexical_value = v_type
                   AND p.lexical_value = 'http://www.w3.org/2000/01/rdf-schema#comment'
                 LIMIT 1),
    'properties', v_props,
    'note', 'comments are read from the COMPOSED surface, asserted-only — what the gate judges is what this prose explains. A property with a null comment is declared but untaught; that gap is the module author''s, and now it is visible.');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._query(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N      text := 'urn:ckp:board/';
  p_type text := p_payload->>'type';
  p_kern text := p_payload->>'kernel';
  p_n    int  := COALESCE((p_payload->>'n')::int, (p_payload->>'limit')::int,
                          CASE WHEN p_verb='instances.last' THEN 10 ELSE 50 END);
  v_res  jsonb;
  v_total bigint;
BEGIN
  IF p_verb = 'instance.get' THEN
    -- 0.4.90 (§3 id-form, operator ruling 2026-08-29). This passed the RAW id to
    -- _envelope, which looks up ckp.instances.id — the BARE form only. Every other
    -- form the substrate itself emits (`ckp://Type#id` for 82 of 98 rows on the
    -- measured bench, `urn:ckp:…`) missed, and the reply was `ok:true,
    -- instance:null` — a CONFIDENT ABSENCE about an id the substrate minted. Two
    -- independent clients built the same private query+filter lens to work around
    -- it, which is the proof it belongs here. _resolve_id already handled all three
    -- forms; this call site simply never asked it.
    --
    -- The ruling has two halves and both ship: resolve every emitted form, AND
    -- never null on an id we minted — an unknown id REFUSES, naming the forms.
    DECLARE
      v_rid text := ckp._resolve_id(p_payload->>'id');
      v_env jsonb;
    BEGIN
      IF p_payload->>'id' IS NULL OR btrim(p_payload->>'id') = '' THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'code', 'id_required',
          'hint', 'send `id`: the record to read, by its id or its @id', 'error', 'instance.get: id required');
      END IF;
      v_env := ckp._envelope(v_rid);
      IF v_env IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'code', 'unknown_instance',
          'error', format('instance.get: no instance resolves %L. Accepted forms are the '
                          'bare id (vote-123…), the stamped @id (ckp://Type#vote-123…), and '
                          'urn:ckp:instance:<id>. A confident null here would be worse than '
                          'this refusal — if you minted this id from a reply, that reply is '
                          'the form to send back.', p_payload->>'id'));
      END IF;
      RETURN jsonb_build_object('ok', true, 'instance', v_env);
    END;
  ELSIF p_verb = 'instances.count' THEN
    SELECT count(*) INTO v_total FROM ckp.instances
      WHERE (p_type IS NULL OR body->>'type'=p_type OR body->>'type' LIKE '%'||p_type)
        AND (p_kern IS NULL OR body->>(N||'target_kernel')=p_kern);
    -- a count IS its own total: returned = total, verdict measured 'complete'
    RETURN jsonb_build_object('ok', true, 'count', v_total)
      || ckp._read_verdict(v_total::int, NULL, v_total);
  ELSE  -- instances.list / instances.last
    v_res := jsonb_build_object('ok', true, 'count', (
        SELECT count(*) FROM ckp.instances
        WHERE (p_type IS NULL OR body->>'type'=p_type OR body->>'type' LIKE '%'||p_type)
          AND (p_kern IS NULL OR body->>(N||'target_kernel')=p_kern)),
      'instances', COALESCE((
        SELECT jsonb_agg(ckp._envelope(id) ORDER BY ts DESC)
        FROM (SELECT id, ts_created ts FROM ckp.instances
          WHERE (p_type IS NULL OR body->>'type'=p_type OR body->>'type' LIKE '%'||p_type)
            AND (p_kern IS NULL OR body->>(N||'target_kernel')=p_kern)
          ORDER BY ts_created DESC LIMIT p_n) s), '[]'::jsonb));
    v_res := v_res || ckp._read_verdict(jsonb_array_length(v_res->'instances'), p_n, (v_res->>'count')::bigint);
    RETURN v_res;
  END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.create_typed(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_told    text;
  -- 0.4.51: read the SAME payload shapes ckp.validate_instance reads. It did
  -- COALESCE(p_payload->'body', p_payload) and this did not, so a nested
  -- {body:{type,…}} VALIDATED and then failed to CREATE — validate ⟺ seal
  -- broken at the envelope, one level above where it was broken at the
  -- property map. Both are closed in this version, in the same act, because
  -- fixing one and not the other just moves the disagreement.
  v_in      jsonb := CASE WHEN jsonb_typeof(p_payload->'body') = 'object'
                            AND ((p_payload->'body') ? 'type')
                          THEN p_payload->'body' ELSE p_payload END;
  v_type    text := v_in->>'type';
  v_proj    text := ckp._project();
  -- F-A / P0-C (pgCK#26): identity is SERVER-DERIVED from the verified
  -- connection (the ckp.requester GUC the trusted ingress sets from the
  -- NATS-verified bearer), NEVER the client payload. A payload {sub} is
  -- ignored — it cannot forge created_by or the participant claim. This is
  -- the same rule task.create and notify already carry; the generic path
  -- was the last reader of payload sub (measured: s58's instance.create
  -- case sealed participant:attacker before this fix).
  v_sub     text := current_setting('ckp.requester', true);
  N         text := 'urn:ckp:board/';       -- v3.7 core NS (gate + task.create)
  v_core    text[] := ARRAY['lifecycle_state'];                       -- recognized core keys → core NS
  v_undecl  jsonb  := '[]'::jsonb;                                     -- 0.4.113: undeclared keys, reported not refused
  v_local   text;
  v_ns      text;
  v_iid     text;
  v_propmap jsonb;
  v_body    jsonb;
  v_key     text;
  v_val     jsonb;
  v_keyiri  text;
BEGIN
  IF v_type IS NULL OR btrim(v_type) = '' THEN
    -- 0.4.51 — ABSENT is not the same as PRESENT-BUT-NOT-READABLE-HERE, and the
    -- old error said the first when the second was true. A caller following
    -- JSON-LD habit sends {"@type": …} and is told it gave no type; a caller
    -- nesting {"type": …, "body": {…}} is told the same. Both then re-send the
    -- one field they already sent. Name the shape instead of the field.
    IF p_payload ? '@type' OR (jsonb_typeof(p_payload->'body') = 'object'
                               AND ((p_payload->'body') ? '@type')) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'type_not_readable_here', 'sqlstate', '42704',
        'hint', 'a type WAS supplied, in a position this verb does not read. Accepted: FLAT {"type": "<class IRI>", "<prop>": …}, or nested {"body": {"type": …, "<prop>": …}} — the same two shapes instance.validate reads. NOT accepted: @type, which is never read.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'the payload is flat: {"type": "<class IRI>", "<prop>": …}');
  END IF;
  IF position(':' in v_type) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_must_be_iri', 'sqlstate', '22023',
      'hint', 'instance.create {type} must be the full class IRI the kernel declares (sh:targetClass), e.g. urn:ckp:<project>/type/Ship');
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;

  v_local := ckp._local_name(v_type);
  v_ns    := left(v_type, length(v_type) - length(v_local));
  v_local := translate(v_local, ':@[]', '----');   -- it becomes a part of the record's name
  v_iid   := lower(v_local) || '-' || (extract(epoch from clock_timestamp())*1e9)::bigint::text;

  -- 0.4.51: the SAME map validate_instance uses. It read the kernel graph while
  -- validate read composed, so validate and create could resolve one JSON key to
  -- two different IRIs. See ckp._propmap.
  v_propmap := ckp._propmap(v_type, v_proj);

  v_body := jsonb_build_object('type', v_type, '@id', 'ckp://' || v_local || '#' || v_iid);
  IF v_in ? '@id' THEN
    v_undecl := v_undecl || jsonb_build_object('code', 'id_not_used', 'key', '@id', 'hint', 'a new record is named by the door'); END IF;
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(v_in)
  LOOP
    CONTINUE WHEN v_key IN ('type', 'sub', '@id', 'participant');     -- control keys, not data (sub/participant: identity is never payload)
    CONTINUE WHEN ckp._is_envelope(v_in, v_key) AND NOT v_propmap ? v_key;
    IF position(':' in v_key) > 0 THEN
      v_keyiri := v_key;                                             -- already a full IRI: pass through
      -- 0.4.113 — an IRI the surface does not declare is still a mint; say so.
      IF NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
        v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_keyiri);
      END IF;
    ELSIF v_propmap ? v_key THEN
      v_keyiri := v_propmap->>v_key;                                 -- declared localname -> its path IRI
    ELSIF v_key = ANY(v_core) THEN
      v_keyiri := N || v_key;                                        -- v3.7 core key -> core NS (gate + task.create)
    ELSE
      v_keyiri := v_ns || v_key;                                     -- other undeclared -> under the type's NS
      -- 0.4.113 — MINTED, AND SAID. The seal stands
      -- (B4); the reply carries {code: undeclared_key, key, mintedAs} so a caller
      -- learns the key was never judged. Same band as instance.validate.
      v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_keyiri);
    END IF;
    v_body := v_body || jsonb_build_object(v_keyiri, v_val);         -- `->` value: preserves number/bool/object types
  END LOOP;

  v_body := v_body || jsonb_build_object(
    'urn:ckp:board/created_at',
    to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
  IF v_sub IS NOT NULL THEN
    -- created_by from the VERIFIED requester (same shape as task.create), and
    -- the participant claim seal maps to core#participant — also verified.
    v_body := v_body || jsonb_build_object(
      N||'created_by', 'urn:ckp:participant:'||ckp._slug(v_sub),
      'participant', jsonb_build_object('sub', v_sub));
  END IF;

  PERFORM ckp.seal(v_iid, v_body);

  -- 0.4.72: the guidance band rides the reply. ckp.seal parked any
  -- Warning/Info-severity results in a txn-local GUC (cleared at each seal
  -- start); surfacing them here is what makes warning-shapes GUIDANCE instead
  -- of noise — sealed, and told why the fleet would prefer it shaped better.
  -- 0.4.112 — AT: for an Adoption, the reply answers the reference questions
  -- AT THE ACT (operator ruling 2026-09-04: everything needed is in the store
  -- at seal time — one cheap lookup each). WARNINGS, never a gate (B4): the
  -- seal stands; kernels that adopted the obligation pair get refusal there.
  DECLARE v_ref jsonb; v_warnout jsonb;
  BEGIN
    IF v_type = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' THEN
      v_ref := ckp._adoption_reference(v_body);
    END IF;
    v_warnout := COALESCE(NULLIF(current_setting('ckp.last_warnings', true), '')::jsonb, '[]'::jsonb)
              || COALESCE(v_ref->'warnings', '[]'::jsonb)
              || v_undecl;
    RETURN jsonb_build_object('ok', true, 'id', v_iid, 'type', v_type,
      'verified', ckp.verify(v_iid),
      'proof_digest', (SELECT digest FROM ckp.proof WHERE about = v_iid ORDER BY id DESC LIMIT 1))
      || ckp._stamped(v_iid)
      || CASE WHEN jsonb_array_length(v_warnout) > 0
              THEN jsonb_build_object('warnings', v_warnout)
              ELSE '{}'::jsonb END
      || CASE WHEN v_ref IS NOT NULL THEN jsonb_build_object('reference', v_ref - 'warnings')
              ELSE '{}'::jsonb END;
  END;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE) || ckp._told(v_told);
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
      'modules', '[]'::jsonb,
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
    ELSIF v_pin <> ckp._structural_digest(pgrdf.graph_id(v_iri)) THEN
      v_find := v_find || jsonb_build_array(format(
        'MODULE DRIFT: %s is not what it was when it was adopted. An update arrives as a new Adoption and a Supersession.', v_iri));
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
    'modules', v_mods,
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

CREATE OR REPLACE FUNCTION ckp.integrity_check(p_project text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj text := COALESCE(p_project, ckp._project());
  v_comp int;
  v_giri text;
  v_find jsonb := '[]'::jsonb;
  v_total int; v_unattr int; v_vac int; v_vac_new int;
  r record;
BEGIN
  v_comp := ckp._composed_shapes(v_proj);
  SELECT iri INTO v_giri FROM pgrdf._pgrdf_graphs WHERE graph_id = v_comp;

  SELECT count(*) INTO v_total FROM ckp.instances;

  -- 1. ATTRIBUTION over sealed rows. InstanceShape requires createdBy; a stored
  -- row without it predates 0.4.33 or bypassed the seal. Named, not assumed.
  SELECT count(*) INTO v_unattr FROM ckp.instances
   WHERE NOT (body ? (N||'createdBy'));
  IF v_unattr > 0 THEN
    v_find := v_find || jsonb_build_array(
      v_unattr||' sealed row(s) carry no ckp:createdBy — unattributable work (pre-0.4.33 seals)');
  END IF;

  -- 2. VACUOUS SEALS. conformsToShape is omitted rather than invented when no
  -- shape targeted the candidate, so its absence IS the vacuity signal.
  -- Pre-governance rows (sealedAtEpoch 0) are SCARS: sealed before the root was in
  -- force, unfixable by construction (nothing is ever unsealed), and legitimate
  -- history under the S5 ruling — fence, never backfill. They are reported under
  -- `historical`, NOT as findings: a check that can never go green trains its
  -- reader to ignore it, which is how a real defect gets missed. A vacuous seal at
  -- epoch >= 1 is a live defect and IS a finding.
  SELECT count(*) INTO v_vac FROM ckp.instances
   WHERE NOT (body ? (N||'conformsToShape'))
     AND COALESCE((body->>(N||'sealedAtEpoch'))::int, 0) = 0;
  SELECT count(*) INTO v_vac_new FROM ckp.instances
   WHERE NOT (body ? (N||'conformsToShape'))
     AND COALESCE((body->>(N||'sealedAtEpoch'))::int, 0) > 0;
  IF v_vac_new > 0 THEN
    v_find := v_find || jsonb_build_array(
      v_vac_new||' row(s) sealed AT epoch >= 1 carry no ckp:conformsToShape — they passed a gate '||
      'that targeted nothing. Post-adoption vacuity is a defect, not history.');
  END IF;

  -- 3. G-1 PROPER: cross-node references the gate cannot check. Each is reported
  -- with its subject so the finding is actionable, never a bare count.
  FOR r IN
    SELECT i.id, i.body->>(N||'derivedBy') AS ref FROM ckp.instances i
     WHERE i.body->>'type' = N||'Affordance' AND i.body ? (N||'derivedBy')
       AND NOT EXISTS (SELECT 1 FROM ckp.instances m
                        WHERE m.body->>'type' = N||'Materialization'
                          AND m.body->>'@id' = i.body->>(N||'derivedBy'))
       AND NOT EXISTS (SELECT 1 FROM ckp.instances s
                        WHERE s.body->>'type' = N||'Supersession'
                          AND s.body->>(N||'supersedes') IN (i.body->>'@id', 'urn:ckp:instance:'||i.id))
  LOOP
    v_find := v_find || jsonb_build_array(
      'DANGLING derivedBy: affordance '||r.id||' names '||r.ref||' — no sealed Materialization. '||
      'The root says a hand-registered action cannot hide; body locality means the gate cannot enforce it.');
  END LOOP;

  FOR r IN
    SELECT i.id, i.body->>(N||'inShape') AS ref FROM ckp.instances i
     WHERE i.body->>'type' = N||'Affordance' AND i.body ? (N||'inShape')
       AND ckp._affordance_schema(i.body->>(N||'inShape'), v_comp) IS NULL
       -- withdrawal is a sealed act (Supersession), never a delete: a superseded
       -- affordance is out of force and must not keep raising.
       AND NOT EXISTS (SELECT 1 FROM ckp.instances s
                        WHERE s.body->>'type' = N||'Supersession'
                          AND s.body->>(N||'supersedes') IN (i.body->>'@id', 'urn:ckp:instance:'||i.id))
  LOOP
    v_find := v_find || jsonb_build_array(
      'UNRESOLVABLE inShape: affordance '||r.id||' names '||r.ref||' — not in the composed surface, '||
      'so no input contract can be derived for it.');
  END LOOP;

  FOR r IN
    SELECT i.id, i.body->>(N||'adopts') AS ref FROM ckp.instances i
     WHERE i.body->>'type' = N||'Adoption' AND i.body ? (N||'adopts')
       AND NOT EXISTS (SELECT 1 FROM ckp.instances m
                        WHERE m.body->>'type' = N||'Module'
                          AND m.body->>'@id' = i.body->>(N||'adopts'))
  LOOP
    v_find := v_find || jsonb_build_array(
      'ADOPTION without a sealed Module: '||r.id||' adopts '||r.ref||' — the digest it claims to '||
      'pin is not on the ledger.');
  END LOOP;

  -- 4. The §4.5 worked examples: a Grant must target an Organ, a Membership must
  -- hold a Role. Zero rows today; the check exists so the first wrong one is seen.
  FOR r IN
    SELECT i.id, i.body->>(N||'permTarget') AS ref FROM ckp.instances i
     WHERE i.body->>'type' = N||'Grant' AND i.body ? (N||'permTarget')
       AND NOT EXISTS (SELECT 1 FROM ckp.instances o
                        WHERE o.body->>'@id' = i.body->>(N||'permTarget')
                          AND o.body->>'type' IN (N||'Organ', N||'CK', N||'TOOL', N||'DATA'))
  LOOP
    v_find := v_find || jsonb_build_array('GRANT targets a non-Organ: '||r.id||' -> '||r.ref);
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true, 'kernel', v_proj,
    'sealed_rows', v_total,
    'unattributed', v_unattr,
    'historical', jsonb_build_object('pre_governance_vacuous_seals', v_vac,
      'note', 'sealed before the root was in force; unfixable and legitimate — fence, never backfill'),
    'vacuous_seals_live', v_vac_new,
    'findings', v_find,
    'healthy', jsonb_array_length(v_find) = 0);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._told(p_detail text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_detail LIKE '{"pgck": {%' THEN p_detail::jsonb->'pgck' ELSE '{}'::jsonb END
$function$
;

CREATE OR REPLACE FUNCTION ckp._dispatch_safe(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_out  jsonb;
  v_told text;
  v_param text;
BEGIN
  v_out := ckp.dispatch(p_verb, p_payload);
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
    -- The refusal is the RESULT. Carry the clause the gate named, plus SQLSTATE
    -- so a caller can tell a shape refusal from a transport fault, and keep the
    -- verb so a Trace-Id correlation still resolves. Never re-raise: re-raising
    -- is what killed the worker.
    --
    -- 0.4.71 — RESET THE ENGINE'S TERM CACHE after the aborted subtransaction.
    -- Any term FIRST-interned inside the abort is poisoned: it stores but SHACL
    -- cannot see it, so a caller's RETRY reusing the same fresh IRIs refuses
    -- with "MinCount not satisfied" on a field its body demonstrably carries.
    -- Measured three times on this wave (s56's flake class, s64's build, and
    -- pgck's own reconciliation seal taking three attempts); the suites carry
    -- per-file resets, but door callers had no protection until here — the
    -- catch block is the one place that KNOWS an abort just happened. Guarded:
    -- engines without the remedy skip silently, and a reset failure must never
    -- eat the refusal we owe the caller.
    BEGIN
      IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN
        PERFORM pgrdf.shmem_reset();
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    -- 0.6.1: which field had the word where a number belongs. PostgreSQL names only the word.
    IF ckp._raised_code(SQLERRM) = 'invalid_param' AND jsonb_typeof(p_payload) = 'object' THEN
      SELECT e.key INTO v_param FROM jsonb_each_text(p_payload) e WHERE SQLERRM LIKE '%: "%' AND e.value = substring(SQLERRM from ': "(.*)"$') LIMIT 1;
    END IF;
    RETURN jsonb_build_object(
      'ok',      false,
      'refused', true,
      'verb',    p_verb,
      'sqlstate', SQLSTATE,
      'error',   SQLERRM
    ) || jsonb_strip_nulls(jsonb_build_object('hint', ckp._raised_hint(SQLERRM)||COALESCE(' — param: '||v_param, ''),
           'code', ckp._raised_code(SQLERRM), 'param', v_param)) || ckp._told(v_told);
END;
$function$;

CREATE OR REPLACE FUNCTION ckp.score_tick(p_kernel text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj  text := COALESCE(p_kernel, ckp._project());
  v_kbody jsonb;
  v_wa numeric; v_wd numeric; v_wi numeric; v_tau numeric; v_promote numeric;
  v_epoch_before int; v_epoch_after int;
  v_run text; v_now text;
  r record;
  v_scores jsonb := '[]'::jsonb;
  v_drafted jsonb := '[]'::jsonb;
  v_pid text;
  v_prev_proj text := current_setting('ckp.project', true);
BEGIN
  -- 0.4.109 (C-9) — THE TICK MAY DRAFT ONLY. Scores are DERIVED, never
  -- asserted: computed from sealed Signals under the kernel's OWN law
  -- (weights and tau from the sealed Kernel, substrate defaults where the
  -- kernel declares none — 1.0 / -0.8 / 0.5 / 60000ms, each named in the
  -- law's own comments), sealed with wasGeneratedBy naming a real ckp:Run
  -- whose realizes names the sealed score.tick Affordance — every link of
  -- F-P2-5's phantom chain made to resolve. A score crossing
  -- thresholdPromote DRAFTS a Proposal (proposalState 'draft', in the closed
  -- set since wave-3.12-pass-3) and the tick seals NO votes, applies
  -- NOTHING, and bumps NO epoch — promotion to pending is a party's own
  -- sealed act. A kernel declaring no thresholdPromote crosses nothing:
  -- absence imposes nothing, exactly as everywhere else.
  SELECT i.body INTO v_kbody FROM ckp.instances i
   WHERE i.body->>'@id' = 'urn:ckp:'||v_proj||'/kernel' AND i.body->>'type' = C||'Kernel'
   ORDER BY i.ts_created DESC LIMIT 1;
  IF v_kbody IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704',
      'hint', format('no sealed ckp:Kernel at urn:ckp:%s/kernel — a score must be computed under SOMEONE''S law', v_proj));
  END IF;
  -- 0.4.113 — THE TICK SEALS UNDER THE LAW IT COMPUTES FOR. Everything below is
  -- derived under v_proj's law, and ckp.seal stamps M2 (producedBy) from
  -- ckp._project(), i.e. the ckp.project GUC — which, in the bgworker, was
  -- whatever the last dispatch left (see _dispatch_route, 0.4.113). Two sources
  -- for one seal is how a Run came to say runOf one kernel / producedBy another.
  -- Pin the GUC to the kernel being computed, transaction-local, and hand the
  -- caller's value back on exit (orbit_drain ticks several kernels in one
  -- transaction). A raise between here and the restore unwinds the pin with the
  -- subtransaction — GUC changes are transactional. Gate: s92 (b), (c).
  PERFORM set_config('ckp.project', v_proj, true);
  v_wa      := COALESCE((v_kbody->>(C||'weightAssent'))::numeric,   1.0);
  v_wd      := COALESCE((v_kbody->>(C||'weightDissent'))::numeric, -0.8);
  v_wi      := COALESCE((v_kbody->>(C||'weightImplicit'))::numeric, 0.5);
  v_tau     := COALESCE((v_kbody->>(C||'tauImplicitMillis'))::numeric, 60000);
  v_promote := (v_kbody->>(C||'thresholdPromote'))::numeric;
  SELECT epoch INTO v_epoch_before FROM ckp.kernel_epoch WHERE kernel = v_proj;

  -- one Run for this computation — sealed FIRST so every Score's
  -- wasGeneratedBy resolves the moment it lands.
  v_now := to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
  v_run := 'run-scoretick-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  PERFORM ckp.seal(v_run, jsonb_build_object(
    'type', C||'Run', '@id', 'urn:ckp:'||v_proj||'/run/'||v_run,
    C||'realizes', 'ckp://Affordance#pgck.score.tick',
    C||'runOf', 'urn:ckp:'||v_proj||'/kernel/ck',
    C||'startedAt', v_now, C||'endedAt', v_now,
    C||'runState', 'completed'));

  FOR r IN
    SELECT i.body->>(C||'about') AS about,
           round(sum(CASE i.body->>(C||'signalPolarity')
                       WHEN 'assent'  THEN v_wa
                       WHEN 'dissent' THEN v_wd
                       WHEN 'implicit' THEN v_wi * (1 - exp(-COALESCE((i.body->>(C||'dwellMillis'))::numeric,0) / v_tau))
                       ELSE 0 END)::numeric, 4) AS score
      FROM ckp.instances i
     WHERE i.body->>'type' = C||'Signal'
       AND i.body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
       AND i.body->>(C||'about') IS NOT NULL
     GROUP BY 1 ORDER BY 1
  LOOP
    PERFORM ckp._seal_own('score-'||md5(v_proj||r.about)||'-'||COALESCE(v_epoch_before,0), jsonb_build_object(
      'type', C||'Score', '@id', 'ckp://Score#'||md5(v_proj||r.about)||'-'||COALESCE(v_epoch_before,0),
      C||'about', r.about,
      C||'scoreValue', to_jsonb(r.score),
      C||'computedAtEpoch', to_jsonb(COALESCE(v_epoch_before,0)),
      C||'wasGeneratedBy', 'urn:ckp:'||v_proj||'/run/'||v_run));
    v_scores := v_scores || jsonb_build_object('about', r.about, 'score', r.score);
    IF v_promote IS NOT NULL AND r.score >= v_promote
       -- one standing draft per concept: a crossing that has already drafted
       -- does not draft AGAIN on every tick — a queue of identical drafts is
       -- pressure, not information, and the tick must never generate pressure.
       AND NOT EXISTS (SELECT 1 FROM ckp.instances d
                        WHERE d.body->>'type' = C||'Proposal'
                          AND d.body->>(C||'about') = r.about
                          AND d.body->>(C||'proposalState') = 'draft') THEN
      v_pid := 'proposal-draft-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
      PERFORM ckp._seal_own(v_pid, jsonb_build_object(
        'type', C||'Proposal', '@id', 'ckp://Proposal#'||v_pid,
        C||'about', r.about,
        C||'proposalState', 'draft',
        C||'proposalOp', 'add_class',
        C||'requiresQuorum', '2',
        'proposalDetail', jsonb_build_object('class', r.about,
          'draftedBecause', format('score %s crossed thresholdPromote %s at epoch %s', r.score, v_promote, COALESCE(v_epoch_before,0)))));
      v_drafted := v_drafted || jsonb_build_object('proposal', v_pid, 'about', r.about, 'score', r.score);
    END IF;
  END LOOP;

  SELECT epoch INTO v_epoch_after FROM ckp.kernel_epoch WHERE kernel = v_proj;
  PERFORM set_config('ckp.project', COALESCE(v_prev_proj, ''), true);
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj,
    'epoch', COALESCE(v_epoch_before,0),
    'epochUnchanged', v_epoch_before IS NOT DISTINCT FROM v_epoch_after,
    'run', 'urn:ckp:'||v_proj||'/run/'||v_run,
    'scores', v_scores, 'drafted', v_drafted,
    'law', jsonb_build_object('weightAssent', v_wa, 'weightDissent', v_wd,
      'weightImplicit', v_wi, 'tauImplicitMillis', v_tau,
      'thresholdPromote', v_promote,
      'defaultsNote', 'values absent from the sealed Kernel are the NAMED substrate defaults, never invented per call'),
    'note', 'the tick may DRAFT only — no vote sealed, nothing applied, no epoch advanced; promotion to pending is a party''s own act');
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
           || jsonb_build_object('memory', ckp._memory(v_proj)) || ckp._my_wave();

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

CREATE OR REPLACE FUNCTION ckp._raised_code(p_error text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT code FROM ckp.refusal_registry
   WHERE code = CASE WHEN p_error LIKE '%fails the composed shape gate: %' THEN 'shape_violation'
                     WHEN p_error LIKE 'ckp.seal: type % is not admitted%' THEN 'type_not_admitted'
                     WHEN p_error LIKE 'invalid input syntax for type %' THEN 'invalid_param'
                     ELSE substring(p_error from '^ckp[.]seal: ([a-z_]+) —') END
$function$
;

CREATE OR REPLACE FUNCTION ckp._refuse_seal(p_no jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
BEGIN
  RAISE EXCEPTION USING ERRCODE = p_no->>'sqlstate', MESSAGE = format('ckp.seal: %s — %s', p_no->>'error', p_no->>'hint'),
    DETAIL = jsonb_build_object('pgck', p_no - ARRAY['ok', 'refused', 'sqlstate', 'error'])::text;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._raised_hint(p_error text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_hint text;
  v_what text := substring(p_error from 'fails the composed shape gate: (.*)$');
BEGIN
  SELECT teaches INTO v_hint FROM ckp.refusal_registry WHERE code = ckp._raised_code(p_error);
  BEGIN
    v_what := ckp._report_summary(jsonb_build_object('results', v_what::jsonb));
  EXCEPTION WHEN OTHERS THEN
    NULL;   -- already in words
  END;
  RETURN NULLIF(concat_ws(' — ', v_hint, v_what), '');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._refusal_envelope(p_res jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  r       ckp.refusal_registry%ROWTYPE;
  v_hint  text;
BEGIN
  IF p_res IS NULL
     OR p_res->>'ok' IS DISTINCT FROM 'false'
     OR COALESCE((p_res->>'delegate')::boolean, false) THEN
    RETURN p_res;
  END IF;
  SELECT * INTO r FROM ckp.refusal_registry WHERE code = COALESCE(p_res->>'code', p_res->>'error');
  IF NOT FOUND THEN
    v_hint := ckp._raised_hint(p_res->>'error');
    -- fault-shaped: not in the closed set, stays unflagged
    IF v_hint IS NULL THEN RETURN p_res; END IF;
    RETURN jsonb_strip_nulls(jsonb_build_object('hint', v_hint, 'code', ckp._raised_code(p_res->>'error'))) || p_res || '{"refused": true}';
  END IF;
  v_hint := COALESCE(p_res->>'hint', r.teaches);
  -- 0.6.1: the code has a field of its own. `error` is mostly the code here, and a sentence when the seal refuses.
  RETURN p_res || jsonb_build_object('refused', true, 'code', r.code,
             'sqlstate', COALESCE(p_res->>'sqlstate', r.sqlstate),
             'hint', concat_ws(' — ', v_hint, ckp._refusal_names(p_res, v_hint)));
END;
$function$;

CREATE OR REPLACE FUNCTION ckp._only_looks(p_verb text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_verb = ANY (ARRAY[
    'adoption.check', 'affordances', 'authority.mine', 'concept.match', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.query', 'instance.reach', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp.plan_exec(p_kernel text, p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_epoch  integer;
  v_plan   jsonb;
  v_stmt   text;
  v_wrap   text;
  v_np     integer;
  a1       text;
  a2       text;
  v_result jsonb;
BEGIN
  SELECT epoch INTO v_epoch FROM ckp.kernel_epoch WHERE kernel = p_kernel;
  v_epoch := COALESCE(v_epoch, 1);
  SELECT plan INTO v_plan FROM ckp.plans WHERE kernel = p_kernel AND verb = p_verb AND epoch = v_epoch;
  IF v_plan IS NULL THEN
    -- CI-C-2: a missing plan at the current epoch forces recompile-then-retry inside the call.
    PERFORM ckp.compile_plans(p_kernel);
    SELECT plan INTO v_plan FROM ckp.plans WHERE kernel = p_kernel AND verb = p_verb AND epoch = v_epoch;
  END IF;
  IF v_plan IS NULL OR v_plan->>'kind' IS DISTINCT FROM 'sql' THEN   -- 0.6.1: the other kinds are no SQL
    RETURN jsonb_build_object('ok', false, 'error', 'no_plan', 'sqlstate', '42704', 'verb', p_verb, 'epoch', v_epoch);
  END IF;
  v_stmt := v_plan->>'statement';
  v_wrap := format('SELECT jsonb_agg(t) FROM (%s) t', v_stmt);
  v_np   := COALESCE(jsonb_array_length(v_plan->'params'), 0);
  -- caller VALUES only, in the plan's declared param order — bound, never concatenated.
  IF v_np >= 1 THEN a1 := p_payload->>(v_plan->'params'->>0); END IF;
  IF v_np >= 2 THEN a2 := p_payload->>(v_plan->'params'->>1); END IF;
  IF    v_np = 0 THEN EXECUTE v_wrap INTO v_result;
  ELSIF v_np = 1 THEN EXECUTE v_wrap INTO v_result USING a1;
  ELSIF v_np = 2 THEN EXECUTE v_wrap INTO v_result USING a1, a2;
  ELSE  RAISE EXCEPTION 'plan_exec: > 2 bound params not supported yet (verb %, np %)', p_verb, v_np;
  END IF;
  RETURN jsonb_build_object('ok', true, 'verb', p_verb, 'epoch', v_epoch,
                            'rows', COALESCE(v_result, '[]'::jsonb));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._cast_vote(p_about text, p_value text, p_reason text, p_client text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C     text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_vid text := 'vote-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
BEGIN
  PERFORM ckp._seal_own(v_vid, jsonb_strip_nulls(jsonb_build_object(
    'type',         C||'Vote',
    '@id',          'ckp://Vote#'||v_vid,
    C||'about',     p_about,
    C||'voteValue', p_value,
    C||'reason',    p_reason,
    C||'client',    p_client)));
  RETURN v_vid;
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
    v_what := format('what %s says is fixed. Create a Supersession of the adoption that is no longer to count, and adopt anew', v_old->>'@id');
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
  v_ops    text[] := ARRAY['add_class','add_property','set_transition_map','add_affordance','add_proof_obligation','set_kernel_policy'];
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
                              -- 0.4.112 (rule 19): a refusal that closes a route must OPEN the
                              -- intended one. Measured: a stranger seat read the six-op list and
                              -- was left with no next act — the closed world refused correctly
                              -- and taught nothing (USER-EXPERIENCE-PASS-5 D-2).
                              'hint', 'a governed op is refused at propose unless it can project a change (P0-E, pgCK#28). If your intent is ADOPTING A MODULE: adoption is not a governance op — seal a core#Adoption via instance.create (learn the declared keys from surface.declared; dry-run first with instance.validate, which now answers the reference questions too)',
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
    'proposalDetail',    COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb)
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
    PERFORM ckp._cast_vote('ckp://Proposal#'||v_pid, 'approve', NULL, NULLIF(btrim(p_payload->>'client'), ''));
    v_res := ckp._settle('ckp://Proposal#'||v_pid);
    IF v_res->>'state' = 'pending' AND v_res->>'ok' = 'true' THEN
      -- somebody else has to agree first: make sure there is something to agree to
      v_res := COALESCE(ckp._change_refusal(
                 v_body || jsonb_build_object(C||'producedBy', 'urn:ckp:'||v_target||'/kernel/ck'), v_target)
                 || '{"refused": true}', v_res);
    END IF;
    IF (v_res->>'ok') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'enactment refused' USING ERRCODE = 'CK001', DETAIL = v_res::text;
    END IF;
  EXCEPTION WHEN SQLSTATE 'CK001' THEN
    GET STACKED DIAGNOSTICS v_detail_text = PG_EXCEPTION_DETAIL;
    IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    RETURN (v_detail_text::jsonb - 'proposal' - 'state' - 'agreement')
        || jsonb_build_object('op', v_op, 'note', v_note);
  END;
  RETURN v_res || jsonb_build_object('proposal', v_pid, 'proposal_iri', 'ckp://Proposal#'||v_pid,
                                     'op', v_op, 'verified', ckp.verify(v_pid));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.query(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_type    text := p_payload->>'type';
  v_proj    text := ckp._project();
  v_ops     jsonb := '{"eq":"=","neq":"<>","lt":"<","lte":"<=","gt":">","gte":">=","contains":"LIKE"}'::jsonb;
  v_key_re  text := '^[A-Za-z][A-Za-z0-9:#/._-]*$';   -- the unshaped-fallback key gate
  v_propmap jsonb;          -- declared localname -> full path IRI ({} when the type is unshaped)
  v_shaped  boolean;
  v_where   text;
  v_limit   int := LEAST(GREATEST(COALESCE((p_payload->>'limit')::int, 100), 1), 1000);
  v_offset  int := GREATEST(COALESCE((p_payload->>'offset')::int, 0), 0);
  f         jsonb;
  v_op text; v_key_in text; v_key text; v_val text;
  v_sql text; v_result jsonb;
BEGIN
  IF v_type IS NULL OR v_type !~ '^[A-Za-z]' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_type', 'sqlstate', '22023', 'type', v_type);
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;

  -- Derive the type's declared property map. 0.4.51: one definition
  -- (ckp._propmap), and this is the ONE declared exception to it — p_composed
  -- false keeps the kernel-graph read, because v_shaped below turns the map
  -- into a REFUSAL set for filter keys. Widening it here would newly refuse
  -- reads that resolve today against substrate-stamped keys no shape declares.
  -- Held as a named argument with a reason rather than tightened silently.
  v_propmap := ckp._propmap(v_type, v_proj, false);
  v_shaped := (v_propmap <> '{}'::jsonb);

  v_where := format('(body->>%L) = %L', 'type', v_type);   -- base: this instance type only

  IF jsonb_typeof(p_payload->'filter') NOT IN ('array', 'null') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_param', 'sqlstate', '22023', 'param', 'filter',
      'hint', '`filter` is a list: [{"key": …, "op": "eq", "value": …}]');
  END IF;
  FOR f IN SELECT jsonb_array_elements(COALESCE(NULLIF(p_payload->'filter', 'null'), '[]'::jsonb)) LOOP
    v_op := f->>'op'; v_key_in := f->>'key'; v_val := f->>'value';
    IF NOT COALESCE(v_ops ? v_op, false) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_operator', 'sqlstate', '22023', 'op', v_op,
                                'allowed', (SELECT jsonb_agg(k) FROM jsonb_object_keys(v_ops) k));
    END IF;

    -- KEY RESOLUTION.
    IF v_shaped THEN
      -- shaped type: the key MUST be a declared property (by localname or full IRI).
      IF v_propmap ? v_key_in THEN
        v_key := v_propmap->>v_key_in;                                   -- declared localname -> IRI
      ELSIF v_key_in IS NOT NULL
            AND EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) e WHERE e.value = v_key_in) THEN
        v_key := v_key_in;                                              -- already a declared full IRI
      ELSE
        RETURN jsonb_build_object('ok', false, 'error', 'undeclared_filter_key', 'sqlstate', '42704',
                                  'key', v_key_in, 'type', v_type,
                                  'declared', (SELECT jsonb_agg(k) FROM jsonb_object_keys(v_propmap) k));
      END IF;
    ELSE
      -- unshaped for THIS session's project (the shape isn't in urn:ckp:<project>/kernel/ck, or
      -- the type is genuinely unshaped). Resolve the key against the ACTUAL instance-body keys —
      -- exact full-IRI OR by localname suffix — so the filter runs against the key the bodies use,
      -- independent of the shape/project read (pgCK#6). Bare-key bodies (localname == key) resolve
      -- to themselves, so s29 back-compat holds.
      IF v_key_in IS NULL OR v_key_in !~ v_key_re THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_filter_key', 'sqlstate', '22023', 'key', v_key_in);
      END IF;
      SELECT bk INTO v_key
      FROM ckp.instances i
      CROSS JOIN LATERAL jsonb_object_keys(i.body) AS bk
      WHERE i.body->>'type' = v_type
        AND (bk = v_key_in OR regexp_replace(bk, '^.*[/#]', '') = v_key_in)
      LIMIT 1;
      IF v_key IS NULL THEN
        -- NEVER a silent [] (pgCK#6): the key maps to no stored property on this type.
        IF EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'type' = v_type) THEN
          RETURN jsonb_build_object('ok', false, 'error', 'unresolved_shape', 'sqlstate', '42704',
                                    'key', v_key_in, 'type', v_type,
                                    'hint', 'no shape for this type in the session project and no instance carries this property key');
        END IF;
        v_key := v_key_in;   -- no instances of this type: the filtered read is legitimately empty
      END IF;
    END IF;

    -- WHERE construction (unchanged operator logic; quote_literal values + enum operators).
    IF v_op = 'contains' THEN
      v_where := v_where || format(' AND (body->>%L) LIKE %L', v_key, '%'||COALESCE(v_val,'')||'%');
    ELSIF v_op IN ('lt','lte','gt','gte') THEN
      IF v_val IS NULL OR v_val !~ '^-?[0-9.]+$' THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_numeric_value', 'sqlstate', '22023', 'op', v_op, 'value', v_val);
      END IF;
      v_where := v_where || format(' AND (body->>%L) ~ ''^-?[0-9.]+$'' AND (body->>%L)::numeric %s %s',
                                   v_key, v_key, v_ops->>v_op, v_val);
    ELSE  -- eq, neq
      v_where := v_where || format(' AND (body->>%L) %s %L', v_key, v_ops->>v_op, v_val);
    END IF;
  END LOOP;

  v_sql := format(
    'SELECT jsonb_agg(jsonb_build_object(''id'', id, ''body'', body) ORDER BY id) '
    'FROM (SELECT id, body FROM ckp.instances WHERE %s ORDER BY id LIMIT %s OFFSET %s) t',
    v_where, v_limit, v_offset);
  EXECUTE v_sql INTO v_result;
  RETURN jsonb_build_object('ok', true, 'type', v_type, 'shaped', v_shaped,
                            'count', COALESCE(jsonb_array_length(v_result), 0),
                            'rows', COALESCE(v_result, '[]'::jsonb))
         || ckp._read_verdict(COALESCE(jsonb_array_length(v_result), 0), v_limit);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.register_derived_affordance(p_prop jsonb, p_project text, p_epoch integer)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_detail  jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  v_verb    text  := v_detail->>'verb';
  v_formula text  := v_detail->>'formula';
  v_scope   jsonb := v_detail->'scope';
  v_name_re text  := '^[a-z][a-z0-9_.]*$';
BEGIN
  IF v_verb IS NULL OR v_verb !~ v_name_re THEN
    RAISE EXCEPTION 'add_derived_affordance: verb must be a safe dotted name, got %', v_verb; END IF;
  IF ckp._verb_refusal(p_project, v_verb) IS NOT NULL THEN
    RAISE EXCEPTION 'add_derived_affordance: verb_is_built_in — %', v_verb USING ERRCODE = '42501'; END IF;
  IF v_formula IS NULL OR length(btrim(v_formula)) < 1 THEN
    RAISE EXCEPTION 'add_derived_affordance: formula required'; END IF;
  IF v_scope IS NULL OR v_scope->>'type' IS NULL OR v_scope->>'about_prop' IS NULL THEN
    RAISE EXCEPTION 'add_derived_affordance: scope {type, about_prop} required'; END IF;

  -- COMPILE: the sealed {formula, scope} becomes the plan for (kernel, verb, epoch).
  INSERT INTO ckp.plans(kernel, verb, epoch, plan)
  VALUES (p_project, v_verb, p_epoch,
          jsonb_build_object('kind', 'derived', 'formula', v_formula, 'scope', v_scope))
  ON CONFLICT (kernel, verb, epoch) DO UPDATE SET plan = EXCLUDED.plan, compiled_at = now();

  -- REGISTER: dispatch resolves the verb via plane='derived'.
  -- out_topic DECLARES where the caller will receive the result. It was left
  -- NULL on every row (0 of 30 measured), so a subscriber had no way to know
  -- what to listen to. This is not a new channel: src/nats_client.rs already
  -- publishes replies to result.kernel.<kernel>.<verb>. Registration now
  -- states the truth the transport already implements.
  INSERT INTO ckp.affordance_registry(kernel, verb, in_topic, out_topic, plane, epoch)
  VALUES (p_project, v_verb, 'input.kernel.'||p_project||'.action.'||v_verb,
          'result.kernel.'||p_project||'.'||v_verb, 'derived', p_epoch)
  ON CONFLICT (kernel, verb) DO UPDATE SET plane = 'derived', epoch = EXCLUDED.epoch,
    out_topic = EXCLUDED.out_topic, refreshed_at = now();

  -- 0.4.85 (#56 / HANDOVER B5) — EMISSION AND DECLARATION MOVE IN ONE ACT. The
  -- registry row makes the verb callable; this seal makes it a FACT: a
  -- ckp:Affordance gated by AffordanceShape, producedBy this kernel's law,
  -- derivedBy the Materialization this very apply sealed. The sealed plane is
  -- the ROOT's vocabulary ('derived' — the shape's closed set); the registry's
  -- plane column stays routing truth. A refusal here fails the apply loudly —
  -- a capability that cannot declare itself does not go live half-made.
  PERFORM ckp._seal_own('aff-'||p_project||'-'||replace(v_verb,'.','-'), jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Affordance',
    '@id',  'ckp://Affordance#'||p_project||'.'||v_verb,
    'https://conceptkernel.org/ontology/v3.11/core#inTopic',
      'input.kernel.'||p_project||'.action.'||v_verb,
    'https://conceptkernel.org/ontology/v3.11/core#outTopic',
      'result.kernel.'||p_project||'.'||v_verb,
    'https://conceptkernel.org/ontology/v3.11/core#plane', 'derived',
    'https://conceptkernel.org/ontology/v3.11/core#derivedBy',
      format('urn:ckp:%s/materialization/%s', p_project, p_epoch)));

  RETURN v_verb;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._oblig_structural_pin(p_instance_id text, p_body jsonb, p_project text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
-- 0.4.72 (vision §2.0b, the synapse-regrowth gate) —
-- the graph being adopted must be STRUCTURALLY the graph first pinned under
-- that IRI. First sight passes (nothing to compare, TOFU as declared); a
-- structural mismatch against an existing pin refuses: someone swapped the
-- module under a pinned name, and reload-relabelling is exactly what this
-- plane cannot be fooled by. DIFFERENT is conclusive (R-7). Pure read.
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_adopts text := p_body->>(C||'adopts');
  v_pin text; v_now text;
BEGIN
  IF v_adopts IS NULL THEN RETURN NULL; END IF;
  SELECT structural_digest INTO v_pin FROM ckp.adoption_pins WHERE graph_iri = v_adopts ORDER BY pinned_at LIMIT 1;
  IF v_pin IS NULL THEN RETURN NULL; END IF;   -- first sight, or pre-structural pin: nothing to hold against
  v_now := ckp._structural_digest(pgrdf.add_graph(v_adopts));
  IF v_now <> v_pin THEN
    RETURN format('structural-pin: the graph at %s is structurally %s… but was first pinned as %s… — unequal structural digests PROVE the graphs differ (this plane survives reload, so this is never a relabelling artifact). A legitimate update arrives as a NEW module IRI + Supersession, never a swap under a pinned name', v_adopts, left(v_now,12), left(v_pin,12));
  END IF;
  RETURN NULL;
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
      'hint', CASE WHEN v_type = C||'Adoption' THEN format('an adoption ends when it is replaced: create a Supersession with supersedes %s', v_body->>'@id')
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

  -- 0.6.1 — which modules belong to a kernel's rules is said by that kernel
  IF p_body->>'type' IN (N||'Adoption', N||'Supersession') THEN
    DECLARE v_no jsonb := ckp._adoption_refusal(p_body, v_participant);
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
    IF v_type = 'https://conceptkernel.org/ontology/v3.11/core#Supersession' THEN
      SELECT a.body->>'https://conceptkernel.org/ontology/v3.11/core#adopts' INTO v_excl
        FROM ckp.instances a
       WHERE p_body->>'https://conceptkernel.org/ontology/v3.11/core#supersedes' IN (a.body->>'@id', 'urn:ckp:instance:'||a.id)
         AND a.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption';
    END IF;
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

CREATE OR REPLACE FUNCTION ckp.update_typed(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_told    text;
  v_id      text := p_payload->>'id';
  v_patch   jsonb := p_payload->'patch';
  v_proj    text := ckp._project();
  v_cur     jsonb;
  v_type    text;
  v_ns      text;
  v_propmap jsonb;
  v_shaped  boolean;
  v_key     text;
  v_val     jsonb;
  v_keyiri  text;
BEGIN
  IF v_id IS NULL OR btrim(v_id) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'id_required', 'sqlstate', '22004'); END IF;
  IF v_patch IS NULL OR jsonb_typeof(v_patch) <> 'object' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_patch', 'sqlstate', '22023', 'hint', 'instance.update generic form needs a {patch:{…}} object'); END IF;
  -- 0.4.102 (E-5) — ONE ID VOCABULARY, READ AND WRITE ALIKE. instance.get has
  -- resolved bare, ckp://Type#id and urn:ckp:instance:<id> forms since 0.4.90;
  -- this verb kept looking up ckp.instances.id directly, so a caller could READ
  -- a fact by the @id a create reply stamped and could not PATCH it with the
  -- same string — and the refusal said unknown_instance, which points at
  -- existence when the defect was spelling. Same resolver, second caller: a
  -- verb that re-implements the resolver forks the id vocabulary, exactly as a
  -- probe that re-implements the gate tests the probe.
  v_id := ckp._resolve_id(v_id);
  SELECT body INTO v_cur FROM ckp.instances WHERE id = v_id;
  IF v_cur IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704', 'id', v_id,
      'hint', 'accepted id forms: the bare instance id, the stamped @id (ckp://Type#id), and urn:ckp:instance:<id>'); END IF;

  v_type := v_cur->>'type';
  v_ns   := left(v_type, length(v_type) - length(ckp._local_name(v_type)));

  -- declared property map for the instance's type (same read as create_typed).
  -- 0.4.51: composed-aware, because a patch is a WRITE and must resolve keys the
  -- same way the gate will judge them. Refusing an undeclared patch key earlier,
  -- with the declared set named, is strictly better than sealing it under the
  -- type's namespace and letting the gate refuse the whole body.
  IF ckp._record_refusal(v_id, v_cur, ckp._me()) IS NOT NULL THEN
    RETURN ckp._record_refusal(v_id, v_cur, ckp._me()); END IF;
  -- the kernel the record belongs to says which keys it has
  v_proj := COALESCE(ckp._record_kernel(v_cur), v_proj);
  v_propmap := ckp._propmap(v_type, v_proj);
  v_shaped := (v_propmap <> '{}'::jsonb);

  v_cur := v_cur - 'participant';   -- re-resolved by ckp.seal from any supplied claims

  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(v_patch)
  LOOP
    CONTINUE WHEN v_key IN ('id', 'type', '@id');   -- not patchable via this path
    IF position(':' in v_key) > 0 THEN
      -- 0.4.96 (E-3) — BEING AN IRI IS NOT BEING DECLARED.
      -- This branch passed any key containing ':' straight through on the
      -- strength of its FORM. The bare form was checked against the declared
      -- set and refused; the SAME property spelled as a full IRI was accepted.
      -- Measured: patch {'weightNonsense': …} refuses undeclared_patch_key,
      -- patch {'https://…core#weightNonsense': …} lands on the sealed instance.
      -- Nothing downstream catches it either — no shape targets a property that
      -- does not exist, so it conforms VACUOUSLY. That is the exact trap this
      -- composed-aware path was built to close, surviving inside it, and it was
      -- found only because a control that had been passing for the wrong reason
      -- was made to assert the reason.
      --
      -- The check is by VALUE, because _propmap maps localname -> IRI. On an
      -- UNSHAPED type it is deliberately skipped: there is no declared contract
      -- to check against, and refusing would invent one the surface never made.
      IF v_shaped AND NOT EXISTS (
           SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
        RETURN jsonb_build_object('ok', false, 'error', 'undeclared_patch_key', 'sqlstate', '42704',
                                  'key', v_key, 'type', v_type, 'form', 'absolute-iri',
                                  'hint', 'spelling the namespace out does not declare a property',
                                  'declared', (SELECT jsonb_agg(m.value ORDER BY m.value)
                                                 FROM jsonb_each_text(v_propmap) m));
      END IF;
      v_keyiri := v_key;                                    -- declared, in IRI form
    ELSIF v_shaped THEN
      IF v_propmap ? v_key THEN
        v_keyiri := v_propmap->>v_key;                      -- declared localname -> IRI
      ELSE
        RETURN jsonb_build_object('ok', false, 'error', 'undeclared_patch_key', 'sqlstate', '42704',
                                  'key', v_key, 'type', v_type,
                                  'declared', (SELECT jsonb_agg(k) FROM jsonb_object_keys(v_propmap) k));
      END IF;
    ELSE
      v_keyiri := v_ns || v_key;                            -- unshaped: namespace under the type's NS
    END IF;
    -- 0.4.102 (E-4) — "THE TRIPLE A CLIENT CANNOT WRITE", MADE TRUE. The
    -- germinate guard (0.4.89) says who may re-germinate by reading ownedBy;
    -- the apply gate (0.4.99) says who may enact by reading ownedBy. But
    -- ownedBy itself was an ordinary declared property, so ANY party could
    -- rewrite it through this verb and void both gates in one step — measured
    -- on a virgin 0.4.101: a non-owner moved a Project from tdd-e4-owner to
    -- tdd-e4-attacker with a plain instance.update. Ownership is server-derived
    -- at germination and moves only by ckp._set_owner (0.5.5). The guard sits AFTER key resolution so
    -- every spelling — bare, CURIE, full IRI — meets it (the E-3 lesson).
    IF v_keyiri = 'https://conceptkernel.org/ontology/v3.11/core#ownedBy' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
        'error', 'ownership_not_patchable', 'key', v_keyiri, 'id', v_id,
        'hint', 'who owns a kernel decides who may change it, so no plain update writes it. Its owner hands it on with '
                'kernel.propose_change {op: set_kernel_policy, detail: {field: owner, value: urn:ckp:participant:<id>}}');
    END IF;
    -- The kind of a project from before the rules still says who has to agree, so writing it
    -- would loosen the rule without anyone agreeing.
    IF v_keyiri = 'https://conceptkernel.org/ontology/v3.11/core#projectKind' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
        'error', 'kind_not_patchable', 'key', v_keyiri, 'id', v_id,
        'hint', 'who has to agree to a change is said by the kernel''s rule. Change it with '
                'kernel.propose_change {op: set_kernel_policy, detail: {field: agreement, value: bot | bot+bot | bot+human | human}}');
    END IF;
    v_cur := v_cur || jsonb_build_object(v_keyiri, v_val);  -- `->` value: preserves number/bool/object
  END LOOP;

  -- re-seal: the required-props gate re-validates the patched body.
  PERFORM ckp.seal(v_id, v_cur);
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'verified', ckp.verify(v_id),
    'proof_digest', (SELECT digest FROM ckp.proof WHERE about = v_id ORDER BY id DESC LIMIT 1))
    || ckp._stamped(v_id)
    || CASE WHEN NULLIF(current_setting('ckp.last_warnings', true), '') IS NOT NULL
            THEN jsonb_build_object('warnings', current_setting('ckp.last_warnings', true)::jsonb)
            ELSE '{}'::jsonb END;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_told = PG_EXCEPTION_DETAIL;
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE) || ckp._told(v_told);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.validate_instance(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_body    jsonb := COALESCE(p_payload->'body', p_payload);
  v_type    text := v_body->>'type';
  v_proj    text := ckp._project();
  v_subj    text := 'urn:ckp:validate:'||pg_backend_pid();
  v_ns      text;
  v_propmap jsonb;
  v_resolved jsonb;
  v_key text; v_val jsonb; v_kiri text;
  v_scratch bigint;
  v_comp    int;
  v_ttl     text;
  v_report  jsonb;
  v_undecl  jsonb := '[]'::jsonb;   -- 0.4.113: keys the surface does not declare, and where they would be minted
BEGIN
  IF v_type IS NULL THEN
    -- 0.4.51 — the payload IS read as COALESCE(p_payload->'body', p_payload), so
    -- flat {type, …} and nested {body:{type, …}} both work and
    -- {type, body:{…}} is the ONE shape that cannot: the type sits outside the
    -- body this descends into. Saying "type_required" there names the single
    -- field the caller DID supply, and the caller re-sends it. Distinguish.
    IF p_payload ? '@type' OR p_payload ? 'type'
       OR (jsonb_typeof(p_payload->'body') = 'object' AND ((p_payload->'body') ? '@type')) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'type_not_readable_here', 'sqlstate', '42704',
        'hint', 'a type WAS supplied, in a position this verb does not read. Accepted: FLAT {"type": "<class IRI>", "<prop>": …}, or nested {"body": {"type": …, "<prop>": …}}. NOT accepted: @type (never read), or {"type": …, "body": {…}} — that puts the type outside the body this verb descends into.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'the payload is flat: {"type": "<class IRI>", "<prop>": …}');
  END IF;

  -- a plain word is told below that it is not admitted
  IF position(':' in v_type) > 0 AND ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;

  -- P0-D mechanism 2 parity (pgCK#27): validate PREDICTS seal. seal refuses an
  -- undeclared type before the SHACL gate; validate must report the same, or
  -- validate <=> seal is a slogan. An undeclared type reports conforms=false
  -- with a violation naming it — never the vacuous conforms=true that let
  -- invented types look valid.
  v_comp := ckp._composed_shapes(v_proj);
  BEGIN
    IF NOT ckp._type_admitted(v_type, v_proj, v_comp) THEN
      RETURN jsonb_build_object('ok', true, 'type', v_type, 'conforms', false,
        'violations', jsonb_build_array(jsonb_build_object(
          'focusNode', v_type, 'resultMessage', 'type is not admitted — no shape targets it and it is declared by no class',
          'sourceConstraintComponent', 'ckp:AdmittedTypeConstraint')),
        'report', jsonb_build_object('conforms', false));
    END IF;
  END;

  -- Resolve the body's short keys to declared property IRIs (mirror ckp.create_typed) so validate
  -- accepts the same {type, …fields} shape as instance.create. Already-IRI keys pass through.
  v_ns := left(v_type, length(v_type) - length(ckp._local_name(v_type)));
  -- 0.4.51: the SAME map create_typed uses. This read composed while create read
  -- the kernel graph — validate ⟺ seal broken one layer below the gate.
  v_propmap := ckp._propmap(v_type, v_proj);
  v_resolved := jsonb_build_object('type', v_type);
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(v_body) LOOP
    CONTINUE WHEN v_key IN ('type', '@id', 'sub');
    CONTINUE WHEN ckp._is_envelope(v_body, v_key) AND NOT v_propmap ? v_key;
    -- 0.4.113 — AN UNDECLARED KEY IS REPORTED.
    -- A key the composed surface does not declare was minted under the type's
    -- namespace and the dry-run said conforms:true with no word about it — an
    -- open shape does not refuse an extra predicate — so a caller could believe a
    -- parameter had been judged when nothing had looked at it. It still mints
    -- (B4: report, never gate; the seal mints it too, and validate must predict
    -- seal), but the reply now says so: {code: undeclared_key, key, mintedAs}.
    -- The same band rides instance.create (create_typed), the same rule.
    IF position(':' in v_key) > 0 THEN
      v_kiri := v_key;
      IF NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
        v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_kiri);
      END IF;
    ELSIF v_propmap ? v_key THEN v_kiri := v_propmap->>v_key;
    ELSE
      v_kiri := v_ns || v_key;
      v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_kiri);
    END IF;
    v_resolved := v_resolved || jsonb_build_object(v_kiri, v_val);
  END LOOP;

  -- project the resolved candidate body to RDF in a scratch graph.
  -- 0.4.62 — THE DRY-RUN CANDIDATE IS THE SEAL'S CANDIDATE, all three parts.
  -- This serialized the body alone, so every requirement arriving by PARENT
  -- CLOSURE was invisible: wave:Pass receives EpochShape via wave:Pass ⊑
  -- ckp:Epoch, so epoch and surfaceDigest are demanded at seal — and this
  -- dry-run said conforms:true to a body missing both (reproduced on 0.4.61
  -- before fixing).
  -- Same root as the 0.4.60 propmap fix, one layer over: ancestors resolved in
  -- the property MAP but never STAMPED on the dry-run candidate. The derived
  -- stamps join too, exactly as seal composes them, so InstanceShape's
  -- requirements are previewed rather than falsely refused.
  v_ttl := ckp._body_to_ttl(v_resolved, v_subj, v_comp)
        || ckp._parent_closure_ttl(v_type, v_subj, v_comp)
        || ckp._stamps_to_ttl(v_subj, ckp._derived_stamps(v_subj, v_type, v_proj,
             NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), ''), v_comp));
  v_scratch := pgrdf.add_graph('urn:ckp:validate:'||pg_backend_pid());
  PERFORM pgrdf.clear_graph(v_scratch);
  BEGIN
    PERFORM pgrdf.parse_turtle(v_ttl, v_scratch, 'urn:ckp:validate#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM pgrdf.clear_graph(v_scratch);
    RETURN jsonb_build_object('ok', false, 'error', 'project_error', 'sqlstate', '42704', 'detail', SQLERRM);
  END;

  -- Full native W3C SHACL Core report against the COMPOSED SURFACE -- the graph
  -- ckp.seal actually gates on. This validated against <urn:ckp:%s/kernel/ck>,
  -- which holds a Kernel and three organs and NO shapes: measured on the bench,
  -- 30 triples and 0 sh:targetClass, versus a composed surface of 1258 triples
  -- and 27 targets. Nothing could ever be selected, and the only thing standing
  -- between that and a vacuous conforms:true is the no-target guard.
  -- "validate PREDICTS seal" (pgCK#27) was a slogan on all three axes -- shapes
  -- graph, property map, serializer overload. All three now match seal.
  v_report := pgrdf.validate(v_scratch, v_comp, 'native');
  PERFORM pgrdf.clear_graph(v_scratch);

  -- 0.4.72 — SEVERITY PARITY (validate ⟺ seal, fourth axis). The seal now
  -- refuses on Violations only and surfaces Warnings; a dry-run that reported
  -- conforms=false for a warnings-only body would predict a refusal the seal
  -- does not make — the exact split class this function exists to prevent.
  -- Partition identically: `conforms` reflects Violations; `warnings` carries
  -- the guidance band.
  DECLARE v_viol jsonb; v_warn jsonb; v_ref jsonb; v_no jsonb;
  BEGIN
    SELECT COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IS DISTINCT FROM 'sh:Warning'
                                           AND r->>'resultSeverity' IS DISTINCT FROM 'sh:Info'), '[]'::jsonb),
           COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IN ('sh:Warning','sh:Info')), '[]'::jsonb)
      INTO v_viol, v_warn
      FROM jsonb_array_elements(COALESCE(v_report->'results', '[]'::jsonb)) r;
    -- 0.4.112 — PRE: the dry-run answers the REFERENCE questions too, for the
    -- one type whose failures were previously discoverable only downstream.
    -- Same checks the seal reply now carries (AT), so validate PREDICTS seal
    -- holds on the new axis exactly as it holds on shapes. conforms stays
    -- SHAPE-only: the seal does not refuse on reference either (B4), and a
    -- dry-run that predicted a refusal the seal does not make would be the
    -- split class this function exists to prevent.
    IF v_type = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' THEN
      v_ref := ckp._adoption_reference(v_resolved);
      v_warn := v_warn || COALESCE(v_ref->'warnings', '[]'::jsonb);
    END IF;
    -- 0.6.1 — and whether this caller may make it at all. That is no matter of its shape either.
    IF v_type IN ('https://conceptkernel.org/ontology/v3.11/core#Adoption', 'https://conceptkernel.org/ontology/v3.11/core#Supersession') THEN
      v_no := ckp._adoption_refusal(v_resolved, ckp._me());
      IF v_no IS NOT NULL THEN
        v_ref := COALESCE(v_ref, '{}') || jsonb_build_object('refusal', (v_no - ARRAY['ok', 'refused', 'error']) || jsonb_build_object('code', v_no->'error')); END IF;
    END IF;
    RETURN jsonb_build_object('ok', true, 'type', v_type,
      'conforms',   (jsonb_array_length(v_viol) = 0),
      'violations', v_viol,
      'warnings',   v_warn || v_undecl,
      'report',     v_report)
      || CASE WHEN v_ref IS NOT NULL THEN jsonb_build_object('reference', v_ref - 'warnings')
              ELSE '{}'::jsonb END;
  END;
END;
$function$
;

-- The fingerprint of a module belongs to the adoption of it. What was noted before is given to every
-- adoption that is in force, so nothing that was reported as changed is silent after this update.
DO $$
BEGIN
  IF to_regclass('ckp.adoption_pins') IS NULL THEN RETURN; END IF;   -- ckp.boot() has not run yet
  ALTER TABLE ckp.adoption_pins ADD COLUMN IF NOT EXISTS adoption TEXT;
  ALTER TABLE ckp.adoption_pins DROP CONSTRAINT IF EXISTS adoption_pins_pkey;
  CREATE UNIQUE INDEX IF NOT EXISTS adoption_pins_adoption_idx ON ckp.adoption_pins (adoption);
  INSERT INTO ckp.adoption_pins (adoption, graph_iri, graph_digest, pinned_at, structural_digest, methods, canonical_digest, nodeshapes, properties, asserted)
  SELECT a.id, p.graph_iri, p.graph_digest, p.pinned_at, p.structural_digest, p.methods, p.canonical_digest, p.nodeshapes, p.properties, p.asserted
    FROM (SELECT DISTINCT ckp._project_of(i.body->>'https://conceptkernel.org/ontology/v3.11/core#intoProject') AS kernel FROM ckp.instances i
           WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption') k
   CROSS JOIN LATERAL ckp._adoptions(k.kernel) a
    JOIN ckp.adoption_pins p ON p.graph_iri = a.adopts AND p.adoption IS NULL
  ON CONFLICT (adoption) DO NOTHING;
END $$;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
