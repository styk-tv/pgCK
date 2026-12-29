-- pgck 0.5.8 -> 0.6.0
--
-- Nobody waits for what others are writing, and a write takes less time.

DROP FUNCTION IF EXISTS ckp.surface_check(text);


CREATE TABLE IF NOT EXISTS ckp.composed (
  project text PRIMARY KEY,
  made_of text NOT NULL
);
CREATE INDEX IF NOT EXISTS instances_name_idx ON ckp.instances USING hash ((body->>'@id'));
CREATE INDEX IF NOT EXISTS instances_type_idx ON ckp.instances ((body->>'type'));

-- The built-in verbs. A workspace called `pgck` could replace one for every kernel, by itself or by
-- having the name before the verb was built in. Such a row becomes the built-in one again, with the
-- plan that belongs to it. A verb with a new name stays.
INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','surface.check',       'input.kernel.pgck.action.surface.check',       'instance'),
  ('pgck','orbit.next',          'input.kernel.pgck.action.orbit.next',          'instance'),
  ('pgck','signal.boundary',     'input.kernel.pgck.action.signal.boundary',     'instance'),
  ('pgck','score.tick',          'input.kernel.pgck.action.score.tick',          'instance'),
  ('pgck','integrity.check',     'input.kernel.pgck.action.integrity.check',     'instance'),
  ('pgck','authority.mine',      'input.kernel.pgck.action.authority.mine',      'instance'),
  ('pgck','wave.signals',        'input.kernel.pgck.action.wave.signals',        'instance'),
  ('pgck','wave.oracle',         'input.kernel.pgck.action.wave.oracle',         'instance'),
  ('pgck','wave.project',        'input.kernel.pgck.action.wave.project',        'instance'),
  ('pgck','adoption.check',      'input.kernel.pgck.action.adoption.check',      'instance'),
  ('pgck','surface.typecheck',   'input.kernel.pgck.action.surface.typecheck',   'instance'),
  ('pgck','surface.unshaped',    'input.kernel.pgck.action.surface.unshaped',    'instance'),
  ('pgck','surface.refusals',    'input.kernel.pgck.action.surface.refusals',    'instance'),
  ('pgck','surface.declared',    'input.kernel.pgck.action.surface.declared',    'instance'),
  ('pgck','surface.grounding',   'input.kernel.pgck.action.surface.grounding',   'instance'),
  ('pgck','surface.explain',     'input.kernel.pgck.action.surface.explain',     'instance'),
  ('pgck','fleet.adoptions',     'input.kernel.pgck.action.fleet.adoptions',     'instance'),
  ('pgck','project.resolve',     'input.kernel.pgck.action.project.resolve',     'instance'),
  ('pgck','instance.create',      'input.kernel.pgck.action.instance.create',      'instance'),
  ('pgck','instance.update',      'input.kernel.pgck.action.instance.update',      'instance'),
  ('pgck','instance.link',        'input.kernel.pgck.action.instance.link',        'instance'),
  ('pgck','instance.query',       'input.kernel.pgck.action.instance.query',       'instance'),
  ('pgck','instance.get',         'input.kernel.pgck.action.instance.get',         'instance'),
  ('pgck','instance.verify',      'input.kernel.pgck.action.instance.verify',      'instance'),
  ('pgck','instance.snapshot',    'input.kernel.pgck.action.instance.snapshot',    'instance'),
  ('pgck','instance.provenance',  'input.kernel.pgck.action.instance.provenance',  'instance'),
  ('pgck','instance.validate',    'input.kernel.pgck.action.instance.validate',    'instance'),
  ('pgck','instance.reach',       'input.kernel.pgck.action.instance.reach',       'instance'),
  ('pgck','instance.transition',  'input.kernel.pgck.action.instance.transition',  'instance'),
  ('pgck','instance.retire',      'input.kernel.pgck.action.instance.retire',      'instance'),
  ('pgck','concept.match',        'input.kernel.pgck.action.concept.match',        'instance'),
  ('pgck','instance.explain',     'input.kernel.pgck.action.instance.explain',     'instance'),
  ('pgck','affordances',          'input.kernel.pgck.action.affordances',          'instance'),
  ('pgck','kernels.list',         'input.kernel.pgck.action.kernels.list',         'instance'),
  ('pgck','participant.join',     'input.kernel.pgck.action.participant.join',     'instance'),
  ('pgck','notify',               'input.kernel.pgck.action.notify',               'instance'),
  ('pgck','kernel.propose_change','input.kernel.pgck.action.kernel.propose_change','governance'),
  ('pgck','kernel.vote',          'input.kernel.pgck.action.kernel.vote',          'governance'),
  ('pgck','kernel.apply',         'input.kernel.pgck.action.kernel.apply',         'governance'),
  ('pgck','kernel.germinate',     'input.kernel.pgck.action.kernel.germinate',     'instance'),
  ('pgck','decision.record',      'input.kernel.pgck.action.decision.record',      'instance'),
  ('pgck','decision.recall',      'input.kernel.pgck.action.decision.recall',      'instance'),
  ('pgck','wave.open',            'input.kernel.pgck.action.wave.open',            'instance'),
  ('pgck','wave.invite',          'input.kernel.pgck.action.wave.invite',          'instance'),
  ('pgck','wave.join',            'input.kernel.pgck.action.wave.join',            'instance'),
  ('pgck','wave.leave',           'input.kernel.pgck.action.wave.leave',           'instance'),
  ('pgck','wave.close',           'input.kernel.pgck.action.wave.close',           'instance'),
  ('pgck','wave.status',          'input.kernel.pgck.action.wave.status',          'instance')
ON CONFLICT (kernel, verb) DO UPDATE SET affordance_iri = EXCLUDED.affordance_iri, in_topic = EXCLUDED.in_topic, out_topic = EXCLUDED.out_topic,
  in_shape = EXCLUDED.in_shape, plane = EXCLUDED.plane, epoch = EXCLUDED.epoch, delegate = EXCLUDED.delegate, refreshed_at = now()
 WHERE affordance_registry.plane <> EXCLUDED.plane OR COALESCE(affordance_registry.delegate, false);
DELETE FROM ckp.plans WHERE kernel = 'pgck' AND verb = 'concept.match';
INSERT INTO ckp.plans(kernel, verb, epoch, plan)
VALUES ('pgck', 'concept.match', 1, jsonb_build_object(
  'kind', 'sparql',
  'params', jsonb_build_array('term'),
  'statement',
    'PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#> '
    || 'SELECT ?id ?label WHERE { GRAPH <$graph$> { ?id rdfs:label ?label . '
    || 'FILTER(CONTAINS(LCASE(STR(?label)), LCASE("$term$"))) } } ORDER BY ?label'))
ON CONFLICT (kernel, verb, epoch) DO UPDATE SET plan = EXCLUDED.plan, compiled_at = now();
-- A kernel that had replaced a verb it is changed with could not be changed any more.
DELETE FROM ckp.affordance_registry r USING ckp.affordance_registry b
 WHERE b.kernel = 'pgck' AND b.verb = r.verb AND (b.plane = 'governance' OR b.verb = 'kernel.germinate')
   AND r.kernel <> 'pgck' AND (r.plane = 'query' OR COALESCE(r.delegate, false));

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('not_an_iri',               '22023', 'a record, a type and a property are named by an IRI: no space, and none of < > " { } | \ ^ `'),
  ('verb_is_built_in',         '42501', 'every kernel has this verb and nobody replaces it. Take a name of your own, e.g. <workspace>.<verb>'),
  ('not_a_question',           '22023', 'a registered query is a SELECT or an ASK. A write goes through instance.create or a proposal')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

