-- pgck 0.5.4 -> 0.5.5
--
-- A decision can be worded again while it waits, and a question is settled by the person's
-- answer in the chat.

DROP FUNCTION IF EXISTS ckp._quorum_floor(text);
DROP FUNCTION IF EXISTS ckp._cast_vote(text, text, text);
DROP FUNCTION IF EXISTS ckp._tell_workspaces(text, jsonb);
DROP FUNCTION IF EXISTS ckp._answer_decision(text, text, text);

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('invalid_requires_quorum',  '22023', '`requires_quorum` is a whole number of 1 or more: how many voices have to agree at least. The rule of the kernel applies as well'),
  ('unknown_kernel',           '42704', 'no kernel of this name exists here. It is created when its workspace connects, or with kernel.germinate'),
  ('ownership_not_patchable',    '42501', 'who owns a kernel decides who may change it, so no plain update writes ckp:ownedBy; its owner hands it on with set_kernel_policy, field owner'),
  ('type_declared_elsewhere',    '42501', 'a type is changed only where it is declared: the shared law, a module or another project. Make your own type under urn:ckp:<project>/type/ instead'),
  ('kind_not_patchable',         '42501', 'the kind of an older project still says who has to agree; that is changed as the rule of the kernel, with set_kernel_policy, field agreement'),
  ('unknown_person',             '42704', 'the new owner of a kernel is a person who has signed in at this door; a kernel owned by a misspelled name could never move again'),
  ('rules_too_long',             '22023', 'the working rules that bind one workspace may have 1000 characters together, because every new chat reads all of them')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

