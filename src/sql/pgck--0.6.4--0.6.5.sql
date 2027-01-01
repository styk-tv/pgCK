-- pgck 0.6.4 -> 0.6.5
--
-- Small things from trying 0.6.4: a full copy in parts, a word that refuses undeclared fields, one check for a
-- record that is refused. Everything that was recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;




CREATE INDEX IF NOT EXISTS instances_made_in_wave_idx ON ckp.instances ((body->>'https://conceptkernel.org/ontology/v3.11/core#madeInWave')) WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#madeInWave' IS NOT NULL;

INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','decision.in_force',    'input.kernel.pgck.action.decision.in_force',    'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('undeclared_key',           '42704', 'the type has no such property, and the record asked for declared ones only. Nothing was written. Use one it declares, or add it with kernel.propose_change {op: add_property}'),
  ('invalid_place',              '22023', 'places is a list of names: function:<name>, file:<path> or command:<first words>. The reply''s `hint` says more')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'declared' WHERE plane IS NULL AND code LIKE 'undeclared\_%' ESCAPE '\';
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

CREATE OR REPLACE FUNCTION ckp._is_envelope(p_payload jsonb, p_key text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT p_key = '@onlyDeclared' OR p_key IN ('action', 'timestamp') AND COALESCE(p_payload->>'action', '') IN ('instance.create', 'instance.validate');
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
      -- 0.6.5: but not of rdfs:label. The door itself reads it as the name of any record, whatever its type declares.
      -- A closed type still refuses it, by its shape.
      IF v_key <> 'http://www.w3.org/2000/01/rdf-schema#label' AND NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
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

  -- 0.6.5 — WHO ASKS FOR IT GETS NO FIELD THAT NOBODY DECLARED. `"@onlyDeclared": true` in the record or beside its
  -- body: then such a field is refused before anything is written, as instance.update does. A type that declares
  -- none has nothing to hold a field against, there as here.
  IF COALESCE('true' IN (v_in->>'@onlyDeclared', p_payload->>'@onlyDeclared'), false) AND v_propmap <> '{}' THEN
    DECLARE v_keys jsonb := (SELECT jsonb_agg(w->'key') FROM jsonb_array_elements(v_undecl) w WHERE w->>'code' = 'undeclared_key');
            v_has  jsonb := (SELECT jsonb_agg(k ORDER BY k) FROM jsonb_object_keys(v_propmap) k);
    BEGIN
      IF v_keys IS NOT NULL THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'error', 'undeclared_key', 'sqlstate', '42704', 'type', v_type, 'keys', v_keys, 'declared', v_has,
          'hint', format('Nothing was written. This type does not declare %s. It declares %s. Use these, or add one with kernel.propose_change {op: add_property}',
            (SELECT string_agg(k, ', ') FROM jsonb_array_elements_text(v_keys) k), (SELECT string_agg(k, ', ') FROM jsonb_array_elements_text(v_has) k)));
      END IF;
    END;
  END IF;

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
           || jsonb_build_object('epoch', ckp._epoch_of(v_proj), 'memory', ckp._memory(v_proj), 'proposals', ckp._proposals_waiting(v_proj), 'changedModules', ckp._changed_modules(v_proj),
             -- what this version understands and an older one would store as a field
             'accepts', '{"instance.create": ["@onlyDeclared"], "decision.record": ["places"], "decision.in_force": ["workspace"]}'::jsonb) || ckp._my_wave();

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
    'adoption.check', 'affordances', 'authority.mine', 'concept.match', 'decision.in_force', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.provenance', 'instance.query', 'instance.reach', 'instance.snapshot', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'proposal.recall', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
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
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b . ?b sh:path ckp:place } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._names(p_list jsonb, p_kinds text, p_most integer)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN bool_and(u.good) IS NOT FALSE AND count(*) <= p_most THEN COALESCE(jsonb_agg(u.name ORDER BY u.n), '[]'::jsonb) END
    FROM (SELECT x.name, min(x.n) AS n,
                 bool_and(x.text AND length(x.name) <= 300 AND x.name ~ ('^([a-z0-9-]+/)?('||p_kinds||'):[^[:space:][:cntrl:]][^[:cntrl:]]*$')) AS good
            FROM (SELECT btrim(e.v #>> '{}') AS name, jsonb_typeof(e.v) = 'string' AS text, e.n
                    FROM jsonb_array_elements(CASE jsonb_typeof(p_list) WHEN 'array' THEN p_list ELSE '[null]' END) WITH ORDINALITY e(v, n)) x
           GROUP BY x.name) u;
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
  v_for      text   := NULLIF(lower(btrim(p_payload->>'for')), '');   -- 0.5.7: whose way it is. NULL: not said
  v_way      text;      -- the person or the kernel it names, NULL for the workspace
  v_person   text;
  v_own_yes  boolean;   -- a quote is not enough
  v_wave     text;      -- 0.5.8: the wave it is a claim of
  v_made     text;      -- 0.6.5: the one this chat has a seat in, whether the claim is for it or not
  v_places   jsonb;     -- 0.6.5: where it applies. NULL: not said
  v_note     jsonb   := '{}'::jsonb;
  v_named    boolean := p_payload ? 'with';   -- this call says who is asked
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
  IF COALESCE(jsonb_typeof(p_payload->'places'), 'null') <> 'null' THEN
    v_places := ckp._names(p_payload->'places', 'function|file|command', 16);
    IF v_places IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_place', 'places', p_payload->'places',
        'hint', 'places is a list of at most 16 names, each of at most 300 characters: function:<name as it is defined>, file:<path in the repository, or a folder>, '
                'command:<its first words>. One in the repository of another workspace has that one in front: <workspace>/file:<path>. An empty list takes them away');
    END IF;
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

  IF v_for IS NOT NULL AND v_for NOT IN ('person', 'workspace', 'kernel') THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_for', 'for', v_for,
      'hint', 'for is person (how this person wants it, in all their workspaces), workspace (how this project works) '
              'or kernel (what holds for everybody, for what they do in this kernel)');
  END IF;
  v_person := ckp._kernel_person(v_proj);
  IF v_for = 'person' AND v_person IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'no_person', 'kernel', v_proj,
                              'hint', ckp._name_a_person(v_proj));
  END IF;

  -- 0.5.4: the workspaces to settle it with.
  FOR v_name IN SELECT x FROM jsonb_array_elements_text(CASE jsonb_typeof(p_payload->'with')
                  WHEN 'array' THEN p_payload->'with' WHEN 'null' THEN '[]'::jsonb
                  ELSE jsonb_build_array(COALESCE(p_payload->'with', 'null')) END) x WHERE p_payload ? 'with' LOOP
    IF ckp._slug(v_name) = v_proj OR NOT ckp._workspace_answers(ckp._slug(v_name)) THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace',
                                'workspace', v_name);
    END IF;
    IF ckp._slug(v_name) <> ALL (v_with) THEN v_with := v_with || ckp._slug(v_name); END IF;
  END LOOP;

  -- 0.5.8: a claim of the wave asks the workspaces that have a seat in it now. The seats stay as
  -- they are until it is recorded.
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.wave:'||COALESCE(v_person, ''), 0));
  SELECT s.wave INTO v_made FROM ckp._seats(NULL, ckp._login()) s WHERE s.state = 'taken' LIMIT 1;
  IF lower(COALESCE(p_payload->>'wave', 'false')) <> 'false' THEN
    IF lower(p_payload->>'wave') <> 'true' OR cardinality(v_with) > 0 OR v_for = 'person' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_wave',
        'hint', CASE WHEN v_for = 'person' THEN 'a claim for the person holds in all their workspaces as it is, so it is not one of a wave'
                     WHEN cardinality(v_with) > 0 THEN 'send wave: true, and the workspaces of the wave are asked. To ask others, send `with` alone'
                     ELSE 'wave is true: the claim is for the wave this chat is in' END);
    END IF;
    v_wave := v_made;
    IF v_wave IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'no_seat',
        'hint', 'this chat is in no wave, so it has none to claim for. Record it without `wave`, or join one with wave.join');
    END IF;
    v_named := true;
    v_with := ckp._wave_asks(v_wave, v_proj);
    -- the same words again ask nobody anew, whoever came or left since
    SELECT d.circle INTO v_with FROM (SELECT v_with AS circle, 0 AS n UNION ALL
      SELECT m.circle, m.nth FROM ckp._claims_of(v_proj) m WHERE m.kernel = v_proj AND m.topic = v_topic AND m.words = v_text
         AND m.state IN ('waiting', 'settled') AND m.body->>(C||'inWave') = v_wave) d ORDER BY d.n DESC LIMIT 1;
  END IF;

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
              AND ((v_named AND NOT (d.circle @> v_with AND d.circle <@ v_with))
                   OR v_for <> d.way
                   OR v_standing <> (COALESCE(d.body->>(C||'workingRule'), 'false') = 'true'))));
  -- 0.5.8: another chat of this workspace may say the same in its own wave. That does not take
  -- the claim away from the wave that is still answering it.
  IF v_replaces IS NULL AND v_wave <> v_draft.body->>(C||'inWave') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
      'topic', v_topic, 'current', ckp._decision(v_draft.iri), 'agreement', ckp._agreement(v_draft.iri),
      'hint', format('this workspace has the same words open in the wave %s, and they still wait there. To ask this wave instead, '
                     'record them with replaces: %s', ckp._wave(v_draft.body->>(C||'inWave'))->>'name', v_draft.iri));
  END IF;
  -- 0.5.7: what was said about one project does not make it the person's way everywhere
  IF v_draft.iri IS NOT NULL AND v_draft.words = v_text AND NOT (COALESCE(v_for, v_draft.way) = 'person' AND v_draft.way <> 'person') THEN
    v_quote := COALESCE(v_quote, (SELECT q.quote FROM ckp.quotes q WHERE q.decision = v_draft.id));
    IF array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_draft.basis) THEN v_basis := v_draft.basis; END IF;
  END IF;
  IF v_draft.iri IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||v_draft.topic, 0));
    v_replaces := (SELECT d.iri FROM ckp._claims_of(v_proj) d
                    WHERE d.iri = v_draft.body->>(C||'replaces') AND d.state = 'settled');
    -- A new text for one of a wave asks whoever has a seat by now. The same words ask the same
    -- ones, or a no would be gone by recording them again, and so does a wave that is over.
    IF NOT v_named THEN
      v_wave := v_draft.body->>(C||'inWave');
      v_with := CASE WHEN v_draft.words <> v_text AND ckp._wave(v_wave)->>'state' = 'open' THEN ckp._wave_asks(v_wave, v_proj)
                     ELSE v_draft.circle END;
    END IF;
    v_way := CASE WHEN v_for IS NULL THEN v_draft.body->>(C||'wayOf') END;
    v_for := COALESCE(v_for, v_draft.way);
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
              AND NOT (d.circle @> v_with AND d.circle <@ v_with AND COALESCE(v_for, d.way) = d.way
                       AND COALESCE(v_standing, false) = (COALESCE(d.body->>(C||'workingRule'), 'false') = 'true')))
   ORDER BY d.way = v_for DESC NULLS LAST, d.state DESC, d.kernel = v_proj DESC, d.nth DESC LIMIT 1;
  IF v_same.iri IS NOT NULL THEN
    -- 0.6.5: where it applies is not what was agreed, so nobody is asked again. It is in the repository of
    -- the workspace that recorded it, so that one says it.
    IF v_same.kernel = v_proj AND v_places <> COALESCE(v_same.body->(C||'place'), '[]'::jsonb) THEN
      PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'place', NULLIF(v_places, '[]'::jsonb)));
    ELSIF v_same.kernel <> v_proj AND v_places IS NOT NULL THEN
      v_note := jsonb_build_object('hint', format('%s recorded this claim and says where it applies, so your `places` were not kept. Tell it', v_same.kernel));
    END IF;
    -- 0.5.7: a person's claim belongs to all their workspaces alike
    IF v_same.state = 'settled' AND ((v_for = 'person' AND v_same.way <> 'person')
         OR ((v_same.kernel = v_proj OR v_same.way = 'person')
             AND (NOT v_with <@ v_same.circle OR v_standing <> (COALESCE(v_same.body->>(C||'workingRule'), 'false') = 'true')
                  OR (v_for <> v_same.way AND (v_same.way <> 'person' OR v_replaces IN (v_same.iri, v_same.id)))))) THEN
      -- the same words, now with others, as a working rule or for another of the three: a new
      -- decision takes over, and whoever stood behind these words still does. Only what was said
      -- about one project does not make it the person's way everywhere.
      v_replaces := v_same.iri;
      IF NOT (COALESCE(v_for, v_same.way) = 'person' AND v_same.way <> 'person') THEN
        IF array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_same.basis) THEN
          v_basis := v_same.basis;
        END IF;
        v_quote := COALESCE(v_quote, (SELECT q.quote FROM ckp.quotes q WHERE q.decision = v_same.id));
      END IF;
    ELSIF v_same.kernel <> v_proj AND v_same.way <> 'person' AND v_role = 'own-bot'
          AND (v_same.state = 'settled' OR ckp._answer_of(v_same.iri, v_proj)) THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri)) || v_note;
    ELSIF (v_same.kernel <> v_proj AND v_same.way <> 'person')
          OR ((SELECT w.voice FROM ckp._voice(v_same.body->>(C||'createdBy'), v_proj) w) IS DISTINCT FROM v_voice
              AND NOT (v_same.way = 'person' AND v_role = 'own-bot')) THEN
      v_res := ckp._answer_decision(v_same.iri, 'approve', NULL, NULLIF(btrim(p_payload->>'client'), ''));
      RETURN v_res || jsonb_build_object('id', v_same.iri)
             || CASE WHEN v_res->>'ok' = 'true' THEN '{"already": true}'::jsonb ELSE '{}'::jsonb END || v_note;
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
                                  'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri)) || v_note;
      END IF;
    ELSIF v_same.state = 'waiting' AND v_quote IS NOT NULL THEN
      -- 0.5.5 — the person has answered in the chat. That settles a question the agent asked
      -- by itself. It never replaces what the person confirmed: there only their own yes counts.
      -- 0.5.7 — a call that asks keeps asking, so the same call sent twice gives one answer.
      PERFORM ckp._keep_quote(v_same.id, v_quote);
      PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'quoted', true,
        C||'basis', STRENGTH[GREATEST(array_position(STRENGTH, v_basis), array_position(STRENGTH, v_same.basis))],
        C||'needsPerson', (v_ask AND v_role <> 'person')
          OR ckp._outranked(v_proj, v_topic, v_text, v_same.way, v_basis, v_same.body->>(C||'replaces'))
          OR (v_same.way = 'person' AND (v_same.body->>(C||'workingRule') = 'true' OR NOT ckp._acts_for(v_person)))));
      IF ckp._agreement(v_same.iri)->>'state' = 'settled' THEN
        PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'decisionState', 'settled'));
        PERFORM ckp._takes_over(v_same.iri);
      END IF;
      PERFORM ckp._tell_workspaces(v_same.iri);
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri)) || v_note;
    ELSE
      RETURN jsonb_build_object('ok', true, 'already', true, 'id', v_same.iri,
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri)) || v_note;
    END IF;
  END IF;

  SELECT * INTO v_old FROM ckp._claims_of(v_proj) d WHERE d.state = 'settled' AND (d.iri = v_replaces OR d.id = v_replaces);
  IF v_old.iri IS NULL AND v_replaces IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '42704', 'error', 'unknown_decision', 'replaces', v_replaces);
  END IF;
  -- 0.5.7: a new text for a claim is whose the claim was, unless it is said
  IF v_old.iri IS NOT NULL AND v_for IS NULL THEN
    v_way := v_old.body->>(C||'wayOf');
    v_for := v_old.way;
  END IF;
  v_way := COALESCE(v_way, CASE v_for WHEN 'person' THEN v_person WHEN 'kernel' THEN 'urn:ckp:'||v_proj||'/kernel' END);
  IF v_for = 'person' THEN v_wave := NULL; END IF;
  IF v_for = 'person' AND cardinality(v_with) > 0 THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22023', 'error', 'invalid_for', 'for', v_for,
      'hint', 'a claim for the person holds in all workspaces of the person as it is, so it names none: leave `with` out');
  END IF;
  -- Whoever shares the old one has to agree to the new one. The person's own workspaces do not
  -- have to agree to what their person wants, and other people's have a say of their own.
  IF v_old.iri IS NOT NULL AND v_for = 'person' THEN
    SELECT array_agg(n.name) INTO v_with FROM unnest(v_old.circle || v_old.kernel) n(name)
     WHERE ckp._kernel_person(n.name) IS DISTINCT FROM v_person;
    IF cardinality(v_with) > 0 THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_for', 'for', v_for,
        'hint', format('%s holds to this claim too and does not belong to the same person, so it stays as it is. '
                       'Record what the person wants under a topic of its own', array_to_string(v_with, ', ')));
    END IF;
    v_with := ARRAY[]::text[];
  ELSIF v_old.iri IS NOT NULL AND v_old.way <> 'person' THEN
    SELECT array_agg(n.name ORDER BY n.ord) INTO v_with FROM (
      SELECT name, min(ord) AS ord FROM unnest(v_with || v_old.kernel || v_old.circle) WITH ORDINALITY u(name, ord)
       WHERE name <> v_proj GROUP BY name) n;
    v_with := COALESCE(v_with, ARRAY[]::text[]);
  END IF;
  IF cardinality(v_with) > 8 THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'too_many_workspaces',
                              'with', to_jsonb(v_with),
      'hint', 'name in `with` the ones it is about, at most eight.'
              ||CASE WHEN v_wave IS NOT NULL THEN ' With wave: true every workspace that has a seat is asked' ELSE '' END
              ||CASE WHEN v_old.iri IS NOT NULL THEN ' Those who hold to the claim it replaces are always asked' ELSE '' END);
  END IF;

  -- Taken: by one in force, by an open one of its own, or by one it has already said yes to.
  SELECT d.iri INTO v_current FROM ckp._claims_of(v_proj) d
   WHERE d.topic = v_topic AND d.iri IS DISTINCT FROM v_old.iri AND d.iri IS DISTINCT FROM v_draft.iri
     AND (d.held OR (d.state = 'waiting' AND ckp._answer_of(d.iri, v_proj)))
     AND d.way = COALESCE(v_for, d.way)   -- 0.5.7: one for each of the three, and beside another only when that is said
   ORDER BY d.state DESC, d.nth DESC LIMIT 1;   -- a waiting one first: that is the open question
  IF v_current IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
      'topic', v_topic, 'current', ckp._decision(v_current), 'agreement', ckp._agreement(v_current))
      || CASE WHEN EXISTS (SELECT 1 FROM ckp._claims_of(v_proj) d
                            WHERE d.iri = v_current AND d.kernel = v_proj AND d.state = 'waiting')
              THEN jsonb_build_object('hint', format('this workspace already proposed one on this topic, and it still waits. '
                     'To change its text, record the new one with replaces: %s', v_current))
              ELSE (SELECT CASE WHEN d.way <> 'workspace' AND v_for IS NULL THEN jsonb_build_object('hint',
                      CASE d.way WHEN 'person' THEN 'this is how the person wants it, in all their workspaces. '
                                 ELSE 'this holds for everybody who works in this kernel. ' END
                      ||'To do it differently in this workspace only, send for: workspace. To change it, name it in `replaces`')
                    ELSE '{}'::jsonb END FROM ckp._claims_of(v_proj) d WHERE d.iri = v_current) END;
  END IF;
  v_for := COALESCE(v_for, 'workspace');

  -- a working rule stays one when its text changes, unless told otherwise
  v_standing := COALESCE(v_standing, v_old.body->>(C||'workingRule') = 'true', false);
  IF v_standing THEN
    v_res := ckp._rules_full(CASE WHEN v_for = 'person' THEN ckp._workspaces_of(v_person) ELSE v_proj || v_with END, v_topic, v_text, ARRAY[COALESCE(v_old.iri, ''), COALESCE(v_draft.iri, '')]);
    IF v_res IS NOT NULL THEN RETURN v_res; END IF;
  END IF;

  -- 0.5.7: a person's claim holds in all their workspaces without a vote of those, so an agent
  -- needs the person's words for it. For a rule, which every chat of theirs follows, and from a
  -- login that has no key of theirs behind it, only their own yes counts (rules-for-everywhere).
  v_own_yes := v_for = 'person' AND (v_basis = 'self-agreed' OR v_standing OR NOT ckp._acts_for(v_person));
  v_ask  := v_role <> 'person' AND (v_ask OR v_own_yes OR ckp._outranked(v_proj, v_topic, v_text, v_for, v_basis, v_old.iri));
  v_rule := COALESCE(ckp._agreement_rule(v_proj), 'bot');
  IF v_for = 'person' THEN v_rule := ckp._person_rule(v_rule); END IF;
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
    C||'wayOf',       v_way,
    C||'inWave',      v_wave,
    C||'madeInWave',  v_made,
    -- a new text applies where the old one did, unless it says so
    C||'place',       NULLIF(COALESCE(v_places, CASE WHEN v_draft.iri IS NOT NULL THEN v_draft.body ELSE v_old.body END->(C||'place')), '[]'::jsonb),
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
  IF v_draft.iri IS NOT NULL AND NOT v_draft.circle <@ v_with THEN PERFORM ckp._tell_workspaces(v_draft.iri, p_but => v_with); END IF;
  RETURN jsonb_build_object('ok', true, 'id', v_iri, 'agreement', ckp._agreement(v_iri),
      'decision', ckp._decision(v_iri) || COALESCE((SELECT y.shown FROM ckp._layers(v_proj) y WHERE y.iri = v_iri), '{}'::jsonb))
      || COALESCE((SELECT jsonb_build_object('differs', jsonb_agg(jsonb_build_object('from', x.workspace, 'id', t.d->>'id',
                     'topic', t.d->>'topic', 'decision', t.d->>'decision', 'state', t.d->>'state') ORDER BY t.d->>'id' DESC))
                     FROM ckp._differs(v_proj, v_iri) x CROSS JOIN LATERAL (SELECT ckp._decision(x.there) AS d) t
                    HAVING count(*) > 0), '{}'::jsonb);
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
               'at',       ckp._utc(d.ts))) ORDER BY d.nth DESC), '[]'::jsonb))
      FROM d LEFT JOIN y ON y.iri = d.iri LEFT JOIN w ON w.iri = d.body->>(C||'madeInWave')
     WHERE y.holds IS NOT FALSE);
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
DECLARE
  v_req   text := NULLIF(current_setting('ckp.requester', true), '');
  v_limit int;
  v_as_of timestamptz;
  v_rows  jsonb;
  v_next  text;
