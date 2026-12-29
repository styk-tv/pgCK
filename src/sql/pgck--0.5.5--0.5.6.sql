-- pgck 0.5.5 -> 0.5.6
--
-- A record belongs to the workspace that made it.


DROP FUNCTION IF EXISTS ckp._said(text);
DROP FUNCTION IF EXISTS ckp._claims_of(text);

CREATE INDEX IF NOT EXISTS ledger_instance_idx ON ckp.ledger (instance_id, seq);
CREATE INDEX IF NOT EXISTS proof_about_idx ON ckp.proof (about);

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('not_your_record',            '42501', 'a record is changed by the workspace that made it or by its person, unless its type says that everybody may (add_class with shared: true)')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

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
  RETURN v_ttl;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._seal_own(p_id text, p_body jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_was text := COALESCE(current_setting('ckp.governed_act', true), '');
BEGIN
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(p_id, p_body);
  PERFORM set_config('ckp.governed_act', v_was, true);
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
  IF v_field = 'owner' THEN
    IF ckp._kernel_owner(p_project) IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_owner', 'kernel', p_project,
        'hint', ckp._name_a_person(p_project, v_val #>> '{}'));
    END IF;
    RETURN ckp._set_owner(p_project, v_val #>> '{}');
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

CREATE OR REPLACE FUNCTION ckp._set_owner(p_project text, p_owner text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_id   text;
  v_body jsonb;
BEGIN
  IF NOT ckp._is_person(p_owner) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_person', 'value', p_owner,
      'hint', 'the new owner is a person who has signed in at this door, written as urn:ckp:participant:<id>. '
              'One login from any of their workspaces is enough');
  END IF;
  SELECT id, body INTO v_id, v_body FROM ckp.instances
   WHERE body->>'@id' = 'urn:ckp:project:'||p_project AND body->>'type' = C||'Project'
   ORDER BY ts_created DESC LIMIT 1;
  IF v_body IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_kernel', 'about', p_project);
  END IF;
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_id, v_body || jsonb_build_object(C||'ownedBy', p_owner));
  PERFORM set_config('ckp.governed_act', '', true);
  RETURN jsonb_build_object('ok', true, 'policy', jsonb_build_object('field', 'owner', 'value', p_owner,
                                                                     'was', v_body->>(C||'ownedBy')));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.apply_shape_ttl(p_ttl text, p_project text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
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
    v_quads := pgrdf.parse_turtle(p_ttl, v_scratch, 'urn:ckp:apply#');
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
  PERFORM ckp._graph_apply(v_scratch, v_kernel);
  PERFORM pgrdf.materialize(v_kernel);
  PERFORM pgrdf.clear_graph(v_scratch);
  RETURN jsonb_build_object('ok', true, 'applied_quads', v_quads, 'kernel_graph', v_kernel);
END;
$function$
;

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
      PERFORM ckp.seal(v_pid, jsonb_build_object(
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

CREATE OR REPLACE FUNCTION ckp._name_a_person(p_project text, p_who text DEFAULT NULL)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT format('kernel %s names no person yet. ', p_project)
      || CASE WHEN ckp._kernel_owner(p_project) IS NULL
              THEN format('Nobody owns it either, so nobody at the door can name one. It is done inside the database, with '
                          'ckp.requester set to whoever does it: SELECT ckp._set_owner(%L, %L)',
                          p_project, COALESCE(p_who, 'urn:ckp:participant:<id>'))
              ELSE format('Its owner names one with kernel.propose_change {"op":"set_kernel_policy","detail":{"field":"owner","value":"%s"}}, '
                          'and from then on only that person can hand the kernel on', COALESCE(p_who, 'urn:ckp:participant:<id>')) END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._not_its_person(p_project text, p_circle text[] DEFAULT ARRAY[]::text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('you', jsonb_build_object('participant', ckp._me(), 'voice', w.voice, 'role', w.role,
           'hint', 'this login is not the person of this kernel, so its answer does not settle anything here. '
                || CASE WHEN ckp._kernel_person(p_project) IS NULL THEN ckp._name_a_person(p_project, ckp._me())
                        ELSE format('Only the person kernel %s names can do that', p_project) END))
    FROM ckp._voice(ckp._me(), p_project) w
   WHERE w.role = 'other-person'
     AND NOT EXISTS (SELECT 1 FROM unnest(p_circle) n CROSS JOIN LATERAL ckp._voice(ckp._me(), n) v WHERE v.role = 'person');
$function$
;

CREATE OR REPLACE FUNCTION ckp._voice(p_participant text, p_project text)
 RETURNS TABLE(voice text, role text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  P        text := 'urn:ckp:participant:';
  v_a      ckp.arrivals;
  v_person text;
  v_speaks boolean;
BEGIN
  IF p_participant IS NULL OR p_participant LIKE P||'anon%' THEN RETURN; END IF;
  SELECT * INTO v_a FROM ckp.arrivals a WHERE a.participant = p_participant;
  IF v_a.kind = 'human' THEN
    v_person := ckp._kernel_person(p_project);
    voice := 'person:'||substring(p_participant from length(P) + 1);
    role  := CASE WHEN v_person = p_participant THEN 'person' ELSE 'other-person' END;
    RETURN NEXT;
    RETURN;
  END IF;
  v_speaks := v_a.kernel IS NOT NULL AND v_a.conflict IS NULL
          AND (v_a.person IS NULL OR v_a.person = COALESCE(ckp._kernel_owner(v_a.kernel), v_a.person));
  IF p_participant = ckp._kernel_owner(p_project) OR (v_speaks AND v_a.kernel = p_project) THEN
    voice := 'kernel:'||p_project;
    role  := 'own-bot';
  ELSE
    voice := CASE WHEN v_speaks THEN 'kernel:'||v_a.kernel
                  WHEN v_a.kernel IS NOT NULL THEN 'kernel:'||v_a.kernel||'@'||substring(v_a.person from length(P) + 1)
                  ELSE p_participant END;
    role  := 'other-bot';
  END IF;
  RETURN NEXT;
END;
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
  v_open    text[] := ARRAY[]::text[];   -- named workspaces that have not agreed
  v_owner   text;      -- who owns the kernel now, when the change is about that
  v_word    boolean;   -- and what they said to it
  v_who     text;      -- what the kernel's person is called while it has none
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
    SELECT COALESCE(array_agg('workspace:'||o.name ORDER BY o.n), ARRAY[]::text[]) INTO v_open
      FROM unnest(ckp._circle(v_prop)) WITH ORDINALITY o(name, n)
     WHERE ckp._answer_of(p_about, o.name) IS NOT TRUE;
  ELSE
    v_project := substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/');
    v_rule    := ckp._agreement_rule(v_project);
    v_closed  := CASE v_prop->>(C||'proposalState') WHEN 'applied' THEN 'settled' WHEN 'rejected' THEN 'rejected' END;
    IF v_prop->>(C||'proposalOp') = 'set_kernel_policy' AND v_prop->'proposalDetail'->>'field' = 'owner' THEN
      v_owner := ckp._kernel_owner(v_project);
    END IF;
  END IF;
  IF v_rule IS NULL THEN RETURN NULL; END IF;
  v_who := CASE WHEN ckp._kernel_person(v_project) IS NULL THEN 'named-person' ELSE 'person' END;

  WITH latest AS (
    SELECT DISTINCT ON (w.voice) w.voice, w.role, i.yes, i.by, i.reason,
           (SELECT x.body->>(C||'client') FROM ckp.instances x WHERE x.id = i.id) AS client
      FROM ckp._said(p_about) i
      CROSS JOIN LATERAL ckp._voice(i.by, v_project) w
     ORDER BY w.voice, i.nth DESC)
  SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('voice', voice, 'by', by, 'client', client)) ORDER BY voice)
                  FILTER (WHERE yes), '[]'::jsonb),
         COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('voice', voice, 'by', by, 'client', client, 'reason', reason)) ORDER BY voice)
                  FILTER (WHERE NOT yes), '[]'::jsonb),
         COALESCE(bool_or(yes) FILTER (WHERE role = 'own-bot'), false),
         COALESCE(bool_or(yes) FILTER (WHERE role = 'other-bot'), false),
         bool_and(yes) FILTER (WHERE role = 'person'),
         count(*) FILTER (WHERE yes)
    INTO v_yes, v_no, v_own, v_other, v_person, v_voices
    FROM latest;
  v_more := GREATEST(COALESCE((v_prop->>(C||'requiresQuorum'))::int, 1) - v_voices, 0);

  IF v_person IS NOT TRUE AND (v_ask OR v_rule IN ('human', 'bot+human')) THEN v_wait := v_wait || v_who; END IF;
  IF NOT v_own AND v_rule = 'bot+human' THEN v_wait := v_wait || 'own-bot'::text; END IF;
  -- The person's word replaces the bots' under the two bot rules.
  IF v_person IS NOT TRUE AND v_rule IN ('bot', 'bot+bot') THEN
    IF NOT v_own THEN v_wait := v_wait || 'own-bot'::text; END IF;
    IF v_rule = 'bot+bot' AND NOT v_other THEN v_wait := v_wait || 'other-bot'::text; END IF;
  END IF;
  v_wait := v_wait || v_open;   -- 0.5.4: whatever the kernel's own rule is
  -- 0.5.5: a kernel leaves its owner only with that owner's own yes
  IF v_owner IS NOT NULL THEN
    SELECT s.yes INTO v_word FROM ckp._said(p_about) s WHERE s.by = v_owner ORDER BY s.nth DESC LIMIT 1;
    IF v_who = 'named-person' THEN
      -- 0.5.6: the first person is named by the owner alone, whatever the rule is. A rule that
      -- asks for a person could otherwise never be met.
      v_wait := CASE WHEN v_word THEN ARRAY[]::text[] ELSE ARRAY['owner'] END;
    ELSIF v_word IS NOT TRUE AND NOT ('person' = ANY(v_wait)) THEN v_wait := v_wait || 'person'::text; END IF;
  END IF;

  v_state := CASE
    WHEN v_closed IS NOT NULL THEN v_closed
    WHEN v_owner IS NOT NULL AND v_who = 'named-person' THEN
      CASE WHEN v_word THEN 'settled' WHEN NOT v_word THEN 'rejected' ELSE 'waiting' END
    WHEN v_person IS FALSE THEN 'rejected'
    WHEN v_person IS TRUE  THEN CASE WHEN cardinality(v_wait) = 0 THEN 'settled'
                                     WHEN v_no <> '[]'::jsonb THEN 'contested' ELSE 'waiting' END
    WHEN v_no <> '[]'::jsonb THEN 'contested'
    WHEN cardinality(v_wait) = 0 AND v_more = 0 THEN 'settled'
    ELSE 'waiting' END;

  IF v_state IN ('settled', 'rejected') THEN v_wait := ARRAY[]::text[];
  -- a rejection waits for that voice, or for the person
  ELSIF v_state = 'contested' AND NOT (v_who = ANY(v_wait)) THEN v_wait := v_wait || v_who; END IF;
  RETURN jsonb_build_object(
      'rule', v_rule, 'state', v_state, 'approvedBy', v_yes, 'rejectedBy', v_no, 'waitingFor', to_jsonb(v_wait))
    || CASE WHEN v_state = 'waiting' AND v_more > 0 AND v_person IS NOT TRUE AND NOT ('owner' = ANY(v_wait) AND v_who = 'named-person')
            THEN jsonb_build_object('moreVoices', v_more) ELSE '{}'::jsonb END
    || CASE WHEN 'named-person' = ANY(v_wait)
            THEN jsonb_build_object('hint', ckp._name_a_person(v_project)) ELSE '{}'::jsonb END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._record_kernel(p_body jsonb)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT substring(p_body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' from '^urn:ckp:([^/]+)/kernel/ck$');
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
  IF p_type IS NULL OR p_type !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN RETURN false; END IF;
  FOR v_g IN SELECT 'urn:ckp:core' UNION SELECT 'urn:ckp:'||p_project||'/kernel/ck' UNION SELECT unnest(ckp._adopted_graphs(p_project)) LOOP
    IF (SELECT COALESCE(j->>'_ask', j->>'boolean') FROM pgrdf.sparql(format(
          'PREFIX ckp: <https://conceptkernel.org/ontology/v3.11/core#> ASK WHERE { GRAPH <%s> { <%s> ckp:sharedRecords true } }',
          v_g, p_type)) j LIMIT 1) = 'true' THEN RETURN true; END IF;
  END LOOP;
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._record_refusal(p_id text, p_body jsonb, p_participant text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_creator text := p_body->>(C||'createdBy');
  -- the record of a kernel or of its project belongs to that kernel, whoever wrote it
  v_kernel  text := COALESCE(CASE p_body->>'type'
                      WHEN C||'Kernel'  THEN substring(p_body->>'@id' from '^urn:ckp:([a-z0-9-]+)/kernel$')
                      WHEN C||'Project' THEN substring(p_body->>'@id' from '^urn:ckp:project:([a-z0-9-]+)$') END,
                      ckp._record_kernel(p_body));
BEGIN
  IF current_setting('ckp.governed_act', true) = 'on'   -- its verb has already asked who may
     OR v_kernel IS NULL OR (v_creator IS NULL AND ckp._kernel_owner(v_kernel) IS NULL)   -- it says nobody's name
     OR v_creator = p_participant
     OR EXISTS (SELECT 1 FROM ckp._voice(p_participant, v_kernel) w WHERE w.role IN ('own-bot', 'person'))
     OR ckp._shared_type(p_body->>'type', v_kernel) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_record',
    'id', p_id, 'kernel', v_kernel, 'type', p_body->>'type',
    'hint', format('this record belongs to %s. Ask that workspace to change it, or make a record of your own that refers to it. '
                   'A type whose records everybody may update says so itself: add_class with detail.shared = true', v_kernel));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._nth(p_id text)
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT l.seq FROM ckp.ledger l WHERE l.instance_id = p_id ORDER BY l.seq LIMIT 1), 0);
$function$
;