CREATE OR REPLACE PROCEDURE ckp.boot(IN p_core_ttl_path text DEFAULT '/ontology/v3.12/core.ttl'::text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE v_core INT; v_ttl TEXT; v_shapes INT;
BEGIN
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
  IF v_field = 'owner' THEN RETURN ckp._set_owner(p_project, v_val #>> '{}'); END IF;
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
  IF v_body->>(C||'ownedBy') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_owner', 'kernel', p_project,
      'hint', 'this kernel has no owner on record, so nobody can hand it on');
  END IF;
  PERFORM set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(v_id, v_body || jsonb_build_object(C||'ownedBy', p_owner));
  PERFORM set_config('ckp.governed_act', '', true);
  RETURN jsonb_build_object('ok', true, 'policy', jsonb_build_object('field', 'owner', 'value', p_owner,
                                                                     'was', v_body->>(C||'ownedBy')));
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
  IF v_type IS NULL OR v_type !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN RETURN NULL; END IF;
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
  v_res    jsonb := ckp._type_refusal(p_prop, p_project);
  v_told   text;
BEGIN
  IF v_res IS NOT NULL THEN RETURN v_res; END IF;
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
  v_ga := ckp._type_refusal(v_prop, v_proj);
  IF v_ga IS NOT NULL THEN RETURN v_ga; END IF;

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
  RETURN v_res;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.surface_check(p_project text DEFAULT NULL)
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
      'roster', ckp.roster(),          -- 0.4.90 Q-1
      'storage', ckp.storage(),        -- 0.4.91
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
    'roster', ckp.roster(),            -- 0.4.90 Q-1
    'storage', ckp.storage(),          -- 0.4.91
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

CREATE OR REPLACE FUNCTION ckp._role_permits(p_project text, p_participant text, p_action text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_piri text := 'urn:ckp:project:'||p_project;
  v_owner text;
BEGIN
  -- 0.4.107 (C-6) — TIER-2 ROLES, ENFORCED. Role/Grant/Membership have been
  -- declared law since the root shipped, read by NOTHING — the recurring
  -- pathology (declaration outruns projection), here at the authority layer.
  -- The rule, from TICK-ROSTER PASS-3 §5: in-kernel roles NARROW what a
  -- participant may do inside one kernel and never widen the Tier-1 floor.
  -- Three clauses, in order:
  --   * a project with NO sealed Memberships imposes nothing (the 0.4.81
  --     bind-only-what-declared-itself rule — same as ownership);
  --   * the declared OWNER is never narrowed by roles — they set them, and a
  --     lock the keyholder can close on themselves is a foot-gun, not a floor;
  --   * everyone else needs a Membership in THIS project holding a Role whose
  --     Grant carries permAction = the act. Roles only ADD refusals: nothing
  --     here can grant what Tier-1 denied, because this function is consulted
  --     by verbs the caller could already reach.
  IF NOT EXISTS (SELECT 1 FROM ckp.instances i
                  WHERE i.body->>'type' = C||'Membership'
                    AND i.body->>(C||'memberOf') = v_piri) THEN
    RETURN true;
  END IF;
  SELECT i.body->>(C||'ownedBy') INTO v_owner FROM ckp.instances i
   WHERE i.body->>'@id' = v_piri AND i.body->>'type' = C||'Project'
   ORDER BY i.ts_created DESC LIMIT 1;
  IF v_owner IS NOT NULL AND v_owner = p_participant THEN
    RETURN true;
  END IF;
  -- 0.5.2: the kernel's own bot is as much its owner as its person is.
  IF EXISTS (SELECT 1 FROM ckp._voice(p_participant, p_project) w WHERE w.role = 'own-bot') THEN
    RETURN true;
  END IF;
  RETURN EXISTS (
    SELECT 1
      FROM ckp.instances m
      JOIN ckp.instances r ON r.body->>'@id' = m.body->>(C||'holdsRole')
                          AND r.body->>'type' = C||'Role'
      JOIN LATERAL jsonb_array_elements_text(
             CASE WHEN jsonb_typeof(r.body->(C||'grant')) = 'array'
                  THEN r.body->(C||'grant')
                  ELSE jsonb_build_array(r.body->(C||'grant')) END) g(iri) ON true
      JOIN ckp.instances gr ON gr.body->>'@id' = g.iri
                           AND gr.body->>'type' = C||'Grant'
     WHERE m.body->>'type' = C||'Membership'
       AND m.body->>(C||'memberOf') = v_piri
       AND m.body->>(C||'memberIs') = p_participant
       AND gr.body->>(C||'permAction') = p_action);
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

CREATE OR REPLACE FUNCTION ckp._agreement_rule(p_project text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(i.body->>'https://conceptkernel.org/ontology/v3.11/core#agreement',
                  CASE (SELECT p.body->>'https://conceptkernel.org/ontology/v3.11/core#projectKind' FROM ckp.instances p
                         WHERE p.body->>'@id' = 'urn:ckp:project:'||p_project
                           AND p.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Project'
                         ORDER BY p.ts_created DESC LIMIT 1)
                    WHEN 'shared' THEN 'bot+bot' ELSE 'bot' END)
    FROM ckp.instances i
   WHERE i.body->>'@id' = 'urn:ckp:'||p_project||'/kernel'
     AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel'
   ORDER BY i.ts_created DESC LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._no_kernel(p_prop jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'error', 'unknown_kernel', 'sqlstate', '42704',
                            'about', p_prop->>'https://conceptkernel.org/ontology/v3.11/core#about');
$function$
;

CREATE OR REPLACE FUNCTION ckp._is_person(p_participant text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT EXISTS (SELECT 1 FROM ckp.arrivals a
                  WHERE a.person = p_participant OR (a.participant = p_participant AND a.kind = 'human'));
$function$
;

CREATE OR REPLACE FUNCTION ckp._kernel_person(p_project text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT o.owner FROM (SELECT ckp._kernel_owner(p_project) AS owner) o WHERE ckp._is_person(o.owner);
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

  WITH latest AS (
    SELECT DISTINCT ON (w.voice) w.voice, w.role, i.yes, i.by, i.reason,
           (SELECT x.body->>(C||'client') FROM ckp.instances x WHERE x.id = i.id) AS client
      FROM ckp._said(p_about) i
      CROSS JOIN LATERAL ckp._voice(i.by, v_project) w
     ORDER BY w.voice, i.ts DESC, i.id DESC)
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

  IF v_person IS NOT TRUE AND (v_ask OR v_rule IN ('human', 'bot+human')) THEN v_wait := v_wait || 'person'::text; END IF;
  IF NOT v_own AND v_rule = 'bot+human' THEN v_wait := v_wait || 'own-bot'::text; END IF;
  -- The person's word replaces the bots' under the two bot rules.
  IF v_person IS NOT TRUE AND v_rule IN ('bot', 'bot+bot') THEN
    IF NOT v_own THEN v_wait := v_wait || 'own-bot'::text; END IF;
    IF v_rule = 'bot+bot' AND NOT v_other THEN v_wait := v_wait || 'other-bot'::text; END IF;
  END IF;
  v_wait := v_wait || v_open;   -- 0.5.4: whatever the kernel's own rule is
  -- 0.5.5: a kernel leaves its owner only with that owner's own yes
  IF v_owner IS NOT NULL
     AND (SELECT s.yes FROM ckp._said(p_about) s WHERE s.by = v_owner ORDER BY s.ts DESC, s.id DESC LIMIT 1) IS NOT TRUE THEN
    IF NOT ckp._is_person(v_owner) THEN v_wait := v_wait || 'owner'::text;
    ELSIF NOT ('person' = ANY(v_wait)) THEN v_wait := v_wait || 'person'::text; END IF;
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
  PERFORM ckp.seal(v_vid, jsonb_strip_nulls(jsonb_build_object(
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
    PERFORM set_config('ckp.governed_act', 'on', true);
    PERFORM ckp.seal(v_pid, v_prop || jsonb_build_object(C||'proposalState', 'rejected'));
    PERFORM set_config('ckp.governed_act', '', true);
    RETURN v_res || jsonb_build_object('state', 'rejected');
  ELSIF v_a->>'state' <> 'settled' THEN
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
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b . ?b sh:path ckp:client } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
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
      'rule',       CASE WHEN i.body->>(C||'workingRule') = 'true' THEN true END,
      'basis',      i.body->>(C||'basis'),
      'state',      i.body->>(C||'decisionState'),
      'quote',      CASE WHEN o.reads THEN q.words END,
      'quoted',     CASE WHEN NOT o.reads AND q.words IS NOT NULL THEN true END,
      'replaces',   i.body->>(C||'replaces'),
      'withdrawn',  i.body->>(C||'stateReason'),
      'by',         (SELECT w.voice FROM ckp._voice(i.body->>(C||'createdBy'), o.kernel) w),
      'thread',     i.body->>(C||'threadId'),
      'threadName', i.body->>(C||'threadName'),
      'tool',       i.body->>(C||'threadTool'),
      'client',     i.body->>(C||'client'),
      'at',         to_char(i.ts_created AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision'
         CROSS JOIN LATERAL (SELECT p.kernel, ckp._reads_quotes(p.kernel) AS reads
           FROM (SELECT substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel) p) o
         -- the second is a 0.5.3 record before boot() has moved its words
         CROSS JOIN LATERAL (SELECT COALESCE((SELECT x.quote FROM ckp.quotes x WHERE x.decision = i.id),
                                             i.body->>(C||'quote')) AS words) q
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_workspaces(p_iri text, p_vote jsonb DEFAULT NULL, p_rewords text DEFAULT NULL)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (ledger_seq, subject, payload, headers)
  SELECT l.seq, format('event.kernel.%s.claim', t.workspace),
         convert_to(jsonb_strip_nulls(jsonb_build_object(
           'id', p_iri, 'from', d.kernel, 'topic', d.body->>(C||'topic'), 'state', d.body->>(C||'decisionState'),
           'decision', d.body->>'http://www.w3.org/2000/01/rdf-schema#label', 'vote', p_vote,
           'rewords', p_rewords, 'rule', CASE WHEN d.body->>(C||'workingRule') = 'true' THEN true END))::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', l.seq::text, 'Content-Type', 'application/json',
           -- the stream drops a second message with the same id, and the record's own event has the ledger's
           'Nats-Msg-Id', format('claim-%s-%s-%s', pg_current_xact_id(), t.workspace, substring(p_iri from '[0-9]+$')),
           'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT i.body, substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel
                               FROM ckp.instances i WHERE i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision') d
         CROSS JOIN LATERAL unnest(ckp._circle(d.body) || CASE WHEN p_vote IS NOT NULL THEN d.kernel END) t(workspace)
         CROSS JOIN (SELECT max(seq) AS seq FROM ckp.ledger) l
   WHERE d.body ? (C||'sharedWith') AND t.workspace IS NOT NULL;
$function$
;

CREATE OR REPLACE FUNCTION ckp._rules_full(p_names text[], p_topic text, p_text text, p_except text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'rules_too_long',
           'workspace', n.name, 'limit', 1000, 'used', u.used, 'length', length(p_text), 'rules', u.topics,
           'hint', format('the working rules that bind %s may have 1000 characters together. %s are used by: %s. This one has %s. '
                          'Make it shorter, or take the mark off another one: record it again with rule: false',
                          n.name, u.used, COALESCE(array_to_string(u.topics, ', '), 'none'), length(p_text)))
    FROM unnest(p_names) WITH ORDINALITY n(name, ord)
         CROSS JOIN LATERAL (SELECT COALESCE(sum(length(d.words)), 0) AS used, array_agg(d.topic ORDER BY d.ts) AS topics
                               FROM ckp._claims_of(n.name) d
                              WHERE d.state = 'settled' AND d.iri <> ALL (p_except)
                                AND NOT (d.kernel = n.name AND d.topic = p_topic)
                                AND d.body->>'https://conceptkernel.org/ontology/v3.11/core#workingRule' = 'true') u
   WHERE u.used + length(p_text) > 1000
   ORDER BY n.ord LIMIT 1;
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
   ORDER BY d.state DESC, d.kernel = v_proj DESC, d.ts DESC LIMIT 1;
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
   ORDER BY d.state DESC, d.ts DESC LIMIT 1;   -- a waiting one first: that is the open question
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

CREATE OR REPLACE FUNCTION ckp._answer_decision(p_iri text, p_value text, p_reason text, p_client text)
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
  v_yes    boolean;   -- the kernel's person has approved it
BEGIN
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||(v_body->>(C||'topic')), 0));
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  v_proj   := substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/');
  v_state  := v_body->>(C||'decisionState');
  v_circle := ckp._circle(v_body);
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_proj) w;

  IF v_state = 'settled' AND p_value = 'approve'
     AND (v_role IS DISTINCT FROM 'person' OR v_body->>(C||'basis') = 'user-confirmed') THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'vote', NULL, 'value', p_value,
                              'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
  ELSIF v_state <> 'waiting' AND NOT (v_state = 'settled' AND v_role IS NOT DISTINCT FROM 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'decision_not_waiting',
                              'decision', ckp._decision(p_iri));
  END IF;
  IF p_value = 'reject' AND p_reason IS NULL AND cardinality(v_circle) > 0 AND v_role IS DISTINCT FROM 'person' THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required',
      'hint', 'a no on a decision between workspaces needs `reason`: the others read it and answer it');
  END IF;
  IF p_value = 'approve' AND v_state = 'waiting' THEN
    v_a := ckp._cannot_agree(v_circle, v_body->>(C||'topic'), v_body->>(C||'basis'),
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    IF v_a IS NULL AND v_body->>(C||'workingRule') = 'true' THEN
      v_a := ckp._rules_full(v_proj || v_circle, v_body->>(C||'topic'), v_body->>'http://www.w3.org/2000/01/rdf-schema#label',
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    END IF;
    IF v_a IS NOT NULL THEN RETURN v_a; END IF;
  END IF;

  v_vid := ckp._cast_vote(p_iri, p_value, p_reason, p_client);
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
      PERFORM ckp._takes_over(p_iri);
    END IF;
  END IF;
  PERFORM ckp._tell_workspaces(p_iri, jsonb_build_object('by', regexp_replace(v_voice, '^kernel:', ''),
                                                         'value', p_value, 'reason', p_reason));
  RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'value', p_value,
                            'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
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
    SELECT * FROM open WHERE a->'waitingFor' ? 'person'
       AND (cardinality(circle) = 0 OR a->>'state' <> 'contested' OR a->>'rule' IN ('human', 'bot+human')
            OR COALESCE((body->>'https://conceptkernel.org/ontology/v3.11/core#needsPerson')::boolean, false))),
  topics AS (SELECT topic, max(ts) AS ts, max(id) AS id FROM d WHERE state = 'settled' GROUP BY topic),
  concern AS (
    SELECT 1 AS rank, o.ts, jsonb_build_object('kind', 'waits-for-you', 'from', o.kernel, 'id', o.iri, 'topic', o.topic,
             'decision', o.words, 'reason', o.body->>'https://conceptkernel.org/ontology/v3.11/core#reason') AS body
      FROM open o WHERE o.kernel <> p_project AND ckp._answer_of(o.iri, p_project) IS NULL
    UNION ALL
    SELECT 2, o.ts, jsonb_strip_nulls(jsonb_build_object('kind', 'contested', 'id', o.iri, 'topic', o.topic, 'decision', o.words,
             'by', (SELECT jsonb_agg(regexp_replace(n->>'voice', '^kernel:', '')) FROM jsonb_array_elements(o.a->'rejectedBy') n),
             'reason', (SELECT string_agg(n->>'reason', ' · ') FROM jsonb_array_elements(o.a->'rejectedBy') n)))
      FROM open o WHERE o.kernel = p_project AND cardinality(o.circle) > 0 AND o.a->>'state' = 'contested'
    UNION ALL
    SELECT 3, GREATEST(h.ts, i.ts_created), jsonb_build_object('kind', 'differs', 'topic', h.topic,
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
                'basis', basis, 'from', NULLIF(kernel, p_project))) ORDER BY ts, id)
                FROM d WHERE state = 'settled'
                 AND body->>'https://conceptkernel.org/ontology/v3.11/core#workingRule' = 'true'), '[]'::jsonb),
    'latest', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'reason' - 'quote' ORDER BY ts DESC, id DESC)
                FROM (SELECT * FROM d WHERE state = 'settled' ORDER BY ts DESC, id DESC LIMIT 3) x), '[]'::jsonb),
    'needsYou', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'quote' ORDER BY ts DESC, id DESC)
                FROM (SELECT * FROM person ORDER BY ts DESC, id DESC LIMIT 3) x), '[]'::jsonb),
    'topics', COALESCE((SELECT jsonb_agg(topic ORDER BY ts DESC, id DESC)
                FROM (SELECT * FROM topics ORDER BY ts DESC, id DESC LIMIT 60) x), '[]'::jsonb),
    'moreTopics', (SELECT GREATEST(count(*) - 60, 0) FROM topics),
    'concerns', COALESCE((SELECT jsonb_agg(body ORDER BY rank, ts DESC)
                FROM (SELECT * FROM concern ORDER BY rank, ts DESC LIMIT 3) x), '[]'::jsonb),
    'moreConcerns', (SELECT GREATEST(count(*) - 3, 0) FROM concern));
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
      'person', ckp._kernel_person(p_project),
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
    RETURN ckp._answer_decision(v_about, v_value, v_reason, v_client);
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

  -- 4. seal the Vote (sealed by the session identity — a human approval is indistinguishable).
  v_vid := ckp._cast_vote(v_about, v_value, v_reason, v_client);

  -- 0.5.2 — this voice may be the one that settles it.
  v_res := ckp._settle(v_about);
  RETURN v_res || jsonb_build_object('vote', v_vid, 'value', v_value,
                                     'quorum_met', v_res->'agreement'->>'state' = 'settled',
                                     'verified', ckp.verify(v_vid));
END;
$function$
;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
