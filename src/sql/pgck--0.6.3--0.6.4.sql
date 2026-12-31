-- pgck 0.6.3 -> 0.6.4
--
-- A door that is full, or that several chats write to at the same time, stays quick. Everything that was
-- recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;

DROP FUNCTION IF EXISTS ckp._datatypes(integer);


CREATE TABLE IF NOT EXISTS ckp.rule_parts (
  graph_id bigint NOT NULL,
  state    text NOT NULL,
  about    text NOT NULL,
  term     bigint NOT NULL,
  nodes    bigint[] NOT NULL,
  PRIMARY KEY (graph_id, about, term)
);
CREATE TABLE IF NOT EXISTS ckp.rules_loaded (
  graph_id bigint PRIMARY KEY,
  what     text NOT NULL
);
CREATE INDEX IF NOT EXISTS instances_adoptions_idx ON ckp.instances USING hash (ckp._project_of(body->>'https://conceptkernel.org/ontology/v3.11/core#intoProject')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Adoption';
CREATE INDEX IF NOT EXISTS instances_superseded_idx ON ckp.instances USING hash ((body->>'https://conceptkernel.org/ontology/v3.11/core#supersedes')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Supersession';
CREATE INDEX IF NOT EXISTS instances_votes_idx ON ckp.instances USING hash ((body->>'https://conceptkernel.org/ontology/v3.11/core#about')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Vote';

CREATE OR REPLACE PROCEDURE ckp._let_in()
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE r record;
BEGIN
  FOR r IN SELECT c.oid::regclass AS name, CASE c.relkind WHEN 'S' THEN 'SEQUENCE' ELSE 'TABLE' END AS what FROM pg_class c
            WHERE c.relnamespace = 'pgrdf'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
              AND NOT COALESCE(aclcontains(c.relacl, makeaclitem('ck_substrate'::regrole, c.relowner,
                    CASE c.relkind WHEN 'S' THEN 'USAGE,SELECT,UPDATE' ELSE 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER,MAINTAIN' END, false)), false) LOOP
    EXECUTE format('GRANT ALL ON %s %s TO ck_substrate', r.what, r.name);
  END LOOP;
END;
$function$
;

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
  CALL ckp._let_in();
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

CREATE OR REPLACE PROCEDURE ckp.load_kernel(IN p_path text, IN p_project text)
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $procedure$
DECLARE
  v_k   INT := (SELECT v::int FROM ckp.config WHERE k='kernel_graph_id');
  v_iri TEXT := format('urn:ckp:%s/kernel/ck', p_project);
  v_ttl TEXT;
BEGIN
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

CREATE OR REPLACE FUNCTION ckp._body_to_ttl(p_body jsonb, p_subj text, p_shapes_graph integer)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT ckp._body_to_ttl(p_body, p_subj, p_shapes_graph, ckp._datatypes_of(ckp._datatypes(p_shapes_graph, ARRAY(SELECT k FROM jsonb_object_keys(p_body) k WHERE position(':' in k) > 0)), p_body->>'type', p_shapes_graph)) $function$
;

CREATE OR REPLACE FUNCTION ckp._datatypes(p_shapes_graph integer, p_fields text[])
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
                   WHERE q.graph_id = COALESCE(p_shapes_graph, -1) AND p.lexical_value IN ('http://www.w3.org/ns/shacl#path', 'http://www.w3.org/ns/shacl#datatype')
                     AND (p_fields IS NULL OR q.subject_id = ANY (ARRAY(SELECT f.subject_id FROM pgrdf._pgrdf_quads f WHERE f.graph_id = COALESCE(p_shapes_graph, -1)
                           AND f.object_id = ANY (ARRAY(SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = ANY (p_fields) AND d.term_type = 1))))) GROUP BY q.subject_id) x
           WHERE x.path IS NOT NULL AND (p_fields IS NULL OR x.path = ANY (p_fields)) GROUP BY x.path) f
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
  -- 0.6.4: what the law says itself goes first, that is nearly all of it. With the names looked up before, PostgreSQL
  -- read the whole dictionary of a full door for it.
  WITH q AS MATERIALIZED (
    SELECT q.subject_id, q.predicate_id, q.object_id FROM pgrdf._pgrdf_quads q
     WHERE q.graph_id = COALESCE(p_graph, -1) AND NOT q.is_inferred
       AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads l WHERE l.graph_id = COALESCE(p_law, -1) AND l.subject_id = q.subject_id AND l.predicate_id = q.predicate_id AND l.object_id = q.object_id))
  SELECT q.subject_id, q.predicate_id, q.object_id
    FROM q CROSS JOIN LATERAL (SELECT d.term_type, d.lexical_value FROM pgrdf._pgrdf_dictionary d WHERE d.id = q.subject_id OFFSET 0) s CROSS JOIN LATERAL (SELECT d.lexical_value FROM pgrdf._pgrdf_dictionary d WHERE d.id = q.predicate_id OFFSET 0) p
         CROSS JOIN LATERAL (SELECT d.term_type, d.lexical_value FROM pgrdf._pgrdf_dictionary d WHERE d.id = q.object_id OFFSET 0) o
   WHERE CASE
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
  -- 0.6.4: asked only then. With `p_concluded AND …` in the question PostgreSQL had nothing left but false, no longer
  -- knew which graph was meant, and opened all of them: 80 ms on a full door.
  IF NOT p_concluded THEN RETURN; END IF;
  FOR r IN SELECT DISTINCT q.predicate_id AS id FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id
            WHERE q.graph_id = COALESCE(p_graph, -1) AND q.is_inferred
              AND (p.lexical_value LIKE 'http://www.w3.org/ns/shacl#%' OR p.lexical_value IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest')) LOOP
    PERFORM ckp._keep_said(p_graph, r.id);
  END LOOP;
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
  PERFORM ckp._clear(v_comp);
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

CREATE OR REPLACE FUNCTION ckp._epoch_of(p_project text)
 RETURNS int
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT COALESCE((SELECT e.epoch FROM ckp.kernel_epoch e WHERE e.kernel = p_project), 0) $function$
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
  -- 0.6.4: whoever is about to write an adoption needs the epoch, and what the module is here. Both cost a client a
  -- whole surface.check and a dry run before. `available` is there for a module that is asked about and not adopted.
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'epoch', ckp._epoch_of(v_proj),
    'modules', v_rows, 'drifted', v_drift,
    'completeness', jsonb_build_object(
      'verdict', CASE WHEN v_has_src THEN 'complete for recorded loads'
                      ELSE 'UNKNOWN — engine predates loader-side recording' END,
      'counters', ckp._engine_counters()),
    'note', 'drifted:true means an adopted module''s graph no longer matches its first-composition pin — the module was swapped, edited or removed under an unsuperseded Adoption. null means nothing was there to compare. kernel.propose_change {op: adopt_module} agrees to the module as it is now, and re-pins.')
    || CASE WHEN p_payload ? 'adopts' AND v_rows = '[]' THEN jsonb_build_object('available', ckp._module_now(p_payload->>'adopts')) ELSE '{}' END;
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
  -- 0.6.4: at most 1000, as in instance.query. All of them at once is a full copy, and that needs the permission.
  p_n    int  := LEAST(COALESCE((p_payload->>'n')::int, (p_payload->>'limit')::int,
                                CASE WHEN p_verb='instances.last' THEN 10 ELSE 50 END), 1000);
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

CREATE OR REPLACE FUNCTION ckp._nt(p_term smallint, p_value text, p_datatype text, p_language text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE p_term WHEN 1 THEN '<'||p_value||'>' WHEN 2 THEN '_:'||p_value
              ELSE ckp._ttl_string(p_value)||CASE WHEN p_language IS NOT NULL THEN '@'||p_language WHEN p_datatype IS NOT NULL THEN '^^<'||p_datatype||'>' ELSE '' END END
$function$
;

CREATE OR REPLACE FUNCTION ckp._sort_rules(p_shapes bigint, p_state text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_sh bigint[]; v_type bigint[]; v_subject bigint[]; v_object bigint[]; v_always bigint[]; v_leads bigint[];
  v_whole boolean;
BEGIN
  DELETE FROM ckp.rule_parts WHERE graph_id = p_shapes;
  SELECT COALESCE(array_agg(x.id) FILTER (WHERE x.sh), '{}'),
         COALESCE(array_agg(x.id) FILTER (WHERE x.sh AND x.n = 'targetClass'), '{}'),
         COALESCE(array_agg(x.id) FILTER (WHERE x.sh AND x.n = 'targetSubjectsOf'), '{}'),
         COALESCE(array_agg(x.id) FILTER (WHERE x.sh AND x.n = 'targetObjectsOf'), '{}'),
         -- a single thing, a question, or a way of saying it that is not known here
         COALESCE(array_agg(x.id) FILTER (WHERE x.sh AND x.n LIKE 'target%' AND x.n NOT IN ('targetClass', 'targetSubjectsOf', 'targetObjectsOf')), '{}'),
         -- the others name a type, a property or a value, and no further rule
         COALESCE(array_agg(x.id) FILTER (WHERE x.n IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest', 'http://www.w3.org/2002/07/owl#imports')
           OR x.sh AND x.n NOT IN ('targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'targetNode', 'path', 'class', 'datatype', 'nodeKind', 'severity', 'equals', 'disjoint', 'lessThan', 'lessThanOrEquals')), '{}'),
         -- what one rule says here depends on others beside it, or an expression works out which rule it
         -- means: then all of them are read, as before
         COALESCE(bool_or(x.sh AND x.n IN ('qualifiedValueShapesDisjoint', 'parameter', 'validator', 'nodeValidator', 'propertyValidator', 'entailment', 'nodeByExpression')
           OR starts_with(x.n, 'http://www.w3.org/ns/shacl-node-expr#')), true)
    INTO v_sh, v_type, v_subject, v_object, v_always, v_leads, v_whole
    FROM (SELECT p.id, starts_with(d.lexical_value, 'http://www.w3.org/ns/shacl#') AS sh, regexp_replace(d.lexical_value, '^http://www\.w3\.org/ns/shacl#', '') AS n
            FROM (SELECT DISTINCT q.predicate_id AS id FROM pgrdf._pgrdf_quads q WHERE q.graph_id = p_shapes) p JOIN pgrdf._pgrdf_dictionary d ON d.id = p.id) x;
  -- Two loads at once can give one name two numbers, and numbers are what is compared here.
  v_whole := v_whole OR EXISTS (SELECT 1 FROM (SELECT q.subject_id AS id FROM pgrdf._pgrdf_quads q WHERE q.graph_id = p_shapes UNION SELECT q.object_id FROM pgrdf._pgrdf_quads q WHERE q.graph_id = p_shapes) t
    JOIN pgrdf._pgrdf_dictionary a ON a.id = t.id AND a.term_type = 1 JOIN pgrdf._pgrdf_dictionary b ON b.term_type = 1 AND b.lexical_md5 = a.lexical_md5 AND b.id <> a.id);
  IF NOT v_whole THEN
    INSERT INTO ckp.rule_parts (graph_id, state, about, term, nodes)
    WITH RECURSIVE said AS MATERIALIZED (
      SELECT q.subject_id AS s, q.predicate_id AS p, q.object_id AS o, d.term_type AS kind FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary d ON d.id = q.object_id WHERE q.graph_id = p_shapes),
    starts(about, term, node) AS (
      SELECT 'type', o, s FROM said WHERE p = ANY (v_type)
      UNION SELECT 'type', s, s FROM said WHERE p = ANY (v_sh)          -- a rule that is a type itself is about whatever is of it
      UNION SELECT 'subject', o, s FROM said WHERE p = ANY (v_subject)
      UNION SELECT 'object', o, s FROM said WHERE p = ANY (v_object)
      UNION SELECT 'always', 0, s FROM said WHERE p = ANY (v_always)),
    leads AS MATERIALIZED (SELECT DISTINCT s, o FROM said WHERE kind = 2 OR (kind = 1 AND p = ANY (v_leads))),
    reach(start, node) AS (
      SELECT node, node FROM starts UNION SELECT r.start, l.o FROM reach r JOIN leads l ON l.s = r.node)
    SELECT p_shapes, p_state, s.about, s.term, array_agg(DISTINCT r.node) FROM starts s JOIN reach r ON r.start = s.node GROUP BY s.about, s.term
    ON CONFLICT DO NOTHING;
    IF FOUND THEN RETURN; END IF;
  END IF;
  INSERT INTO ckp.rule_parts (graph_id, state, about, term, nodes) VALUES (p_shapes, p_state, 'whole', 0, '{}') ON CONFLICT DO NOTHING;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._rules_for(p_data bigint, p_shapes bigint, p_state text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_is     bigint[] := ARRAY(SELECT d.id FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#type', 'http://www.w3.org/2000/01/rdf-schema#subClassOf') AND d.term_type = 1);
  v_types  bigint[];
  v_props  bigint[];
  v_nodes  bigint[];
  v_whole  boolean;
  v_rules  bigint;
  v_what   text;
BEGIN
  SELECT array_agg(DISTINCT b.id) FILTER (WHERE x.is_type), array_agg(DISTINCT b.id) FILTER (WHERE NOT x.is_type) INTO v_types, v_props
    FROM (SELECT q.object_id AS id, true AS is_type FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_data, -1) AND q.predicate_id = ANY (v_is)
          UNION SELECT q.predicate_id, false FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_data, -1)) x
    JOIN pgrdf._pgrdf_dictionary a ON a.id = x.id JOIN pgrdf._pgrdf_dictionary b ON b.term_type = a.term_type AND b.lexical_md5 = a.lexical_md5;   -- a name can have two numbers
  -- one look: another connection may be sorting a newer state right now, and nothing found would let everything pass
  SELECT COALESCE(array_agg(DISTINCT n ORDER BY n) FILTER (WHERE n IS NOT NULL), '{}'), COALESCE(bool_or(r.about = 'whole'), true) INTO v_nodes, v_whole
    FROM (SELECT r.*, (r.about = 'type' AND r.term = ANY (v_types) OR r.about IN ('subject', 'object') AND r.term = ANY (v_props) OR r.about = 'always') AS fits FROM ckp.rule_parts r WHERE r.graph_id = p_shapes AND r.state = p_state) r
    LEFT JOIN LATERAL unnest(r.nodes) n ON r.fits;
  IF v_whole THEN RETURN p_shapes; END IF;
  -- The law judges what the door writes itself, the same few types with every record: they stay loaded.
  v_rules := pgrdf.add_graph('urn:ckp:validate-scratch:'||pg_backend_pid()||CASE WHEN p_shapes = pgrdf.graph_id('urn:ckp:core') THEN ':law' ELSE ':rules' END);
  v_what  := concat_ws(' ', p_shapes, p_state, md5(array_to_string(v_nodes, ' ')));
  IF EXISTS (SELECT 1 FROM ckp.rules_loaded l WHERE l.graph_id = v_rules AND l.what = v_what) THEN RETURN v_rules; END IF;
  PERFORM ckp._clear(v_rules);
  -- The engine refuses rules that are about nothing at all, for they would let everything pass. These were
  -- read whole before, so the first line is about a type that nobody has.
  PERFORM pgrdf.parse_turtle(concat_ws(E'\n', '<urn:ckp:rules> a <http://www.w3.org/ns/shacl#NodeShape> ; <http://www.w3.org/ns/shacl#targetClass> <urn:ckp:rules:nobody> .', (
    SELECT string_agg(concat_ws(' ', ckp._nt(s.term_type, s.lexical_value, NULL, NULL), ckp._nt(p.term_type, p.lexical_value, NULL, NULL), ckp._nt(o.term_type, o.lexical_value, t.lexical_value, o.language_tag), '.'), E'\n')
      FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
      LEFT JOIN pgrdf._pgrdf_dictionary t ON t.id = o.datatype_iri_id
     WHERE q.graph_id = p_shapes AND q.subject_id = ANY (v_nodes))), v_rules);
  INSERT INTO ckp.rules_loaded AS l (graph_id, what) VALUES (v_rules, v_what) ON CONFLICT (graph_id) DO UPDATE SET what = EXCLUDED.what;
  RETURN v_rules;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._validate(p_data_graph integer, p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_iri    text := (SELECT g.iri FROM pgrdf._pgrdf_graphs g WHERE g.graph_id = p_shapes_graph);
  v_state  text;
  v_rules  bigint;
  v_report jsonb;
BEGIN
  IF v_iri IS NULL THEN RETURN pgrdf.validate(p_data_graph, p_shapes_graph); END IF;
  v_state := md5(ckp._graph_marks(ARRAY[v_iri]));
  -- 0.6.4: a rule that can't be read anywhere in the graph has to stop every check, not only those about its
  -- type. So the first check against each new state reads all of them, and only what was read whole is sorted.
  IF NOT EXISTS (SELECT 1 FROM ckp.rule_parts r WHERE r.graph_id = p_shapes_graph AND r.state = v_state) THEN
    v_report := pgrdf.validate(p_data_graph, p_shapes_graph);
    PERFORM ckp._sort_rules(p_shapes_graph, v_state);
    RETURN v_report;
  END IF;
  v_rules  := ckp._rules_for(p_data_graph, p_shapes_graph, v_state);
  v_report := pgrdf.validate(p_data_graph, v_rules);
  RETURN v_report || jsonb_build_object('shapes_graph_id', p_shapes_graph);
END;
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
    UNION SELECT q.s, NULL FROM q WHERE (q.p IN ('targetSubjectsOf', 'targetNode', 'target') OR (q.p = 'targetObjectsOf' AND q.ot <> 1)) AND q.s NOT IN (SELECT s FROM off)
  ), vals AS MATERIALIZED (            -- 0.6.4: a shape about whatever is named with a field: a rule on the values of that field
    SELECT q.s, q.ov AS at FROM q WHERE q.p = 'targetObjectsOf' AND q.ot = 1 AND q.s NOT IN (SELECT s FROM off)
  ), path AS MATERIALIZED (            -- a shape with a field of its own judges the values of that, and not the record
    SELECT q.s, count(DISTINCT q.o) AS n FROM q WHERE q.p = 'path' GROUP BY q.s
  ), part AS MATERIALIZED (            -- the fields of it, and with ps = NULL the type as a whole
    SELECT a.kind, a.s AS ns, p.o AS ps, NULL::text AS at FROM (SELECT * FROM aim UNION SELECT v.s, NULL FROM vals v) a JOIN q p ON p.s = a.s AND p.p = 'property' AND p.o NOT IN (SELECT s FROM off) WHERE a.s NOT IN (SELECT s FROM path)
    UNION ALL SELECT a.kind, a.s, NULL, NULL FROM aim a
    UNION ALL SELECT NULL, v.s, NULL, v.at FROM vals v
  ), member AS (                       -- lists, in their order
    SELECT q.s AS list, q.s AS at, 1 AS n FROM q WHERE q.p = 'first' OR q.p = ':first'
     AND q.s IN (SELECT o FROM q l WHERE l.p IN ('in', 'ignoredProperties'))
    UNION ALL SELECT m.list, r.o, m.n + 1 FROM member m JOIN q r ON r.s = m.at AND r.p = ':rest' WHERE m.n < 1000
  ), list AS MATERIALIZED (
    SELECT m.list, jsonb_agg(CASE WHEN f.ot = 1 THEN to_jsonb(f.ov) WHEN d.lexical_value ~ '#(integer|decimal|double)$' AND f.ov ~ '^-?[0-9]+([.][0-9]+)?$' THEN to_jsonb(f.ov::numeric)
             WHEN d.lexical_value LIKE '%#boolean' THEN to_jsonb(f.ov = 'true') ELSE to_jsonb(f.ov) END ORDER BY m.n) AS values
      FROM member m JOIN q f ON f.s = m.at AND f.p = ':first' LEFT JOIN pgrdf._pgrdf_dictionary d ON d.id = f.dt GROUP BY m.list
  ), say AS MATERIALIZED (             -- every statement about a part of a rule
    SELECT x.kind, x.ns, x.ps, x.at, q.p, q.o, q.ot, q.ov,
           CASE WHEN x.ps IS NULL THEN (q.p NOT IN ('targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'targetNode', 'property', 'closed', 'ignoredProperties', 'message', 'name', 'description', 'severity', 'order')
                         AND NOT (x.at IS NOT NULL AND q.p IN ('datatype', 'nodeKind', 'class', 'in', 'pattern', 'minLength', 'maxLength', 'minInclusive', 'maxInclusive', 'minExclusive', 'maxExclusive')))
                  OR (q.p = 'property' AND x.ns IN (SELECT s FROM path)) OR (q.p = 'closed' AND x.ns IN (SELECT s FROM ajar))
                  OR (x.at IS NOT NULL AND ((q.p IN ('minLength', 'maxLength') AND q.ov !~ '^[0-9]+$') OR (q.p = 'in' AND q.ov = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#nil')))
                ELSE q.p NOT IN ('path', 'minCount', 'maxCount', 'datatype', 'nodeKind', 'class', 'in', 'pattern', 'minLength', 'maxLength', 'minInclusive', 'maxInclusive', 'minExclusive', 'maxExclusive', 'message', 'severity', 'name', 'description', 'order', 'group', 'deactivated', 'defaultValue')
                  OR (q.p = 'path' AND (q.ot <> 1 OR q.s IN (SELECT s FROM path WHERE n > 1)))
                  -- what is no number, and a list with nothing in it
                  OR (q.p IN ('minCount', 'maxCount', 'minLength', 'maxLength') AND q.ov !~ '^[0-9]+$') OR (q.p = 'in' AND q.ov = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#nil') END AS more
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
    SELECT s.*, COALESCE(s.ps, 0) AS pk, COALESCE(s.at, max(s.ov) FILTER (WHERE s.p = 'path' AND s.ot = 1) OVER w) AS field,
           COALESCE(max(lower(substr(s.ov, 28))) FILTER (WHERE s.p = 'severity') OVER w, 'violation') AS severity
      FROM say s WINDOW w AS (PARTITION BY s.kind, s.ns, s.ps, s.at)
  ), one AS (
    SELECT s.kind, s.field, s.severity, s.ps IS NULL AND s.at IS NULL AS whole, s.at IS NOT NULL AS of_values,
           max(s.ov::numeric) FILTER (WHERE s.p = 'minCount' AND s.ov ~ '^[0-9]+$') AS minc, min(s.ov::numeric) FILTER (WHERE s.p = 'maxCount' AND s.ov ~ '^[0-9]+$') AS maxc,
           max(s.ov::numeric) FILTER (WHERE s.p = 'minLength' AND s.ov ~ '^[0-9]+$') AS minl,
           array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'datatype') AS dt, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'class') AS cl,
           array_agg(DISTINCT substr(s.ov, 28)) FILTER (WHERE s.p = 'nodeKind') AS nk, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'pattern') AS pt,
           array_agg(DISTINCT l.values) FILTER (WHERE s.p = 'in' AND (s.ps IS NOT NULL OR s.at IS NOT NULL)) AS vals,
           min(s.ov::numeric) FILTER (WHERE s.p = 'maxLength' AND s.ov ~ '^[0-9]+$') AS maxl,
           array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'minInclusive') AS mini, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'maxInclusive') AS maxi,
           array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'minExclusive') AS mine, array_agg(DISTINCT s.ov) FILTER (WHERE s.p = 'maxExclusive') AS maxe,
           min(s.ov) FILTER (WHERE s.p = 'message') AS message, min(s.ov) FILTER (WHERE s.p = 'name' AND s.ps IS NOT NULL) AS name,
           COALESCE(bool_or(s.p = 'closed' AND s.ov = 'true'), false) AS closed,
           COALESCE(bool_or(s.more), false) AS more,
           concat_ws(E'\n', string_agg(DISTINCT m.said, E'\n' ORDER BY m.said), string_agg(DISTINCT l.values::text, ' ') FILTER (WHERE s.p = 'ignoredProperties'), string_agg(DISTINCT w.said, ' ')) AS mark
      FROM each s LEFT JOIN list l ON l.list = s.o AND s.p IN ('in', 'ignoredProperties')
           LEFT JOIN marks m ON m.ns = s.ns AND m.pk = s.pk LEFT JOIN whom w ON w.s = s.ns AND s.kind IS NULL
     GROUP BY s.kind, s.field, s.severity, s.ps IS NULL AND s.at IS NULL, s.at IS NOT NULL
  ), names AS MATERIALIZED (SELECT COALESCE(jsonb_object_agg(d.lexical_value, l.label), '{}') || ckp._law_names(pgrdf.graph_id('urn:ckp:core')) AS of FROM (SELECT q.s, left(min(q.ov), 200) AS label FROM q WHERE q.p = ':label' GROUP BY q.s) l
           JOIN pgrdf._pgrdf_dictionary d ON d.id = l.s WHERE d.lexical_value NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%'   -- these only the law calls something
  ), law AS MATERIALIZED (SELECT ckp._types_in(pgrdf.graph_id('urn:ckp:core')) AS types)
  SELECT o.kind, o.field, CASE WHEN o.whole THEN 'type' WHEN o.of_values THEN 'values '||o.severity ELSE o.severity END, jsonb_strip_nulls(jsonb_build_object('type', o.kind, 'typeLabel', (SELECT n.of FROM names n)->>o.kind, 'anyType', CASE WHEN o.kind IS NULL THEN true END,
           'law', CASE WHEN o.kind = ANY (w.types) THEN true END, 'path', o.field, 'values', NULLIF(o.of_values, false), 'label', COALESCE(CASE WHEN o.field NOT LIKE 'https://conceptkernel.org/ontology/v3.11/core#%' THEN o.name END, (SELECT n.of FROM names n)->>o.field),
           'minCount', o.minc, 'maxCount', o.maxc, 'datatype', CASE cardinality(o.dt) WHEN 1 THEN o.dt[1] END, 'nodeKind', CASE cardinality(o.nk) WHEN 1 THEN o.nk[1] END,
           'class', CASE cardinality(o.cl) WHEN 1 THEN o.cl[1] END, 'in', CASE cardinality(o.vals) WHEN 1 THEN o.vals[1] END, 'pattern', CASE cardinality(o.pt) WHEN 1 THEN o.pt[1] END,
           'minLength', o.minl, 'maxLength', o.maxl, 'minInclusive', CASE WHEN o.mini IS NOT NULL THEN ckp._limit(o.mini) END, 'maxInclusive', CASE WHEN o.maxi IS NOT NULL THEN ckp._limit(o.maxi) END, 'minExclusive', CASE WHEN o.mine IS NOT NULL THEN ckp._limit(o.mine) END, 'maxExclusive', CASE WHEN o.maxe IS NOT NULL THEN ckp._limit(o.maxe) END, 'message', o.message, 'severity', NULLIF(o.severity, 'violation'), 'closed', NULLIF(o.closed, false),
           'other', CASE WHEN o.more OR (NOT o.whole AND o.field IS NULL) OR GREATEST(cardinality(o.dt), cardinality(o.nk), cardinality(o.cl), cardinality(o.vals), cardinality(o.pt), cardinality(o.mini), cardinality(o.maxi), cardinality(o.mine), cardinality(o.maxe)) > 1 THEN true END)),
         COALESCE(o.mark, '')||COALESCE(array_to_string(o.dt||o.nk||o.cl||o.pt||o.mini||o.maxi||o.mine||o.maxe, ' '), '')
    FROM one o CROSS JOIN law w
   WHERE o.closed OR o.more OR (NOT o.whole AND (NOT o.of_values OR COALESCE(o.minl, o.maxl) IS NOT NULL OR COALESCE(o.dt, o.nk, o.cl, o.pt, o.mini, o.maxi, o.mine, o.maxe) IS NOT NULL OR o.vals IS NOT NULL))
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

CREATE OR REPLACE FUNCTION ckp._limit(p_said text[])
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$ SELECT CASE WHEN cardinality(p_said) <> 1 THEN NULL WHEN p_said[1] ~ '^-?[0-9]+([.][0-9]+)?$' THEN to_jsonb(p_said[1]::numeric) ELSE to_jsonb(p_said[1]) END $function$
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
  v_dt := ckp._datatypes(p_shapes, NULL);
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
      -- 0.6.4: and a type is new when neither the module had it then, nor another part of the rules has it. Not known: NULL
      IF v_op = 'adopt_module' AND v_iri = v_detail->>'adopts' AND v_pin.adoption IS NOT NULL THEN v_look := v_look || jsonb_build_object('agreed', v_pin.rules, 'agreedHad', CASE WHEN v_pin.types IS NOT NULL THEN to_jsonb(v_pin.types || ARRAY(
        SELECT DISTINCT k FROM unnest(array_remove(ARRAY['urn:ckp:core', format('urn:ckp:%s/kernel/ck', p_project)] || ckp._adopted_graphs(p_project), v_iri)) g CROSS JOIN LATERAL unnest(ckp._types_in(pgrdf.graph_id(g))) k)) END); END IF;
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
    v_change := ckp._book_change(NULLIF(p_was->'agreed', 'null'), v_book, CASE WHEN jsonb_typeof(p_was->'agreedHad') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(p_was->'agreedHad')) END, v_has);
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
  PERFORM ckp._clear(v_scratch);
  BEGIN
    PERFORM pgrdf.parse_turtle(p_ttl, v_scratch, 'urn:ckp:apply#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM ckp._clear(v_scratch);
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
    PERFORM ckp._clear(v_scratch);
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
  PERFORM ckp._clear(v_scratch);
  RETURN jsonb_build_object('ok', true, 'applied_quads', v_quads, 'kernel_graph', v_kernel);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.germinate_kernel(p_project text, p_label text DEFAULT NULL,
                                                -- the older way to say the rule:
                                                -- personal is bot, shared is bot+bot
                                                p_kind text DEFAULT NULL,
                                                -- who must agree to a change; left
                                                -- out, the kernel's own agent is enough
                                                p_agreement text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_law_epoch boolean;
  v_sub   text := NULLIF(current_setting('ckp.requester', true), '');
  v_owner text;
  v_label text := COALESCE(p_label, p_project);
  v_iri   text := format('urn:ckp:%s/kernel/ck', p_project);
  v_g     int;
  v_ttl   text;
  v_base  text := format('urn:ckp:%s', p_project);
  v_kid   text := format('urn:ckp:%s/kernel', p_project);
  v_pid   text := format('urn:ckp:project:%s', p_project);
  v_prior text;
  v_seeded boolean;
  v_rule   text := COALESCE(p_agreement, CASE p_kind WHEN 'personal' THEN 'bot' WHEN 'shared' THEN 'bot+bot'
                                                     ELSE COALESCE(p_kind, 'bot') END);
BEGIN
  IF v_rule NOT IN ('bot', 'bot+bot', 'bot+human', 'human') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023',
      'error', 'invalid_agreement', 'value', v_rule,
      'allowed', jsonb_build_array('bot', 'bot+bot', 'bot+human', 'human'));
  END IF;
  IF p_project IS NULL OR btrim(p_project) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'project required', 'sqlstate', '22004');
  END IF;
  -- The transport segment is one NATS token. A dotted name can never be granted
  -- (configured_kernels drops it), so germinating one would build a kernel nobody
  -- can ever reach. Refuse at the door with the slug it should use.
  -- p_project is ONE transport segment, not an IRI. The metacharacter test alone
  -- let ':' and '/' through, so a caller passing the project URN
  -- ('urn:ckp:project:my-app') germinated a graph named
  -- <urn:ckp:urn:ckp:project:my-app/kernel/ck> -- structurally valid, and
  -- reachable by nobody. Measured on the bench: 22 asserted triples in exactly
  -- that graph. Require a bare segment; the metacharacter case keeps its own
  -- message because the slug is actionable there.
  IF p_project ~ '[.*> \t\r\n]' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '22023', 'error', format('kernel id %L carries a NATS subject metacharacter, so it can never be granted. Use %L.',
                      p_project, ckp._slug(p_project)));
  END IF;
  IF p_project !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '22023', 'error', format('kernel id %L is not canonical. A project name is lowercase, dashes optional, one transport segment -- use %L.',
                      p_project, ckp._slug(regexp_replace(p_project, '^.*[:/]', ''))));
  END IF;
  -- IDENTITY IS SERVER-DERIVED. No verified connection, no owner, no germination —
  -- fail closed rather than mint an unowned project or invent an owner.
  IF v_sub IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '42501', 'error', 'germination requires a verified identity: ckp.ownedBy is stamped from the connection, never supplied. Anonymous callers cannot own a project.');
  END IF;
  -- 0.5.2: a bot that acts for a known person creates the kernel for that person.
  v_owner := COALESCE((SELECT a.person FROM ckp.arrivals a WHERE a.participant = ckp._participant(v_sub) AND a.kind = 'bot'),
                      'urn:ckp:participant:' || ckp._slug(v_sub));

  -- 0.4.89 (F-TAKEOVER): germination CLEARS the kernel
  -- graph and re-stamps ownedBy, and until now nothing refused a SECOND germination
  -- of a project someone else owns. Every verified identity holds publish on every
  -- ROSTERED segment (auth_callout::permissions_for mints input.kernel.<k>.id.<own
  -- sub>.action.> per roster entry, measured), so any bot on a shared door could
  -- wipe a live kernel's graph and stamp itself as its owner. The act was always
  -- ATTRIBUTED — the four stamps never lie — but attribution is a record, not a
  -- refusal, and a destructive act must be refused. It also blocked the bootstrap
  -- cure for a new name: a self-grant on your own segment is only
  -- safe once re-germination is gated, or the hazard goes from bounded to open.
  --
  -- Ownership lives on the sealed ckp:Project (ckp:ownedBy); existence is the sealed
  -- ckp:Kernel. FAIL CLOSED on the destructive path: an existing kernel whose owner
  -- this ledger cannot name refuses too, rather than being clearable by anyone.
  SELECT i.body->>'https://conceptkernel.org/ontology/v3.11/core#ownedBy' INTO v_prior
    FROM ckp.instances i
   WHERE i.body->>'@id' = v_pid
     AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Project'
   ORDER BY i.ts_created DESC LIMIT 1;
  SELECT EXISTS(SELECT 1 FROM ckp.instances i
                 WHERE i.body->>'@id' = v_kid
                   AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel')
    INTO v_seeded;
  -- 0.5.2: a kernel is created once. Doing it again would clear its graph and
  -- its rule in one step, past everyone the rule says must agree.
  IF v_seeded AND EXISTS (SELECT 1 FROM ckp._voice(ckp._participant(v_sub), p_project) w
                  WHERE w.role = 'own-bot' OR ckp._participant(v_sub) = v_prior) THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'kernel', v_kid, 'graph', v_iri,
                              'project', v_pid, 'ownedBy', v_prior, 'organs', 3,
                              'agreement', ckp._agreement_rule(p_project));
  END IF;
  IF v_seeded AND COALESCE(v_prior, '') IS DISTINCT FROM v_owner THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '42501',
      'error', format('kernel %L is already germinated and owned by %s. Germination CLEARS the kernel graph, so re-germinating a kernel you do not own is refused -- ask its owner, or germinate a name you own.',
                      p_project, COALESCE(v_prior, 'an owner this ledger cannot name')));
  END IF;

  -- 1. the structure — Kernel + three organs, counted dependencies, gated authorities.
  -- 0.4.104 (C-13): the epoch stamp follows the LOADED law — ckp:epoch where the
  -- loaded KernelShape still forces it (an upgraded door whose core predates the
  -- rename), germinatedAtEpoch where the revised law is loaded. Emitting against
  -- the other door's law is a MinCount refusal — the 0.4.88 G-1 defect class.
  v_law_epoch := ckp._law_forces_kernel_epoch();
  v_g := pgrdf.add_graph(v_iri);
  PERFORM pgrdf.clear_graph(v_g);
  v_ttl := format($ttl$
@prefix ckp:  <https://conceptkernel.org/ontology/v3.11/core#> .
@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
<%1$s/kernel> a ckp:Kernel ; rdfs:label %2$s ; %4$s 0 ;
  ckp:inProject <%3$s> ;
  ckp:hasOrgan <%1$s/organ/ck> , <%1$s/organ/tool> , <%1$s/organ/data> .
<%1$s/organ/ck>   a ckp:Organ , ckp:CK   ; ckp:organKind "ck"   ; ckp:writeAuthority "governed-only" .
<%1$s/organ/tool> a ckp:Organ , ckp:TOOL ; ckp:organKind "tool" ; ckp:writeAuthority "readonly-on-ontology" ;
  ckp:dependsOn <%1$s/organ/ck> .
<%1$s/organ/data> a ckp:Organ , ckp:DATA ; ckp:organKind "data" ; ckp:writeAuthority "readwrite" ;
  ckp:dependsOn <%1$s/organ/ck> , <%1$s/organ/tool> .
$ttl$, v_base, ckp._ttl_string(v_label), v_pid,
    CASE WHEN v_law_epoch THEN 'ckp:epoch' ELSE 'ckp:germinatedAtEpoch' END);
  PERFORM pgrdf.parse_turtle(v_ttl, v_g, v_iri || '#');
  PERFORM pgrdf.materialize(v_g);
  CALL ckp._let_in();

  -- 0.4.90 (§2): seed the epoch ledger at germination so the row EXISTS from the
  -- kernel's first moment. Both planes then read a real 0 rather than each
  -- rendering an absent row by its own convention.
  INSERT INTO ckp.kernel_epoch(kernel, epoch) VALUES (p_project, 0)
    ON CONFLICT (kernel) DO NOTHING;

  -- 2. the Project — ownedBy STAMPED, never supplied. This is the triple a client
  --    cannot write and the reason germination is a governed verb at all.
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_pid, jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Project',
    '@id',  v_pid,
    'http://www.w3.org/2000/01/rdf-schema#label', v_label,
    'https://conceptkernel.org/ontology/v3.11/core#ownedBy', v_owner)
    -- an upgraded door asks for the kind until ckp.boot() has loaded this version's law
    || CASE WHEN ckp._law_declares_decisions() THEN '{}'::jsonb
            ELSE jsonb_build_object('https://conceptkernel.org/ontology/v3.11/core#projectKind',
                   CASE WHEN v_rule IN ('bot', 'human') THEN 'personal' ELSE 'shared' END) END);

  -- 3. the Kernel as a SEALED, ATTRIBUTED fact — so the kernel exists in the ledger
  --    and not only as quads a stranger could have written.
  IF NOT ckp._law_declares_agreement() THEN v_rule := NULL; END IF;
  PERFORM ckp.seal(v_kid, jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Kernel',
    '@id',  v_kid,
    'http://www.w3.org/2000/01/rdf-schema#label', v_label,
    CASE WHEN v_law_epoch THEN 'https://conceptkernel.org/ontology/v3.11/core#epoch'
         ELSE 'https://conceptkernel.org/ontology/v3.11/core#germinatedAtEpoch' END, 0,
    'https://conceptkernel.org/ontology/v3.11/core#inProject', v_pid,
    -- 0.4.88 (G-1): the wire form is the SUBSTRATE's, derived from the id the caller
    -- already named and this function already validated at the canonical guard above.
    -- KernelShape gained transportSegment with minCount 1 in root 97f97cb2…; this
    -- emitter did not move with it, so germination refused itself on every door
    -- carrying that root — MinCountConstraintComponent, value null, fleet-wide.
    -- Not caller-supplied ON PURPOSE: a payload-supplied segment is one more place
    -- two names could disagree, and the caller has already said which project it means.
    'https://conceptkernel.org/ontology/v3.11/core#transportSegment', p_project,
    'https://conceptkernel.org/ontology/v3.11/core#hasOrgan',
      -- The organs live at <base>/organ/*, NOT <base>/kernel/organ/*. Both the
      -- graph above and pgCK's own kernel use the former; deriving these from
      -- v_kid (which already ends in /kernel) sealed a Kernel whose hasOrgan
      -- pointed at three resources that do not exist. KernelShape only counts
      -- them and checks nodeKind, so the gate passed and the drift was silent.
      jsonb_build_array(v_base||'/organ/ck', v_base||'/organ/tool', v_base||'/organ/data'))
    || CASE WHEN v_rule IS NULL THEN '{}'::jsonb
            ELSE jsonb_build_object('https://conceptkernel.org/ontology/v3.11/core#agreement', v_rule) END);
  PERFORM set_config('ckp.governed_act', '', true);

  -- 0.5.3 — boot declares routed verbs for every kernel that has a graph, and reading a name
  -- is enough to make one. It then pins the digests of an empty kernel, so the kernel created
  -- here reported drift nobody caused. Its position starts now: pin what it starts with.
  DECLARE
    C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
    v_src  text;
    v_surf text;
    v_comp int;
    v_row  record;
  BEGIN
    IF EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'type' = C||'Epoch' AND body->>'@id' = v_base||'/epoch/0') THEN
      v_comp := ckp._composed_shapes(p_project);
      v_src  := ckp._surface_digest(v_g);
      v_surf := ckp._surface_digest(v_comp);
      FOR v_row IN SELECT id, body FROM ckp.instances
                    WHERE (body->>'type' = C||'Epoch' AND body->>'@id' = v_base||'/epoch/0')
                       OR (body->>'type' = C||'Materialization' AND body->>(C||'producesEpoch') = v_base||'/epoch/0')
                    ORDER BY ts_created LOOP
        PERFORM ckp._seal_own(v_row.id, v_row.body || CASE WHEN v_row.body->>'type' = C||'Epoch'
          THEN jsonb_build_object(C||'surfaceDigest', v_surf, C||'structuralDigest', ckp._structural_digest(v_comp))
          ELSE jsonb_build_object(C||'surfaceDigest', v_surf, C||'sourceDigest', v_src) END);
      END LOOP;
      UPDATE ckp.kernel_epoch SET surface_digest = v_surf WHERE kernel = p_project AND epoch = 0;
    END IF;
  END;

  RETURN jsonb_build_object('ok', true, 'kernel', v_kid, 'graph', v_iri,
                            'project', v_pid, 'ownedBy', v_owner, 'organs', 3, 'agreement', v_rule);
END;
$function$;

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
           || jsonb_build_object('epoch', ckp._epoch_of(v_proj), 'memory', ckp._memory(v_proj), 'proposals', ckp._proposals_waiting(v_proj), 'changedModules', ckp._changed_modules(v_proj)) || ckp._my_wave();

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
    'adoption.check', 'affordances', 'authority.mine', 'concept.match', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.provenance', 'instance.query', 'instance.reach', 'instance.snapshot', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'proposal.recall', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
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
  PERFORM ckp._clear(v_scratch_g);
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
  v_validation := ckp._validate(v_scratch_g::int, ckp._composed_shapes(p_project));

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

CREATE OR REPLACE FUNCTION ckp._has_kernel(p_kernel text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.body->>'@id' = 'urn:ckp:'||p_kernel||'/kernel' AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel')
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

  IF p_kind = 'bot' AND p_kernel IS NOT NULL AND v_conflict IS NULL AND NOT ckp._has_kernel(p_kernel) THEN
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

  -- 2. SEAL the Proposal{pending} — DATA about the type, not yet the type. ckp.seal writes the
  --    instance + ledger + proof HMAC chain, and judges it by ProposalShape. (0.6.4: once, not here before it too.)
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

CREATE OR REPLACE FUNCTION ckp._entry(p_id text, p_body jsonb, p_key text, p_prev bigint, p_at timestamptz, p_satisfied jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_sha    text := encode(digest(convert_to(p_body::text,'UTF8'),'sha256'),'hex');
  v_sig    text := encode(hmac(v_sha, p_key, 'sha256'),'hex');
  v_at     text := to_char(p_at,'YYYY-MM-DD"T"HH24:MI:SS"Z"');
  v_ops    text[];
  v_says   text[];
  -- THE PROOFS. The first one proves the bytes.
  v_proofs jsonb := jsonb_build_array(jsonb_build_object('at', '', 'method', 'hmac+sha256', 'digest', v_sha, 'says', 'proof'));
  v_proof  jsonb;
  v_ob     text;
  v_res    text;
  v_gref   text;
BEGIN
  v_ops := ARRAY[format($t$
    @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
    <urn:ckp:led:%s> a ckp:LedgerEntry ;
      ckp:about <%s> ; ckp:bodySha "%s" ; ckp:sig "%s" ;
      ckp:prev %s ;
      ckp:ts "%s"^^xsd:dateTime .$t$,
    p_id, p_id, v_sha, v_sig,
    -- v3.11 LedgerEntryShape demands ckp:prev (minCount 1, xsd:integer) — the
    -- chain position, which v3.8 left implicit in the relational prev_seq.
    -- Genesis encodes as 0: the column stays NULL (no referent), the protocol
    -- statement is "nothing precedes me", and a bare Turtle integer is
    -- xsd:integer, matching the declared datatype.
    COALESCE(p_prev, 0)::text, v_at)];
  v_says := ARRAY['ledger entry fails ckp:LedgerEntryShape'];

  -- One proof per SATISFIED obligation (0.4.65, §5b) — same digest,
  -- method naming the agreement ('obligation:<name>'). ckp.proof's absent
  -- uniqueness is the placed joint this stands on: the hmac row proves the
  -- bytes, each obligation row proves one agreed check held when they sealed.
  FOR v_ob IN SELECT jsonb_array_elements_text(COALESCE(p_satisfied, '[]'))
  LOOP
    v_proofs := v_proofs || jsonb_build_object('at', ':'||v_ob, 'method', 'obligation:'||v_ob, 'digest', v_sha, 'says', 'obligation proof '||v_ob);
  END LOOP;

  -- IDENTITY EVIDENCE (0.4.70) — the sealed half of the identity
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
      p_id, v_proof->>'at', p_id, v_proof->>'method', v_proof->>'digest', v_at);
    v_says := v_says || ((v_proof->>'says')||' fails ckp:ProofShape');
  END LOOP;
  RETURN jsonb_build_object('sha', v_sha, 'sig', v_sig, 'ops', to_jsonb(v_ops), 'says', to_jsonb(v_says), 'proofs', v_proofs);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._only_forward(p_shapes bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
  SELECT NOT EXISTS (SELECT 1 FROM (SELECT DISTINCT q.predicate_id AS id FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_shapes, -1)) p JOIN pgrdf._pgrdf_dictionary d ON d.id = p.id
    WHERE starts_with(d.lexical_value, 'http://www.w3.org/ns/shacl') AND d.lexical_value <> ALL (ARRAY(SELECT 'http://www.w3.org/ns/shacl#'||w FROM unnest(ARRAY[
      'targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'property', 'path', 'alternativePath', 'zeroOrMorePath', 'oneOrMorePath', 'zeroOrOnePath', 'node', 'and', 'or', 'not', 'xone',
      'class', 'datatype', 'nodeKind', 'in', 'hasValue', 'minCount', 'maxCount', 'minLength', 'maxLength', 'pattern', 'flags', 'minInclusive', 'maxInclusive', 'minExclusive', 'maxExclusive',
      'languageIn', 'uniqueLang', 'equals', 'disjoint', 'lessThan', 'lessThanOrEquals', 'qualifiedValueShape', 'qualifiedMinCount', 'qualifiedMaxCount', 'qualifiedValueShapesDisjoint',
      'closed', 'ignoredProperties', 'deactivated', 'severity', 'message', 'name', 'description', 'order', 'group', 'defaultValue', 'declare', 'prefix', 'prefixes', 'namespace']) w)))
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
      -- 0.6.4 — ONE CHECK FOR THE RECORD AND WHAT IS WRITTEN ABOUT IT. On a full door each check costs the
      -- engine some 50 ms, whatever is in it. The joined rules have the law in them, so they judge the ledger
      -- entry and the proof too. Only where neither text can change what is said about the other: the rules look
      -- nowhere but forward from a record, and it names no such entry. An obligation leaves a proof of its own,
      -- and is asked after this. Anything found is found again with the record alone, and that is what counts.
      SELECT max(seq) INTO v_prev FROM ckp.ledger;
      IF v_cand !~ 'urn:ckp:(led|prf):' AND ckp._only_forward(v_comp) AND NOT EXISTS (SELECT 1 FROM ckp.proof_obligations o WHERE o.active AND o.target_type = v_type) THEN
        v_entry := ckp._entry(p_instance_id, p_body || v_stamps, v_identity_key, v_prev, v_now, NULL);
        BEGIN
          v_report := ckp.validate_report(concat_ws(E'\n', v_cand, v_entry->'ops'->>0, v_entry->'ops'->>1, v_entry->'ops'->>2, v_entry->'ops'->>3), v_comp);
          v_held   := (v_report->>'conforms' = 'true' OR v_report->'violations' <> '[]')
                      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_report->'violations') r WHERE r->>'focusNode' ~ 'urn:ckp:(led|prf):');
        EXCEPTION WHEN OTHERS THEN
          -- a rule of a module about proofs can be one that the engine stops at. Alone they were never asked of it.
          v_report := NULL; v_held := false;
          IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN PERFORM pgrdf.shmem_reset(); END IF;
        END;
      END IF;
      IF v_report IS NULL OR v_report->>'conforms' <> 'true' OR v_report->'violations' <> '[]' THEN v_report := ckp.validate_report(v_cand, v_comp); END IF;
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
  INSERT INTO ckp.instances(id, body) VALUES (p_instance_id, p_body)
  ON CONFLICT (id) DO UPDATE SET body = EXCLUDED.body, ts_updated = v_now;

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

CREATE OR REPLACE FUNCTION ckp.snapshot(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_req text := NULLIF(current_setting('ckp.requester', true), ''); v_rows jsonb;
BEGIN
  -- F-E: a bulk replay requires an explicit grant on the requester. 0.6.4: who that is, the login says. A name
  -- in the message was believed before.
  IF v_req IS NULL OR NOT ckp.has_grant(v_req, 'snapshot') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'snapshot_not_granted', 'sqlstate', '42501', 'requester', v_req);
  END IF;
  SELECT jsonb_agg(jsonb_build_object('id', id, 'type', body->>'type') ORDER BY id) INTO v_rows FROM ckp.instances;
  RETURN jsonb_build_object('ok', true, 'requester', v_req,
                            'count', COALESCE(jsonb_array_length(v_rows), 0),
                            'instances', COALESCE(v_rows, '[]'::jsonb));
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

CREATE OR REPLACE FUNCTION ckp._reap()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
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
  --   named as one  ·  EMPTY  ·  its pid is not an active backend.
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
  -- 0.6.4: all names a connection keeps something under, and the rules it had loaded to check against, which
  -- are only a copy.
  IF to_regprocedure('pgrdf.drop_graph(bigint,boolean)') IS NOT NULL THEN
    SELECT COALESCE(array_agg(g.graph_id), ARRAY[]::bigint[]) INTO dead_ids
      FROM (SELECT x.graph_id, substring(x.iri from '^urn:ckp:(?:validate-scratch|vreport-scratch|validate|apply|stage):([0-9]{1,9})(?::law|:rules)?$')::int AS pid FROM pgrdf._pgrdf_graphs x WHERE x.iri LIKE 'urn:ckp:%') g
     WHERE g.pid <> pg_backend_pid()
       AND NOT EXISTS (SELECT 1 FROM pg_stat_activity a WHERE a.pid = g.pid);

    FOREACH one_id IN ARRAY dead_ids LOOP
      EXIT WHEN reaped >= 25;
      BEGIN
        DELETE FROM ckp.rules_loaded WHERE graph_id = one_id;
        CONTINUE WHEN NOT FOUND AND EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = one_id);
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
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._clear(p_graph bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
BEGIN
  IF EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_graph, -1)) THEN PERFORM pgrdf.clear_graph(p_graph); END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._judge(p_ttl text, p_shapes integer, p_base text)
 RETURNS jsonb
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
  v_iri    text := 'urn:ckp:validate-scratch:'||pg_backend_pid();
  v_graph  bigint := pgrdf.graph_id(v_iri);
  v_report jsonb;
BEGIN
  IF v_graph IS NULL THEN PERFORM ckp._reap(); v_graph := pgrdf.add_graph(v_iri); END IF;
  PERFORM ckp._clear(v_graph);
  PERFORM pgrdf.parse_turtle(p_ttl, v_graph, p_base);
  v_report := ckp._validate(v_graph::int, p_shapes);
  PERFORM ckp._clear(v_graph);
  RETURN v_report;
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
  v_scratch := pgrdf.add_graph('urn:ckp:validate-scratch:'||pg_backend_pid());
  PERFORM ckp._clear(v_scratch);
  BEGIN
    PERFORM pgrdf.parse_turtle(v_ttl, v_scratch, 'urn:ckp:validate#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM ckp._clear(v_scratch);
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
  v_report := ckp._validate(v_scratch::int, v_comp);
  PERFORM ckp._clear(v_scratch);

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

CREATE OR REPLACE FUNCTION ckp.validate_report(p_ttl text, p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_report  jsonb := ckp._judge(p_ttl, p_shapes_graph, 'urn:ckp:vreport#');   -- Ring-1: full sh:ValidationReport
BEGIN
  RETURN jsonb_build_object(
    'conforms',   COALESCE((v_report->>'conforms')::boolean, false),
    'violations', COALESCE(v_report->'results', '[]'::jsonb));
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
  v_about     text := p_payload->>'about';   -- the Proposal @id (IRI)
  -- VoteShape declares ckp:voteValue; this read only 'value', so a caller using
  -- the declared name got invalid_vote_value. Accept both.
  v_value     text := COALESCE(p_payload->>'value', p_payload->>'voteValue');
  v_reason    text := NULLIF(btrim(p_payload->>'reason'), '');
  v_client    text := NULLIF(btrim(p_payload->>'client'), '');
  v_prop      jsonb;
  v_vid       text;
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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