CREATE OR REPLACE FUNCTION ckp._said(p_about text)
 RETURNS TABLE(by text, yes boolean, reason text, nth bigint, id text)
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

CREATE OR REPLACE FUNCTION ckp._answer_of(p_about text, p_workspace text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(bool_and(l.yes) FILTER (WHERE l.role = 'person'), bool_and(l.yes) FILTER (WHERE l.role = 'own-bot'))
    FROM (SELECT DISTINCT ON (w.voice) w.role, s.yes
            FROM ckp._said(p_about) s CROSS JOIN LATERAL ckp._voice(s.by, p_workspace) w
           ORDER BY w.voice, s.nth DESC) l;
$function$
;

CREATE OR REPLACE FUNCTION ckp._claims_of(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb, nth bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.ts_created, i.body->>(C||'decisionState'), i.body->>(C||'topic'),
         i.body->>'http://www.w3.org/2000/01/rdf-schema#label', i.body->>(C||'basis'), o.kernel, ckp._circle(i.body),
         i.body->>(C||'decisionState') = 'settled' OR (o.kernel = p_project AND i.body->>(C||'decisionState') = 'waiting'),
         i.body, ckp._nth(i.id)
    FROM (SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_project||'/kernel/ck'
          UNION ALL
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith' ? ('urn:ckp:'||p_project||'/kernel')) i
         CROSS JOIN (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel) o;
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
  v_with     text[] := ARRAY[]::text[];
  v_name     text;
  v_old      record;
  v_same     record;
  v_draft    record;    -- 0.5.5: its own open one, which this text takes the place of
  v_current  text;
  v_voice    text;
  v_role     text;
  v_rule     text;
  v_basis    text;
  v_ask      boolean := lower(COALESCE(p_payload->>'ask', '')) = 'true';
  v_standing boolean := CASE lower(p_payload->>'rule') WHEN 'true' THEN true WHEN 'false' THEN false END;  -- NULL: not said
  v_settled  boolean;
  v_id       text;
  v_iri      text;
  v_res      jsonb;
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

  -- 0.5.4: the workspaces to settle it with.
  FOR v_name IN SELECT x FROM jsonb_array_elements_text(CASE jsonb_typeof(p_payload->'with')
                  WHEN 'array' THEN p_payload->'with' WHEN 'null' THEN '[]'::jsonb
                  ELSE jsonb_build_array(COALESCE(p_payload->'with', 'null')) END) x WHERE p_payload ? 'with' LOOP
    IF ckp._slug(v_name) = v_proj OR NOT ckp._workspace_exists(ckp._slug(v_name))
       OR EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'@id' = 'urn:ckp:'||ckp._slug(v_name)||'/kernel'
                     AND body->>'type' = C||'Kernel' AND body ? (C||'retiredAtEpoch')) THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace',
                                'workspace', v_name);
    END IF;
    IF ckp._slug(v_name) <> ALL (v_with) THEN v_with := v_with || ckp._slug(v_name); END IF;
  END LOOP;

  -- How it was agreed is read from the verified connection, never from the message.
  v_basis := CASE WHEN v_role = 'person' THEN 'user-confirmed'
                  WHEN v_quote IS NOT NULL THEN 'user-reported' ELSE 'self-agreed' END;

  -- One at a time per topic, or two chats could both find it free. For all workspaces, because
  -- one decision can cover several.
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||v_topic, 0));

  -- 0.5.5 — whoever proposed a decision may word it again while it waits. The new text stands
  -- where the old one stood: it takes over from the same decision, names the same workspaces
  -- unless told otherwise, and everyone answers anew. The person's words are not carried along,
  -- because they were said about the old text.
  SELECT * INTO v_draft FROM ckp._claims_of(v_proj) d
   WHERE d.kernel = v_proj AND d.state = 'waiting'
     AND (d.iri = v_replaces OR d.id = v_replaces
          -- or the same words, now with others or as a working rule
          OR (v_replaces IS NULL AND d.topic = v_topic AND d.words = v_text
              AND ((p_payload ? 'with' AND NOT (d.circle @> v_with AND d.circle <@ v_with))
                   OR v_standing <> (COALESCE(d.body->>(C||'workingRule'), 'false') = 'true'))));
  IF v_draft.iri IS NOT NULL AND v_draft.words = v_text THEN
    v_quote := COALESCE(v_quote, (SELECT q.quote FROM ckp.quotes q WHERE q.decision = v_draft.id));
    IF array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_draft.basis) THEN v_basis := v_draft.basis; END IF;
  END IF;
  IF v_draft.iri IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||v_draft.topic, 0));
    v_replaces := (SELECT d.iri FROM ckp._claims_of(v_proj) d
                    WHERE d.iri = v_draft.body->>(C||'replaces') AND d.state = 'settled');
    IF NOT p_payload ? 'with' THEN v_with := v_draft.circle; END IF;
    v_standing := COALESCE(v_standing, v_draft.body->>(C||'workingRule') = 'true');
    -- a question to the person stays one until they have answered, here or in the chat
    v_ask := v_ask OR ((p_payload->>'quote') IS NULL AND COALESCE((v_draft.body->>(C||'needsPerson'))::boolean, false))
                   OR EXISTS (SELECT 1 FROM ckp._said(v_draft.iri) x CROSS JOIN LATERAL ckp._voice(x.by, v_proj) w
                               WHERE w.role = 'person' AND x.yes);
  END IF;

  -- The same words again are not a conflict. From the same voice it is a repeat, usually
  -- because a reply was lost. From another voice it is that voice agreeing.
  SELECT * INTO v_same FROM ckp._claims_of(v_proj) d
   WHERE d.topic = v_topic AND d.state IN ('settled', 'waiting') AND d.words = v_text
     AND NOT (d.iri IS NOT DISTINCT FROM v_draft.iri
              AND NOT (d.circle @> v_with AND d.circle <@ v_with
                       AND COALESCE(v_standing, false) = (COALESCE(d.body->>(C||'workingRule'), 'false') = 'true')))
   ORDER BY d.state DESC, d.kernel = v_proj DESC, d.nth DESC LIMIT 1;
  IF v_same.iri IS NOT NULL THEN
    IF v_same.kernel = v_proj AND v_same.state = 'settled'
       AND (NOT v_with <@ v_same.circle OR v_standing <> (COALESCE(v_same.body->>(C||'workingRule'), 'false') = 'true')) THEN
      -- the same words, now with others or as a working rule: a new decision takes over, and
      -- whoever stood behind these words still does
      v_replaces := v_same.iri;
      IF array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_same.basis) THEN
        v_basis := v_same.basis;
      END IF;
      v_quote := COALESCE(v_quote, (SELECT q.quote FROM ckp.quotes q WHERE q.decision = v_same.id));
    ELSIF v_same.kernel <> v_proj AND v_role = 'own-bot'
          AND (v_same.state = 'settled' OR ckp._answer_of(v_same.iri, v_proj)) THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri));
    ELSIF v_same.kernel <> v_proj
          OR (SELECT w.voice FROM ckp._voice(v_same.body->>(C||'createdBy'), v_proj) w) IS DISTINCT FROM v_voice THEN
      v_res := ckp._answer_decision(v_same.iri, 'approve', NULL, NULLIF(btrim(p_payload->>'client'), ''));
      RETURN v_res || jsonb_build_object('id', v_same.iri)
             || CASE WHEN v_res->>'ok' = 'true' THEN '{"already": true}'::jsonb ELSE '{}'::jsonb END;
    ELSIF v_same.state = 'settled' AND array_position(STRENGTH, v_basis) > array_position(STRENGTH, v_same.basis) THEN
      IF cardinality(v_same.circle) = 0 THEN
        v_replaces := v_same.iri;   -- the user has now agreed to it: the stronger one takes over
      ELSE
        -- the others agreed to these words already, so it only stands on firmer ground
        PERFORM ckp._keep_quote(v_same.id, v_quote);
        PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'basis', v_basis)
          || CASE WHEN v_quote IS NOT NULL THEN jsonb_build_object(C||'quoted', true) ELSE '{}'::jsonb END);
        PERFORM ckp._tell_workspaces(v_same.iri);
        RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                  'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri));
      END IF;
    ELSIF v_same.state = 'waiting' AND v_quote IS NOT NULL THEN
      -- 0.5.5 — the person has answered in the chat. That settles a question the agent asked
      -- by itself. It never replaces what the person confirmed: there only their own yes counts.
      PERFORM ckp._keep_quote(v_same.id, v_quote);
      PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'quoted', true,
        C||'basis', STRENGTH[GREATEST(array_position(STRENGTH, v_basis), array_position(STRENGTH, v_same.basis))],
        C||'needsPerson', EXISTS (SELECT 1 FROM ckp._claims_of(v_proj) d
                                   WHERE d.iri = v_same.body->>(C||'replaces') AND d.basis = 'user-confirmed')));
      IF ckp._agreement(v_same.iri)->>'state' = 'settled' THEN
        PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'decisionState', 'settled'));
        PERFORM ckp._takes_over(v_same.iri);
      END IF;
      PERFORM ckp._tell_workspaces(v_same.iri);
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri));
    ELSE
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri));
    END IF;
  END IF;

  SELECT * INTO v_old FROM ckp._claims_of(v_proj) d WHERE d.state = 'settled' AND (d.iri = v_replaces OR d.id = v_replaces);
  IF v_old.iri IS NULL AND v_replaces IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '42704', 'error', 'unknown_decision', 'replaces', v_replaces);
  END IF;
  -- Whoever shares the old one has to agree to the new one.
  IF v_old.iri IS NOT NULL THEN
    SELECT array_agg(n.name ORDER BY n.ord) INTO v_with FROM (
      SELECT name, min(ord) AS ord FROM unnest(v_with || v_old.kernel || v_old.circle) WITH ORDINALITY u(name, ord)
       WHERE name <> v_proj GROUP BY name) n;
    v_with := COALESCE(v_with, ARRAY[]::text[]);
  END IF;
  IF cardinality(v_with) > 8 THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'too_many_workspaces',
                              'with', to_jsonb(v_with));
  END IF;

  -- Taken: by one in force, by an open one of its own, or by one it has already said yes to.
  SELECT d.iri INTO v_current FROM ckp._claims_of(v_proj) d
   WHERE d.topic = v_topic AND d.iri IS DISTINCT FROM v_old.iri AND d.iri IS DISTINCT FROM v_draft.iri
     AND (d.held OR (d.state = 'waiting' AND ckp._answer_of(d.iri, v_proj)))
   ORDER BY d.state DESC, d.nth DESC LIMIT 1;   -- a waiting one first: that is the open question
  IF v_current IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
      'topic', v_topic, 'current', ckp._decision(v_current), 'agreement', ckp._agreement(v_current))
      || CASE WHEN EXISTS (SELECT 1 FROM ckp._claims_of(v_proj) d
                            WHERE d.iri = v_current AND d.kernel = v_proj AND d.state = 'waiting')
              THEN jsonb_build_object('hint', format('this workspace already proposed one on this topic, and it still waits. '
                     'To change its text, record the new one with replaces: %s', v_current)) ELSE '{}'::jsonb END;
  END IF;

  -- a working rule stays one when its text changes, unless told otherwise
  v_standing := COALESCE(v_standing, v_old.body->>(C||'workingRule') = 'true', false);
  IF v_standing THEN
    v_res := ckp._rules_full(v_proj || v_with, v_topic, v_text, ARRAY[COALESCE(v_old.iri, ''), COALESCE(v_draft.iri, '')]);
    IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  END IF;

  v_ask := v_role <> 'person' AND (v_ask OR COALESCE(
             array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_old.basis), false));
  v_rule := COALESCE(ckp._agreement_rule(v_proj), 'bot');
  -- The usual case needs nobody else, so it is sealed once, already settled. A person speaks
  -- for every workspace that is theirs.
  v_settled := CASE v_role
    WHEN 'person' THEN v_rule <> 'bot+human' AND NOT EXISTS (
           SELECT 1 FROM unnest(v_with) u(name)
            WHERE (SELECT w.role FROM ckp._voice(ckp._me(), u.name) w) IS DISTINCT FROM 'person')
    ELSE v_rule = 'bot' AND NOT v_ask AND cardinality(v_with) = 0 END;
  IF v_settled THEN
    v_res := ckp._cannot_agree(v_with, v_topic, v_basis, ARRAY[COALESCE(v_old.iri, ''), COALESCE(v_draft.iri, '')]);
    IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  END IF;

  v_id  := 'decision-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  v_iri := 'ckp://Decision#'||v_id;
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_id, jsonb_strip_nulls(jsonb_build_object(
    'type', C||'Decision', '@id', v_iri,
    'http://www.w3.org/2000/01/rdf-schema#label', v_text,
    C||'reason', v_reason, C||'topic', v_topic, C||'basis', v_basis,
    C||'decisionState', CASE WHEN v_settled THEN 'settled' ELSE 'waiting' END,
    C||'quoted', CASE WHEN v_quote IS NOT NULL THEN true END, C||'replaces', v_old.iri,
    C||'sharedWith', CASE WHEN cardinality(v_with) > 0
      THEN (SELECT jsonb_agg('urn:ckp:'||u.name||'/kernel' ORDER BY u.ord) FROM unnest(v_with) WITH ORDINALITY u(name, ord)) END,
    C||'needsPerson', CASE WHEN v_ask THEN true END,
    C||'workingRule', CASE WHEN v_standing THEN true END,
    C||'threadId',   NULLIF(btrim(p_payload->>'thread'), ''),
    C||'threadName', NULLIF(btrim(p_payload->>'threadName'), ''),
    C||'threadTool', NULLIF(btrim(p_payload->>'tool'), ''),
    C||'client',     NULLIF(btrim(p_payload->>'client'), ''))));
  PERFORM set_config('ckp.governed_act', '', true);
  PERFORM ckp._keep_quote(v_id, v_quote);
  IF v_draft.iri IS NOT NULL THEN
    PERFORM ckp._move_decision(v_draft.iri, jsonb_build_object(C||'decisionState', 'withdrawn',
                                                               C||'stateReason', 'reworded as '||v_iri));
  END IF;
  IF v_settled THEN PERFORM ckp._takes_over(v_iri); END IF;
  PERFORM ckp._tell_workspaces(v_iri, NULL, v_draft.iri);
  -- a workspace that is not named any more still has the old one open in its chat
  IF v_draft.iri IS NOT NULL AND NOT v_draft.circle <@ v_with THEN PERFORM ckp._tell_workspaces(v_draft.iri); END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_iri, 'decision', ckp._decision(v_iri), 'agreement', ckp._agreement(v_iri))
      || COALESCE((SELECT jsonb_build_object('differs', jsonb_agg(jsonb_build_object('from', x.workspace, 'id', t.d->>'id',
                     'topic', t.d->>'topic', 'decision', t.d->>'decision', 'state', t.d->>'state') ORDER BY t.d->>'id' DESC))
                     FROM ckp._differs(v_proj, v_iri) x CROSS JOIN LATERAL (SELECT ckp._decision(x.there) AS d) t
                    HAVING count(*) > 0), '{}'::jsonb);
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
  v_other  text   := NULLIF(btrim(p_payload->>'workspace'), '');
  v_proj   text   := CASE WHEN v_other IS NULL THEN ckp._project() ELSE ckp._slug(v_other) END;
  v_id     text   := NULLIF(btrim(p_payload->>'id'), '');
  v_state  text   := NULLIF(btrim(p_payload->>'state'), '');
  v_topic  text   := NULLIF(btrim(p_payload->>'topic'), '');
  v_words  text[] := regexp_split_to_array(NULLIF(lower(btrim(p_payload->>'find')), ''), '\s+');
  v_limit  int    := CASE WHEN p_payload->>'limit' ~ '^[0-9]{1,6}$'
                          THEN LEAST(GREATEST((p_payload->>'limit')::int, 1), 50) ELSE 10 END;
  v_iri    text;
  v_counts jsonb;
  v_rows   jsonb;
  v_total  int;
