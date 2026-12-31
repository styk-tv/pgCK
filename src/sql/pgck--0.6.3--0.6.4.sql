-- pgck 0.6.3 -> 0.6.4
--
-- A door that is full, or that several chats write to at the same time, stays quick. Everything that was
-- recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;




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
         COALESCE(array_agg(x.id) FILTER (WHERE x.n IN ('http://www.w3.org/1999/02/22-rdf-syntax-ns#first', 'http://www.w3.org/1999/02/22-rdf-syntax-ns#rest')
           OR x.sh AND x.n NOT IN ('targetClass', 'targetSubjectsOf', 'targetObjectsOf', 'targetNode', 'path', 'class', 'datatype', 'nodeKind', 'severity', 'equals', 'disjoint', 'lessThan', 'lessThanOrEquals')), '{}'),
         -- what one rule says here depends on others beside it: then all of them are read, as before
         COALESCE(bool_or(x.sh AND x.n IN ('qualifiedValueShapesDisjoint', 'parameter', 'validator', 'nodeValidator', 'propertyValidator', 'entailment')), true)
    INTO v_sh, v_type, v_subject, v_object, v_always, v_leads, v_whole
    FROM (SELECT p.id, starts_with(d.lexical_value, 'http://www.w3.org/ns/shacl#') AS sh, regexp_replace(d.lexical_value, '^http://www\.w3\.org/ns/shacl#', '') AS n
            FROM (SELECT DISTINCT q.predicate_id AS id FROM pgrdf._pgrdf_quads q WHERE q.graph_id = p_shapes) p JOIN pgrdf._pgrdf_dictionary d ON d.id = p.id) x;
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
    SELECT p_shapes, p_state, s.about, s.term, array_agg(DISTINCT r.node) FROM starts s JOIN reach r ON r.start = s.node GROUP BY s.about, s.term;
    IF FOUND THEN RETURN; END IF;
  END IF;
  INSERT INTO ckp.rule_parts (graph_id, state, about, term, nodes) VALUES (p_shapes, p_state, 'whole', 0, '{}');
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
  v_rules  bigint;
  v_what   text;
BEGIN
  IF EXISTS (SELECT 1 FROM ckp.rule_parts r WHERE r.graph_id = p_shapes AND r.about = 'whole') THEN RETURN p_shapes; END IF;
  SELECT array_agg(DISTINCT q.object_id) FILTER (WHERE q.predicate_id = ANY (v_is)), array_agg(DISTINCT q.predicate_id) INTO v_types, v_props
    FROM pgrdf._pgrdf_quads q WHERE q.graph_id = COALESCE(p_data, -1);
  SELECT COALESCE(array_agg(DISTINCT n ORDER BY n), '{}') INTO v_nodes FROM ckp.rule_parts r CROSS JOIN LATERAL unnest(r.nodes) n
   WHERE r.graph_id = p_shapes AND r.state = p_state
     AND (r.about = 'type' AND r.term = ANY (v_types) OR r.about IN ('subject', 'object') AND r.term = ANY (v_props) OR r.about = 'always');
  -- The law judges what the door writes itself, the same few types with every record: they stay loaded.
  v_rules := pgrdf.add_graph('urn:ckp:validate-scratch:'||pg_backend_pid()||CASE WHEN p_shapes = pgrdf.graph_id('urn:ckp:core') THEN ':law' ELSE ':rules' END);
  v_what  := concat_ws(' ', p_shapes, p_state, md5(array_to_string(v_nodes, ' ')));
  IF EXISTS (SELECT 1 FROM ckp.rules_loaded l WHERE l.graph_id = v_rules AND l.what = v_what) THEN RETURN v_rules; END IF;
  PERFORM pgrdf.clear_graph(v_rules);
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
     WHERE g.iri ~ '^urn:ckp:validate-scratch:[0-9]+(:law|:rules)?$'
       AND split_part(g.iri, ':', 4)::int <> pg_backend_pid()
       AND NOT EXISTS (SELECT 1 FROM pg_stat_activity a WHERE a.pid = split_part(g.iri, ':', 4)::int);

    FOREACH one_id IN ARRAY dead_ids LOOP
      EXIT WHEN reaped >= 25;
      BEGIN
        -- 0.6.4: rules that were loaded to check against are only a copy, and go with their connection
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
  -- Bench-proven form (2026-08-08): the graph
  -- is materialized BEFORE validation. pgrdf.validate does not entail and
  -- entailment is per-graph, so without this the candidate's rdf:type closure
  -- is invisible to targetClass resolution and a malformed entry can conform
  -- vacuously — the PASS-10/PASS-17 failure shape, at the innermost gate.
  PERFORM pgrdf.clear_graph(scratch_id);
  PERFORM pgrdf.parse_turtle(ttl, scratch_id, 'urn:ckp:scratch#');
  PERFORM pgrdf.materialize(scratch_id);
  report := ckp._validate(scratch_id::int, shapes_graph_id);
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
  v_report := ckp._validate(v_scratch::int, v_comp);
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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