BEGIN
  -- F-E: a bulk replay requires an explicit grant on the requester. 0.6.4: who that is, the login says. A name
  -- in the message was believed before.
  IF v_req IS NULL OR NOT ckp.has_grant(v_req, 'snapshot') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'snapshot_not_granted', 'sqlstate', '42501', 'requester', v_req);
  END IF;
  -- 0.6.5: in parts of 5000 at most for whoever sends `limit` or `after`, because the broker takes no message above
  -- its limit. Everybody else gets all of it or is told that it is too large, but never a part that they take for
  -- the whole. While there is more, `next` is what to send as `after`. `asOf` goes along unchanged: a record made
  -- meanwhile can come before `after`, so the later parts keep to what was there with the first. All acts that come
  -- over the wire are done one after the other, so none of an earlier time is still on its way.
  v_limit := CASE WHEN p_payload ?| ARRAY['limit', 'after'] THEN LEAST(GREATEST(COALESCE((p_payload->>'limit')::int, 5000), 1), 5000) ELSE 2147483646 END;
  v_as_of := COALESCE((p_payload->>'asOf')::timestamptz, now());
  WITH part AS (
    SELECT i.id, i.body->>'type' AS type, row_number() OVER (ORDER BY i.id) AS n FROM ckp.instances i
     WHERE i.id > COALESCE(p_payload->>'after', '') AND i.ts_created <= v_as_of ORDER BY i.id LIMIT v_limit + 1)
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', p.id, 'type', p.type) ORDER BY p.n) FILTER (WHERE p.n <= v_limit), '[]'),
         CASE WHEN count(*) > v_limit THEN max(p.id) FILTER (WHERE p.n = v_limit) END
    INTO v_rows, v_next FROM part p;
  RETURN jsonb_build_object('ok', true, 'requester', v_req, 'asOf', v_as_of, 'count', jsonb_array_length(v_rows), 'instances', v_rows)
         || CASE WHEN v_next IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('next', v_next) END;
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
      -- 0.6.5: rdfs:label is the name of any record, see ckp.create_typed.
      IF v_shaped AND v_key <> 'http://www.w3.org/2000/01/rdf-schema#label' AND NOT EXISTS (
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
      IF v_key <> 'http://www.w3.org/2000/01/rdf-schema#label' AND NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