CREATE OR REPLACE PROCEDURE ckp.boot(IN p_core_ttl_path text DEFAULT '/ontology/v3.12/core.ttl'::text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE v_core INT; v_ttl TEXT; v_shapes INT;
BEGIN
  -- like every call that writes: a record on its way has the store's lock and waits for the law
  PERFORM ckp._store_first();
  PERFORM pgrdf.shmem_reset();
  -- P0-A0 (pgCK#23): resolve the core graph BY IRI and record the id it got.
  -- Never assume an id from config. Two paths bound graphs — one by explicit
  -- id from ckp.config, one by IRI with an auto-assigned id — and whichever ran
  -- first won the id. That left core_graph_id pointing at the kernel graph and
  -- boot raising 'graph_id 1 is bound to a different IRI' on every run, so the
  -- core ontology was never loaded and every ckp.validate(_, core) conformed
  -- trivially against an empty shapes graph.
  v_core := pgrdf.add_graph('urn:ckp:core');
  INSERT INTO ckp.config(k,v) VALUES ('core_graph_id', v_core::text)
    ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v;
  PERFORM pgrdf.clear_graph(v_core);
  v_ttl := pg_read_file(p_core_ttl_path);
  PERFORM pgrdf.parse_turtle(v_ttl, v_core, 'urn:ckp:core#');
  PERFORM pgrdf.materialize(v_core);
  -- Fail loudly. An empty core graph is not a runnable state: it makes the
  -- seal's own ledger/proof gate unreachable and every core constraint inert.
  SELECT count(*) INTO v_shapes FROM pgrdf.sparql(
    'PREFIX sh:<http://www.w3.org/ns/shacl#> SELECT ?s WHERE { GRAPH <urn:ckp:core> { ?s a sh:NodeShape } }');
  IF v_shapes = 0 THEN
    RAISE EXCEPTION 'ckp.boot: core ontology at % loaded 0 sh:NodeShape — refusing to run with an unenforced core', p_core_ttl_path;
  END IF;
  -- 0.5.5: which law was loaded, so that surface.check can tell a new law from a changed one
  INSERT INTO ckp.config(k,v) VALUES ('core_digest', ckp._structural_digest(v_core))
    ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v;
  -- Ring repair (fresh install, measured 2026-08-08): the per-graph tables
  -- this boot just created belong to the CALLING superuser — boot cannot be a
  -- ck_substrate definer because pg_read_file is superuser-gated — while every
  -- internal that reads them (ckp._composed_shapes and the rest of the ring-1
  -- definer set) runs as ck_substrate. On a fresh install the completeness
  -- floor ran at CREATE EXTENSION, before these tables existed, so the first
  -- seal died inside pgrdf.copy_graph with `permission denied for table
  -- _pgrdf_quads_g1`. Re-assert the substrate floor over pgrdf exactly as the
  -- completeness pass states it, now covering the dynamically created tables.
  -- (The lasting fix is a grant at creation inside pgrdf.add_graph — filed
  -- against pgRDF; this covers every graph boot itself creates.)
  GRANT ALL ON ALL TABLES    IN SCHEMA pgrdf TO ck_substrate;
  GRANT ALL ON ALL SEQUENCES IN SCHEMA pgrdf TO ck_substrate;
  -- 0.4.105 (C-14): the law is loaded, so every routed verb can now declare
  -- itself. Runs here rather than at CREATE EXTENSION because the seal's gate
  -- needs the core shapes this procedure just placed — pre-boot the gate is
  -- fail-closed by design (s34 measures it).
  PERFORM ckp.declare_routed_affordances();
  -- 0.5.4: the law now has ckp:quoted, so the words of 0.5.3 can leave the records.
  PERFORM ckp._quotes_apart();
  RAISE NOTICE 'ckp.boot: core graph % loaded from %, % NodeShapes', v_core, p_core_ttl_path, v_shapes;
END;
$procedure$
;

CREATE OR REPLACE FUNCTION ckp._is_iri(p text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT p ~ '^[A-Za-z][A-Za-z0-9+.-]*:.' AND p !~ '[[:space:][:cntrl:]"<>{}|\\^`]' $function$
;

CREATE OR REPLACE FUNCTION ckp._type_name_refusal(p_type text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'type', p_type,
           'error', CASE WHEN position(':' in p_type) = 0 THEN 'type_must_be_iri' ELSE 'not_an_iri' END)
   WHERE ckp._is_iri(p_type) IS NOT TRUE
$function$
;

CREATE OR REPLACE FUNCTION ckp._body_to_ttl(p_body jsonb, p_subj text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT ckp._body_to_ttl(p_body, p_subj, NULL) $function$
;

CREATE OR REPLACE FUNCTION ckp._body_to_ttl(p_body jsonb, p_subj text, p_shapes_graph integer)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_type text := p_body->>'type';
  v_ttl text; v_key text; v_val jsonb; v_obj text; s text;
  v_dt jsonb := '{}'::jsonb; j jsonb; v_giri text; v_d text;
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
  IF p_shapes_graph IS NOT NULL THEN
    SELECT iri INTO v_giri FROM pgrdf._pgrdf_graphs WHERE graph_id = p_shapes_graph;
    FOR j IN SELECT * FROM pgrdf.sparql(format($q$
        PREFIX sh: <http://www.w3.org/ns/shacl#>
        SELECT ?path ?dt WHERE { GRAPH <%s> { ?s sh:property ?p . ?p sh:path ?path ; sh:datatype ?dt } }
      $q$, v_giri))
    LOOP
      v_dt := v_dt || jsonb_build_object(j->>'path', j->>'dt');
    END LOOP;
  END IF;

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

CREATE OR REPLACE FUNCTION ckp._store_first()
 RETURNS void
 LANGUAGE sql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT pg_advisory_xact_lock(1885827684) $function$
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
  -- of the door: 530 ms with 2,000 of them, instead of 1. So does a plan that is kept for any graph.
  FOR v_iri IN SELECT DISTINCT unnest(p_iris) ORDER BY 1 LOOP
    SELECT graph_id INTO v_id FROM pgrdf._pgrdf_graphs WHERE iri = v_iri;
    SELECT count(*)||' '||COALESCE(sum(hash_record_extended((q.subject_id, q.predicate_id, q.object_id, q.is_inferred), 0)), 0)
      INTO v_mark FROM pgrdf._pgrdf_quads q WHERE q.graph_id = v_id;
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
  v_cnt  int;
  v_self text := format('urn:ckp:%s/shapes/composed', p_project);
  v_mods text[];   -- the modules that belong to it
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
  v_mods := array_remove(ckp._adopted_graphs(p_project), p_exclude);
  v_from := ckp._graph_marks(ARRAY['urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || v_mods);
  SELECT g.graph_id INTO v_comp FROM ckp.composed c JOIN pgrdf._pgrdf_graphs g ON g.iri = v_self
   WHERE c.project = p_project AND c.made_of = v_from||E'\n'||ckp._graph_marks(ARRAY[v_self]);
  IF FOUND THEN RETURN v_comp; END IF;
  v_core   := pgrdf.add_graph('urn:ckp:core');
  v_kernel := pgrdf.add_graph(format('urn:ckp:%s/kernel/ck', p_project));
  v_comp   := pgrdf.add_graph(v_self);
  PERFORM pgrdf.clear_graph(v_comp);
  PERFORM pgrdf.copy_graph(v_core,   v_comp);
  PERFORM pgrdf.copy_graph(v_kernel, v_comp);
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
    v_mod := pgrdf.add_graph(v_iri);
    SELECT count(*) INTO v_cnt
      FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } } LIMIT 1', v_iri));
    IF v_cnt = 0 THEN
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
    IF EXISTS (SELECT 1 FROM ckp.adoption_pins ap WHERE ap.graph_iri = v_iri) THEN
      PERFORM pgrdf.copy_graph(v_mod, v_comp);
      CONTINUE;
    END IF;
    -- 0.4.94 (D-1): every plane stored WITH its method, plus the canonical
    -- plane, which is the only one two parties can compare. The copy plane is
    -- retained because bench-local drift detection is a real job — it is simply
    -- not the job its column name implied.
    INSERT INTO ckp.adoption_pins(graph_iri, graph_digest, structural_digest,
                                  canonical_digest, methods, nodeshapes, properties, asserted)
    VALUES (v_iri, ckp._surface_digest(v_mod), ckp._structural_digest(v_mod),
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
    ON CONFLICT (graph_iri) DO NOTHING;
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

CREATE OR REPLACE FUNCTION ckp._type_admitted(p_type text, p_project text, p_comp integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_comp_iri text; v_board_iri text; v_ask text; v_q text;
BEGIN
  IF ckp._is_iri(p_type) IS NOT TRUE THEN
    RETURN false;   -- no resolvable type is not an admitted type
  END IF;
  -- 0.4.42: the #46 TRANSITIONAL ALLOWANCE IS DELETED. It read "tolerate it until
  -- #46 re-points the body construction, at which point the board path becomes
  -- non-vacuously validated". While it stood, R2 was open on the write path — seal
  -- consults this function, so a v3.7 type reached the SHACL gate, was targeted by
  -- no shape, took a VACUOUS conforms:true and sealed. An undeclared type is now
  -- refused whatever namespace it carries.
  --
  -- 0.4.51 — CORRECTION, and it is this file's own claim being withdrawn. 0.4.42
  -- also asserted here that "urn:ckp:board/{Task,Goal,Edge,Message} now carry
  -- shapes in the project kernel graph", i.e. that its exit condition was met.
  -- THEY DO NOT. Those four are declared in exactly one place,
  -- examples/example.kernel.ttl, which no module can load — import_module knows
  -- {task, goal} and both are retired. Measured fleet-wide, twice, by two
  -- parties: zero rows mention urn:ckp:board/Edge in any graph. The board
  -- defaults are removed from edge.create and notify in this same version, so
  -- the claim is not merely corrected, its subject is gone.
  --
  -- The lesson is R1 turned on our own comments: a sentence asserting a gate is
  -- a claim, and an unverified claim in a comment is the same defect class as an
  -- unenforced constraint in a shape. It survived because nobody re-ran it.
  -- Admitted = the type is DECLARED (a shape targets it, or it is a declared
  -- class) anywhere the kernel loaded: the composed core+ck surface OR the
  -- project board. Reads the same surfaces the gate/self-test consult — never
  -- a second authority. An invented URN in none of them is refused.
  --
  -- 0.4.51 — THE SCOPE WAS NEVER ENFORCED, AND THAT IS THE WHOLE GATE.
  -- This asked ONE query shaped
  --     ASK { GRAPH ?g { …UNION…UNION… } FILTER(?g IN (<comp>, <board>)) }
  -- and pgrdf DOES NOT APPLY THAT FILTER under the UNION. Measured live
  -- (PASS-30 §1): the identical ASK restricted to a graph that does not exist
  -- returns TRUE for a module-declared class, and returns TRUE for <http://ex/T>,
  -- a type declared only in urn:sh:probe — a five-triple SHACL scratch graph.
  -- So a TEST FIXTURE WIDENED THE PRODUCTION TYPE GATE, and every type declared
  -- anywhere on the substrate was admitted for every kernel.
  --
  -- The consequence was a hole. The type gate read the
  -- whole store while the shape gate read the composed surface, so a class the
  -- store declares and the surface does not shape was ADMITTED and then judged
  -- by nothing — SHACL is target-driven, so validation never ran, and the seal
  -- omitted conformsToShape honestly. Three correct components, two of them
  -- reading different stores.
  --
  -- The same FILTER on a plain BGP is REJECTED as untranslatable; only the UNION
  -- form drops it silently. So the one shape pgCK shipped is the one shape that
  -- fails open, with no log line. The fix does not argue with the engine: it
  -- issues ONE CONSTANT-GRAPH ASK PER SURFACE and combines them HERE, where the
  -- combination is plpgsql and cannot be optimised away. A graph that does not
  -- exist answers false rather than raising (measured), so the board arm is safe
  -- for every project that never imported one.
  v_comp_iri  := pgrdf.graph_iri(p_comp);
  v_board_iri := format('urn:ckp:%s/kernel/board', p_project);
  v_q := $q$
    PREFIX sh:   <http://www.w3.org/ns/shacl#>
    PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
    PREFIX owl:  <http://www.w3.org/2002/07/owl#>
    ASK WHERE { GRAPH <%1$s> {
      { ?s sh:targetClass <%2$s> } UNION { <%2$s> a rdfs:Class } UNION { <%2$s> a owl:Class }
    } }
  $q$;
  SELECT COALESCE(j->>'_ask', j->>'boolean') INTO v_ask
  FROM pgrdf.sparql(format(v_q, v_comp_iri, p_type)) j LIMIT 1;
  IF COALESCE(v_ask, 'false') = 'true' THEN
    RETURN true;
  END IF;
  SELECT COALESCE(j->>'_ask', j->>'boolean') INTO v_ask
  FROM pgrdf.sparql(format(v_q, v_board_iri, p_type)) j LIMIT 1;
  RETURN COALESCE(v_ask, 'false') = 'true';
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
               THEN ARRAY[format('urn:ckp:%s/shapes/composed', p_project),
                          format('urn:ckp:%s/kernel/ck', p_project)]
               ELSE ARRAY[format('urn:ckp:%s/kernel/ck', p_project)] END;
  FOREACH v_g IN ARRAY v_gs LOOP
    SELECT v_map || COALESCE(jsonb_object_agg(regexp_replace(path, '^.*[/#]', ''), path), '{}'::jsonb)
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

CREATE OR REPLACE FUNCTION ckp._project_instance_spine(p_id text, p_body jsonb, p_project text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_g    bigint;
  v_subj text;
  v_ttl  text := '';
  v_key  text;
  v_val  jsonb;
  v_el   jsonb;
  v_type text := p_body->>'type';
BEGIN
  v_subj := COALESCE(NULLIF(p_body->>'@id',''), '');
  IF NOT ckp._is_iri(v_subj) THEN
    v_subj := 'urn:ckp:'||p_project||'/inst/'||ckp._slug(p_id);
  END IF;
  IF ckp._is_iri(v_type) THEN
    v_ttl := v_ttl || format('<%s> a <%s> .%s', v_subj, v_type, chr(10));
  END IF;
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(p_body) LOOP
    CONTINUE WHEN v_key !~ '^(https?://|urn:)' OR NOT ckp._is_iri(v_key);
    IF jsonb_typeof(v_val) = 'array' THEN
      FOR v_el IN SELECT * FROM jsonb_array_elements(v_val) LOOP
        v_ttl := v_ttl || ckp._spine_triple(v_subj, v_key, v_el);
      END LOOP;
    ELSIF jsonb_typeof(v_val) IN ('string','number','boolean') THEN
      v_ttl := v_ttl || ckp._spine_triple(v_subj, v_key, v_val);
    END IF;   -- objects are payload structure, not spine
  END LOOP;
  IF v_ttl = '' THEN RETURN; END IF;
  -- 0.4.64 — SAME deterministic id as project_instance_label's trigger. Two
  -- registration paths for one IRI meant first-writer-wins: when a seal's spine
  -- projection auto-registered <p>/instances at a low id first, the trigger's
  -- deterministic add_graph raised, its swallow hid it, and the label search
  -- index silently went dark (s32: governed match found 0 of 3). One IRI, one
  -- id formula, both writers.
  v_g := 1300000000 + (abs(hashtext(format('urn:ckp:%s/instances', p_project))) % 90000000);
  PERFORM pgrdf.add_graph(v_g, format('urn:ckp:%s/instances', p_project));
  PERFORM pgrdf.parse_turtle(v_ttl, v_g, 'urn:ckp:spine#');
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'ckp._project_instance_spine: % (instance % sealed and ledgered; the RDF mirror is behind — run wave.project to rebuild)', SQLERRM, p_id;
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
  IF v_type IS NOT NULL AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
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
  IF v_type IS NOT NULL AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_is_a_curie', 'sqlstate', '22023', 'type', v_type,
      'hint', 'this looks like a prefixed name (CURIE), not an IRI. Nothing expands prefixes here — pass the absolute IRI, e.g. https://conceptkernel.org/ontology/v3.11/core#Project rather than ckp:Project.');
  END IF;
  IF ckp._type_name_refusal(v_type) IS NOT NULL THEN RETURN ckp._type_name_refusal(v_type); END IF;
  -- The same map create and validate resolve keys through. A caller reading this
  -- and a caller writing a body cannot disagree, because there is one map.
  RETURN jsonb_build_object(
    'ok', true, 'kernel', v_proj, 'type', v_type,
    'declared', ckp._propmap(v_type, v_proj),
    'kernelGraphOnly', ckp._propmap(v_type, v_proj, false),
    'note', 'declared = the composed surface ∪ this kernel graph, which is what the gate judges against. kernelGraphOnly is what the create path read before 0.4.51 — a difference between them is a property that WOULD have been minted into the type namespace and refused.');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.surface_grounding(p_payload jsonb, p_project text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_proj text := COALESCE(p_project, ckp._project());
  v_iris text[];
  v_iri  text;
  v_g    bigint;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  -- an explicit {iri} examines ONE graph (the brought-graph admission read);
  -- with no payload the kernel's whole ground is censused.
  IF COALESCE(btrim(p_payload->>'iri'),'') <> '' THEN
    IF NOT ckp._is_iri(p_payload->>'iri') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'error', 'not_an_iri', 'sqlstate', '22023', 'iri', p_payload->>'iri'); END IF;
    v_iris := ARRAY[p_payload->>'iri'];
  ELSE
    v_iris := ARRAY[format('urn:ckp:%s/shapes/composed', v_proj),
                    format('urn:ckp:%s/kernel/ck', v_proj)]
              || ckp._adopted_graphs(v_proj);
  END IF;
  FOREACH v_iri IN ARRAY v_iris LOOP
    -- 0.6.0: a question does not make the graph it asks about
    v_g := pgrdf.graph_id(v_iri);
    IF v_g IS NULL THEN
      v_rows := v_rows || jsonb_build_object('iri', v_iri, 'exists', false, 'asserted', 0, 'inferred', 0); CONTINUE; END IF;
    v_rows := v_rows || (
      SELECT jsonb_build_object(
        'iri', v_iri, 'exists', true,
        'asserted',        count(*),
        -- 0.4.76 — the entailed plane, reported rather than filtered away. Every
        -- other count here is asserted-only BY DESIGN; this one is its complement,
        -- so a caller can see whether the reasoner has ever run over this graph
        -- without borrowing an instrument it does not have.
        'inferred',        (SELECT count(*) FROM pgrdf._pgrdf_quads qi
                             WHERE qi.graph_id = v_g AND qi.is_inferred),
        'groundTriples',   count(*) FILTER (WHERE s.term_type <> 2 AND o.term_type <> 2),
        'bnodeTriples',    count(*) FILTER (WHERE s.term_type = 2 OR o.term_type = 2),
        'distinctBnodes',  (SELECT count(DISTINCT d) FROM (
                              SELECT q2.subject_id d FROM pgrdf._pgrdf_quads q2
                                JOIN pgrdf._pgrdf_dictionary s2 ON s2.id = q2.subject_id
                               WHERE q2.graph_id = v_g AND NOT q2.is_inferred AND s2.term_type = 2
                              UNION
                              SELECT q3.object_id FROM pgrdf._pgrdf_quads q3
                                JOIN pgrdf._pgrdf_dictionary o3 ON o3.id = q3.object_id
                               WHERE q3.graph_id = v_g AND NOT q3.is_inferred AND o3.term_type = 2) u),
        'copyDigest',       ckp._surface_digest(v_g),
        'structuralDigest', ckp._structural_digest(v_g),
        -- 0.4.68 — COUNTS NAME THEIR METHOD (F3: two shape counts disagreed in
        -- the same instant because neither named its method; this verb shipped
        -- a third). Measured on the founding graphs, three methods, three
        -- numbers: declared vocabulary properties 80/33/17 (the fleet's
        -- arithmetic), asserted property shapes 107/44/10, sh:path rows with
        -- inferred = a fourth. All counts here are ASSERTED-ONLY and distinct.
        'nodeshapes', (SELECT count(DISTINCT q4.subject_id) FROM pgrdf._pgrdf_quads q4
           JOIN pgrdf._pgrdf_dictionary p4 ON p4.id = q4.predicate_id
           JOIN pgrdf._pgrdf_dictionary o4 ON o4.id = q4.object_id
          WHERE q4.graph_id = v_g AND NOT q4.is_inferred
            AND p4.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
            AND o4.lexical_value = 'http://www.w3.org/ns/shacl#NodeShape'),
        'propertyShapes', (SELECT count(DISTINCT q5.subject_id) FROM pgrdf._pgrdf_quads q5
           JOIN pgrdf._pgrdf_dictionary p5 ON p5.id = q5.predicate_id
          WHERE q5.graph_id = v_g AND NOT q5.is_inferred
            AND p5.lexical_value = 'http://www.w3.org/ns/shacl#path'),
        'declaredProperties', (SELECT count(DISTINCT q6.subject_id) FROM pgrdf._pgrdf_quads q6
           JOIN pgrdf._pgrdf_dictionary p6 ON p6.id = q6.predicate_id
           JOIN pgrdf._pgrdf_dictionary o6 ON o6.id = q6.object_id
          WHERE q6.graph_id = v_g AND NOT q6.is_inferred
            AND p6.lexical_value = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type'
            AND o6.lexical_value IN ('http://www.w3.org/2002/07/owl#DatatypeProperty',
                                     'http://www.w3.org/2002/07/owl#ObjectProperty',
                                     'http://www.w3.org/2002/07/owl#AnnotationProperty',
                                     'http://www.w3.org/1999/02/22-rdf-syntax-ns#Property')))
      FROM pgrdf._pgrdf_quads q
      JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id
      JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
      WHERE q.graph_id = v_g AND NOT q.is_inferred);
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'graphs', v_rows,
    'planes', 'FILE digests pin published bytes (verify with shasum against the sidecar). copyDigest pins THIS store''s bytes and moves on every reload — in-store drift detection only, never cross-bench identity. structuralDigest survives reload (first-degree blank-node signatures, the fleet algorithm) — what a third party recomputes from the published modules. Counts are the blank-node-immune instrument and NAME THEIR METHOD: nodeshapes (asserted sh:NodeShape typing; 42 = 27 core + 11 wave + 4 lexicon fully adopted) · declaredProperties (asserted owl/rdf property declarations; 130 = 80 + 33 + 17) · propertyShapes (asserted distinct sh:path subjects). asserted counts ASSERTED-ONLY quads; inferred (0.4.76) counts ENTAILED quads — the reasoner''s output for this graph, whole and NOT deduplicated against asserted, so asserted+inferred is the store total. A count without its method is not a number (F3).',
    'inferredNote', 'inferred = 0 on a POPULATED graph is a positive finding, not an absence of data: nothing has ever been derived from those facts. lexicon#Pattern declares that membership is INFERRED from the symptom and never asserted, so a lexicon teaching cannot be earned on a graph whose inferred count is 0.',
    'verdictAsymmetry', 'unequal structural digests PROVE two graphs differ; equal ones are strong evidence of isomorphism and NOT proof (not RDFC-1.0). Never upgrade ISOMORPHIC_LIKELY to identical.');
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
  IF v_type IS NOT NULL AND v_type NOT LIKE '%://%' AND v_type NOT LIKE 'urn:%' THEN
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

CREATE OR REPLACE FUNCTION ckp._type_refusal(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_op     text  := p_prop->>(C||'proposalOp');
  v_detail jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  -- the kernel the change is about, whichever one the caller speaks to
  v_own    text  := COALESCE(substring(p_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/'), p_project);
  v_type   text;
  v_seg    text;
  v_where  text;     -- the graph that declares it
  v_whose  text;
BEGIN
  v_type := CASE v_op WHEN 'add_class' THEN COALESCE(v_detail->>'class', v_detail->>'targetClass', p_prop->>(C||'about'))
                      WHEN 'add_property' THEN v_detail->>'targetClass'
                      WHEN 'set_transition_map' THEN v_detail->>'targetClass' END;
  -- a type that is missing or malformed is refused by ckp._op_to_ttl, with its own words
  IF v_type IS NULL OR v_type !~ '^[A-Za-z][A-Za-z0-9+.-]*:[A-Za-z0-9+.:#/_-]+$' THEN RETURN NULL; END IF;
  v_seg := substring(v_type from '^urn:ckp:([^/:]+)/');
  IF v_seg = v_own THEN RETURN NULL; END IF;

  IF v_seg IS NOT NULL THEN
    v_where := 'urn:ckp:'||v_seg||'/kernel/ck';
    v_whose := format('the project %s. Propose it there', v_seg);
  ELSIF left(v_type, length(C)) = C THEN
    v_where := 'urn:ckp:core';
  ELSE
    SELECT g.iri INTO v_where
      FROM (SELECT 'urn:ckp:core' AS iri UNION SELECT unnest(ckp._adopted_graphs(v_own))
            UNION SELECT x.iri FROM pgrdf._pgrdf_graphs x WHERE x.iri LIKE 'urn:ckp:module:%') g
     WHERE (SELECT COALESCE(j->>'_ask', j->>'boolean') FROM pgrdf.sparql(format(
              'PREFIX sh: <http://www.w3.org/ns/shacl#> PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#> PREFIX owl: <http://www.w3.org/2002/07/owl#>
               ASK WHERE { GRAPH <%1$s> { { ?s sh:targetClass <%2$s> } UNION { <%2$s> a rdfs:Class } UNION { <%2$s> a owl:Class } } }',
              g.iri, v_type)) j LIMIT 1) = 'true'
     ORDER BY g.iri <> 'urn:ckp:core', g.iri LIMIT 1;
  END IF;
  IF v_where IS NULL THEN RETURN NULL; END IF;
  v_whose := COALESCE(v_whose, CASE v_where
    WHEN 'urn:ckp:core' THEN 'the law every project shares, and changes with a release of it'
    ELSE format('the module %s, and changes in that module', v_where) END);
  RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'type_declared_elsewhere',
    'type', v_type, 'declaredIn', v_where,
    'hint', format('%s belongs to %s. For something of your own, make your own type: urn:ckp:%s/type/%s',
                   v_type, v_whose, v_own, regexp_replace(v_type, '^.*[/#:]', '')));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.concept_match(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_term   text := p_payload->>'term';
  v_proj   text := ckp._project();
  v_limit  int  := LEAST(GREATEST(COALESCE((p_payload->>'limit')::int, 10), 1), 100);
  v_term_esc text;
  v_plan   jsonb;
  v_stmt   text;
  v_rows   jsonb;
BEGIN
  IF v_term IS NULL OR length(v_term) < 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_term', 'sqlstate', '22023', 'term', v_term);
  END IF;

  -- the GOVERNED query: latest-epoch concept.match plan.
  -- PLAN RESOLUTION = your own first, then the substrate floor. A plan the
  -- calling project registered wins; otherwise fall back to the one seeded at
  -- install, which belongs to no kernel because install runs before any kernel
  -- exists. Reading ONLY the floor made every project share one kernel's plans;
  -- reading ONLY v_proj made the seeded substrate verbs unreachable for
  -- everyone (smoke-s4 s32). Both halves are needed until the seed itself stops
  -- naming a kernel.
  SELECT plan INTO v_plan FROM ckp.plans
   WHERE kernel IN (v_proj, 'pgck') AND verb = 'concept.match'
   ORDER BY (kernel = v_proj) DESC, epoch DESC LIMIT 1;

  IF v_plan IS NOT NULL AND v_plan->>'kind' = 'sparql' THEN
    -- BIND (not reject): escape the term for the SPARQL string literal so any term is contained —
    -- an injection-shaped term becomes a literal that matches nothing (never breaks the query).
    v_term_esc := replace(replace(replace(replace(v_term, '\', '\\'), '"', '\"'), chr(10), '\n'), chr(13), '\r');
    v_stmt := replace(v_plan->>'statement', '$graph$', format('urn:ckp:%s/instances', v_proj));
    v_stmt := replace(v_stmt, '$term$', v_term_esc);
    IF ckp._query_refusal(v_stmt) IS NOT NULL THEN RETURN ckp._query_refusal(v_stmt); END IF;
    -- run + RANK in pgCK (exact > prefix > contains; the governed query supplies the matches).
    SELECT jsonb_agg(jsonb_build_object('id', id, 'label', lbl, 'rank', rnk) ORDER BY rnk, lbl)
      INTO v_rows
    FROM (
      SELECT j->>'id' AS id, j->>'label' AS lbl,
        CASE WHEN lower(j->>'label') = lower(v_term)         THEN 1
             WHEN lower(j->>'label') LIKE lower(v_term)||'%' THEN 2
             ELSE 3 END AS rnk
      FROM pgrdf.sparql(v_stmt) j
      LIMIT v_limit
    ) t;
    RETURN jsonb_build_object('ok', true, 'term', v_term, 'governed', true,
                              'count', COALESCE(jsonb_array_length(v_rows), 0),
                              'candidates', COALESCE(v_rows, '[]'::jsonb));
  END IF;

  -- fallback: the legacy in-table label search (no governed plan present).
  SELECT jsonb_agg(jsonb_build_object('id', id, 'label', lbl, 'rank', rnk) ORDER BY rnk, lbl)
  INTO v_rows FROM (
    SELECT id, lbl,
      CASE WHEN lower(lbl) = lower(v_term)         THEN 1
           WHEN lower(lbl) LIKE lower(v_term)||'%' THEN 2
           ELSE 3 END AS rnk
    FROM (
      SELECT id, COALESCE(body->>'rdfs:label',
                          body->>'urn:ckp:board/title',
                          body->>'title') AS lbl
      FROM ckp.instances
    ) s
    WHERE lbl ILIKE '%'||v_term||'%'
    ORDER BY rnk
    LIMIT v_limit
  ) t;
  RETURN jsonb_build_object('ok', true, 'term', v_term, 'governed', false,
                            'count', COALESCE(jsonb_array_length(v_rows), 0),
                            'candidates', COALESCE(v_rows, '[]'::jsonb));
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

  v_local := regexp_replace(v_type, '^.*[/#]', '');
  v_ns    := regexp_replace(v_type, '[^/#]*$', '');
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
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.storage()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT ckp._storage(true) $function$
;

CREATE OR REPLACE FUNCTION ckp._storage(p_per_kernel boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET join_collapse_limit TO '8'
 SET from_collapse_limit TO '8'
AS $function$
DECLARE v_fresh jsonb; v_orph int; v_scratch int; v_graphs int; v_perk jsonb;
BEGIN
  IF to_regprocedure('pgrdf.graph_inventory()') IS NULL THEN
    RETURN jsonb_build_object(
      'available', false,
      'note', 'pgrdf.graph_inventory() is absent — this engine predates v0.6.34. Storage is UNREPORTED, which is a state, not a fault.');
  END IF;

  SELECT count(*) INTO v_orph FROM pgrdf.orphan_partitions();

  -- 0.4.103 (C-12) — STORAGE IS REPORTED PER KERNEL, so a busy kernel is
  -- distinguishable from a bad one. The data was always attributable — every
  -- kernel-owned graph is prefixed urn:ckp:<kernel>/ — the gap was a report,
  -- not a mechanism. Graphs with no kernel prefix (core, modules, the empty
  -- default, validation scratch) land in the 'substrate' bucket BY NAME, never
  -- silently in somebody's column: mis-attributing shared weight to a kernel
  -- would manufacture exactly the busy-vs-bad confusion this closes. Bytes are
  -- the engine's per-graph partitions where present (pg_total_relation_size of
  -- _pgrdf_quads_g<id>), and absence of a partition is 0, not an error.
  --
  -- 0.6.0 — the inventory is read once. It counts every graph, so it is most of what this costs.
  WITH inv AS MATERIALIZED (SELECT * FROM pgrdf.graph_inventory())
  SELECT (SELECT jsonb_object_agg(m, c) FROM (SELECT COALESCE(materialization,'unknown') m, count(*) c FROM inv GROUP BY 1) s),
         (SELECT count(*) FROM inv),
         (SELECT count(*) FROM inv WHERE iri LIKE 'urn:ckp:validate-scratch%'),
         CASE WHEN p_per_kernel THEN
         (SELECT jsonb_object_agg(k, jsonb_build_object('graphs', gs, 'asserted', a, 'bytes', b))
            FROM (SELECT COALESCE(substring(g.iri from '^urn:ckp:([a-z0-9-]+)/'), 'substrate') k,
                         count(*) gs,
                         COALESCE(sum(inv.asserted),0) a,
                         COALESCE(sum(pg_total_relation_size(p.oid)),0) b
                    FROM pgrdf._pgrdf_graphs g
                    LEFT JOIN inv ON inv.iri = g.iri
                    LEFT JOIN pg_class p ON p.relnamespace = 'pgrdf'::regnamespace AND p.relname = '_pgrdf_quads_g'||g.graph_id
                   GROUP BY 1) t) END
    INTO v_fresh, v_graphs, v_scratch, v_perk;

  RETURN jsonb_build_object(
    'available', true,
    'bytes', pg_database_size(current_database()),
    'pretty', pg_size_pretty(pg_database_size(current_database())),
    'graphs', COALESCE(v_graphs,0),
    'materialization', COALESCE(v_fresh,'{}'::jsonb),
    'orphanPartitions', v_orph,
    'scratchGraphs', v_scratch,
    'note', 'materialization states are pgRDF''s vocabulary, adopted rather than re-minted: '
            '`never` and `unknown` are STATES, only `stale` is a warning, and orphanPartitions '
            'warns only when non-zero. scratchGraphs counts validation leftovers — if that '
            'number grows without validations being run, a schedule is leaking, not a user.'
            || CASE WHEN p_per_kernel THEN '' ELSE ' {"perKernel": true} adds what each kernel takes.' END)
    || CASE WHEN p_per_kernel THEN jsonb_build_object('perKernel', COALESCE(v_perk,'{}'::jsonb)) ELSE '{}'::jsonb END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._roster(p_names boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_names THEN r
              ELSE jsonb_build_object('counts', (SELECT jsonb_object_agg(key, jsonb_array_length(value)) FROM jsonb_each(r) WHERE jsonb_typeof(value) = 'array'),
                                      'note', 'the names are left out, as asked') END
    FROM ckp.roster() r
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
  v_act_src  := ckp._surface_digest(pgrdf.add_graph(v_kiri));

  SELECT count(*) INTO v_kquads
    FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } }', v_kiri));
  SELECT count(*) INTO v_shapes
    FROM pgrdf.sparql(format('PREFIX sh:<http://www.w3.org/ns/shacl#> SELECT ?s WHERE { GRAPH <%s> { ?s a sh:NodeShape } }',
                             (SELECT iri FROM pgrdf._pgrdf_graphs WHERE graph_id = v_comp)));

  v_known := v_law IS NOT NULL AND v_pin_src IS NOT NULL;

  -- Every adopted module: present, non-empty and as adopted, or named.
  FOREACH v_iri IN ARRAY ckp._adopted_graphs(v_proj) LOOP
    SELECT count(*) INTO v_n
      FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } }', v_iri));
    v_mods := v_mods || jsonb_build_array(jsonb_build_object('iri', v_iri, 'quads', v_n, 'present', v_n > 0));
    IF v_n = 0 THEN
      v_find := v_find || jsonb_build_array('adopted module is ABSENT or EMPTY: '||v_iri);
      CONTINUE;
    END IF;
    v_pin := (SELECT p.structural_digest FROM ckp.adoption_pins p WHERE p.graph_iri = v_iri);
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

CREATE OR REPLACE FUNCTION ckp._dispatch_safe(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_out jsonb;
BEGIN
  v_out := ckp.dispatch(p_verb, p_payload);
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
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
    RETURN jsonb_build_object(
      'ok',      false,
      'refused', true,
      'verb',    p_verb,
      'sqlstate', SQLSTATE,
      'error',   SQLERRM
    ) || jsonb_strip_nulls(jsonb_build_object('hint', ckp._raised_hint(SQLERRM)));
END;
$function$;

CREATE OR REPLACE FUNCTION ckp.orbit_drain(p_max integer DEFAULT 4)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  r record; v_res jsonb; v_done int := 0; v_failed int := 0; v_report jsonb := '[]'::jsonb;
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
      v_res := ckp.score_tick(r.kernel);
      IF (v_res->>'ok')::boolean IS TRUE THEN
        UPDATE ckp.orbit_job SET state='done', done_at=now(), attempt_count=attempt_count+1 WHERE id = r.id;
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

CREATE OR REPLACE FUNCTION ckp.orbit_tick()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE v_q int; v_d jsonb; v_prev text := current_setting('ckp.requester', true);
BEGIN
  -- The bgworker's one call per tick: detect crossings, drain fairly. The
  -- tick names its service identity (0.4.64) for the seals the DRAFT-only
  -- work produces, and restores whatever the session carried.
  IF COALESCE(NULLIF(trim(v_prev), ''), '') = '' THEN
    PERFORM set_config('ckp.requester', 'svc:orbit-tick', true);
  END IF;
  v_q := ckp.orbit_enqueue();
  v_d := ckp.orbit_drain(4);
  PERFORM set_config('ckp.requester', COALESCE(v_prev, ''), true);
  RETURN jsonb_build_object('enqueued', v_q) || v_d;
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
    -- 0.4.90 (Q-2 + Q-3). registryDigest is sha256 over the ORDERED
    -- code set, so a client caches on the digest and re-reads only when the set
    -- actually moves. plane rides per row and is NULL where the classification
    -- would be a guess (see the registry table comment).
    -- NOTE: jsonb_strip_nulls is deliberately NOT applied to plane — a stripped
    -- key and an explicit null are different answers, and "we did not classify
    -- this one" must survive the wire. Only `teaches` is stripped when absent.
    res := jsonb_build_object('ok', true,
      'count', (SELECT count(*) FROM ckp.refusal_registry),
      'registryDigest', (SELECT encode(digest(string_agg(code, E'\n' ORDER BY code), 'sha256'), 'hex')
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
      'note', 'an ok:false whose error is not in this set is fault-shaped, not a refusal. '
              'plane:null means the classification would be a guess — 22023 and 42704 each '
              'carry codes of both planes; cache on registryDigest, not on count.');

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
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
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
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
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
        v_ens := regexp_replace(v_etype, '[^/#]*$', '');    -- the declared class's namespace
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
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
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
        v_mns := regexp_replace(v_mtype, '[^/#]*$', '');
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
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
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
    'affordances', 'authority.mine', 'concept.match', 'decision.recall', 'instance.explain', 'instance.get',
    'instance.query', 'instance.reach', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.refusals', 'surface.typecheck',
    'surface.unshaped', 'wave.signals', 'wave.status']), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp.dispatch(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET jit TO 'off'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
BEGIN
  IF NOT ckp._only_looks(p_verb) THEN PERFORM ckp._store_first(); END IF;
  RETURN ckp._refusal_envelope(COALESCE(ckp._enter(p_verb), ckp._dispatch_route(p_verb, p_payload)));
END;
$function$;

CREATE OR REPLACE FUNCTION ckp.explain(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_id     text := ckp._resolve_id(p_payload->>'id');
  v_body   jsonb;
  v_mat    jsonb;
  v_kernel text;
  v_g      bigint;
BEGIN
  SELECT body INTO v_body FROM ckp.instances WHERE id = v_id;
  IF v_body IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704', 'id', v_id);
  END IF;
  -- What the graph of its kernel says about this record, and how much of it was inferred. Until
  -- 0.6.0 this counted every statement of the store, the same number for every record.
  v_kernel := COALESCE(substring(v_body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' FROM '^urn:ckp:([^/]+)/'), ckp._project());
  v_g := pgrdf.graph_id(format('urn:ckp:%s/instances', v_kernel));
  SELECT jsonb_build_object('direct',   count(*) FILTER (WHERE NOT q.is_inferred),
                            'inferred', count(*) FILTER (WHERE q.is_inferred))
    INTO v_mat
    FROM pgrdf._pgrdf_quads q
   WHERE q.graph_id = v_g
     AND q.subject_id IN (SELECT d.id FROM pgrdf._pgrdf_dictionary d
                           WHERE d.term_type = 1
                             AND d.lexical_value IN (v_body->>'@id', format('urn:ckp:%s/inst/%s', v_kernel, ckp._slug(v_id)), 'urn:ckp:instance:'||v_id));
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'materialization', v_mat,
                            'derivation_chain', 'deferred (engine ask #1)');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.materialize_drain_once()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE j record; giri text; wm bigint;
BEGIN
  SELECT concept, scope, formula, epoch INTO j
  FROM ckp.materialize_job ORDER BY enqueued_at LIMIT 1 FOR UPDATE SKIP LOCKED;
  IF NOT FOUND THEN RETURN 0; END IF;
  PERFORM ckp._store_first();
  wm   := ckp._source_watermark(j.scope);
  giri := ckp._epsilon_materialize(j.concept, j.scope, j.formula, j.epoch);
  PERFORM ckp._phenotype_publish(j.concept, giri, j.epoch, wm, now()+interval '1 hour');
  DELETE FROM ckp.materialize_job WHERE concept = j.concept;
  RETURN 1;
END $function$
;

CREATE OR REPLACE FUNCTION ckp.project_instance_label()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N      text := 'urn:ckp:board/';
  RL     text := 'http://www.w3.org/2000/01/rdf-schema#label';
  v_type text := NEW.body->>'type';
  v_id   text := COALESCE(NEW.body->>'@id', 'urn:ckp:instance:'||NEW.id);
  v_lbl  text;
  v_proj text := ckp._project();
  v_g    bigint;
BEGIN
  v_lbl := COALESCE(NEW.body->>RL, NEW.body->>'rdfs:label',
                    NEW.body->>(N||'title'), NEW.body->>'title',
                    NEW.body->>(N||'name'), NEW.body->>'name');
  -- only label-bearing, well-formed instances are projected (Proposals/Votes/Edges have no label).
  IF v_lbl IS NULL OR v_type IS NULL OR v_id !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN NEW;
  END IF;
  BEGIN
    -- DETERMINISTIC HIGH graph id per project (NOT the IRI-variant auto-id, which assigns the lowest
    -- free id and would steal the reserved core(1)/kernel(2) ids if a write lands before ckp.boot — the
    -- s34 fresh-cluster failure). 1.3e9 + hash keeps it clear of every auto-assigned scratch/board id.
    v_g := 1300000000 + (abs(hashtext(format('urn:ckp:%s/instances', v_proj))) % 90000000);
    PERFORM pgrdf.add_graph(v_g, format('urn:ckp:%s/instances', v_proj));
    PERFORM pgrdf.parse_turtle(
      format('<%s> a <%s> ; <%s> %s .', v_id, v_type, RL, ckp._ttl_string(v_lbl)),
      v_g, format('urn:ckp:%s/instances#', v_proj));
  EXCEPTION WHEN OTHERS THEN
    NULL;  -- projection is a search index, never a write-path gate: a failure must not fail the seal.
  END;
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.project_links(p_project text, p_instance_id text, p_body jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_type        text := p_body->>'type';
  v_short_type  text;
  v_board_iri   text := format('urn:ckp:%s/kernel/board', p_project);
  v_board_g     bigint;
  v_scratch_iri text;
  v_scratch_g   bigint;
  v_id          text;
  v_goal_id     text;
  v_kernel      text;
  v_label       text;
  v_subject     text;
  v_ttl         text;
  v_validation  jsonb;
  v_results     jsonb;
  v_added       bigint := 0;
BEGIN
  -- Class detection: only Task and Goal project link triples in v0.1.
  IF v_type ILIKE '%/Task' OR v_type = 'ckp:Task' THEN
    v_short_type := 'Task';
  ELSIF v_type ILIKE '%/Goal' OR v_type = 'ckp:Goal' THEN
    v_short_type := 'Goal';
  ELSE
    RETURN 0;
  END IF;

  -- Build the Turtle that represents this instance's link triples.
  IF v_short_type = 'Task' THEN
    v_id      := p_body->>'urn:ckp:board/task_id';
    v_goal_id := p_body->>'urn:ckp:board/part_of_goal';
    v_kernel  := p_body->>'urn:ckp:board/target_kernel';

    -- Bodies missing any required link field reach the SHACL gate below
    -- with an empty/partial scratch graph — the gate catches them and
    -- rolls back the seal. That keeps the rejection path single-sourced.
    v_subject := 'ckp://Task#' || ckp.urn_normalise(COALESCE(v_id, p_instance_id));

    v_ttl := format(
      '@prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> . '
      || '<%s> a ckp:Task',
      v_subject);

    IF v_goal_id IS NOT NULL THEN
      v_ttl := v_ttl || format(
        ' ; ckp:part_of_goal <ckp://Goal#%s>',
        ckp.urn_normalise(v_goal_id));
    END IF;
    IF v_kernel IS NOT NULL THEN
      v_ttl := v_ttl || format(
        ' ; ckp:target_kernel <ckp://Kernel#%s>',
        ckp.urn_normalise(v_kernel));
    END IF;
    v_ttl := v_ttl || ' .';

  ELSIF v_short_type = 'Goal' THEN
    v_id    := p_body->>'urn:ckp:board/goal_id';
    v_label := p_body->>'urn:ckp:board/title';

    v_subject := 'ckp://Goal#' || ckp.urn_normalise(COALESCE(v_id, p_instance_id));

    v_ttl := format(
      '@prefix ckp:  <https://conceptkernel.org/ontology/v3.11/core#> . '
      || '@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . '
      || '<%s> a ckp:Goal',
      v_subject);

    IF v_label IS NOT NULL THEN
      v_ttl := v_ttl || format(
        ' ; rdfs:label %s',
        ckp._ttl_string(v_label));
    END IF;
    v_ttl := v_ttl || ' .';
  END IF;

  -- CKB-4 pre-flight: refuse to validate if the project board's shapes
  -- are missing (stale /ontology/ mount, project never imported the
  -- modules, etc.). shapes_self_test RAISES on missing shape — propagate.
  PERFORM ckp.shapes_self_test(p_project);

  -- Project into a private scratch graph so the gate decides whether the
  -- triples ever land in the board. add_graph is get-or-create; clear
  -- before parse so a duplicate seal (same id) doesn't pollute.
  v_board_g     := pgrdf.add_graph(v_board_iri);
  v_scratch_iri := format('urn:ckp:%s/seal-scratch/%s', p_project, p_instance_id);
  v_scratch_g   := pgrdf.add_graph(v_scratch_iri);
  PERFORM pgrdf.clear_graph(v_scratch_g);
  PERFORM pgrdf.parse_turtle(v_ttl, v_scratch_g, 'urn:ckp:projection#');

  -- SHACL gate — against the COMPOSED SURFACE, the same law ckp.seal reads.
  -- 0.4.82: this validated against the BOARD graph, which nothing seeds since
  -- the board vocabulary retired from CORE (0.4.51) — get-or-create minted it
  -- empty, and pgRDF 0.6.34's vacuity refusal exposed the path (pgRDF#134,
  -- resolved as ours; the refusal was correct). The composed surface is the one
  -- law (F10). KNOWN RESIDUE, deliberately not fixed in this release: the link
  -- TTL above types core#Task/core#Goal — IRIs no surface declares — so this
  -- gate selects ZERO focus nodes and passes silently; the SEAL gate remains
  -- the real law (a board-declaring project's Task is judged there, M4 =
  -- board/shape/Task, measured). The projection namespace mismatch is
  -- tests/v312-tdd case 16's RED and the next train's fix; changing projection
  -- semantics mid-release would break what bundles rely on.
  v_validation := pgrdf.validate(v_scratch_g, ckp._composed_shapes(p_project));

  IF NOT (v_validation->>'conforms')::boolean THEN
    v_results := v_validation->'results';
    PERFORM pgrdf.drop_graph(v_scratch_g);
    RAISE EXCEPTION 'ckp.seal: SHACL gate rejected % % — % violation(s); first: %',
      v_short_type,
      p_instance_id,
      jsonb_array_length(v_results),
      v_results->0->>'sourceConstraintComponent';
  END IF;

  -- Validation passed: commit the same Turtle into the board graph and
  -- discard the scratch.
  v_added := pgrdf.parse_turtle(v_ttl, v_board_g, 'urn:ckp:projection#');
  PERFORM pgrdf.drop_graph(v_scratch_g);

  RETURN v_added::int;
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
  FOR v_g IN SELECT 'urn:ckp:core' UNION SELECT 'urn:ckp:'||p_project||'/kernel/ck' UNION SELECT unnest(ckp._adopted_graphs(p_project)) LOOP
    IF (SELECT COALESCE(j->>'_ask', j->>'boolean') FROM pgrdf.sparql(format(
          'PREFIX ckp: <https://conceptkernel.org/ontology/v3.11/core#> ASK WHERE { GRAPH <%s> { <%s> ckp:sharedRecords true } }',
          v_g, p_type)) j LIMIT 1) = 'true' THEN RETURN true; END IF;
  END LOOP;
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.arrive(p_sub text, p_kind text, p_person text, p_kernel text, p_repository text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET jit TO 'off'
 SET plan_cache_mode TO 'force_custom_plan'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  C          text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_known    text;
  v_conflict jsonb;
  v_created  boolean := false;
  v_error    text;
  v_res      jsonb;
  v_me       text := ckp._identity(p_sub);
  v_session  text := 'urn:ckp:participant:'||p_sub;
BEGIN
  IF p_kernel IS NOT NULL AND p_repository IS NOT NULL THEN
    SELECT a.repository INTO v_known FROM ckp.arrivals a
     WHERE a.kernel = p_kernel AND a.repository IS NOT NULL AND a.conflict IS NULL
     ORDER BY a.first_seen LIMIT 1;
    IF v_known <> p_repository THEN
      v_conflict := jsonb_build_object('repository', v_known, 'use', ckp._slug(p_repository));
    END IF;
  END IF;

  -- All sessions of a workspace share its row. One that uses a taken name gets its own, under
  -- the full name with the "_", which no identity has.
  INSERT INTO ckp.arrivals AS a (participant, kind, person, kernel, repository, conflict)
  VALUES (CASE WHEN v_conflict IS NOT NULL AND v_me <> p_sub THEN v_session ELSE ckp._participant(v_me) END,
          p_kind, ckp._participant(p_person), p_kernel, p_repository, v_conflict)
  ON CONFLICT (participant) DO UPDATE SET
    kind = EXCLUDED.kind, person = EXCLUDED.person, kernel = EXCLUDED.kernel,
    repository = COALESCE(EXCLUDED.repository, a.repository), conflict = EXCLUDED.conflict,
    created = false, error = NULL, last_seen = now();
  IF v_conflict IS NULL AND v_me <> p_sub THEN
    DELETE FROM ckp.arrivals WHERE participant = v_session;
    IF p_kind = 'bot' AND p_kernel IS NOT NULL THEN   -- 0.5.8
      INSERT INTO ckp.chats (chat, workspace, session, person)
      VALUES (p_sub, p_kernel, substring(p_sub from length(v_me) + 2), ckp._participant(p_person))
      ON CONFLICT (chat) DO UPDATE SET workspace = EXCLUDED.workspace, person = EXCLUDED.person, last_seen = now();
    END IF;
  END IF;

  IF p_kind = 'bot' AND p_kernel IS NOT NULL AND v_conflict IS NULL
     AND NOT EXISTS (SELECT 1 FROM ckp.instances
                      WHERE body->>'@id' = 'urn:ckp:'||p_kernel||'/kernel' AND body->>'type' = C||'Kernel') THEN
    BEGIN
      PERFORM ckp._store_first();
      PERFORM set_config('ckp.requester', v_me, true);
      PERFORM set_config('ckp.connection', p_sub, true);
      PERFORM set_config('ckp.project', p_kernel, true);
      IF pgrdf.graph_id('urn:ckp:'||p_kernel||'/kernel/ck') IS NOT NULL
         AND EXISTS (SELECT 1 FROM pgrdf.sparql(format(
               'SELECT ?s WHERE { GRAPH <urn:ckp:%s/kernel/ck> { ?s ?p ?o } } LIMIT 1', p_kernel))) THEN
        -- Germination clears this graph. Someone filled it from inside the database, so
        -- replacing it is their decision, not a side effect of connecting.
        v_error := format('kernel graph %s already holds data that was loaded directly into the database. Germinate it explicitly with kernel.germinate to replace that data.', p_kernel);
      ELSE
        v_res := ckp.germinate_kernel(p_kernel, p_kernel, NULL, 'bot');
        v_created := COALESCE((v_res->>'ok')::boolean, false);
        IF NOT v_created THEN v_error := v_res->>'error'; END IF;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_created := false;
      v_error := SQLERRM;
      IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
    END;
    UPDATE ckp.arrivals SET created = v_created, error = v_error WHERE participant = ckp._participant(v_me);
  END IF;

  RETURN jsonb_strip_nulls(jsonb_build_object('kind', p_kind, 'kernel', p_kernel,
    'created', v_created, 'conflict', v_conflict, 'error', v_error));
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
    PERFORM ckp.seal(v_pid, v_body);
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

  FOR f IN SELECT jsonb_array_elements(COALESCE(p_payload->'filter', '[]'::jsonb)) LOOP
    v_op := f->>'op'; v_key_in := f->>'key'; v_val := f->>'value';
    IF NOT (v_ops ? v_op) THEN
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

CREATE OR REPLACE FUNCTION ckp.register_delegate_affordance(p_prop jsonb, p_project text, p_epoch integer)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_detail  jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  v_verb    text  := v_detail->>'verb';
  v_name_re text  := '^[a-z][a-z0-9_.]*$';
  v_subj_re text  := '^[A-Za-z0-9_.-]+$';   -- one literal NATS subject: no wildcards, no spaces
  v_in      text  := COALESCE(v_detail->>'inTopic',  'input.kernel.'||p_project||'.action.'||v_verb);
  v_out     text  := COALESCE(v_detail->>'outTopic', 'result.kernel.'||p_project||'.'||v_verb);
BEGIN
  IF v_verb IS NULL OR v_verb !~ v_name_re THEN
    RAISE EXCEPTION 'add_affordance: verb must be a safe dotted name, got %', v_verb; END IF;
  IF ckp._verb_refusal(p_project, v_verb) IS NOT NULL THEN
    RAISE EXCEPTION 'add_affordance: verb_is_built_in — %', v_verb USING ERRCODE = '42501'; END IF;
  IF (v_detail ? 'query') OR (v_detail ? 'formula') THEN
    RAISE EXCEPTION 'add_affordance: a delegate carries no query or formula (delegate_carries_no_query)'; END IF;
  IF v_in !~ v_subj_re OR v_out !~ v_subj_re THEN
    RAISE EXCEPTION 'add_affordance: inTopic/outTopic must each be one literal NATS subject, got % / %', v_in, v_out; END IF;

  -- REGISTER: dispatch resolves the verb to the delegate seam (0A000 + carry).
  INSERT INTO ckp.affordance_registry(kernel, verb, in_topic, out_topic, plane, epoch, delegate)
  VALUES (p_project, v_verb, v_in, v_out, 'instance', p_epoch, true)
  ON CONFLICT (kernel, verb) DO UPDATE SET plane = 'instance', delegate = true, epoch = EXCLUDED.epoch,
    in_topic = EXCLUDED.in_topic, out_topic = EXCLUDED.out_topic, refreshed_at = now();

  -- DECLARE: the same act, the same id form the query registrar and the backfill
  -- use (ckp://Affordance#<kernel>.<verb>), so a harness that resolves the routed
  -- row by @id finds exactly one. A refusal here fails the apply loudly.
  PERFORM ckp._seal_own('aff-'||p_project||'-'||replace(v_verb,'.','-'), jsonb_build_object(
    'type', C||'Affordance',
    '@id',  'ckp://Affordance#'||p_project||'.'||v_verb,
    C||'inTopic',   v_in,
    C||'outTopic',  v_out,
    C||'plane',     'instance',
    C||'delegate',  true,
    C||'derivedBy', format('urn:ckp:%s/materialization/%s', p_project, p_epoch)));

  RETURN v_verb;
END;
$function$;

CREATE OR REPLACE FUNCTION ckp._query_form(p_query text, p_params jsonb DEFAULT '[]'::jsonb)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_value text; v_text text; v_name text;
BEGIN
  FOREACH v_value IN ARRAY ARRAY['1', 'urn:x'] LOOP
    v_text := p_query;
    FOR v_name IN SELECT jsonb_array_elements_text(p_params) LOOP
      v_text := replace(v_text, '$'||v_name||'$', v_value);
    END LOOP;
    BEGIN
      RETURN upper(pgrdf.sparql_parse(v_text)->>'form');
    EXCEPTION WHEN syntax_error THEN NULL;
    END;
  END LOOP;
  RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._query_refusal(p_query text, p_params jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_params jsonb := CASE WHEN jsonb_typeof(p_params) = 'array' THEN p_params ELSE '[]' END; v_form text; v_told text;
BEGIN
  v_form := ckp._query_form(p_query, v_params);
  -- with parameters, a text that cannot be read yet is judged when it runs
  IF v_form IN ('SELECT', 'ASK') OR (v_form IS NULL AND v_params <> '[]') THEN RETURN NULL; END IF;
  IF v_form IS NULL THEN
    BEGIN PERFORM pgrdf.sparql_parse(p_query); EXCEPTION WHEN OTHERS THEN v_told := SQLERRM; END;
  END IF;
  RETURN jsonb_build_object('ok', false, 'refused', true, 'error', 'not_a_question', 'sqlstate', '22023', 'form', v_form,
    'hint', CASE WHEN v_form IS NULL THEN 'this is not SPARQL that can be read: '||COALESCE(v_told, 'no text')
                 ELSE 'a registered query is a SELECT or an ASK, this is '||v_form END);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._verb_refusal(p_kernel text, p_verb text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'error', 'verb_is_built_in', 'sqlstate', '42501', 'verb', p_verb)
    FROM ckp.affordance_registry r
   WHERE r.kernel = 'pgck' AND r.verb = p_verb AND r.plane IN ('instance', 'governance') AND NOT COALESCE(r.delegate, false)
     AND (p_kernel = 'pgck' OR r.plane = 'governance' OR p_verb = 'kernel.germinate')
$function$
;

CREATE OR REPLACE FUNCTION ckp.register_query_affordance(p_prop jsonb, p_project text, p_epoch integer)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_detail  jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  v_verb    text  := v_detail->>'verb';
  v_query   text  := v_detail->>'query';
  v_params  jsonb := COALESCE(v_detail->'params', '[]'::jsonb);
  v_name_re text  := '^[a-z][a-z0-9_.]*$';   -- verb + param NAME gate (lowercase dotted ids)
  v_p       text;
BEGIN
  IF v_verb IS NULL OR v_verb !~ v_name_re THEN
    RAISE EXCEPTION 'add_affordance: verb must be a safe dotted name, got %', v_verb; END IF;
  IF v_query IS NULL OR length(btrim(v_query)) < 1 THEN
    RAISE EXCEPTION 'add_affordance: query text required'; END IF;
  IF jsonb_typeof(v_params) <> 'array' THEN
    RAISE EXCEPTION 'add_affordance: params must be a JSON array of names'; END IF;
  FOR v_p IN SELECT jsonb_array_elements_text(v_params) LOOP
    IF v_p !~ v_name_re THEN RAISE EXCEPTION 'add_affordance: unsafe param name %', v_p; END IF;
  END LOOP;
  IF ckp._verb_refusal(p_project, v_verb) IS NOT NULL THEN
    RAISE EXCEPTION 'add_affordance: verb_is_built_in — %', v_verb USING ERRCODE = '42501'; END IF;
  IF ckp._query_refusal(v_query, v_params) IS NOT NULL THEN
    RAISE EXCEPTION 'add_affordance: not_a_question — %', ckp._query_refusal(v_query, v_params)->>'hint' USING ERRCODE = '22023'; END IF;

  -- COMPILE: the sealed query becomes the plan for (kernel, verb, epoch). §5.3 made real.
  INSERT INTO ckp.plans(kernel, verb, epoch, plan)
  VALUES (p_project, v_verb, p_epoch,
          jsonb_build_object('kind', 'sparql', 'statement', v_query, 'params', v_params))
  ON CONFLICT (kernel, verb, epoch) DO UPDATE SET plan = EXCLUDED.plan, compiled_at = now();

  -- REGISTER: dispatch resolves the verb via plane='query'.
  -- out_topic DECLARES where the caller will receive the result. It was left
  -- NULL on every row (0 of 30 measured), so a subscriber had no way to know
  -- what to listen to. This is not a new channel: src/nats_client.rs already
  -- publishes replies to result.kernel.<kernel>.<verb>. Registration now
  -- states the truth the transport already implements.
  INSERT INTO ckp.affordance_registry(kernel, verb, in_topic, out_topic, plane, epoch)
  VALUES (p_project, v_verb, 'input.kernel.'||p_project||'.action.'||v_verb,
          'result.kernel.'||p_project||'.'||v_verb, 'query', p_epoch)
  ON CONFLICT (kernel, verb) DO UPDATE SET plane = 'query', epoch = EXCLUDED.epoch,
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

CREATE OR REPLACE FUNCTION ckp.registry_lookup(p_kernel text, p_verb text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  -- EMPTY MEANS NONE. A kernel is authorized for the verbs its OWN registry
  -- rows name. It is never authorized for another kernel's, and never for
  -- EVERYTHING on the grounds that it has none -- degrading an empty surface
  -- to the full surface is fail-open authorization (d-28-sah-1). All 26 seeded
  -- rows name kernel pgCK, so every other workspace resolves to zero rows,
  -- which is a true answer meaning none.
  --
  -- ONE bootstrap exception, the narrowest that still permits creation: a
  -- kernel that does not exist yet cannot own a registry row, so without this
  -- no kernel could ever be created through the door. kernel.germinate is the
  -- only verb reachable with no surface -- it refuses anonymous callers and
  -- stamps ownedBy from the verified connection, so reaching it proves an
  -- identity rather than bypassing one. 0.6.0: it is found below, as a row of
  -- `pgck` like every built-in verb. Any kernel's row of that name counted before.
  -- YOUR OWN FIRST, THEN THE SUBSTRATE FLOOR. A row this kernel registered wins;
  -- otherwise the row seeded at install, which belongs to no kernel because
  -- install runs before any kernel exists. Resolving ONLY the floor made every
  -- kernel share one name's surface; resolving ONLY the caller made the seeded
  -- verbs unreachable for everyone. Empty still means NONE -- it is now a real
  -- answer about this kernel rather than a lookup under someone else's name.
  SELECT to_jsonb(r) FROM ckp.affordance_registry r
  WHERE r.verb = p_verb
    AND r.kernel IN (p_kernel, 'pgck')
  ORDER BY (r.kernel = p_kernel) DESC
  LIMIT 1;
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
      SELECT ?a ?it ?ot ?is ?pl ?ep ?dg WHERE {
        GRAPH ?g {
          ?a a ckp:Affordance ; ckp:inTopic ?it .
          OPTIONAL { ?a ckp:outTopic ?ot }
          OPTIONAL { ?a ckp:inShape  ?is }
          OPTIONAL { ?a ckp:plane    ?pl }
          OPTIONAL { ?a ckp:epoch    ?ep }
          OPTIONAL { ?a ckp:delegate ?dg }
        } }
    $q$) AS j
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

CREATE OR REPLACE FUNCTION ckp.run_query_affordance(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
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
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE);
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
          RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'ckp.seal: not_your_record — '||(v_no->>'hint'); END IF;
        v_project := COALESCE(ckp._record_kernel(v_old), v_project);
      END IF;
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
       WHERE a.body->>'@id' = p_body->>'https://conceptkernel.org/ontology/v3.11/core#supersedes'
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
          COALESCE(ckp._report_summary(jsonb_build_object('conforms','false','violations',v_viol)), v_viol::text);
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
  IF v_type = N||'Supersession'
     OR (v_type = N||'Adoption' AND p_body->>(N||'intoProject') = 'urn:ckp:project:'||v_project
         AND EXISTS (SELECT 1 FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <%s> { ?s ?p ?o } } LIMIT 1',
                                                       p_body->>(N||'adopts'))))) THEN
    PERFORM ckp._composed_shapes(v_project);
  END IF;

  RETURN v_sha;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.transition(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  N        text := 'urn:ckp:board/';
  v_id     text := p_payload->>'id';
  v_to     text := p_payload->>'to_state';
  v_state_re text := '^[A-Za-z][A-Za-z0-9_-]*$';
  v_body   jsonb; v_from text; v_type text; v_allowed jsonb; v_has_map boolean; v_src text; v_law text;
BEGIN
  IF v_to IS NULL OR v_to !~ v_state_re THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_to_state', 'sqlstate', '22023', 'to_state', v_to);
  END IF;
  SELECT body INTO v_body FROM ckp.instances WHERE id = v_id;
  IF v_body IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704', 'id', v_id);
  END IF;
  IF ckp._record_refusal(v_id, v_body, ckp._me()) IS NOT NULL THEN
    RETURN ckp._record_refusal(v_id, v_body, ckp._me()); END IF;
  v_type := v_body->>'type';
  v_from := COALESCE(v_body->>(N||'lifecycle_state'), v_body->>'state', v_body->>(C||'lifecycle_state'), 'planned');

  -- T3 (v0.4.20, pgCK#7): does the instance's TYPE carry a sealed transition map?
  -- 0.6.0 — in the rules of the kernel the record was made in: the law, its own and what it adopted.
  -- Any graph of the store counted before, so another kernel could say how these records change.
  v_law := pgrdf.graph_iri(ckp._composed_shapes(COALESCE(substring(v_body->>(C||'producedBy') FROM '^urn:ckp:([^/]+)/'), ckp._project())));
  v_has_map := (ckp._is_iri(v_type) AND EXISTS (
    SELECT 1 FROM pgrdf.sparql(format($q$
      PREFIX ckp: <%s>
      SELECT ?t WHERE { GRAPH <%s> { <%s> ckp:allowsTransition ?t } } LIMIT 1
    $q$, C, v_law, v_type)) j));

  IF v_has_map THEN
    -- the type's sealed map governs. from must be a safe state to bind.
    v_src := 'kernel';
    IF v_from !~ v_state_re OR NOT EXISTS (
      SELECT 1 FROM pgrdf.sparql(format($q$
        PREFIX ckp: <%s>
        SELECT ?t WHERE { GRAPH <%s> {
          <%s> ckp:allowsTransition ?t . ?t ckp:fromState "%s" ; ckp:toState "%s" } }
      $q$, C, v_law, v_type, v_from, v_to)) j) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_transition', 'sqlstate', '55000',
                                'from', v_from, 'to', v_to, 'source', v_src);
    END IF;
  ELSE
    -- fallback: the global config map (back-compat).
    v_src := 'config';
    v_allowed := (SELECT v::jsonb FROM ckp.config WHERE k='transition_map')->v_from;
    IF v_allowed IS NULL OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_allowed) e WHERE e = v_to) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'invalid_transition', 'sqlstate', '55000',
                                'from', v_from, 'to', v_to, 'allowed', v_allowed, 'source', v_src);
    END IF;
  END IF;

  v_body := v_body || jsonb_build_object(N||'lifecycle_state', v_to, 'state', v_to);
  -- 0.4.57 — THE RE-SEAL IS JUDGED BY THE KERNEL THAT PRODUCED THE FACT, never
  -- by the ambient session project. This sealed under _project(), so an
  -- instance produced by demo, transitioned from a session whose GUC named a
  -- different kernel, was re-validated against a FOREIGN surface — an M2
  -- violation (jurisdiction: whose meaning governs it). Invisible while the
  -- type gate was fleet-wide; the moment the gate was scoped (0.4.51), s56
  -- refused exactly this, which is that test doing its job one layer deeper
  -- than it was written for. The map lookup above was already
  -- project-independent; the re-seal now follows the same rule: derive the
  -- project from the substrate-stamped producedBy (unforgeable), fall back to
  -- the session only for pre-stamp rows.
  DECLARE
    v_pb   text := v_body->>(C||'producedBy');
    v_proj text;
  BEGIN
    IF v_pb IS NOT NULL AND v_pb ~ '^urn:ckp:.+/kernel/ck$' THEN
      v_proj := regexp_replace(v_pb, '^urn:ckp:(.+)/kernel/ck$', '\1');
      PERFORM set_config('ckp.project', v_proj, true);
    END IF;
    PERFORM ckp.seal(v_id, v_body);
  END;
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'from', v_from, 'to', v_to,
                            'source', v_src, 'verified', ckp.verify(v_id)) || ckp._stamped(v_id);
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
  -- The scratch graph is allocated BY IRI, never computed as
  -- 1000000000 + pg_backend_pid(). That arithmetic lands inside the very band
  -- pgrdf allocates data graphs from: on the bench 59 live graphs sat at
  -- offsets 112..1637 -- ordinary container pids -- with the core ontology
  -- itself at 1000000221. A backend that drew a colliding pid aimed
  -- clear_graph at real data, and every seal in that session refused with a
  -- shape error that had nothing to do with the payload. Only pgrdf's
  -- "bound to a different IRI" check stood between this and deleting core.
  -- add_graph(iri) is idempotent and returns the id, so the scratch stays
  -- one-per-backend and can never alias a data graph.
  scratch_id BIGINT := pgrdf.add_graph('urn:ckp:validate-scratch:'||pg_backend_pid());
  report jsonb;
  reaped int := 0;
  dead_ids bigint[];
  one_id bigint;
BEGIN
  -- 0.4.92 — REAP THE DEAD SCRATCH GRAPHS. Found by ckp.storage() on its FIRST
  -- gated run, which is the whole argument for building the instrument: the
  -- compose rig reported 49 validate-scratch graphs out of 201 — 24% of every
  -- graph on that database was validation debris. Each is only ~24 kB, and the
  -- bytes are not the point: the count pollutes graph_inventory, skews the
  -- freshness census `stale` is read against, and grows without bound for the
  -- life of the instance.
  --
  -- The scratch graph is one-per-BACKEND by design (see the note above — the
  -- alternative aliased real data), and it is cleared but never dropped. So a
  -- long-lived postmaster accumulates one dead graph per backend that ever
  -- validated. This is what "the clock becomes the leak" looks like in the
  -- small: growth tracking sessions elapsed rather than work retained.
  --
  -- ONE HONEST LIMIT, found by testing: the reap shares this function's
  -- transaction, so a validate that REFUSES (the vacuity guard, a parse error)
  -- rolls the drops back with everything else. Reaping therefore happens on
  -- successful validations only. That is the correct trade — housekeeping must
  -- never be the reason a refusal fails to refuse — and it is stated here rather
  -- than discovered later as a mystery about why debris survives a busy day.
  --
  -- Reaped HERE rather than on the bgworker tick, and that is deliberate. The
  -- tick is a pulse, not a scheduler; giving it per-kernel cleanup work couples
  -- every kernel's latency to every other kernel's debris. Reaping at the point
  -- of use is self-limiting in exactly the right direction: the more validation
  -- runs, the more reaping happens, proportional to the activity that creates
  -- the mess. Bounded per call so no single validate pays an unbounded cost.
  --
  -- Three conditions, all required, because a scratch graph belonging to a LIVE
  -- backend is in use by definition and dropping it would break that session:
  --   named validate-scratch  ·  EMPTY  ·  its pid is not an active backend.
  -- ⚠ TWO PHASES, AND THE SECOND ONE IS WHY. The first draft did the SELECT and
  -- the DROP in one statement, and PostgreSQL refused every time:
  --   cannot DROP TABLE "_pgrdf_quads_gNNN" because it is being used by active
  --   queries in this session
  -- The NOT EXISTS scans the PARTITIONED PARENT, which locks every partition,
  -- while the same statement tries to drop one of them. The scan must COMPLETE
  -- before any drop begins. Collect ids first; drop afterwards, one at a time.
  --
  -- That draft shipped in 0.4.92 and reaped NOTHING, because the exception
  -- handler below swallowed the error and reported success — a defensive block
  -- hiding a real failure, which is the pattern this substrate keeps finding in
  -- other people's code. The handler is kept because housekeeping must never
  -- fail a validation, but it now logs, so a silent no-op cannot recur.
  --
  -- 0.6.0: by name first, and whether one is empty is asked for that one alone. In a single
  -- query the planner asked it of every graph of the door, 34 ms for each record on a full one.
  IF to_regprocedure('pgrdf.drop_graph(bigint,boolean)') IS NOT NULL THEN
    SELECT COALESCE(array_agg(g.graph_id), ARRAY[]::bigint[]) INTO dead_ids
      FROM pgrdf._pgrdf_graphs g
     WHERE g.iri ~ '^urn:ckp:validate-scratch:[0-9]+$'
       AND g.graph_id <> scratch_id
       AND NOT EXISTS (SELECT 1 FROM pg_stat_activity a WHERE g.iri = 'urn:ckp:validate-scratch:'||a.pid);

    FOREACH one_id IN ARRAY dead_ids LOOP
      EXIT WHEN reaped >= 25;
      BEGIN
        CONTINUE WHEN EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = one_id);
        PERFORM pgrdf.drop_graph(one_id, true);
        reaped := reaped + 1;
      EXCEPTION WHEN OTHERS THEN
        -- Per graph, so one stubborn partition cannot cost the rest. Logged, not
        -- swallowed: the previous silent handler is exactly why 0.4.92 shipped a
        -- reaper that never reaped.
        RAISE WARNING 'ckp.validate: could not reap scratch graph % — %', one_id, SQLERRM;
      END;
    END LOOP;
  END IF;
  -- Bench-proven form (2026-08-08): the graph
  -- is materialized BEFORE validation. pgrdf.validate does not entail and
  -- entailment is per-graph, so without this the candidate's rdf:type closure
  -- is invisible to targetClass resolution and a malformed entry can conform
  -- vacuously — the PASS-10/PASS-17 failure shape, at the innermost gate.
  PERFORM pgrdf.clear_graph(scratch_id);
  PERFORM pgrdf.parse_turtle(ttl, scratch_id, 'urn:ckp:scratch#');
  PERFORM pgrdf.materialize(scratch_id);
  report := pgrdf.validate(scratch_id, shapes_graph_id);
  PERFORM pgrdf.clear_graph(scratch_id);
  RETURN COALESCE((report->>'conforms')::boolean, false);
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
  v_ns := CASE WHEN v_type ~ '[/#]' THEN regexp_replace(v_type, '[^/#]*$', '') ELSE '' END;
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
  DECLARE v_viol jsonb; v_warn jsonb; v_ref jsonb;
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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
