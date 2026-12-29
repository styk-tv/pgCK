-- pgck 0.5.2 -> 0.5.3
--
-- A workspace remembers what was decided: decision.record and decision.recall, answered with
-- kernel.vote under the kernel's own rule.
--
-- A workspace is who acts, and the chat it acted from is a label (ckp:session).
--
-- The law gains both. A database keeps its loaded core until ckp.boot() runs again; until
-- then decision.record answers law_without_decisions.

-- 0.5.3 — a workspace's decisions, found without reading every record.
CREATE INDEX IF NOT EXISTS instances_decisions_idx ON ckp.instances
  ((body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy'))
  WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision';

INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','decision.record',      'input.kernel.pgck.action.decision.record',      'instance'),
  ('pgck','decision.recall',      'input.kernel.pgck.action.decision.recall',      'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('governed_record',            '42501', 'kernels, projects, votes, proposals and decisions change only through the verbs that govern them'),
  ('topic_decided',              '55000', 'this topic already has a decision, in the reply''s `current`. Agree with it, or replace it by naming its id in `replaces`'),
  ('decision_required',          '22004', 'decision.record needs `decision`: what was decided, in one sentence'),
  ('topic_required',             '22004', 'decision.record needs `topic`: a short name for what is decided, such as sequence-owner'),
  ('invalid_topic',              '22023', 'a topic is lowercase words joined with -, at most 60 characters'),
  ('invalid_state',              '22023', 'decision.recall takes state waiting, settled, replaced, rejected, withdrawn or all'),
  ('unknown_decision',           '42704', '`replaces` must name a settled decision of this kernel'),
  ('not_your_workspace',         '42501', 'a decision is recorded only by the workspace it belongs to, or by its person. Everyone may read it'),
  ('decision_not_waiting',       '55000', 'this decision is no longer open. A settled one is changed by recording a new one that replaces it, or withdrawn with instance.retire'),
  ('law_without_decisions',      '55000', 'the loaded law predates decisions. The operator runs CALL ckp.boot() once')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;

CREATE OR REPLACE FUNCTION ckp._project_explain()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  -- ONE definition of "which project is this". Twelve call sites resolved it
  -- inline in two spellings that DISAGREED on the empty string: ckp.dispatch
  -- mapped '' to '', everything else mapped '' to 'demo' -- so an empty GUC
  -- sent the affordance lookup and the write to different kernels.
  --
  -- The 'demo' fallback is itself a real kernel name, which makes it a landing
  -- site for writes that belong to nobody. It lives HERE now, in one place, so
  -- it can be made fail-closed in a single edit instead of twelve.
  CANON   text := '^[a-z0-9]+(-[a-z0-9]+)*$';
  v_raw   text := NULLIF(current_setting('ckp.project', true), '');
  v_kid   text;
  v_hits  text[];
  v_ask   text;
BEGIN
  -- 0.4.79 — CLAUSE 0: NO KERNEL NAMED. This slot held 'demo' from the repo's
  -- first day (816e9e3, 2026-05-16) and propagated to 14 load-bearing sites: an
  -- EXAMPLE became infrastructure because no gate could refuse a default. It
  -- invented a jurisdiction, so facts sealed declaring themselves governed by
  -- urn:ckp:demo/kernel/ck -- a graph with ZERO quads, measured on a fresh boot
  -- of the current release. Now: absent means ABSENT. The law is still readable
  -- (surface.declared, surface.typecheck, instance.validate all work core-only);
  -- what refuses is SEALING, because M2 (producedBy) is not optional -- a fact
  -- must name whose law governs it. Not having germinated is a complete and
  -- correct state, not a fault.
  IF v_raw IS NULL THEN
    RETURN jsonb_build_object('project', NULL, 'clause',
      'clause 0 - no kernel named (ckp.project unset). The law is in force and readable; sealing refuses until a kernel is named, because a fact must say whose law governs it.',
      'hits', '[]'::jsonb);
  END IF;
  v_kid := 'urn:ckp:'||v_raw||'/kernel';
  -- 1. a CANONICAL spelling with its own sealed kernel wins outright. This is the
  --    common path and costs one indexless scan of a small table. The canonical
  --    guard is load-bearing: without it a non-canonical twin resolves to itself
  --    and the split it exists to close survives (measured — see above).
  IF v_raw ~ CANON AND EXISTS (SELECT 1 FROM ckp.instances i
              WHERE i.body->>'type' = N||'Kernel' AND i.body->>'@id' = v_kid) THEN
    RETURN jsonb_build_object('project', v_raw, 'clause',
      'clause 1 — canonical, and it carries its own sealed ckp:Kernel', 'hits', to_jsonb(v_hits));
  END IF;
  -- 2/3. resolve case-insensitively against the CANONICAL sealed kernels — the
  --      ones a germination today would have produced.
  SELECT array_agg(DISTINCT i.body->>'@id') INTO v_hits
    FROM ckp.instances i
   WHERE i.body->>'type' = N||'Kernel'
     AND lower(i.body->>'@id') = lower(v_kid)
     AND regexp_replace(i.body->>'@id', '^urn:ckp:(.*)/kernel$', '\1') ~ CANON;
  IF v_hits IS NOT NULL AND array_length(v_hits, 1) = 1 THEN
    RETURN jsonb_build_object('project', regexp_replace(v_hits[1], '^urn:ckp:(.*)/kernel$', '\1'),
      'clause', 'clause 2 — resolved onto the one CANONICAL SEALED kernel that answers to this name',
      'hits', to_jsonb(v_hits));
  ELSIF v_hits IS NOT NULL AND array_length(v_hits, 1) > 1 THEN
    -- RAISE takes only `%`; a `%L` here would print the value followed by a
    -- literal L. Format first, raise the formatted string. (Caught by the
    -- negative control, which is the argument for having written one.)
    RAISE EXCEPTION '%', format(
      'ckp._project: kernel id %L is ambiguous — %s sealed kernels answer to it case-insensitively (%s). One kernel must have one spelling; resolve it by governance (seal a ckp:Supersession for the one that is not authoritative) rather than by guessing here.',
      v_raw, array_length(v_hits, 1), array_to_string(v_hits, ', '));
  END IF;
  -- 4. NO SEALED KERNEL — RESOLVE ONTO THE SPELLING THAT HAS SUBSTANCE.
  --
  -- 0.4.54, and this gap was exposed by pgRDF's own report, not by pgCK. The
  -- 0.4.51 rule resolved case only against SEALED kernels, so it closed the split
  -- for pgck — which happens to have one — and did NOTHING for a kernel that
  -- exists only as a GRAPH. Measured with pgCK's own project.resolve verb:
  --     pgrdf -> clause 4 -> pgrdf   (urn:ckp:pgrdf/kernel/ck EMPTY)
  --     pgRDF -> clause 5 -> pgRDF   (urn:ckp:pgRDF/kernel/ck, 25 triples, their doctrine)
  -- sealedKernelsMatching [] for both. Two spellings, two surfaces, and the fix
  -- shipped to end exactly that could not see it. A rule that only works for
  -- kernels shaped like mine is not a rule.
  --
  -- The ordering principle is NOT "prefer the canonical spelling" — it is PREFER
  -- THE SPELLING WITH SUBSTANCE, sealed beating graph, because the substrate must
  -- derive from a fact rather than from a preference about names. Pointing pgrdf
  -- at its empty canonical graph would be canonically tidy and would lose their
  -- doctrine, which is the wrong trade every time.
  --
  -- Migration path, deliberately: the day a kernel seals a ckp:Kernel under its
  -- canonical name, clauses 1-2 take over and BOTH spellings resolve there. This
  -- clause retires itself; it is not a permanent tolerance.
  -- 0.5.3: looked up by name. This used to read every graph in the store to find one, four
  -- times for each new kernel.
  SELECT array_agg(DISTINCT g.iri) INTO v_hits FROM pgrdf._pgrdf_graphs g
   WHERE lower(g.iri) = lower(format('urn:ckp:%s/kernel/ck', v_raw))
     AND pgrdf.count_quads(g.graph_id) > 0;
  IF v_hits IS NOT NULL AND array_length(v_hits, 1) = 1 THEN
    RETURN jsonb_build_object('project', regexp_replace(v_hits[1], '^urn:ckp:(.*)/kernel/ck$', '\1'),
      'clause', 'clause 4 — no sealed kernel anywhere; resolved onto the one spelling whose kernel GRAPH has substance',
      'hits', to_jsonb(v_hits));
  ELSIF v_hits IS NOT NULL AND array_length(v_hits, 1) > 1 THEN
    RAISE EXCEPTION '%', format(
      'ckp._project: kernel id %L is ambiguous — %s non-empty kernel graphs answer to it case-insensitively (%s), and none carries a sealed ckp:Kernel to break the tie. Seal a ckp:Kernel under the canonical spelling; that resolves it permanently.',
      v_raw, array_length(v_hits, 1), array_to_string(v_hits, ', '));
  END IF;
  -- 5. nothing behind any spelling. A canonical name is the germination path and
  --    MUST stay open, or kernel.germinate is unreachable for every project that
  --    does not exist yet.
  IF v_raw ~ CANON THEN
    RETURN jsonb_build_object('project', v_raw, 'clause',
      'clause 5 — canonical, nothing sealed or graphed behind it yet; the germination path stays open',
      'hits', '[]'::jsonb);
  END IF;
  -- 6. neither a seal nor a graph stands behind this name. Refuse with the slug,
  --    the same message germination gives, so the two doors teach one rule.
  RAISE EXCEPTION '%', format(
    'ckp._project: kernel id %L is not canonical, no sealed kernel carries it and no kernel graph stands behind it. A project name is lowercase, dashes optional, one transport segment — use %L. (ckp.germinate_kernel refuses the same name; this door now applies the same rule, so a fact can never be sealed into a project that could not be germinated.)',
    v_raw, ckp._slug(regexp_replace(v_raw, '^.*[:/]', '')));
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
BEGIN
  v_core   := pgrdf.add_graph('urn:ckp:core');
  -- 0.4.79 -- CORE-ONLY IS A REAL STATE. Composition is the act of unioning a
  -- kernel's own graph and its sealed Adoptions INTO core. With no kernel there
  -- is nothing to union, so the surface simply IS core -- returned directly
  -- rather than copied into an invented urn:ckp:<somebody>/shapes/composed.
  -- Reads and validation work here; sealing refuses in _derived_stamps.
  IF p_project IS NULL OR btrim(p_project) = '' THEN
    RETURN v_core;
  END IF;
  v_kernel := pgrdf.add_graph(format('urn:ckp:%s/kernel/ck', p_project));
  v_comp   := pgrdf.add_graph(format('urn:ckp:%s/shapes/composed', p_project));
  PERFORM pgrdf.clear_graph(v_comp);
  PERFORM pgrdf.copy_graph(v_core,   v_comp);
  PERFORM pgrdf.copy_graph(v_kernel, v_comp);
  -- A2: every graph a sealed unsuperseded Adoption names joins the surface.
  -- Module-IRI-is-graph-IRI: the adopts value IS the graph. Fail CLOSED on a
  -- dangling or empty reference — a vanished module silently narrowing the
  -- gate is un-enforcement nobody would see.
  FOREACH v_iri IN ARRAY ckp._adopted_graphs(p_project) LOOP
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
    CONTINUE WHEN p_exclude IS NOT NULL AND v_iri = p_exclude;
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
  RETURN v_comp;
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
  v_iri_re   text := '^[A-Za-z][A-Za-z0-9+.:#/_-]*$';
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
    -- detail.properties[] WAS ACCEPTED AND SILENTLY DROPPED. The op emitted one
    -- quad (<class> a owl:Class) and reported graph_changed:true, so a caller
    -- who declared constraints got a class carrying none and no complaint --
    -- the same family as detail/proposalDetail and the inert epoch. Reported by
    -- pgCK.MCP against urn:ckp:pgck-mcp/type/ToolProjection: two property
    -- shapes sent, one quad applied, nothing validatable.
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
             '<'||v_class||'> a owl:Class .';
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
            ||' <'||C||'onBehalfOf> <'||C||'session>'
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
           v_ttl;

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

CREATE OR REPLACE FUNCTION ckp._derived_stamps(p_subj text, p_type text, p_project text, p_participant text, p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N     text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_ep  int;
  v_shp text;
  v_giri text;
  v_out jsonb := '{}'::jsonb;
BEGIN
  IF p_subj IS NULL OR p_type IS NULL THEN RETURN '{}'::jsonb; END IF;

  -- 0.4.79 -- M2 IS NOT OPTIONAL. producedBy names the kernel whose law governs
  -- this fact. With no kernel named this built 'urn:ckp:'||NULL||'/kernel/ck',
  -- and before clause 0 it built urn:ckp:demo/kernel/ck -- a jurisdiction that
  -- was never germinated. A fact governed by nobody is worse than a refused one.
  IF p_project IS NULL OR btrim(p_project) = '' THEN
    RAISE EXCEPTION 'ckp.seal: no kernel named, so this fact cannot carry M2 (producedBy) -- and a fact must say whose law governs it. The law IS loaded and readable: surface.declared, surface.typecheck and instance.validate all answer core-only. To seal, name your kernel: SELECT set_config(''ckp.project'', ''<your-kernel>'', true), or germinate one. (Until 0.4.79 this silently landed in the project ''demo'', whose kernel graph is empty.)';
  END IF;

  -- producedBy — the kernel that processed this instance. Server-derived.
  v_out := v_out || jsonb_build_object(N||'producedBy', 'urn:ckp:'||p_project||'/kernel/ck');

  -- createdBy — the resolved participant. Never from the payload; the caller's
  -- own claim was stripped before this ran.
  IF p_participant IS NOT NULL THEN
    v_out := v_out || jsonb_build_object(N||'createdBy', p_participant);
  END IF;

  -- 0.4.107 (C-7) — onBehalfOf, SERVER-DERIVED, ABSENCE IS THE SIGNAL. When an
  -- agent's verified connection acts for a participant, the trusted ingress
  -- sets ckp.on_behalf_of beside ckp.requester (exactly as it sets requester:
  -- from the verified connection, never the payload — a body carrying its own
  -- claim had it stripped before this ran). Present ⇒ an Agent sealed on that
  -- participant's behalf; absent ⇒ the participant acted directly. The two
  -- must stay distinguishable, so a value equal to the actor itself is NOT
  -- stamped — "on behalf of myself" is acting directly, and stamping it would
  -- erase the distinction the property exists to carry.
  DECLARE v_obo text := NULLIF(trim(COALESCE(current_setting('ckp.on_behalf_of', true), '')), '');
  BEGIN
    IF v_obo IS NOT NULL THEN
      -- urn_normalise, matching createdBy's own derivation two lines up — one
      -- normaliser for both identity stamps, or the same person diverges into
      -- two IRIs the moment their name carries an edge character.
      v_obo := 'urn:ckp:participant:'||ckp.urn_normalise(v_obo);
      IF v_obo IS DISTINCT FROM p_participant THEN
        v_out := v_out || jsonb_build_object(N||'onBehalfOf', v_obo);
      END IF;
    END IF;
  END;

  -- 0.5.3 — session: which chat of the workspace it was. A label for people to find the
  -- conversation again. Nothing is allowed or refused because of it.
  IF ckp._session() IS NOT NULL THEN
    v_out := v_out || jsonb_build_object(N||'session', ckp._session());
  END IF;

  -- sealedAtEpoch — the producing kernel's epoch at seal. Carried as a JSON
  -- number so a re-projection of the stored body yields xsd:integer, which is
  -- what InstanceShape declares.
  SELECT epoch INTO v_ep FROM ckp.kernel_epoch WHERE kernel = p_project;
  v_out := v_out || jsonb_build_object(N||'sealedAtEpoch', to_jsonb(COALESCE(v_ep,0)));

  -- conformsToShape — the declared shape that targets this type, resolved from the
  -- same graph the gate validates against. Absent => omitted rather than invented.
  IF p_shapes_graph IS NOT NULL THEN
    SELECT iri INTO v_giri FROM pgrdf._pgrdf_graphs WHERE graph_id = p_shapes_graph;
    SELECT j->>'s' INTO v_shp FROM pgrdf.sparql(format($q$
        PREFIX sh: <http://www.w3.org/ns/shacl#>
        SELECT ?s WHERE { GRAPH <%s> { ?s sh:targetClass <%s> } } LIMIT 1
      $q$, v_giri, p_type)) j;
    IF v_shp IS NOT NULL THEN
      v_out := v_out || jsonb_build_object(N||'conformsToShape', v_shp);
    END IF;
  END IF;
  RETURN v_out;
END;
$function$
;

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

  -- onBehalfOf and session are left out on purpose. Classes that were closed before these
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
  RETURN v_ttl;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._set_kernel_policy(p_prop jsonb, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  -- the sealed body keeps proposalDetail under its BARE key, unlike proposalOp
  v_field text  := p_prop->'proposalDetail'->>'field';
  v_val   jsonb := p_prop->'proposalDetail'->'value';
  v_upd   jsonb;
BEGIN
  IF v_field IS NULL OR v_val IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_patch', 'sqlstate', '22023',
      'hint', 'set_kernel_policy needs {field, value}');
  END IF;
  PERFORM set_config('ckp.governed_act', 'on', true);
  v_upd := ckp.update_typed(jsonb_build_object(
             'id', 'urn:ckp:'||p_project||'/kernel',
             'patch', jsonb_build_object(C||v_field, v_val)));
  PERFORM set_config('ckp.governed_act', '', true);
  IF (v_upd->>'ok') IS DISTINCT FROM 'true' THEN
    -- the refusal travels VERBATIM. A policy refused by the shape gate must
    -- say which clause refused it, not be flattened into "apply failed".
    RETURN jsonb_build_object('ok', false, 'error', 'policy_apply_refused', 'sqlstate', '55000',
      'field', v_field, 'detail', v_upd);
  END IF;
  RETURN jsonb_build_object('ok', true, 'policy', jsonb_build_object('field', v_field, 'value', v_val));
END;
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
                              ELSE 'policy_apply_refused' END;
  v_res    jsonb;
  v_told   text;
BEGIN
  BEGIN
    PERFORM ckp._op_to_ttl(p_prop);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_translate_failed', 'sqlstate', '22023', 'detail', SQLERRM);
  END;
  IF v_op NOT IN ('set_kernel_policy', 'add_affordance', 'add_proof_obligation') THEN
    RETURN NULL;
  END IF;

  BEGIN
    PERFORM set_config('ckp.project', p_project, true);
    v_res := '{"ok": true}';
    IF v_op = 'set_kernel_policy' THEN
      v_res := ckp._set_kernel_policy(p_prop, p_project);
    ELSIF v_op = 'add_proof_obligation' THEN
      PERFORM ckp.register_proof_obligation(p_prop, p_project, 0);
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
    v_applied := jsonb_build_object('graph_changed', true, 'applied_quads', v_ga->'applied_quads');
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

  -- 4c-bis. DELEGATE AFFORDANCE (0.4.113, finding-1790274701975363000) — an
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

  -- 0.4.90 (L-6 / R5.3, CK.Lib.Js) — THE SUCCESS PATH CARRIES THE PAIR TOO.
  -- The REFUSAL path returned approvals AND quorum (see quorum_not_met above);
  -- the success path returned approvals alone, so a caller reading a successful
  -- apply could not tell 1-of-1 from 3-of-3 without a second read. The pair is
  -- the whole meaning: an approval count without the bar it cleared is not a
  -- number. `rehearsal` states the standing rule out loud rather than leaving
  -- the reader to infer it — quorum 1 means proposer, voter and applier may be
  -- the same identity, which is a rehearsal of governance, not consensus, and
  -- this substrate says so every time rather than once in a document.
  RETURN jsonb_build_object('ok', true, 'proposal', v_about, 'state', 'applied', 'epoch', v_epoch,
                            'op', v_op, 'approvals', v_approvals, 'quorum', v_quorum,
                            'rehearsal', (v_quorum = 1),
                            'quorumNote', CASE WHEN v_quorum = 1
                              THEN 'quorum 1 — proposer, voter and applier may be one identity. This is REHEARSAL, not consensus.'
                              ELSE format('quorum %s cleared by %s DISTINCT non-anonymous identities', v_quorum, v_approvals) END,
                            'applied', v_applied,
                            'verified', ckp.verify(v_pid));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._is_envelope(p_payload jsonb, p_key text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT p_key IN ('action', 'timestamp') AND COALESCE(p_payload->>'action', '') IN ('instance.create', 'instance.validate');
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
    -- one field they already sent. pgCK.MCP lost two calls to exactly this
    -- (F9) before reading the spec. Name the shape instead of the field.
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

  v_local := regexp_replace(v_type, '^.*[/#]', '');
  v_ns    := regexp_replace(v_type, '[^/#]*$', '');
  v_iid   := lower(v_local) || '-' || (extract(epoch from clock_timestamp())*1e9)::bigint::text;

  -- 0.4.51: the SAME map validate_instance uses. It read the kernel graph while
  -- validate read composed, so validate and create could resolve one JSON key to
  -- two different IRIs. See ckp._propmap.
  v_propmap := ckp._propmap(v_type, v_proj);

  v_body := jsonb_build_object('type', v_type, '@id', 'ckp://' || v_local || '#' || v_iid);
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
      -- 0.4.113 (finding-1790275356381905000) — MINTED, AND SAID. The seal stands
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

CREATE OR REPLACE FUNCTION ckp.germinate_kernel(p_project text, p_label text DEFAULT NULL,
                                                -- 0.4.81: DEFAULT NULL, not
                                                -- 'personal'. NULL is the ABSENCE
                                                -- itself; ProjectShape then refuses
                                                -- on minCount/sh:in and names the
                                                -- clause, instead of the substrate
                                                -- choosing a kind nobody asked for.
                                                p_kind text DEFAULT NULL,
                                                -- 0.5.2: who must agree to a change.
                                                -- Left out, it follows the kind.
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
  v_rule   text := COALESCE(p_agreement, CASE p_kind WHEN 'personal' THEN 'bot' WHEN 'shared' THEN 'bot+bot' END);
  v_kind   text := CASE p_agreement WHEN 'bot' THEN 'personal' WHEN 'human' THEN 'personal'
                                    WHEN 'bot+bot' THEN 'shared' WHEN 'bot+human' THEN 'shared' ELSE p_kind END;
BEGIN
  IF p_agreement IS NOT NULL AND p_agreement NOT IN ('bot', 'bot+bot', 'bot+human', 'human') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023',
      'error', 'invalid_agreement', 'value', p_agreement,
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
  -- ('urn:ckp:project:ck-lib-js') germinated a graph named
  -- <urn:ckp:urn:ckp:project:ck-lib-js/kernel/ck> -- structurally valid, and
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

  -- 0.4.89 (F-TAKEOVER, finding-1788052032938005000): germination CLEARS the kernel
  -- graph and re-stamps ownedBy, and until now nothing refused a SECOND germination
  -- of a project someone else owns. Every verified identity holds publish on every
  -- ROSTERED segment (auth_callout::permissions_for mints input.kernel.<k>.id.<own
  -- sub>.action.> per roster entry, measured), so any bot on a shared door could
  -- wipe a live kernel's graph and stamp itself as its owner. The act was always
  -- ATTRIBUTED — the four stamps never lie — but attribution is a record, not a
  -- refusal, and a destructive act must be refused. It also blocked the bootstrap
  -- cure for finding-1788051883233705000: a self-grant on your own segment is only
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
  -- 0.5.2: a kernel with a rule is created once. Doing it again would clear its graph and
  -- its rule in one step, past everyone the rule says must agree.
  IF v_seeded AND ckp._agreement_rule(p_project) IS NOT NULL
     AND EXISTS (SELECT 1 FROM ckp._voice(ckp._participant(v_sub), p_project) w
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
  GRANT ALL ON ALL TABLES    IN SCHEMA pgrdf TO ck_substrate;
  GRANT ALL ON ALL SEQUENCES IN SCHEMA pgrdf TO ck_substrate;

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
    'https://conceptkernel.org/ontology/v3.11/core#projectKind', v_kind,
    'https://conceptkernel.org/ontology/v3.11/core#ownedBy', v_owner));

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
        PERFORM ckp.seal(v_row.id, v_row.body || CASE WHEN v_row.body->>'type' = C||'Epoch'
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
BEGIN
  -- 0.4.113 — TRANSACTION-LOCAL, NEVER SESSION. These were set with
  -- is_local = false, so a dispatch as kernel X left ckp.project = X on the
  -- SESSION after its transaction committed. The bgworker is one backend: the
  -- inbound relay sets ckp.project local per action (inbound_dispatch.rs), this
  -- line overrode it session-wide, and the orbit tick ran later in the same
  -- session — so ckp.seal's M2 stamp (producedBy, from ckp._project()) named
  -- whichever kernel had LAST dispatched, while the Run's @id and runOf named
  -- the orbit job's kernel. Measured 2026-09-24 (finding-1790252500067489000):
  -- ≥100 pgck-mcp Runs stamped producedBy ckh; a READ by a merely-rostered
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
    -- 0.4.113 (finding-1790274701975363000) — THE SEAM CARRIES THE CALL. This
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
    res := ckp.surface_check(v_proj);

  -- B3: the store-level G-1 audit — the cross-node integrity body locality puts
  -- beyond the instance gate (§4.5). B1a: authority resolved by traversal, with
  -- an empty chain reported AS empty (persona spec §3).
  WHEN 'integrity.check' THEN
    res := ckp.integrity_check(v_proj);

  WHEN 'authority.mine' THEN
    res := ckp.authority_of(NULL) || ckp._arrival_report(v_proj)
           || jsonb_build_object('memory', ckp._memory(v_proj));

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
    -- 0.4.90 (Q-2 + Q-3, CK.Lib.Js). registryDigest is sha256 over the ORDERED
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
    res := jsonb_build_object('ok', true, 'id', p_payload->>'id', 'verified', ckp.verify(p_payload->>'id'));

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
      ELSE
        cur := cur - 'participant';
        -- Apply EVERY patchable task field the caller sent (closed allow-list = the task
        -- model's mutable properties; never arbitrary keys), preserving JSON type with ->
        -- not ->> so a number stays a number end-to-end. Pre-0.4.3 this hardcoded only
        -- lifecycle_state + priority — it silently dropped title (CK.Lib.Js report 2.1) and
        -- ->> coerced priority 1 → "1" (report 2.2).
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
  -- ANY PARTICIPANT ON ANY KERNEL SURFACE, regardless of grants — measured by
  -- pgCK.MCP as F6 and re-measured here: SELECT ?g ?p WHERE { GRAPH ?g { ?s ?p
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
    || CASE WHEN v_body ? 'https://conceptkernel.org/ontology/v3.11/core#createdBy'
            -- 0.5.3: with the session, so a chat can tell its own writes from those of the
            -- next chat in the same workspace. It is then the connection's full name.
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

CREATE OR REPLACE FUNCTION ckp._identity(p_connection text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(substring(p_connection from '^(local-[a-z0-9-]+)_[A-Za-z0-9-]+$'), p_connection);
$function$
;

CREATE OR REPLACE FUNCTION ckp._session()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT NULLIF(substring(c from length(r) + 2), '')
    FROM (SELECT current_setting('ckp.connection', true) AS c, current_setting('ckp.requester', true) AS r) x
   WHERE r <> '' AND left(c, length(r) + 1) = r||'_';
$function$
;

CREATE OR REPLACE FUNCTION ckp._arrival()
 RETURNS ckp.arrivals
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT a FROM ckp.arrivals a
   WHERE a.participant = ckp._me()
      OR (ckp._session() IS NOT NULL AND a.participant = 'urn:ckp:participant:'||current_setting('ckp.connection', true))
   ORDER BY a.conflict IS NULL LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._agreement(p_about text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_prop    jsonb;
  v_project text;
  v_rule    text;
  v_closed  text;      -- how it ended, when it has
  v_ask     boolean := false;
  v_state   text;
  v_yes     jsonb;
  v_no      jsonb;
  v_own     boolean;
  v_other   boolean;
  v_person  boolean;   -- true approved, false rejected, NULL has not said
  v_voices  int;
  v_more    int;
  v_wait    text[] := ARRAY[]::text[];
BEGIN
  SELECT body INTO v_prop FROM ckp.instances
   WHERE body->>'@id' = p_about AND body->>'type' IN (C||'Proposal', C||'Decision');
  IF v_prop->>'type' = C||'Decision' THEN
    v_project := substring(v_prop->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/');
    -- a kernel from before the rules still remembers; its own bot is enough
    v_rule    := COALESCE(ckp._agreement_rule(v_project), 'bot');
    v_ask     := COALESCE((v_prop->>(C||'needsPerson'))::boolean, false);
    v_closed  := CASE v_prop->>(C||'decisionState')
                   WHEN 'settled' THEN 'settled' WHEN 'replaced' THEN 'settled'
                   WHEN 'rejected' THEN 'rejected' WHEN 'withdrawn' THEN 'rejected' END;
  ELSE
    v_project := substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/');
    v_rule    := ckp._agreement_rule(v_project);
    v_closed  := CASE v_prop->>(C||'proposalState') WHEN 'applied' THEN 'settled' WHEN 'rejected' THEN 'rejected' END;
  END IF;
  IF v_rule IS NULL THEN RETURN NULL; END IF;

  WITH said AS (
    SELECT i.body->>(C||'createdBy') AS by, i.body->>'type' = C||'Decision' OR i.body->>(C||'voteValue') = 'approve' AS yes,
           i.ts_created, i.id
      FROM ckp.instances i
     WHERE (i.body->>'type' = C||'Vote' AND i.body->>(C||'about') = p_about)
        OR (i.body->>'type' = C||'Decision' AND i.body->>'@id' = p_about)),
  latest AS (
    SELECT DISTINCT ON (w.voice) w.voice, w.role, i.yes, i.by
      FROM said i
      CROSS JOIN LATERAL ckp._voice(i.by, v_project) w
     ORDER BY w.voice, i.ts_created DESC, i.id DESC)
  SELECT COALESCE(jsonb_agg(jsonb_build_object('voice', voice, 'by', by) ORDER BY voice) FILTER (WHERE yes), '[]'::jsonb),
         COALESCE(jsonb_agg(jsonb_build_object('voice', voice, 'by', by) ORDER BY voice) FILTER (WHERE NOT yes), '[]'::jsonb),
         COALESCE(bool_or(yes) FILTER (WHERE role = 'own-bot'), false),
         COALESCE(bool_or(yes) FILTER (WHERE role = 'other-bot'), false),
         bool_and(yes) FILTER (WHERE role = 'person'),
         count(*) FILTER (WHERE yes)
    INTO v_yes, v_no, v_own, v_other, v_person, v_voices
    FROM latest;
  v_more := GREATEST(COALESCE((v_prop->>(C||'requiresQuorum'))::int, 1) - v_voices, 0);

  IF v_person IS NOT TRUE AND (v_ask OR v_rule IN ('human', 'bot+human')) THEN v_wait := v_wait || 'person'::text; END IF;
  IF NOT v_own AND v_rule = 'bot+human' THEN v_wait := v_wait || 'own-bot'::text; END IF;
  -- The person's word replaces the bots' under the two bot rules.
  IF v_person IS NOT TRUE AND v_rule IN ('bot', 'bot+bot') THEN
    IF NOT v_own THEN v_wait := v_wait || 'own-bot'::text; END IF;
    IF v_rule = 'bot+bot' AND NOT v_other THEN v_wait := v_wait || 'other-bot'::text; END IF;
  END IF;

  v_state := CASE
    WHEN v_closed IS NOT NULL THEN v_closed
    WHEN v_person IS FALSE THEN 'rejected'
    WHEN v_person IS TRUE  THEN CASE WHEN cardinality(v_wait) = 0 THEN 'settled'
                                     WHEN v_no <> '[]'::jsonb THEN 'contested' ELSE 'waiting' END
    WHEN v_no <> '[]'::jsonb THEN 'contested'
    WHEN cardinality(v_wait) = 0 AND v_more = 0 THEN 'settled'
    ELSE 'waiting' END;

  RETURN jsonb_build_object(
      'rule', v_rule, 'state', v_state, 'approvedBy', v_yes, 'rejectedBy', v_no,
      'waitingFor', CASE WHEN v_state IN ('settled', 'rejected') THEN '[]'::jsonb
                         -- a rejection waits for that voice, or for the person
                         WHEN v_state = 'contested' AND NOT ('person' = ANY(v_wait)) THEN to_jsonb(v_wait || 'person'::text)
                         ELSE to_jsonb(v_wait) END)
    || CASE WHEN v_state = 'waiting' AND v_more > 0 AND v_person IS NOT TRUE
            THEN jsonb_build_object('moreVoices', v_more) ELSE '{}'::jsonb END;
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
  GOVERNED text[] := ARRAY[C||'Kernel', C||'Project', C||'Vote', C||'Proposal', C||'Decision'];
  v_type   text := p_body->>'type';
  v_old    jsonb;
  v_was    text;
  v_what   text;
BEGIN
  IF current_setting('ckp.governed_act', true) = 'on' THEN RETURN; END IF;

  SELECT body INTO v_old FROM ckp.instances WHERE id = p_id;
  IF v_old->>'type' = ANY(GOVERNED) AND v_type IS DISTINCT FROM v_old->>'type' THEN
    v_what := format('%s is a %s and cannot be replaced by another type', p_id, substring(v_old->>'type' from '[^#]*$'));
  ELSIF v_type = C||'Decision' THEN
    v_what := 'a decision is made with decision.record, answered with kernel.vote and withdrawn with instance.retire';
  ELSIF v_type = ANY(GOVERNED) THEN
    IF v_old IS NULL THEN
      SELECT body INTO v_old FROM ckp.instances
       WHERE body->>'@id' = p_body->>'@id' AND body->>'type' = v_type
       ORDER BY ts_created DESC LIMIT 1;
    END IF;
    IF v_old IS NULL THEN
      IF v_type IN (C||'Kernel', C||'Project') THEN
        v_what := 'a kernel and its project are created by connecting from the workspace, or by kernel.germinate';
      END IF;
    ELSIF v_type = C||'Kernel' THEN
      IF p_body->>(C||'agreement') IS DISTINCT FROM v_old->>(C||'agreement')
         OR p_body->(C||'retiredAtEpoch') IS DISTINCT FROM v_old->(C||'retiredAtEpoch') THEN
        v_what := 'the rule of a kernel changes only through kernel.propose_change {op: set_kernel_policy, detail: {field: agreement, value: …}}, and a kernel is retired only by instance.retire';
      END IF;
    ELSIF v_type = C||'Project' THEN
      IF p_body->>(C||'ownedBy') IS DISTINCT FROM v_old->>(C||'ownedBy') THEN
        v_what := format('%s is owned by %s, and no verb transfers ownership', v_old->>'@id', v_old->>(C||'ownedBy'));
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
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'ckp.seal: governed_record — '||v_what;
  END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._law_declares_decisions()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
BEGIN
  RETURN EXISTS (SELECT 1 FROM pgrdf.sparql(
    'PREFIX sh: <http://www.w3.org/ns/shacl#>
     PREFIX ckp: <https://conceptkernel.org/ontology/v3.11/core#>
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._decision(p_iri text)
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
      'basis',      i.body->>(C||'basis'),
      'state',      i.body->>(C||'decisionState'),
      'quote',      i.body->>(C||'quote'),
      'replaces',   i.body->>(C||'replaces'),
      'withdrawn',  i.body->>(C||'stateReason'),
      'by',         (SELECT w.voice FROM ckp._voice(i.body->>(C||'createdBy'),
                       substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/')) w),
      'thread',     i.body->>(C||'threadId'),
      'threadName', i.body->>(C||'threadName'),
      'tool',       i.body->>(C||'threadTool'),
      'at',         to_char(i.ts_created AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')))
    FROM ckp.instances i, (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
   WHERE i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision'
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._move_decision(p_iri text, p_change jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_was  text := current_setting('ckp.project', true);
  v_id   text;
  v_body jsonb;
BEGIN
  SELECT id, body INTO v_id, v_body FROM ckp.instances
   WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  PERFORM set_config('ckp.project', substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/'), true);
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_id, v_body || p_change);
  PERFORM set_config('ckp.governed_act', '', true);
  PERFORM set_config('ckp.project', COALESCE(v_was, ''), true);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.record_decision(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C          text   := 'https://conceptkernel.org/ontology/v3.11/core#';
  STRENGTH   text[] := ARRAY['self-agreed', 'user-reported', 'user-confirmed'];
  v_proj     text   := ckp._project();
  v_text     text   := NULLIF(btrim(p_payload->>'decision'), '');
  v_reason   text   := NULLIF(btrim(p_payload->>'reason'), '');
  v_topic    text   := NULLIF(btrim(p_payload->>'topic'), '');
  v_quote    text   := NULLIF(btrim(p_payload->>'quote'), '');
  v_replaces text   := NULLIF(btrim(p_payload->>'replaces'), '');
  v_old      jsonb;
  v_same     jsonb;
  v_current  text;
  v_voice    text;
  v_role     text;
  v_rule     text;
  v_basis    text;
  v_ask      boolean := lower(COALESCE(p_payload->>'ask', '')) = 'true';
  v_settled  boolean;
  v_id       text;
  v_iri      text;
BEGIN
  IF v_text IS NULL THEN RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'decision_required'); END IF;
  IF v_reason IS NULL THEN RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required'); END IF;
  IF v_topic IS NULL THEN RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'topic_required'); END IF;
  IF v_topic !~ '^[a-z0-9]+(-[a-z0-9]+)*$' OR length(v_topic) > 60 THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_topic', 'topic', v_topic);
  END IF;
  IF NOT ckp._law_declares_decisions() THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'law_without_decisions');
  END IF;

  -- A workspace decides for itself. The rule says who else must agree, never who may record.
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_proj) w;
  IF v_role IS NULL OR v_role NOT IN ('own-bot', 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace',
                              'kernel', v_proj, 'you', v_voice);
  END IF;

  -- How it was agreed is read from the verified connection, never from the message.
  v_basis := CASE WHEN v_role = 'person' THEN 'user-confirmed'
                  WHEN v_quote IS NOT NULL THEN 'user-reported' ELSE 'self-agreed' END;

  -- One at a time per topic, or two chats could both find it free.
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||v_proj||':'||v_topic, 0));

  -- The same words again are not a conflict. From the same voice it is a repeat, usually
  -- because a reply was lost. From another voice it is that voice agreeing.
  SELECT body INTO v_same FROM ckp.instances
   WHERE body->>'type' = C||'Decision' AND body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
     AND body->>(C||'topic') = v_topic AND body->>(C||'decisionState') IN ('settled', 'waiting')
     AND body->>'http://www.w3.org/2000/01/rdf-schema#label' = v_text
   ORDER BY body->>(C||'decisionState') DESC LIMIT 1;
  IF v_same IS NOT NULL THEN
    IF (SELECT w.voice FROM ckp._voice(v_same->>(C||'createdBy'), v_proj) w) IS DISTINCT FROM v_voice THEN
      RETURN ckp._answer_decision(v_same->>'@id', 'approve')
             || jsonb_build_object('id', v_same->>'@id', 'already', true);
    ELSIF v_same->>(C||'decisionState') = 'settled'
          AND array_position(STRENGTH, v_basis) > array_position(STRENGTH, v_same->>(C||'basis')) THEN
      v_replaces := v_same->>'@id';   -- the user has now agreed to it: the stronger one takes over
    ELSE
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same->>'@id',
                                'decision', ckp._decision(v_same->>'@id'), 'agreement', ckp._agreement(v_same->>'@id'));
    END IF;
  END IF;

  IF v_replaces IS NOT NULL THEN
    SELECT body INTO v_old FROM ckp.instances
     WHERE (body->>'@id' = v_replaces OR id = v_replaces) AND body->>'type' = C||'Decision'
       AND body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
       AND body->>(C||'decisionState') = 'settled';
    IF v_old IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'sqlstate', '42704', 'error', 'unknown_decision', 'replaces', v_replaces);
    END IF;
  END IF;
  SELECT body->>'@id' INTO v_current FROM ckp.instances
   WHERE body->>'type' = C||'Decision' AND body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
     AND body->>(C||'topic') = v_topic AND body->>(C||'decisionState') IN ('settled', 'waiting')
     AND body->>'@id' IS DISTINCT FROM v_old->>'@id'
   ORDER BY body->>(C||'decisionState') DESC LIMIT 1;   -- a waiting one first: that is the open question
  IF v_current IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
      'topic', v_topic, 'current', ckp._decision(v_current), 'agreement', ckp._agreement(v_current));
  END IF;

  v_ask := v_role <> 'person' AND (v_ask OR COALESCE(
             array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_old->>(C||'basis')), false));
  v_rule := COALESCE(ckp._agreement_rule(v_proj), 'bot');
  -- The usual case needs nobody else, so it is sealed once, already settled.
  v_settled := (v_role = 'person' AND v_rule <> 'bot+human')
            OR (v_role = 'own-bot' AND v_rule = 'bot' AND NOT v_ask);

  v_id  := 'decision-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  v_iri := 'ckp://Decision#'||v_id;
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_id, jsonb_strip_nulls(jsonb_build_object(
    'type', C||'Decision', '@id', v_iri,
    'http://www.w3.org/2000/01/rdf-schema#label', v_text,
    C||'reason', v_reason, C||'topic', v_topic, C||'basis', v_basis,
    C||'decisionState', CASE WHEN v_settled THEN 'settled' ELSE 'waiting' END,
    C||'quote', v_quote, C||'replaces', v_old->>'@id',
    C||'needsPerson', CASE WHEN v_ask THEN true END,
    C||'threadId',   NULLIF(btrim(p_payload->>'thread'), ''),
    C||'threadName', NULLIF(btrim(p_payload->>'threadName'), ''),
    C||'threadTool', NULLIF(btrim(p_payload->>'tool'), ''))));
  PERFORM set_config('ckp.governed_act', '', true);
  IF v_settled AND v_old IS NOT NULL THEN
    PERFORM ckp._move_decision(v_old->>'@id', jsonb_build_object(C||'decisionState', 'replaced'));
  END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_iri, 'decision', ckp._decision(v_iri),
                            'agreement', ckp._agreement(v_iri));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._answer_decision(p_iri text, p_value text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_body  jsonb;
  v_proj  text;
  v_state text;
  v_role  text;
  v_vid   text;
  v_a     jsonb;
  v_yes   boolean;   -- the kernel's person has approved it
BEGIN
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  v_proj  := substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/');
  v_state := v_body->>(C||'decisionState');
  SELECT w.role INTO v_role FROM ckp._voice(ckp._me(), v_proj) w;

  IF v_state = 'settled' AND p_value = 'approve'
     AND (v_role IS DISTINCT FROM 'person' OR v_body->>(C||'basis') = 'user-confirmed') THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'vote', NULL, 'value', p_value,
                              'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
  ELSIF v_state <> 'waiting' AND NOT (v_state = 'settled' AND v_role IS NOT DISTINCT FROM 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'decision_not_waiting',
                              'decision', ckp._decision(p_iri));
  END IF;

  v_vid := ckp._cast_vote(p_iri, p_value);
  IF v_state = 'settled' THEN
    PERFORM ckp._move_decision(p_iri, CASE p_value WHEN 'approve' THEN jsonb_build_object(C||'basis', 'user-confirmed')
                                                   ELSE jsonb_build_object(C||'decisionState', 'rejected') END);
  ELSE
    v_a := ckp._agreement(p_iri);
    IF v_a->>'state' = 'rejected' THEN
      PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'rejected'));
    ELSIF v_a->>'state' = 'settled' THEN
      SELECT COALESCE(bool_or(w.role = 'person'), false) INTO v_yes
        FROM jsonb_array_elements(v_a->'approvedBy') a CROSS JOIN LATERAL ckp._voice(a->>'by', v_proj) w;
      PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'settled')
        || CASE WHEN v_yes THEN jsonb_build_object(C||'basis', 'user-confirmed') ELSE '{}'::jsonb END);
      IF EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'@id' = v_body->>(C||'replaces')
                    AND body->>'type' = C||'Decision' AND body->>(C||'decisionState') = 'settled') THEN
        PERFORM ckp._move_decision(v_body->>(C||'replaces'), jsonb_build_object(C||'decisionState', 'replaced'));
      END IF;
    END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'value', p_value,
                            'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.recall(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text   := 'https://conceptkernel.org/ontology/v3.11/core#';
  STATES   text[] := ARRAY['waiting', 'settled', 'replaced', 'rejected', 'withdrawn'];
  v_proj   text   := ckp._project();
  v_state  text   := NULLIF(btrim(p_payload->>'state'), '');
  v_topic  text   := NULLIF(btrim(p_payload->>'topic'), '');
  v_words  text[] := regexp_split_to_array(NULLIF(lower(btrim(p_payload->>'find')), ''), '\s+');
  v_limit  int    := CASE WHEN p_payload->>'limit' ~ '^[0-9]{1,6}$'
                          THEN LEAST(GREATEST((p_payload->>'limit')::int, 1), 50) ELSE 10 END;
  v_counts jsonb;
  v_rows   jsonb;
  v_total  int;
BEGIN
  IF v_state IS NOT NULL AND v_state <> 'all' AND v_state <> ALL (STATES) THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_state', 'state', v_state);
  END IF;
  -- Both are always there, so that nothing decided yet reads as an answer.
  SELECT '{"settled": 0, "waiting": 0}' || COALESCE(jsonb_object_agg(state, n), '{}'::jsonb) INTO v_counts FROM (
    SELECT body->>(C||'decisionState') AS state, count(*) AS n FROM ckp.instances
     WHERE body->>'type' = C||'Decision' AND body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
     GROUP BY 1) x;
  WITH hit AS (
    SELECT body->>'@id' AS iri, ts_created, id FROM ckp.instances
     WHERE body->>'type' = C||'Decision' AND body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
       AND body->>(C||'decisionState') = ANY (CASE WHEN v_state = 'all' THEN STATES
             WHEN v_state IS NULL THEN ARRAY['waiting', 'settled'] ELSE ARRAY[v_state] END)
       AND (v_topic IS NULL OR body->>(C||'topic') = v_topic)
       AND NOT EXISTS (SELECT 1 FROM unnest(v_words) w WHERE position(w IN lower(concat_ws(' ',
             body->>(C||'topic'), body->>'http://www.w3.org/2000/01/rdf-schema#label',
             body->>(C||'reason'), body->>(C||'quote')))) = 0)),
  page AS (SELECT * FROM hit ORDER BY ts_created DESC, id DESC LIMIT v_limit)
  SELECT (SELECT count(*) FROM hit),
         COALESCE(jsonb_agg(ckp._decision(iri) ORDER BY ts_created DESC, id DESC), '[]'::jsonb)
    INTO v_total, v_rows FROM page;
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', v_counts, 'decisions', v_rows,
                            'more', v_total - jsonb_array_length(v_rows));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._memory(p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH d AS (
    SELECT i.body->>'@id' AS iri, i.ts_created, i.id,
           i.body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' AS state
      FROM ckp.instances i
     WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
       AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_project||'/kernel/ck')
  SELECT jsonb_build_object(
    'settled', (SELECT count(*) FROM d WHERE state = 'settled'),
    'waiting', (SELECT count(*) FROM d WHERE state = 'waiting'),
    'latest', COALESCE((SELECT jsonb_agg(ckp._decision(iri) - 'reason' - 'quote' ORDER BY ts_created DESC, id DESC)
                FROM (SELECT * FROM d WHERE state = 'settled' ORDER BY ts_created DESC, id DESC LIMIT 3) x), '[]'::jsonb),
    'needsYou', COALESCE((SELECT jsonb_agg(ckp._decision(iri) - 'quote' ORDER BY ts_created DESC, id DESC)
                FROM (SELECT * FROM d WHERE state = 'waiting' AND ckp._agreement(iri)->'waitingFor' ? 'person'
                       ORDER BY ts_created DESC, id DESC LIMIT 3) x), '[]'::jsonb));
$function$
;

CREATE OR REPLACE FUNCTION ckp.arrive(p_sub text, p_kind text, p_person text, p_kernel text, p_repository text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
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
  END IF;

  IF p_kind = 'bot' AND p_kernel IS NOT NULL AND v_conflict IS NULL
     AND NOT EXISTS (SELECT 1 FROM ckp.instances
                      WHERE body->>'@id' = 'urn:ckp:'||p_kernel||'/kernel' AND body->>'type' = C||'Kernel') THEN
    BEGIN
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

CREATE OR REPLACE FUNCTION ckp._enter(p_verb text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_a   ckp.arrivals;
  v_sub text := current_setting('ckp.requester', true);
BEGIN
  IF ckp._identity(v_sub) <> v_sub THEN
    PERFORM set_config('ckp.connection', v_sub, true), set_config('ckp.requester', ckp._identity(v_sub), true);
  END IF;
  v_a := ckp._arrival();
  IF v_a.participant IS NULL THEN RETURN NULL; END IF;
  IF v_a.kind = 'bot' AND v_a.person IS NOT NULL
     AND COALESCE(current_setting('ckp.on_behalf_of', true), '') = '' THEN
    PERFORM set_config('ckp.on_behalf_of', substring(v_a.person from length('urn:ckp:participant:') + 1), true);
  END IF;
  IF v_a.conflict IS NOT NULL AND p_verb <> 'authority.mine' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000',
      'error', 'workspace_name_taken', 'kernel', v_a.kernel,
      'repository', v_a.conflict->>'repository', 'use', v_a.conflict->>'use',
      'hint', format('kernel %s belongs to %s. Connect again as workspace %s.',
                     v_a.kernel, v_a.conflict->>'repository', v_a.conflict->>'use'));
  END IF;
  RETURN NULL;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._arrival_report(p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_a      ckp.arrivals;
  v_voice  text;
  v_exists boolean;
  v_new    boolean;
  v_mine   boolean;
BEGIN
  v_a := ckp._arrival();
  SELECT w.voice INTO v_voice FROM ckp._voice(COALESCE(v_a.participant, ckp._me()), p_project) w;
  -- 0.5.3: read from the kernel itself. A client opens several connections at once, and the
  -- flag on its arrival was gone before it could ask.
  SELECT true, body->>(C||'createdBy') = ckp._me() AND ts_created > now() - interval '10 minutes'
    INTO v_exists, v_new FROM ckp.instances
   WHERE body->>'@id' = 'urn:ckp:'||p_project||'/kernel' AND body->>'type' = C||'Kernel'
   ORDER BY ts_created DESC LIMIT 1;
  v_exists := COALESCE(v_exists, false);
  v_mine := COALESCE(v_a.kernel = p_project, false);
  RETURN jsonb_build_object(
    'you', jsonb_build_object('kind', v_a.kind, 'voice', v_voice, 'person', v_a.person,
      'identity', CASE WHEN v_a.conflict IS NULL THEN ckp._me() END, 'session', ckp._session()),
    'kernel', jsonb_build_object(
      'name', p_project, 'exists', v_exists,
      'created', CASE WHEN NOT v_exists THEN NULL WHEN v_new THEN 'now' ELSE 'earlier' END,
      'agreement', ckp._agreement_rule(p_project), 'owner', ckp._kernel_owner(p_project),
      'error', CASE WHEN v_mine THEN v_a.error END,
      'conflict', CASE WHEN v_mine THEN v_a.conflict END));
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
  -- 0.5.2: the kernel this change is about, and the rule it is settled by, if it has one
  v_target text := substring(v_about from '^urn:ckp:([a-z0-9-]+)/');
  v_rule   text := ckp._agreement_rule(v_target);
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
    -- 0.4.113 — A DELEGATE PROJECTS A ROUTE, NOT A QUERY (finding-1790274701975363000).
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
  BEGIN
    v_quorum := COALESCE((p_payload->>'requires_quorum')::int, 1);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_requires_quorum', 'sqlstate', '22023',
                              'value', p_payload->>'requires_quorum');
  END;
  -- 0.4.98 (C-1 / L-8): a project that declared `shared` cannot then propose a
  -- change it may approve alone. The refusal names the clause and the cure, and
  -- points at the declaration rather than at a policy nobody can read.
  IF v_rule IS NULL AND v_quorum < ckp._quorum_floor(p_kernel_urn) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000',
      'error', 'invalid_requires_quorum',
      'value', v_quorum,
      'floor', ckp._quorum_floor(p_kernel_urn),
      'hint', format('this project seals ckp:projectKind "shared", whose declared meaning is '
                     '"several members, where governed change clears a quorum". A quorum of %s '
                     'would let the proposer approve its own change. Propose at %s or higher, or '
                     'govern the project to "personal" first — that is a decision with a record, '
                     'which is the point.', v_quorum, ckp._quorum_floor(p_kernel_urn)));
  END IF;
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
  IF v_rule IS NULL THEN
    v_res := ckp._change_refusal(v_body || jsonb_build_object(C||'producedBy', 'urn:ckp:'||ckp._project()||'/kernel/ck'),
                                 ckp._project());
    IF v_res IS NOT NULL THEN
      RETURN v_res || jsonb_build_object('refused', true, 'op', v_op, 'note', v_note);
    END IF;
    PERFORM ckp.seal(v_pid, v_body);
    RETURN jsonb_build_object('ok', true, 'proposal', v_pid, 'proposal_iri', 'ckp://Proposal#'||v_pid,
                              'state', 'pending', 'op', v_op, 'verified', ckp.verify(v_pid));
  END IF;

  -- 0.5.2 — under a rule, proposing is agreeing, and a change that settles at once takes
  -- effect in this call. If it cannot take effect, nothing is recorded: a proposal that
  -- everyone needed has approved and that can never land would only be litter.
  BEGIN
    PERFORM ckp.seal(v_pid, v_body);
    PERFORM ckp._cast_vote('ckp://Proposal#'||v_pid, 'approve');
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
  -- pgCK.MCP found it from outside and filed it as F15, and its reasoning is the
  -- correct one: it counted those proposals as pending "because the declared
  -- property is the only one another kernel can rely on". A retraction that only
  -- a private key records is not a retraction — it is a note.
  --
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
  v_type  := v_body->>'type';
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
              THEN 'a decision is withdrawn by the workspace that made it or by its person, and one the person confirmed only by them'
              ELSE format('this decision is already %s', v_was) END
            ELSE format('kernel %s has the rule %s, so its person retires it', v_kernel, v_rule) END);
      END IF;
    END IF;
    IF v_kernel IS NOT NULL THEN PERFORM set_config('ckp.governed_act', 'on', true); END IF;
    IF v_type = C||'Decision' THEN
      -- it stays in the memory it belongs to, wherever it was withdrawn from
      PERFORM set_config('ckp.project', v_kernel, true);
    END IF;
    PERFORM ckp.seal(v_id, v_body);
    PERFORM set_config('ckp.governed_act', '', true);
    PERFORM set_config('ckp.project', v_proj, true);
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
  v_led_ttl TEXT;
  v_prf_ttl TEXT;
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
    -- N naked-path seals presented as N distinct participants (ck-dev's
    -- finding-1786732252462817000; quorum was closed at 0.4.62, and THIS closes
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
    N||'session'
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
    -- 0.5.2: the verbs that govern a record move its state, they do not become its author.
    -- Approving a proposal used to make the approver its createdBy. Who retired a record is
    -- still recorded, because retiring is an act of its own.
    IF current_setting('ckp.governed_act', true) = 'on' THEN
      DECLARE v_old jsonb;
      BEGIN
        SELECT body INTO v_old FROM ckp.instances WHERE id = p_instance_id AND body->>'type' = v_type;
        IF v_old ? (N||'createdBy') AND v_old->(N||'retiredAtEpoch') IS NOT DISTINCT FROM p_body->(N||'retiredAtEpoch') THEN
          v_stamps := (v_stamps - ARRAY[N||'onBehalfOf', N||'session']) || jsonb_strip_nulls(jsonb_build_object(
            N||'createdBy', v_old->(N||'createdBy'), N||'onBehalfOf', v_old->(N||'onBehalfOf'),
            N||'session', v_old->(N||'session')));
          p_body := p_body || jsonb_strip_nulls(jsonb_build_object(N||'participant', v_old->(N||'participant')));
        END IF;
      END;
    END IF;
    v_cand := ckp._body_to_ttl(p_body, p_instance_id, v_comp)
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

  -- 3. VALIDATE the protocol's OWN ledger op, then write it.
  v_led_ttl := format($t$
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
    COALESCE(v_prev, 0)::text, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
  IF NOT ckp.validate(v_led_ttl, v_core) THEN
    RAISE EXCEPTION 'ckp.seal: ledger entry fails ckp:LedgerEntryShape (core governance)';
  END IF;
  INSERT INTO ckp.ledger(instance_id, body_sha256, sig, prev_seq)
  VALUES (p_instance_id, v_sha, v_sig, v_prev);

  -- 4. VALIDATE the protocol's OWN proof op, then write it.
  v_prf_ttl := format($t$
    @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
    @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
    <urn:ckp:prf:%s> a ckp:Proof ;
      ckp:about <%s> ; ckp:method "hmac+sha256" ; ckp:digest "%s" ;
      ckp:verifiedAt "%s"^^xsd:dateTime .$t$,
    p_instance_id, p_instance_id, v_sha, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
  IF NOT ckp.validate(v_prf_ttl, v_core) THEN
    RAISE EXCEPTION 'ckp.seal: proof fails ckp:ProofShape (core governance)';
  END IF;
  INSERT INTO ckp.proof(about, method, digest) VALUES (p_instance_id,'hmac+sha256',v_sha);

  -- 4b. APPEND one proof per SATISFIED obligation (0.4.65, §5b) — same digest,
  -- method naming the agreement ('obligation:<name>'). ckp.proof's absent
  -- uniqueness is the placed joint this stands on: the hmac row proves the
  -- bytes, each obligation row proves one agreed check held when they sealed.
  -- Validated against ckp:ProofShape like the hmac row — the protocol's own
  -- ops pass their own gate or nothing does.
  FOR v_ob IN SELECT jsonb_array_elements_text(COALESCE(v_oblig->'satisfied','[]'::jsonb))
  LOOP
    v_prf_ttl := format($t$
      @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
      @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
      <urn:ckp:prf:%s:%s> a ckp:Proof ;
        ckp:about <%s> ; ckp:method "obligation:%s" ; ckp:digest "%s" ;
        ckp:verifiedAt "%s"^^xsd:dateTime .$t$,
      p_instance_id, v_ob, p_instance_id, v_ob, v_sha, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    IF NOT ckp.validate(v_prf_ttl, v_core) THEN
      RAISE EXCEPTION 'ckp.seal: obligation proof % fails ckp:ProofShape (core governance)', v_ob;
    END IF;
    INSERT INTO ckp.proof(about, method, digest) VALUES (p_instance_id, 'obligation:'||v_ob, v_sha);
  END LOOP;

  -- 4c. IDENTITY EVIDENCE (0.4.70) — the sealed half of the fleet identity
  -- contract (pgRDF operation-1786906298085342000, confirmed by pgck in
  -- operation-1786897156122855000). Two GUCs, relay-set on the channel clients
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
    v_prf_ttl := format($t$
      @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
      @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
      <urn:ckp:prf:%s:tr> a ckp:Proof ;
        ckp:about <%s> ; ckp:method "token-residue" ; ckp:digest "%s" ;
        ckp:verifiedAt "%s"^^xsd:dateTime .$t$,
      p_instance_id, p_instance_id, v_res, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    IF NOT ckp.validate(v_prf_ttl, v_core) THEN
      RAISE EXCEPTION 'ckp.seal: token-residue proof fails ckp:ProofShape (core governance)';
    END IF;
    INSERT INTO ckp.proof(about, method, digest) VALUES (p_instance_id, 'token-residue', v_res);
  END IF;
  v_gref := NULLIF(trim(COALESCE(current_setting('ckp.grant_ref', true), '')), '');
  IF v_gref IS NOT NULL THEN
    IF v_gref !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
      RAISE EXCEPTION 'ckp.seal: ckp.grant_ref must be the acting Grant''s URN/IRI, got %', v_gref;
    END IF;
    -- the URN character gate above makes this string build injection-safe.
    v_prf_ttl := format($t$
      @prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> .
      @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .
      <urn:ckp:prf:%s:gr> a ckp:Proof ;
        ckp:about <%s> ; ckp:method "grant-ref:%s" ; ckp:digest "%s" ;
        ckp:verifiedAt "%s"^^xsd:dateTime .$t$,
      p_instance_id, p_instance_id, v_gref, v_sha, to_char(v_now,'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    IF NOT ckp.validate(v_prf_ttl, v_core) THEN
      RAISE EXCEPTION 'ckp.seal: grant-ref proof fails ckp:ProofShape (core governance)';
    END IF;
    INSERT INTO ckp.proof(about, method, digest) VALUES (p_instance_id, 'grant-ref:'||v_gref, v_sha);
  END IF;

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
  IF to_regprocedure('pgrdf.drop_graph(bigint,boolean)') IS NOT NULL THEN
    SELECT COALESCE(array_agg(g.graph_id), ARRAY[]::bigint[]) INTO dead_ids
      FROM (SELECT g.graph_id
              FROM pgrdf._pgrdf_graphs g
             WHERE g.iri LIKE 'urn:ckp:validate-scratch:%'
               AND g.graph_id <> scratch_id
               AND substring(g.iri from '^urn:ckp:validate-scratch:([0-9]+)$') IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM pg_stat_activity a
                                WHERE a.pid = substring(g.iri from '^urn:ckp:validate-scratch:([0-9]+)$')::int)
               AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_quads q WHERE q.graph_id = g.graph_id)
             LIMIT 25) g;

    FOREACH one_id IN ARRAY dead_ids LOOP
      BEGIN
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
  -- Bench-proven form (reconciled from pgck.localhost, 2026-08-08): the graph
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
    -- 0.4.113 (finding-1790275356381905000) — AN UNDECLARED KEY IS REPORTED.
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
  -- dry-run said conforms:true to a body missing both (ck-dev's escalation
  -- operation-1786642612862085000, reproduced here on 0.4.61 before fixing).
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

CREATE OR REPLACE FUNCTION ckp.validate_report(p_ttl text, p_shapes_graph integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET pgrdf.auto_analyze TO 'off'
AS $function$
DECLARE
  v_iri     text := 'urn:ckp:vreport-scratch:'||pg_backend_pid();
  v_scratch integer;
  v_report  jsonb;
BEGIN
  v_scratch := pgrdf.add_graph(v_iri);   -- get-or-create BY IRI (the stage_ttl fix, applied here)
  PERFORM pgrdf.clear_graph(v_scratch);
  PERFORM pgrdf.parse_turtle(p_ttl, v_scratch, 'urn:ckp:vreport#');
  v_report := ckp._validate(v_scratch, p_shapes_graph);   -- Ring-1: full sh:ValidationReport
  PERFORM pgrdf.clear_graph(v_scratch);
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
  v_core      int  := (SELECT v::int FROM ckp.config WHERE k='core_graph_id');
  v_about     text := p_payload->>'about';   -- the Proposal @id (IRI)
  -- VoteShape declares ckp:voteValue; this read only 'value', so a caller using
  -- the declared name got invalid_vote_value. Accept both.
  v_value     text := COALESCE(p_payload->>'value', p_payload->>'voteValue');
  v_prop      jsonb;
  v_quorum    int;
  v_approvals int;
  v_vid       text;
  v_ttl       text;
  v_report    jsonb;
  v_res       jsonb;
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
    RETURN ckp._answer_decision(v_about, v_value);
  END IF;

  -- 2. the Proposal must exist and still be pending.
  SELECT body INTO v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Proposal';
  IF v_prop IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_proposal', 'sqlstate', '42704', 'about', v_about);
  END IF;
  IF v_prop->>(C||'proposalState') <> 'pending' THEN
    -- 0.5.2: under a rule a proposal may settle before its proposer votes. Agreeing with
    -- what already took effect is not an error, and no vote is recorded for it.
    IF v_prop->>(C||'proposalState') = 'applied' AND v_value = 'approve' AND ckp._agreement(v_about) IS NOT NULL THEN
      RETURN ckp._settle(v_about) || jsonb_build_object('vote', NULL, 'value', v_value, 'quorum_met', true);
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'proposal_not_pending', 'sqlstate', '55000',
                              'state', v_prop->>(C||'proposalState'));
  END IF;
  -- 0.4.107 (C-6): role narrowing on the vote, derived from the SEALED
  -- proposal's target project (never the caller's word) — same derivation as
  -- apply's ownership gate.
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
  v_quorum := COALESCE((v_prop->>(C||'requiresQuorum'))::int, 1);

  -- 3. authoritative SHACL gate (VoteShape) — values field-validated, so the TTL is safe.
  v_ttl := '@prefix ckp: <'||C||'> .'||chr(10)||
           '<ckp://Vote#new> a ckp:Vote ; ckp:about <'||v_about||'> ; '||
           'ckp:voteValue "'||v_value||'" .';
  v_report := ckp.validate_report(v_ttl, v_core);
  IF (v_report->>'conforms') IS DISTINCT FROM 'true' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'shape_violation', 'sqlstate', '23514', 'violations', v_report->'violations');
  END IF;

  -- 4. seal the Vote (sealed by the session identity — a human approval is indistinguishable).
  v_vid := ckp._cast_vote(v_about, v_value);

  -- 0.5.2 — a kernel with a rule: this voice may be the one that settles it.
  IF ckp._agreement(v_about) IS NOT NULL THEN
    v_res := ckp._settle(v_about);
    RETURN v_res || jsonb_build_object('vote', v_vid, 'value', v_value,
                                       'quorum_met', v_res->'agreement'->>'state' = 'settled',
                                       'verified', ckp.verify(v_vid));
  END IF;

  -- 5. quorum: DISTINCT accountable parties (0.4.62) — see ckp.apply for the
  -- mechanism and ck-dev's finding. Votes are not approvals; parties are.
  SELECT count(DISTINCT body->>(C||'createdBy')) INTO v_approvals FROM ckp.instances
    WHERE body->>'type' = C||'Vote'
      AND body->>(C||'about') = v_about
      AND body->>(C||'voteValue') = 'approve'
      AND COALESCE(body->>(C||'createdBy'),'') NOT LIKE 'urn:ckp:participant:anon:%';

  RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'proposal', v_about, 'value', v_value,
                            'approvals', v_approvals, 'quorum', v_quorum,
                            'quorum_met', v_approvals >= v_quorum, 'verified', ckp.verify(v_vid));
END;
$function$
;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