BEGIN
  IF v_state IS NOT NULL AND v_state <> 'all' AND v_state <> ALL (STATES) THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_state', 'state', v_state);
  END IF;
  IF v_other IS NOT NULL AND NOT ckp._workspace_exists(v_proj) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace',
                              'workspace', v_other);
  END IF;
  -- Both are always there, so that nothing decided yet reads as an answer.
  SELECT '{"settled": 0, "waiting": 0}' || COALESCE(jsonb_object_agg(state, n), '{}'::jsonb) INTO v_counts
    FROM (SELECT d.state, count(*) AS n FROM ckp._claims_of(v_proj) d GROUP BY 1) x;
  IF v_id IS NOT NULL THEN
    SELECT body->>'@id' INTO v_iri FROM ckp.instances WHERE (body->>'@id' = v_id OR id = v_id) AND body->>'type' = C||'Decision';
    IF v_iri IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_decision', 'id', v_id,
        'hint', 'no decision has this id. decision.recall without `id` lists them, and `topic` or `find` narrows it');
    END IF;
    RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', v_counts, 'more', 0,
      'decisions', jsonb_build_array(ckp._decision(v_iri, v_proj)), 'agreement', ckp._agreement(v_iri));
  END IF;
  WITH reads AS MATERIALIZED (SELECT DISTINCT d.kernel, ckp._reads_quotes(d.kernel) AS ok FROM ckp._claims_of(v_proj) d WHERE v_words IS NOT NULL),
  hit AS (
    SELECT d.iri, d.nth FROM ckp._claims_of(v_proj) d
     WHERE d.state = ANY (CASE WHEN v_state = 'all' THEN STATES
             WHEN v_state IS NULL THEN ARRAY['waiting', 'settled'] ELSE ARRAY[v_state] END)
       AND (v_topic IS NULL OR d.topic = v_topic)
       AND (v_words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(v_words) w WHERE position(w IN lower(concat_ws(' ',
             d.topic, d.words, d.body->>(C||'reason'),
             CASE WHEN (SELECT r.ok FROM reads r WHERE r.kernel = d.kernel)
                  THEN COALESCE((SELECT q.quote FROM ckp.quotes q WHERE q.decision = d.id), d.body->>(C||'quote')) END))) = 0))),
  page AS (SELECT * FROM hit ORDER BY nth DESC LIMIT v_limit)
  SELECT (SELECT count(*) FROM hit),
         COALESCE(jsonb_agg(ckp._decision(iri, v_proj) ORDER BY nth DESC), '[]'::jsonb)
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
  WITH d AS MATERIALIZED (SELECT * FROM ckp._claims_of(p_project)),
  open AS MATERIALIZED (SELECT d.*, ckp._agreement(d.iri) AS a FROM d WHERE d.state = 'waiting'),
  -- An agent's no between workspaces is for the agents to settle. The person is asked when the
  -- rule or an agent says so.
  person AS (
    SELECT * FROM open WHERE a->'waitingFor' ?| ARRAY['person', 'named-person']
       AND (cardinality(circle) = 0 OR a->>'state' <> 'contested' OR a->>'rule' IN ('human', 'bot+human')
            OR COALESCE((body->>'https://conceptkernel.org/ontology/v3.11/core#needsPerson')::boolean, false))),
  topics AS (SELECT topic, max(nth) AS nth FROM d WHERE state = 'settled' GROUP BY topic),
  concern AS (
    SELECT 1 AS rank, o.nth, jsonb_build_object('kind', 'waits-for-you', 'from', o.kernel, 'id', o.iri, 'topic', o.topic,
             'decision', o.words, 'reason', o.body->>'https://conceptkernel.org/ontology/v3.11/core#reason') AS body
      FROM open o WHERE o.kernel <> p_project AND ckp._answer_of(o.iri, p_project) IS NULL
    UNION ALL
    SELECT 2, o.nth, jsonb_strip_nulls(jsonb_build_object('kind', 'contested', 'id', o.iri, 'topic', o.topic, 'decision', o.words,
             'by', (SELECT jsonb_agg(regexp_replace(n->>'voice', '^kernel:', '')) FROM jsonb_array_elements(o.a->'rejectedBy') n),
             'reason', (SELECT string_agg(n->>'reason', ' · ') FROM jsonb_array_elements(o.a->'rejectedBy') n)))
      FROM open o WHERE o.kernel = p_project AND cardinality(o.circle) > 0 AND o.a->>'state' = 'contested'
    UNION ALL
    SELECT 3, GREATEST(h.nth, ckp._nth(i.id)), jsonb_build_object('kind', 'differs', 'topic', h.topic,
             'here',  jsonb_build_object('id', h.iri, 'decision', h.words, 'state', h.state),
             'there', jsonb_build_object('from', x.workspace, 'id', x.there,
                        'decision', i.body->>'http://www.w3.org/2000/01/rdf-schema#label',
                        'state', i.body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState'))
      FROM ckp._differs(p_project) x JOIN d h ON h.iri = x.here
           JOIN ckp.instances i ON i.body->>'@id' = x.there
            AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision')
  SELECT jsonb_build_object(
    'settled', (SELECT count(*) FROM d WHERE state = 'settled'),
    'waiting', (SELECT count(*) FROM d WHERE state = 'waiting'),
    'rules', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', iri, 'topic', topic, 'decision', words,
                'basis', basis, 'from', NULLIF(kernel, p_project))) ORDER BY nth)
                FROM d WHERE state = 'settled'
                 AND body->>'https://conceptkernel.org/ontology/v3.11/core#workingRule' = 'true'), '[]'::jsonb),
    'latest', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'reason' - 'quote' ORDER BY nth DESC)
                FROM (SELECT * FROM d WHERE state = 'settled' ORDER BY nth DESC LIMIT 3) x), '[]'::jsonb),
    'needsYou', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'quote' ORDER BY nth DESC)
                FROM (SELECT * FROM person ORDER BY nth DESC LIMIT 3) x), '[]'::jsonb),
    'topics', COALESCE((SELECT jsonb_agg(topic ORDER BY nth DESC)
                FROM (SELECT * FROM topics ORDER BY nth DESC LIMIT 60) x), '[]'::jsonb),
    'moreTopics', (SELECT GREATEST(count(*) - 60, 0) FROM topics),
    'concerns', COALESCE((SELECT jsonb_agg(body ORDER BY rank, nth DESC)
                FROM (SELECT * FROM concern ORDER BY rank, nth DESC LIMIT 3) x), '[]'::jsonb),
    'moreConcerns', (SELECT GREATEST(count(*) - 3, 0) FROM concern));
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
  -- A client found it from outside, and its reasoning is the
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
  v_body   jsonb; v_from text; v_type text; v_allowed jsonb; v_has_map boolean; v_src text;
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

  -- T3 (v0.4.20, pgCK#7): does the instance's TYPE carry a sealed transition map in ANY kernel
  -- graph? Resolve project-independently — ckp:allowsTransition only exists in kernel graphs.
  v_has_map := (v_type IS NOT NULL AND v_type ~ '^[A-Za-z]' AND EXISTS (
    SELECT 1 FROM pgrdf.sparql(format($q$
      PREFIX ckp: <%s>
      SELECT ?t WHERE { GRAPH ?g { <%s> ckp:allowsTransition ?t } } LIMIT 1
    $q$, C, v_type)) j));

  IF v_has_map THEN
    -- the type's sealed map governs (wherever it lives). from must be a safe state to bind.
    v_src := 'kernel';
    IF v_from !~ v_state_re OR NOT EXISTS (
      SELECT 1 FROM pgrdf.sparql(format($q$
        PREFIX ckp: <%s>
        SELECT ?t WHERE { GRAPH ?g {
          <%s> ckp:allowsTransition ?t . ?t ckp:fromState "%s" ; ckp:toState "%s" } }
      $q$, C, v_type, v_from, v_to)) j) THEN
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

CREATE OR REPLACE FUNCTION ckp.update_typed(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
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
  v_ns   := CASE WHEN v_type ~ '[/#]' THEN regexp_replace(v_type, '[^/#]*$', '') ELSE '' END;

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
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE);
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
  -- 4. seal the Vote (sealed by the session identity — a human approval is indistinguishable).
  v_vid := ckp._cast_vote(v_about, v_value, v_reason, v_client);

  -- 0.5.2 — this voice may be the one that settles it.
  v_res := ckp._settle(v_about);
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
