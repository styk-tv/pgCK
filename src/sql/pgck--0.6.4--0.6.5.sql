-- pgck 0.6.4 -> 0.6.5
--
-- Small things from trying 0.6.4: a full copy in parts, a word that refuses undeclared fields, one check for a
-- record that is refused. Everything that was recorded or agreed on stays as it is.

SET LOCAL check_function_bodies = false;

DROP FUNCTION IF EXISTS ckp._cast_vote(text, text, text, text);
DROP FUNCTION IF EXISTS ckp._answer_decision(text, text, text, text);


CREATE INDEX IF NOT EXISTS instances_made_in_wave_idx ON ckp.instances ((body->>'https://conceptkernel.org/ontology/v3.11/core#madeInWave')) WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#madeInWave' IS NOT NULL;
CREATE INDEX IF NOT EXISTS instances_against_idx ON ckp.instances USING hash ((body->>'https://conceptkernel.org/ontology/v3.11/core#about')) WHERE body->>'type' IN ('https://conceptkernel.org/ontology/v3.11/core#Objection', 'https://conceptkernel.org/ontology/v3.11/core#Answer');

INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','decision.in_force',    'input.kernel.pgck.action.decision.in_force',    'instance'),
  ('pgck','chat.recall',          'input.kernel.pgck.action.chat.recall',          'instance'),
  ('pgck','decision.object',      'input.kernel.pgck.action.decision.object',      'instance'),
  ('pgck','decision.answer',      'input.kernel.pgck.action.decision.answer',      'instance'),
  ('pgck','decision.concede',     'input.kernel.pgck.action.decision.concede',     'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('undeclared_key',           '42704', 'the type has no such property, and the record asked for declared ones only. Nothing was written. Use one it declares, or add it with kernel.propose_change {op: add_property}'),
  ('chat_unnamed',               '42501', 'only a chat does this, and this login names none. The reply''s `hint` says what to do'),
  ('invalid_place',              '22023', 'places is a list of names: function:<name>, file:<path> or command:<first words>. The reply''s `hint` says more'),
  ('invalid_rests_on',           '22023', 'an objection, or an answer to one, names what it rests on, so that the other side can look. The reply''s `hint` says how'),
  ('own_claim',                  '55000', 'this chat made the claim. When it sees it otherwise now, it records the new text with `replaces`'),
  ('own_objection',              '42501', 'whoever raised an objection does not answer it. decision.concede takes it back, decision.object keeps it after an answer'),
  ('not_your_objection',         '42501', 'only the chat that raised an objection takes it back. Another one answers it with decision.answer'),
  ('unknown_objection',          '42704', 'no objection has this id. A claim shows the open ones in `disputed`, and decision.recall {id} all of them'),
  ('objection_over',             '55000', 'this objection is over: answered, taken back, or ended with its claim. The reply''s `objection` says how'),
  ('decision_over',              '55000', 'this claim is not in force and does not wait, so there is nothing to object to. The reply''s `hint` names what took over'),
  ('ask_required',               '22004', 'both sides have spoken, so somebody else answers next. Name one of the reply''s `workspaces` in `ask`, or the person'),
  ('person_answers',             '42501', 'this was kept a second time, so only the person ends it: kernel.vote on the objection, approve when it is right, reject when the claim stands')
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
  ELSIF p_verb = 'chat.recall' THEN
    RETURN ckp.recall_chat(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb IN ('decision.object', 'decision.answer', 'decision.concede') THEN
    RETURN ckp.dispute(p_verb, p_payload) || jsonb_build_object('req', req);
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
             'accepts', '{"instance.create": ["@onlyDeclared"], "decision.record": ["places"], "decision.in_force": ["workspace"], "decision.object": ["ask"], "decision.answer": ["agrees"], "decision.concede": [], "chat.recall": ["chat", "wave", "since"]}'::jsonb) || ckp._my_wave();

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
    'adoption.check', 'affordances', 'authority.mine', 'chat.recall', 'concept.match', 'decision.in_force', 'decision.recall', 'fleet.adoptions', 'instance.explain', 'instance.get',
    'instance.provenance', 'instance.query', 'instance.reach', 'instance.snapshot', 'instance.verify', 'instances.count', 'instances.last',
    'instances.list', 'kernels.list', 'project.resolve', 'proposal.recall', 'provenance', 'snapshot.board',
    'surface.check', 'surface.declared', 'surface.explain', 'surface.grounding', 'surface.refusals',
    'surface.typecheck', 'surface.unshaped', 'wave.signals', 'wave.status']), false);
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
  IF NOT ckp._only_looks(p_verb) THEN
    PERFORM ckp._store_first();
    PERFORM set_config('ckp.this_chat', COALESCE(ckp._this_chat(p_payload), ''), true);   -- 0.6.5: who is not told of it
  END IF;
  RETURN ckp._refusal_envelope(COALESCE(ckp._enter(p_verb), ckp._dispatch_route(p_verb, p_payload)));
END;
$function$;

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
  v_against int;       -- 0.6.5: how far the objection to it has come that has come farthest
BEGIN
  SELECT body INTO v_prop FROM ckp.instances
   WHERE body->>'@id' = p_about AND body->>'type' IN (C||'Proposal', C||'Decision');
  IF v_prop->>'type' = C||'Decision' THEN
    v_project := substring(v_prop->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/');
    -- a kernel from before the rules still remembers; its own bot is enough
    v_rule    := COALESCE(ckp._agreement_rule(v_project), 'bot');
    IF v_prop->>(C||'wayOf') LIKE 'urn:ckp:participant:%' THEN v_rule := ckp._person_rule(v_rule); END IF;
    v_ask     := COALESCE((v_prop->>(C||'needsPerson'))::boolean, false);
    v_closed  := CASE v_prop->>(C||'decisionState')
                   WHEN 'settled' THEN 'settled' WHEN 'replaced' THEN 'settled'
                   WHEN 'rejected' THEN 'rejected' WHEN 'withdrawn' THEN 'rejected' END;
    SELECT COALESCE(array_agg('workspace:'||o.name ORDER BY o.n), ARRAY[]::text[]) INTO v_open
      FROM unnest(ckp._circle(v_prop)) WITH ORDINALITY o(name, n)
     WHERE ckp._answer_of(p_about, o.name) IS NOT TRUE;
    IF v_closed IS NULL THEN SELECT max((o.body->>(C||'round'))::int) INTO v_against FROM ckp._disputes(p_about) o; END IF;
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
  SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('voice', voice, 'by', by, 'client', client, 'reason', reason)) ORDER BY voice)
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
  -- 0.6.5: nobody settles over an objection but the person, and the third time it is for them
  IF v_against IS NOT NULL AND v_person IS NOT TRUE THEN
    v_wait := v_wait || CASE WHEN v_against < 3 THEN 'objection'::text WHEN v_who <> ALL (v_wait) THEN v_who END;
    v_wait := array_remove(v_wait, NULL);
  END IF;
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

CREATE OR REPLACE FUNCTION ckp._cast_vote(p_about text, p_value text, p_reason text, p_sent jsonb)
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
    C||'reason',    p_reason)) || COALESCE(p_sent, '{}'::jsonb));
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
  GOVERNED text[] := ARRAY[C||'Kernel', C||'Project', C||'Vote', C||'Proposal', C||'Decision', C||'Seat', C||'Objection', C||'Answer'];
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
  ELSIF v_type IN (C||'Objection', C||'Answer') THEN
    v_what := 'an objection is raised with decision.object, answered with decision.answer and taken back with decision.concede';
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

CREATE OR REPLACE FUNCTION ckp._chat_in(p_body jsonb)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_body->>'https://conceptkernel.org/ontology/v3.11/core#threadId', p_body->>'https://conceptkernel.org/ontology/v3.11/core#session');
$function$
;

CREATE OR REPLACE FUNCTION ckp._same_chat(p_one text, p_other text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(p_one = p_other OR (length(p_other) >= 16 AND right(p_one, length(p_other) + 1) = '-'||p_other)
                                  OR (length(p_one) >= 16 AND right(p_other, length(p_one) + 1) = '-'||p_one), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp._this_chat(p_payload jsonb)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(NULLIF(btrim(p_payload->>'thread'), ''), ckp._session());
$function$
;

CREATE OR REPLACE FUNCTION ckp._sent_from(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(C||'threadId', NULLIF(btrim(p_payload->>'thread'), ''), C||'threadName', NULLIF(btrim(p_payload->>'threadName'), ''),
                                              C||'threadTool', NULLIF(btrim(p_payload->>'tool'), ''), C||'client', NULLIF(btrim(p_payload->>'client'), ''),
                                              C||'madeInWave', (SELECT s.wave FROM ckp._seats(NULL, ckp._login()) s WHERE s.state = 'taken' LIMIT 1)))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k;
$function$
;

CREATE OR REPLACE FUNCTION ckp._made_by(p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object('workspace', k.kernel, 'chat', ckp._chat_in(p_body),
           'name', COALESCE(p_body->>'https://conceptkernel.org/ontology/v3.11/core#threadName',
                            (SELECT c.name FROM ckp.chats c WHERE c.workspace = k.kernel AND ckp._same_chat(c.session, ckp._chat_in(p_body)) LIMIT 1))))
    FROM (SELECT ckp._record_kernel(p_body) AS kernel) k;
$function$
;

CREATE OR REPLACE FUNCTION ckp._answers(p_iri text)
 RETURNS TABLE(id text, body jsonb, keeps boolean, nth bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.id, i.body, COALESCE((i.body->>'https://conceptkernel.org/ontology/v3.11/core#keeps')::boolean, false), ckp._nth(i.id) AS nth FROM ckp.instances i
   WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Answer'
   ORDER BY nth;
$function$
;

CREATE OR REPLACE FUNCTION ckp._is_answered(p_iri text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT NOT x.keeps FROM (
           SELECT a.keeps, a.nth FROM ckp._answers(p_iri) a WHERE a.body->>'https://conceptkernel.org/ontology/v3.11/core#agrees' IS DISTINCT FROM 'true'
           UNION ALL
           SELECT false, ckp._nth(d.id) FROM ckp.instances o JOIN ckp.instances d ON d.body->>'@id' = o.body->>'https://conceptkernel.org/ontology/v3.11/core#about'
            WHERE o.body->>'@id' = p_iri AND o.body ? 'https://conceptkernel.org/ontology/v3.11/core#raisedAbout') x ORDER BY x.nth DESC LIMIT 1), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp._asks(p_body jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_body->>(C||'objectionState') <> 'open' THEN NULL WHEN p_body->>(C||'round') = '3' THEN '["person"]'::jsonb
              ELSE (SELECT jsonb_agg(substring(x.iri from '^urn:ckp:([a-z0-9-]+)/kernel$') ORDER BY x.n) FROM jsonb_array_elements_text(COALESCE(p_body->(C||'asks'), '[]')) WITH ORDINALITY x(iri, n)) END
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k;
$function$
;

CREATE OR REPLACE FUNCTION ckp._answers_shown(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', a.body->>'@id', 'reason', a.body->>'https://conceptkernel.org/ontology/v3.11/core#reason',
                     'restsOn', a.body->'https://conceptkernel.org/ontology/v3.11/core#restsOn', 'keeps', NULLIF(a.keeps, false),
                     'agrees', a.body->'https://conceptkernel.org/ontology/v3.11/core#agrees', 'at', ckp._utc(x.ts_created))) || ckp._made_by(a.body) ORDER BY a.nth)
    FROM ckp._answers(p_iri) a JOIN ckp.instances x ON x.id = a.id;
$function$
;

CREATE OR REPLACE FUNCTION ckp._objection(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',          i.body->>'@id',
      'about',       i.body->>(C||'about'),
      'raisedAbout', i.body->>(C||'raisedAbout'),
      'topic',       d.body->>(C||'topic'),
      'decision',    d.body->>'http://www.w3.org/2000/01/rdf-schema#label',
      'reason',      i.body->>(C||'reason'),
      'restsOn',     i.body->(C||'restsOn'),
      'state',       i.body->>(C||'objectionState'),
      'stateReason', i.body->>(C||'stateReason'),
      'round',       (i.body->>(C||'round'))::int,
      'asks',        ckp._asks(i.body),
      'at',          ckp._utc(i.ts_created),
      'answers',     ckp._answers_shown(p_iri))) || ckp._made_by(i.body)
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = C||'Objection'
         LEFT JOIN ckp.instances d ON d.body->>'@id' = i.body->>(C||'about') AND d.body->>'type' = C||'Decision'
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._disputes(p_iri text)
 RETURNS TABLE(iri text, id text, body jsonb, nth bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.body, ckp._nth(i.id) FROM ckp.instances i
   WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#about' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Objection'
     AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#objectionState' = 'open';
$function$
;

CREATE OR REPLACE FUNCTION ckp._disputed(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', d.iri, 'reason', d.body->>(C||'reason'), 'restsOn', d.body->(C||'restsOn'),
                     'round', (d.body->>(C||'round'))::int, 'asks', ckp._asks(d.body), 'answered', NULLIF(ckp._is_answered(d.iri), false), 'answers', ckp._answers_shown(d.iri))) || ckp._made_by(d.body) ORDER BY d.nth)
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k CROSS JOIN LATERAL ckp._disputes(p_iri) d;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_objection(p_what text, p_objection text, p_claim text, p_reason text, p_workspace text, p_chat text, p_more jsonb DEFAULT '{}')
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (seq, ledger_seq, subject, payload, headers)
  SELECT n.seq, (SELECT max(l.seq) FROM ckp.ledger l WHERE l.instance_id = COALESCE(substring(p_objection from '#(.*)$'), d.id)), format('event.kernel.%s.objection', p_workspace),
         convert_to((jsonb_strip_nulls(jsonb_build_object('what', p_what, 'id', p_objection, 'about', p_claim, 'topic', d.body->>'https://conceptkernel.org/ontology/v3.11/core#topic',
                       'reason', p_reason, 'chat', p_chat)) || p_more
                       || COALESCE((SELECT jsonb_strip_nulls(jsonb_build_object('state', o->'state', 'round', o->'round', 'asks', o->'asks')) FROM (SELECT ckp._objection(p_objection) AS o) x), '{}'::jsonb))::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', n.seq::text, 'Content-Type', 'application/json', 'Nats-Msg-Id', format('objection-%s-%s', pg_current_xact_id(), n.seq),
                            'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT i.id, i.body FROM ckp.instances i WHERE i.body->>'@id' = p_claim AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision' LIMIT 1) d
         CROSS JOIN LATERAL (SELECT nextval('ckp.outbox_seq_seq') AS seq WHERE d.id IS NOT NULL) n
   WHERE p_workspace IS NOT NULL AND NOT (p_chat IS NOT NULL AND p_workspace = ckp._project() AND ckp._same_chat(p_chat, COALESCE(NULLIF(current_setting('ckp.this_chat', true), ''), ckp._session())));
$function$
;

CREATE OR REPLACE FUNCTION ckp._end_objections(p_claim text, p_why text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r record;
BEGIN
  FOR r IN SELECT * FROM ckp._disputes(p_claim) d ORDER BY d.nth LOOP
    PERFORM ckp._move_record(r.iri, C||'Objection', jsonb_build_object(C||'objectionState', 'ended', C||'stateReason', p_why));
    PERFORM ckp._tell_objection('ended', r.iri, p_claim, p_why, ckp._record_kernel(r.body), ckp._chat_in(r.body));
    PERFORM ckp._tell_objection('ended', r.iri, p_claim, p_why, ckp._record_kernel(i.body), ckp._chat_in(i.body)) FROM ckp.instances i
      WHERE i.body->>'@id' = p_claim AND i.body->>'type' = C||'Decision' AND ckp._chat_in(i.body) IS NOT NULL;   -- and the chat that made the claim
    PERFORM ckp._tell_objection('ended', r.iri, p_claim, p_why, a.name, NULL) FROM jsonb_array_elements_text(COALESCE(ckp._asks(r.body), '[]')) a(name)
     WHERE a.name <> 'person' AND a.name IS DISTINCT FROM (SELECT ckp._record_kernel(i.body) FROM ckp.instances i WHERE i.body->>'@id' = p_claim LIMIT 1);
  END LOOP;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._new_text(p_old text, p_new text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_old  jsonb;
  v_new  jsonb;
  v_told jsonb;
  r      record;
BEGIN
  SELECT body INTO v_old FROM ckp.instances WHERE body->>'@id' = p_old AND body->>'type' = C||'Decision';
  SELECT body INTO v_new FROM ckp.instances WHERE body->>'@id' = p_new AND body->>'type' = C||'Decision';
  v_told := jsonb_build_object('replaces', p_old, 'decision', v_new->>'http://www.w3.org/2000/01/rdf-schema#label');
  FOR r IN SELECT * FROM ckp._disputes(p_old) d ORDER BY d.nth LOOP
    IF ckp._record_kernel(r.body) = ckp._record_kernel(v_new) AND ckp._same_chat(ckp._chat_in(r.body), ckp._chat_in(v_new)) THEN
      PERFORM ckp._move_record(r.iri, C||'Objection', jsonb_build_object(C||'objectionState', 'ended', C||'stateReason', 'whoever raised it wrote the new text'));
    ELSE
      PERFORM ckp._move_record(r.iri, C||'Objection', jsonb_build_object(C||'about', p_new, C||'raisedAbout', COALESCE(r.body->>(C||'raisedAbout'), p_old),
                                                                            C||'round', 1, C||'asks', NULL));   -- the two sides speak first again
      PERFORM ckp._tell_objection('replaced', r.iri, p_new, v_new->>(C||'reason'), ckp._record_kernel(r.body), ckp._chat_in(r.body), v_told);
    END IF;
  END LOOP;
  IF ckp._record_kernel(v_old) = ckp._record_kernel(v_new) AND NOT ckp._same_chat(ckp._chat_in(v_old), ckp._chat_in(v_new)) THEN
    PERFORM ckp._tell_objection('replaced', NULL, p_new, v_new->>(C||'reason'), ckp._record_kernel(v_old), ckp._chat_in(v_old), v_told);
  END IF;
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
      'disputed',   CASE WHEN i.body->>(C||'decisionState') IN ('settled', 'waiting') THEN ckp._disputed(p_iri) END,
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

CREATE OR REPLACE FUNCTION ckp._move_decision(p_iri text, p_change jsonb)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ckp._move_record(p_iri, 'https://conceptkernel.org/ontology/v3.11/core#Decision', p_change);
  SELECT ckp._end_objections(p_iri, CASE s.state WHEN 'rejected' THEN 'the claim was turned down' ELSE 'the claim was withdrawn' END)
    FROM (SELECT p_change->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' AS state) s WHERE s.state IN ('rejected', 'withdrawn');
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_workspaces(p_iri text, p_vote jsonb DEFAULT NULL, p_rewords text DEFAULT NULL, p_but text[] DEFAULT '{}', p_left text DEFAULT NULL)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (ledger_seq, subject, payload, headers)
  SELECT l.seq, format('event.kernel.%s.claim', t.workspace),
         convert_to(jsonb_strip_nulls(jsonb_build_object(
           'id', p_iri, 'from', d.kernel, 'topic', d.body->>(C||'topic'), 'state', d.body->>(C||'decisionState'),
           'decision', d.body->>'http://www.w3.org/2000/01/rdf-schema#label', 'vote', p_vote - 'id',
           'for', ckp._way(d.body->>(C||'wayOf')), 'replaces', d.body->>(C||'replaces'),
           'rewords', p_rewords, 'left', p_left, 'rule', CASE WHEN d.body->>(C||'workingRule') = 'true' THEN true END))::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', l.seq::text, 'Content-Type', 'application/json',
           -- the stream drops a second message with the same id, and the record's own event has the ledger's
           'Nats-Msg-Id', format('claim-%s-%s-%s', pg_current_xact_id(), t.workspace, substring(p_iri from '[0-9]+$')),
           'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT i.id, i.body, substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel
                               FROM ckp.instances i WHERE i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision') d
         CROSS JOIN LATERAL (
           SELECT DISTINCT u.name FROM unnest(ckp._hears_of(d.body) || CASE WHEN p_vote IS NOT NULL OR p_left IS NOT NULL THEN d.kernel END || p_left) u(name)
            WHERE u.name <> ALL (p_but)) t(workspace)
         -- 0.5.7: the number of the vote, or of the claim itself. A client takes a second message with
         -- the same Ck-Seq on one subject for a repeat, and one act can change two claims.
         CROSS JOIN LATERAL (SELECT max(g.seq) AS seq FROM ckp.ledger g WHERE g.instance_id = COALESCE(p_vote->>'id', d.id)) l
   WHERE (d.body ? (C||'sharedWith') OR p_left IS NOT NULL OR ckp._way(d.body->>(C||'wayOf')) = 'person'
          OR (p_vote IS NOT NULL AND d.body->>(C||'decisionState') = 'rejected')) AND t.workspace IS NOT NULL;   -- 0.6.5: the other chats of the workspace, when it is out of force
$function$
;

CREATE OR REPLACE FUNCTION ckp._takes_over(p_iri text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_body jsonb;
  v_iri  text;
BEGIN
  SELECT body INTO v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision';
  FOR v_iri IN
    SELECT body->>'@id' FROM ckp.instances
     WHERE body->>'@id' = v_body->>(C||'replaces') AND body->>'type' = C||'Decision' AND body->>(C||'decisionState') = 'settled'
    UNION
    SELECT d.iri FROM unnest(ckp._circle(v_body)) w(name) CROSS JOIN LATERAL ckp._claims_of(w.name) d
     WHERE d.kernel = w.name AND d.topic = v_body->>(C||'topic') AND d.state IN ('settled', 'waiting') AND d.iri <> p_iri
       -- only the one of the three that it is itself in that workspace
       AND d.way = CASE WHEN v_body->>(C||'wayOf') = 'urn:ckp:'||w.name||'/kernel' THEN 'kernel' ELSE 'workspace' END
  LOOP
    PERFORM ckp._move_decision(v_iri, jsonb_build_object(C||'decisionState', 'replaced'));
    PERFORM ckp._new_text(v_iri, p_iri);
    -- whoever hears of the new one reads there which one it replaces
    PERFORM ckp._tell_workspaces(v_iri, p_but => CASE WHEN v_iri = v_body->>(C||'replaces')
      THEN ckp._hears_of(v_body) || substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') ELSE '{}' END);
  END LOOP;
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
      v_res := ckp._answer_decision(v_same.iri, 'approve', NULL, ckp._sent_from(p_payload));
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
    PERFORM ckp._new_text(v_draft.iri, v_iri);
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

CREATE OR REPLACE FUNCTION ckp._answer_decision(p_iri text, p_value text, p_reason text, p_sent jsonb)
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
    IF v_role = 'person' THEN PERFORM ckp._end_objections(p_iri, COALESCE(p_reason, 'the person said that the claim stands')); END IF;
    RETURN jsonb_build_object('ok', true, 'already', true, 'vote', NULL, 'value', p_value,
                              'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
  ELSIF v_state <> 'waiting' AND NOT (v_state = 'settled' AND v_role IS NOT DISTINCT FROM 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'decision_not_waiting',
                              'decision', ckp._decision(p_iri));
  END IF;
  -- 0.5.8: a no stops a claim, so only those it asks can say one: the workspace itself, the ones
  -- it names, their person, and any other agent where the kernel's rule asks for one.
  IF p_value = 'reject' AND NOT COALESCE(v_role IN ('own-bot', 'person'), false)
     AND NOT (v_role IS NOT DISTINCT FROM 'other-bot' AND ckp._agreement(p_iri)->>'rule' = 'bot+bot')
     AND NOT EXISTS (SELECT 1 FROM unnest(v_circle) n(name) CROSS JOIN LATERAL ckp._voice(ckp._me(), n.name) w
                      WHERE w.role IN ('own-bot', 'person')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_asked',
      'decision', ckp._decision(p_iri), 'you', v_voice,
      'hint', CASE WHEN ckp._way(v_body->>(C||'wayOf')) = 'person'
                   THEN format('this claim is for the person, so only they can say no to it. Tell %s what speaks against it', v_proj)
                   ELSE format('this claim asks only %s. Tell %s what speaks against it, or ask it to name your workspace in `with`',
                               array_to_string(v_proj || v_circle, ', '), v_proj) END);
  END IF;
  IF p_value = 'reject' AND p_reason IS NULL AND cardinality(v_circle) > 0 AND v_role IS DISTINCT FROM 'person' THEN
    RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required',
      'hint', 'a no on a decision between workspaces needs `reason`: the others read it and answer it');
  END IF;
  IF p_value = 'approve' AND v_state = 'waiting' THEN
    v_a := ckp._cannot_agree(v_circle, v_body->>(C||'topic'), v_body->>(C||'basis'),
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    IF v_a IS NULL AND v_body->>(C||'workingRule') = 'true' THEN
      v_a := ckp._rules_full(CASE WHEN ckp._way(v_body->>(C||'wayOf')) = 'person' THEN ckp._workspaces_of(v_body->>(C||'wayOf'))
                                  ELSE v_proj || v_circle END, v_body->>(C||'topic'), v_body->>'http://www.w3.org/2000/01/rdf-schema#label',
                             ARRAY[p_iri, COALESCE(v_body->>(C||'replaces'), '')]);
    END IF;
    IF v_a IS NOT NULL THEN RETURN v_a; END IF;
  END IF;

  v_vid := ckp._cast_vote(p_iri, p_value, p_reason, p_sent);
  IF v_role = 'person' THEN PERFORM ckp._end_objections(p_iri, COALESCE(p_reason, CASE p_value WHEN 'approve' THEN 'the person said that the claim stands' ELSE 'the claim was turned down' END)); END IF;
  IF v_state = 'settled' THEN
    PERFORM ckp._move_decision(p_iri, CASE p_value WHEN 'approve' THEN jsonb_build_object(C||'basis', 'user-confirmed')
                                                   ELSE jsonb_build_object(C||'decisionState', 'rejected') END);
  ELSE
    v_a := ckp._agreement(p_iri);
    IF v_a->>'state' = 'rejected' THEN
      PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'rejected'));
    ELSIF v_a->>'state' = 'settled' THEN
      PERFORM ckp._settle_decision(p_iri, v_a);
    END IF;
  END IF;
  PERFORM ckp._tell_workspaces(p_iri, jsonb_build_object('id', v_vid, 'by', regexp_replace(v_voice, '^kernel:', ''),
                                                         'value', p_value, 'reason', p_reason));
  RETURN jsonb_build_object('ok', true, 'vote', v_vid, 'value', p_value,
                            'decision', ckp._decision(p_iri), 'agreement', ckp._agreement(p_iri));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._look_again(p_claim text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE v_a jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'@id' = p_claim AND body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' = 'waiting') THEN RETURN; END IF;
  v_a := ckp._agreement(p_claim);
  IF v_a->>'state' = 'settled' THEN
    PERFORM ckp._settle_decision(p_claim, v_a);
    PERFORM ckp._tell_workspaces(p_claim);
  END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._holds_for(p_claim text, p_body jsonb, p_project text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ckp._way(p_body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf') = 'kernel' OR EXISTS (SELECT 1 FROM ckp._claims_of(p_project) c WHERE c.iri = p_claim);
$function$
;

CREATE OR REPLACE FUNCTION ckp.dispute(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj    text := ckp._project();
  v_chat    text := ckp._this_chat(p_payload);
  v_reason  text := NULLIF(btrim(p_payload->>'reason'), '');
  v_rests   jsonb;
  v_ref     text := NULLIF(btrim(COALESCE(p_payload->>CASE p_verb WHEN 'decision.object' THEN 'about' ELSE 'objection' END, p_payload->>'id')), '');
  v_ask     text := NULLIF(btrim(p_payload->>'ask'), '');
  v_voice   text;
  v_role    text;
  v_obj     jsonb;     -- the objection, and its name
  v_iri     text;
  v_about   text;      -- the claim, and who made it
  v_claim   jsonb;
  v_maker   boolean;   -- this chat made it
  v_kernel  text;
  v_mine    boolean;   -- this chat raised the objection
  v_round   int;
  v_asks    text[];
  v_id      text;
  v_others  text[];
  v_agrees  boolean := p_verb = 'decision.answer' AND COALESCE(p_payload->>'agrees', '') = 'true';   -- the objection is right
BEGIN
  IF NOT ckp._law_declares_decisions() THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'law_without_decisions');
  END IF;
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_proj) w;
  IF v_role IS DISTINCT FROM 'own-bot' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', CASE WHEN v_role = 'person' THEN 'chat_unnamed' ELSE 'not_your_workspace' END,
                              'kernel', v_proj, 'you', v_voice)
      || CASE WHEN v_role = 'person' THEN jsonb_build_object('hint', 'chats object and answer. The person ends a claim, or an objection to it, with kernel.vote on its id') ELSE '{}'::jsonb END;
  ELSIF v_chat IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'chat_unnamed',
      'hint', 'an objection belongs to a chat, and this login names none. A chat signs in as <workspace>_<session>, or sends its id in `thread`');
  END IF;
  IF p_verb <> 'decision.concede' THEN
    IF v_reason IS NULL THEN RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'reason_required'); END IF;
    v_rests := ckp._names(p_payload->'restsOn', 'function|file|command|claim|commit|test', 8);
    IF v_rests IS NULL OR v_rests = '[]'::jsonb THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_rests_on', 'restsOn', p_payload->'restsOn',
        'hint', 'restsOn is a list of 1 to 8 names of what the other side can look at: function:<name>, file:<path>, command:<words>, claim:<topic or id>, commit:<hash>, test:<name>');
    END IF;
  END IF;

  -- the claim, and the objection when it is about one
  IF p_verb = 'decision.object' THEN
    SELECT body->>'@id' INTO v_about FROM ckp.instances WHERE (body->>'@id' = v_ref OR id = v_ref) AND body->>'type' = C||'Decision';
  ELSE
    SELECT body->>'@id', body->>(C||'about') INTO v_iri, v_about FROM ckp.instances WHERE (body->>'@id' = v_ref OR id = v_ref) AND body->>'type' = C||'Objection';
    IF v_iri IS NULL THEN RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_objection', 'objection', v_ref); END IF;
  END IF;
  SELECT body INTO v_claim FROM ckp.instances WHERE body->>'@id' = v_about AND body->>'type' = C||'Decision';
  IF v_claim IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_decision', 'id', v_ref,
      'hint', 'no decision has this id. decision.in_force lists those in force, decision.recall the others too');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||(v_claim->>(C||'topic')), 0));
  SELECT body INTO v_claim FROM ckp.instances WHERE body->>'@id' = v_about AND body->>'type' = C||'Decision';
  v_kernel := ckp._record_kernel(v_claim);
  v_maker  := v_kernel = v_proj AND ckp._same_chat(ckp._chat_in(v_claim), v_chat);
  IF NOT ckp._role_permits(v_kernel, ckp._me(), 'vote') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'role_required', 'action', 'vote');
  END IF;

  IF p_verb = 'decision.object' THEN
    IF v_claim->>(C||'decisionState') NOT IN ('waiting', 'settled') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'decision_over', 'decision', ckp._decision(v_about),
        'hint', COALESCE((WITH RECURSIVE later(iri, state, n) AS (
                            SELECT v_about, v_claim->>(C||'decisionState'), 0
                            UNION ALL SELECT i.body->>'@id', i.body->>(C||'decisionState'), l.n + 1 FROM later l JOIN ckp.instances i
                                          ON i.body->>(C||'replaces') = l.iri AND i.body->>'type' = C||'Decision' AND i.body->>(C||'decisionState') IN ('settled', 'replaced') WHERE l.n < 50)
                          SELECT format('a new text has taken over: %s. Look whether you hold it against that one too', l.iri) FROM later l WHERE l.state = 'settled' ORDER BY l.n DESC LIMIT 1),
                         'this claim is over, so there is nothing to object to'));
    ELSIF NOT ckp._holds_for(v_about, v_claim, v_proj) THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_asked', 'decision', ckp._decision(v_about), 'you', v_voice,
        'hint', CASE WHEN ckp._way(v_claim->>(C||'wayOf')) = 'person' THEN 'this claim is for a person, and only the workspaces of that person have a say in it'
                     ELSE format('this claim holds for %s, not for %s. Tell one of them what speaks against it', array_to_string(v_kernel || ckp._circle(v_claim), ', '), v_proj) END);
    ELSIF v_maker THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'own_claim', 'decision', ckp._decision(v_about));
    END IF;
    SELECT i.body->>'@id', i.body INTO v_iri, v_obj FROM ckp.instances i
     WHERE i.body->>(C||'about') = v_about AND i.body->>'type' = C||'Objection' AND i.body->>(C||'objectionState') IN ('open', 'answered')
       AND ckp._record_kernel(i.body) = v_proj AND ckp._same_chat(ckp._chat_in(i.body), v_chat) ORDER BY ckp._nth(i.id) DESC LIMIT 1;
    IF v_iri IS NULL THEN
      v_id  := 'objection-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
      v_iri := 'ckp://Objection#'||v_id;
      PERFORM ckp._seal_own(v_id, jsonb_build_object('type', C||'Objection', '@id', v_iri, C||'about', v_about, C||'reason', v_reason, C||'restsOn', v_rests,
                                                     C||'objectionState', 'open', C||'round', 1) || ckp._sent_from(p_payload));
      PERFORM ckp._tell_objection('raised', v_iri, v_about, v_reason, v_kernel, ckp._chat_in(v_claim));
    ELSIF NOT ckp._is_answered(v_iri) THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about))
        || CASE WHEN v_reason IS DISTINCT FROM v_obj->>(C||'reason') AND NOT EXISTS (SELECT 1 FROM ckp._answers(v_iri) a WHERE a.keeps AND a.body->>(C||'reason') = v_reason)
                THEN jsonb_build_object('hint', 'this chat has an objection to this claim already, and it still waits for an answer. To say something else, take it back with decision.concede first') ELSE '{}'::jsonb END;
    ELSE
      -- It has been answered, and that was not enough. Now somebody has to say it who is neither side.
      v_round := LEAST((v_obj->>(C||'round'))::int + 1, 3);
      IF lower(v_ask) = 'person' THEN v_round := 3; END IF;
      IF v_round = 2 THEN
        IF v_ask IS NOT NULL THEN
          v_asks := ARRAY[ckp._slug(v_ask)];
          IF v_asks[1] IN (v_proj, v_kernel) OR NOT ckp._workspace_answers(v_asks[1]) THEN
            RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_workspace', 'workspace', v_ask,
              'hint', 'ask names a workspace that is neither yours nor the one that made the claim');
          END IF;
        ELSE
          SELECT array_agg(n.name ORDER BY n.ord) INTO v_asks FROM unnest(ckp._circle(v_claim)) WITH ORDINALITY n(name, ord) WHERE n.name NOT IN (v_proj, v_kernel) AND ckp._workspace_answers(n.name);
          IF v_asks IS NULL THEN
            SELECT array_agg(n.name ORDER BY n.name) INTO v_others FROM unnest(ckp._workspaces_of(ckp._kernel_person(v_kernel))) n(name) WHERE n.name NOT IN (v_proj, v_kernel);
            IF v_others IS NOT NULL THEN
              RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22004', 'error', 'ask_required', 'workspaces', to_jsonb(v_others), 'objection', ckp._objection(v_iri),
                'hint', 'both sides have spoken. Name in `ask` the workspace that knows this best, and it answers next. `ask: person` leaves it to the person');
            END IF;
            v_round := 3;
          END IF;
        END IF;
      END IF;
      v_id := 'answer-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
      PERFORM ckp._seal_own(v_id, jsonb_build_object('type', C||'Answer', '@id', 'ckp://Answer#'||v_id, C||'about', v_iri, C||'raisedAbout', v_about, C||'reason', v_reason, C||'restsOn', v_rests, C||'keeps', true) || ckp._sent_from(p_payload));
      PERFORM ckp._move_record(v_iri, C||'Objection', jsonb_build_object(C||'objectionState', 'open', C||'round', v_round,
        C||'asks', CASE WHEN v_round = 2 THEN (SELECT jsonb_agg('urn:ckp:'||n.name||'/kernel' ORDER BY n.ord) FROM unnest(v_asks) WITH ORDINALITY n(name, ord)) END));
      -- those who answered hear it, the chat that made the claim, and the workspaces that are asked now
      PERFORM ckp._tell_objection('kept', v_iri, v_about, v_reason, t.workspace, t.chat)
         FROM (SELECT v_kernel AS workspace, ckp._chat_in(v_claim) AS chat WHERE ckp._chat_in(v_claim) IS NOT NULL
               UNION SELECT ckp._record_kernel(a.body), ckp._chat_in(a.body) FROM ckp._answers(v_iri) a WHERE NOT a.keeps
               UNION SELECT n.name, NULL FROM unnest(CASE WHEN v_round = 2 THEN v_asks END) n(name)) t;
    END IF;
    RETURN jsonb_build_object('ok', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
  END IF;

  SELECT body INTO v_obj FROM ckp.instances WHERE body->>'@id' = v_iri AND body->>'type' = C||'Objection';
  v_mine  := ckp._record_kernel(v_obj) = v_proj AND ckp._same_chat(ckp._chat_in(v_obj), v_chat);
  v_round := (v_obj->>(C||'round'))::int;

  IF p_verb = 'decision.concede' THEN
    IF NOT v_mine THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_objection', 'objection', ckp._objection(v_iri));
    ELSIF v_obj->>(C||'objectionState') <> 'open' THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
    END IF;
    PERFORM ckp._move_record(v_iri, C||'Objection', jsonb_build_object(C||'objectionState', 'conceded', C||'stateReason', v_reason));
    PERFORM ckp._tell_objection('conceded', v_iri, v_about, v_reason, v_kernel, ckp._chat_in(v_claim));
    PERFORM ckp._tell_objection('conceded', v_iri, v_about, v_reason, a.name, NULL) FROM jsonb_array_elements_text(COALESCE(ckp._asks(v_obj), '[]')) a(name) WHERE a.name NOT IN ('person', v_kernel);
    PERFORM ckp._look_again(v_about);
    RETURN jsonb_build_object('ok', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
  END IF;

  -- decision.answer
  IF v_mine THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'own_objection', 'objection', ckp._objection(v_iri),
      'hint', 'this chat raised it. When it has been answered, take it back with decision.concede, or keep it with decision.object');
  ELSIF EXISTS (SELECT 1 FROM (SELECT a.* FROM ckp._answers(v_iri) a ORDER BY a.nth DESC LIMIT 1) a
                 WHERE ckp._record_kernel(a.body) = v_proj AND ckp._same_chat(ckp._chat_in(a.body), v_chat) AND a.body->>(C||'reason') = v_reason) THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
  ELSIF v_obj->>(C||'objectionState') <> 'open' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'objection_over', 'objection', ckp._objection(v_iri));
  ELSIF v_round = 3 THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'person_answers', 'objection', ckp._objection(v_iri));
  ELSIF (v_round = 2 AND NOT ckp._asks(v_obj) ? v_proj) OR (v_round = 1 AND NOT ckp._holds_for(v_about, v_claim, v_proj)) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_asked', 'objection', ckp._objection(v_iri), 'you', v_voice,
      'hint', CASE v_round WHEN 2 THEN format('both sides have spoken, and now %s is asked', (SELECT string_agg(x, ', ') FROM jsonb_array_elements_text(ckp._asks(v_obj)) x))
                           ELSE format('this claim holds for %s, and they answer what is said against it', array_to_string(v_kernel || ckp._circle(v_claim), ', ')) END);
  END IF;
  IF v_agrees AND v_maker THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'own_claim', 'decision', ckp._decision(v_about), 'objection', ckp._objection(v_iri),
      'hint', 'this chat made the claim. When the objection is right, replace the claim with decision.record and `replaces`, or withdraw it with instance.retire');
  END IF;
  v_id := 'answer-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  PERFORM ckp._seal_own(v_id, jsonb_build_object('type', C||'Answer', '@id', 'ckp://Answer#'||v_id, C||'about', v_iri, C||'raisedAbout', v_about, C||'reason', v_reason, C||'restsOn', v_rests)
    || CASE WHEN v_agrees THEN jsonb_build_object(C||'agrees', true) ELSE '{}'::jsonb END || ckp._sent_from(p_payload));
  IF v_agrees THEN
    -- It ends nothing. The claim belongs to its workspace, which changes it or answers once more.
    IF v_round = 2 THEN PERFORM ckp._move_record(v_iri, C||'Objection', jsonb_build_object(C||'asks', jsonb_build_array('urn:ckp:'||v_kernel||'/kernel'))); END IF;
    PERFORM ckp._tell_objection('agreed', v_iri, v_about, v_reason, v_kernel, ckp._chat_in(v_claim));
    RETURN jsonb_build_object('ok', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
  END IF;
  -- The one who made the claim does not say that their own answer is enough. Everybody else's ends it, and when
  -- the one that was asked had agreed with the objection, an answer leaves it to the person.
  IF v_round = 2 AND v_proj = v_kernel THEN
    PERFORM ckp._move_record(v_iri, C||'Objection', jsonb_build_object(C||'round', 3, C||'asks', NULL));
  ELSIF v_round = 2 OR NOT v_maker THEN
    PERFORM ckp._move_record(v_iri, C||'Objection', jsonb_build_object(C||'objectionState', 'answered'));
    PERFORM ckp._tell_objection('ended', v_iri, v_about, v_reason, v_kernel, ckp._chat_in(v_claim)) WHERE ckp._chat_in(v_claim) IS NOT NULL;
  END IF;
  PERFORM ckp._tell_objection('answered', v_iri, v_about, v_reason, ckp._record_kernel(v_obj), ckp._chat_in(v_obj));
  PERFORM ckp._look_again(v_about);
  RETURN jsonb_build_object('ok', true, 'objection', ckp._objection(v_iri), 'decision', ckp._decision(v_about));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._person_says(p_objection jsonb, p_value text, p_reason text, p_sent jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_iri   text := p_objection->>'@id';
  v_about text := p_objection->>(C||'about');
  v_kernel text;
  v_voice text;
  v_role  text;
  v_res   jsonb;
BEGIN
  SELECT ckp._record_kernel(body) INTO v_kernel FROM ckp.instances WHERE body->>'@id' = v_about AND body->>'type' = C||'Decision';
  SELECT w.voice, w.role INTO v_voice, v_role FROM ckp._voice(ckp._me(), v_kernel) w;
  IF v_role IS DISTINCT FROM 'person' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_asked', 'objection', ckp._objection(v_iri), 'you', v_voice,
      'hint', format('an objection is answered with decision.answer. Only the person of %s votes on it', v_kernel));
  ELSIF p_objection->>(C||'objectionState') NOT IN ('open', 'answered') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'objection_over', 'objection', ckp._objection(v_iri));
  END IF;
  v_res := ckp._answer_decision(v_about, CASE p_value WHEN 'approve' THEN 'reject' ELSE 'approve' END, p_reason, p_sent);
  RETURN v_res || jsonb_build_object('value', p_value, 'objection', ckp._objection(v_iri));   -- as it is after that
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
    FROM (SELECT d.state, count(*) AS n FROM ckp._claims_seen(v_proj) d GROUP BY 1) x;
  IF v_id IS NOT NULL THEN
    SELECT body->>CASE WHEN body->>'type' = C||'Decision' THEN '@id' ELSE C||'about' END INTO v_iri FROM ckp.instances   -- 0.6.5: an objection finds its claim
     WHERE (body->>'@id' = v_id OR id = v_id) AND body->>'type' IN (C||'Decision', C||'Objection');
    IF v_iri IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_decision', 'id', v_id,
        'hint', 'no decision has this id. decision.recall without `id` lists them, and `topic` or `find` narrows it');
    END IF;
    RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', v_counts, 'more', 0,
      'decisions', jsonb_build_array(ckp._decision(v_iri, v_proj)
        || COALESCE((SELECT y.shown FROM ckp._layers(v_proj) y WHERE y.iri = v_iri), '{}'::jsonb)), 'agreement', ckp._agreement(v_iri))
      || COALESCE((SELECT jsonb_build_object('objections', jsonb_agg(ckp._objection(o.body->>'@id') ORDER BY ckp._nth(o.id))) FROM ckp.instances o
                    WHERE o.body->>(C||'about') = v_iri AND o.body->>'type' = C||'Objection' HAVING count(*) > 0), '{}'::jsonb);
  END IF;
  WITH d AS MATERIALIZED (SELECT * FROM ckp._claims_seen(v_proj)),
  reads AS MATERIALIZED (SELECT x.kernel, x.way, ckp._reads_quotes(x.kernel) OR (x.way = 'person' AND ckp._acts_for(ckp._kernel_person(v_proj))) AS ok
                           FROM (SELECT DISTINCT d.kernel, d.way FROM d WHERE v_words IS NOT NULL) x),
  hit AS (
    SELECT d.iri, d.nth FROM d
     WHERE d.state = ANY (CASE WHEN v_state = 'all' THEN STATES
             WHEN v_state IS NULL THEN ARRAY['waiting', 'settled'] ELSE ARRAY[v_state] END)
       AND (v_topic IS NULL OR d.topic = v_topic)
       AND (v_words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(v_words) w WHERE position(w IN lower(concat_ws(' ',
             d.topic, d.words, d.body->>(C||'reason'),
             CASE WHEN (SELECT r.ok FROM reads r WHERE r.kernel = d.kernel AND r.way = d.way)
                  THEN COALESCE((SELECT q.quote FROM ckp.quotes q WHERE q.decision = d.id), d.body->>(C||'quote')) END))) = 0))),
  page AS (SELECT * FROM hit ORDER BY nth DESC LIMIT v_limit)
  SELECT (SELECT count(*) FROM hit),
         COALESCE(jsonb_agg(ckp._decision(p.iri, v_proj) || COALESCE(y.shown, '{}'::jsonb) ORDER BY p.nth DESC), '[]'::jsonb)
    INTO v_total, v_rows FROM page p LEFT JOIN ckp._layers(v_proj) y ON y.iri = p.iri;
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', v_counts, 'decisions', v_rows,
                            'more', v_total - jsonb_array_length(v_rows));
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
               'at',       ckp._utc(d.ts),
               'disputed', ckp._disputed(d.iri))) ORDER BY d.nth DESC), '[]'::jsonb))
      FROM d LEFT JOIN y ON y.iri = d.iri LEFT JOIN w ON w.iri = d.body->>(C||'madeInWave')
     WHERE y.holds IS NOT FALSE);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.recall_chat(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj    text := ckp._project();
  v_ref     text := NULLIF(btrim(p_payload->>'chat'), '');
  v_wref    text := NULLIF(btrim(p_payload->>'wave'), '');
  v_since   bigint;
  v_role    text;
  v_chat    text;
  v_session text;      -- as it signed in, which is what holds its name and its seats
  v_wave    text;
  v_found   text[];
BEGIN
  SELECT w.role INTO v_role FROM ckp._voice(ckp._me(), v_proj) w;
  IF v_role IS NULL OR v_role NOT IN ('own-bot', 'person') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'not_your_workspace', 'kernel', v_proj);
  END IF;
  IF jsonb_typeof(p_payload->'since') IS DISTINCT FROM 'null' AND p_payload ? 'since' THEN
    IF p_payload->>'since' !~ '^[0-9]{1,18}$' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_param', 'param', 'since',
        'hint', 'since is a number of the ledger: the `ledger` of the last reply');
    END IF;
    v_since := (p_payload->>'since')::bigint;
  END IF;
  IF v_wref IS NOT NULL THEN
    v_wave := ckp._find_wave(ckp._kernel_person(v_proj), v_wref);
    IF v_wave IS NULL THEN RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'wave_unknown', 'wave', v_wref); END IF;
  END IF;
  IF v_ref IS NULL AND v_wave IS NULL THEN
    v_chat := ckp._this_chat(p_payload); v_session := ckp._session();
    IF v_chat IS NULL THEN RETURN jsonb_build_object('ok', false, 'sqlstate', '22004', 'error', 'missing_param', 'param', 'chat'); END IF;
  ELSIF v_ref IS NOT NULL THEN
    SELECT array_agg(h.session) INTO v_found FROM ckp.chats h WHERE h.workspace = v_proj AND ckp._same_chat(h.session, v_ref);
    IF v_found IS NULL THEN
      SELECT array_agg(h.session) INTO v_found FROM ckp.chats h WHERE h.workspace = v_proj AND lower(h.name) = lower(v_ref);
      IF cardinality(v_found) = 1 THEN v_ref := v_found[1]; END IF;
    END IF;
    IF v_found IS NULL THEN
      -- after it was cleared a chat has a new id, and is still signed in as before
      SELECT array_agg(DISTINCT i.body->>(C||'session')) INTO v_found FROM ckp.instances i
       WHERE i.body->>'type' = ANY (ARRAY[C||'Decision', C||'Vote', C||'Objection', C||'Answer']) AND i.body->>(C||'threadId') = v_ref AND ckp._record_kernel(i.body) = v_proj;
    END IF;
    IF v_found IS NULL OR cardinality(v_found) > 1 THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'workspace', v_proj, 'chat', v_ref, 'error', CASE WHEN v_found IS NULL THEN 'chat_unknown' ELSE 'chat_ambiguous' END,
        'chats', (SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(ckp._chat_shown(x.chat) || jsonb_build_object('tool', x.tool, 'lastSeen', ckp._utc(x.last_seen))) ORDER BY x.last_seen DESC), '[]'::jsonb)
                    FROM (SELECT * FROM ckp.chats h WHERE h.workspace = v_proj AND (v_found IS NULL OR h.session = ANY (v_found)) ORDER BY h.last_seen DESC LIMIT 10) x));
    END IF;
    v_chat := v_ref; v_session := v_found[1];
  END IF;

  RETURN (
    WITH act AS MATERIALIZED (
      SELECT i.id, i.body, i.ts_created, ckp._nth(i.id) AS nth, substring(i.body->>'type' from '#(.*)$') AS kind,
             -- each act stays with the text it was about, also when a new one has taken over
             CASE i.body->>'type' WHEN C||'Decision' THEN i.body->>'@id' ELSE COALESCE(i.body->>(C||'raisedAbout'), i.body->>(C||'about')) END AS about
        FROM ckp.instances i
       WHERE i.body->>'type' = ANY (ARRAY[C||'Decision', C||'Vote', C||'Objection', C||'Answer']) AND ckp._record_kernel(i.body) = v_proj
         AND (v_chat IS NULL OR ckp._same_chat(ckp._chat_in(i.body), v_chat) OR i.body->>(C||'session') = v_chat)
         AND (v_wave IS NULL OR i.body->>(C||'madeInWave') = v_wave OR i.body->>(C||'inWave') = v_wave)),
    later AS MATERIALIZED (SELECT n.body->>(C||'replaces') AS was, n.body->>'@id' AS iri, ckp._nth(n.id) AS nth FROM ckp.instances n
                            WHERE n.body->>'type' = C||'Decision' AND n.body ? (C||'replaces') AND n.body->>(C||'decisionState') IN ('settled', 'replaced')),
    did AS MATERIALIZED (
      SELECT a.about, max(a.nth) AS last, jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
               'what',     CASE a.kind WHEN 'Decision' THEN 'wrote' WHEN 'Vote' THEN 'voted' WHEN 'Objection' THEN 'objected'
                                       ELSE CASE WHEN a.body->>(C||'keeps') = 'true' THEN 'kept' WHEN a.body->>(C||'agrees') = 'true' THEN 'agreed' ELSE 'answered' END END,
               'seq',      a.nth,
               'at',       ckp._utc(a.ts_created),
               'chat',     CASE WHEN v_chat IS NULL THEN ckp._chat_in(a.body) END,
               'value',    a.body->>(C||'voteValue'),
               'reason',   CASE WHEN a.kind <> 'Decision' THEN a.body->>(C||'reason') END,
               'restsOn',  a.body->(C||'restsOn'),
               'objection', CASE a.kind WHEN 'Objection' THEN a.body->>'@id' WHEN 'Answer' THEN a.body->>(C||'about') END,
               'state',    a.body->>(C||'objectionState'),
               'movedTo',  CASE WHEN a.kind = 'Objection' AND a.body ? (C||'raisedAbout') THEN a.body->>(C||'about') END)) ORDER BY a.nth) AS acts
        FROM act a GROUP BY a.about),
    claim AS MATERIALIZED (
      SELECT d.*, i.id, i.body, i.body->>(C||'decisionState') AS state, ckp._record_kernel(i.body) AS kernel
        FROM did d JOIN ckp.instances i ON i.body->>'@id' = d.about AND i.body->>'type' = C||'Decision'),      -- a vote on a change of the kernel is not about a claim
    told AS (
      SELECT * FROM claim m
       WHERE v_since IS NULL OR m.last > v_since
          OR EXISTS (SELECT 1 FROM ckp.ledger l WHERE l.instance_id = m.id AND l.seq > v_since)
          OR EXISTS (SELECT 1 FROM ckp.instances o JOIN ckp.ledger l ON l.instance_id = o.id AND l.seq > v_since
                      WHERE m.about IN (o.body->>(C||'about'), o.body->>(C||'raisedAbout')) AND o.body->>'type' = C||'Objection')
          OR EXISTS (SELECT 1 FROM ckp.instances o CROSS JOIN LATERAL ckp._answers(o.body->>'@id') w
                      WHERE o.body->>(C||'about') = m.about AND o.body->>'type' = C||'Objection' AND w.nth > v_since))
    SELECT jsonb_build_object('ok', true, 'kernel', v_proj, 'ledger', (SELECT max(l.seq) FROM ckp.ledger l),
      'chats', (SELECT COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                    'chat',       COALESCE(v_chat, h.session),
                    'session',    NULLIF(h.session, COALESCE(v_chat, h.session)),
                    'workspace',  h.workspace,
                    'repository', (SELECT a.repository FROM ckp.arrivals a WHERE a.kernel = h.workspace AND a.repository IS NOT NULL ORDER BY a.last_seen DESC LIMIT 1),
                    'name',       h.name,
                    'tool',       h.tool,
                    'client',     (SELECT a.body->>(C||'client') FROM act a WHERE a.body->>(C||'session') = h.session AND a.body ? (C||'client') ORDER BY a.nth DESC LIMIT 1),
                    'lastSeen',   ckp._utc(h.last_seen),
                    'waves',      (SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', s.wave, 'name', w->'name', 'state', w->'state', 'seat', s.state, 'task', t->'task', 'at', t->'at')) ORDER BY s.nth DESC)
                                     FROM ckp._seats(v_wave, h.chat) s CROSS JOIN LATERAL (SELECT ckp._wave(s.wave) AS w, ckp._seat(s.iri) AS t) x))) ORDER BY h.last_seen DESC), '[]'::jsonb)
                  FROM ckp.chats h
                 WHERE h.workspace = v_proj AND CASE WHEN v_chat IS NOT NULL THEN h.session = v_session
                                                     ELSE EXISTS (SELECT 1 FROM ckp._seats(v_wave, h.chat)) OR EXISTS (SELECT 1 FROM act a WHERE a.body->>(C||'session') = h.session) END),
      'claims', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                    'id',         t.about,
                    'seq',        ckp._nth(t.id),
                    'topic',      t.body->>(C||'topic'),
                    'decision',   t.body->>'http://www.w3.org/2000/01/rdf-schema#label',
                    'reason',     t.body->>(C||'reason'),
                    'from',       NULLIF(t.kernel, v_proj),
                    'for',        ckp._way(t.body->>(C||'wayOf')),
                    'state',      t.state,
                    'replacedBy', CASE WHEN t.state = 'replaced' THEN (SELECT n.iri FROM later n WHERE n.was = t.about ORDER BY n.nth DESC LIMIT 1) END,
                    'stateReason', t.body->>(C||'stateReason'),
                    'disputed',   CASE WHEN t.state IN ('settled', 'waiting') THEN ckp._disputed(t.about) END,
                    'did',        t.acts)) ORDER BY t.last DESC) FROM told t), '[]'::jsonb)));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._memory(p_project text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH d AS MATERIALIZED (SELECT * FROM ckp._claims_seen(p_project)),
  -- 0.5.7: of the person's, the workspace's and the kernel's only the one that holds here, with a
  -- note where another one differs
  y AS MATERIALIZED (SELECT * FROM ckp._layers(p_project)),
  f AS MATERIALIZED (SELECT d.*, COALESCE(y.shown, '{}'::jsonb) AS shown FROM d LEFT JOIN y ON y.iri = d.iri
                      WHERE d.state = 'settled' AND y.holds IS NOT FALSE),
  open AS MATERIALIZED (SELECT d.*, ckp._agreement(d.iri) AS a FROM d WHERE d.state = 'waiting'),
  -- An agent's no between workspaces is for the agents to settle. The person is asked when the
  -- rule or an agent says so.
  person AS (
    SELECT * FROM open WHERE a->'waitingFor' ?| ARRAY['person', 'named-person']
       AND (way <> 'person' OR kernel = p_project)   -- asked in one chat, not in all of them
       AND (cardinality(circle) = 0 OR a->>'state' <> 'contested' OR a->>'rule' IN ('human', 'bot+human')
            OR COALESCE((body->>'https://conceptkernel.org/ontology/v3.11/core#needsPerson')::boolean, false))),
  topics AS (SELECT topic, max(nth) AS nth FROM f GROUP BY topic),
  -- 0.6.5: what is held against a claim, where somebody has to do something about it. The claim's own workspace
  -- or the one that was asked answers, and then the one it came from says whether that is enough.
  against AS MATERIALIZED (
    SELECT CASE WHEN o.body->>(k.C||'round') = '3' THEN 'person' WHEN ckp._is_answered(o.body->>'@id') THEN 'enough'
                WHEN o.body->>(k.C||'round') = '2' AND ckp._record_kernel(i.body) = p_project THEN 'change' ELSE 'answer' END AS need, o.body->>'@id' AS iri, o.body->>(k.C||'about') AS about, o.body->>(k.C||'reason') AS reason, o.body->(k.C||'restsOn') AS rests,
           ckp._nth(o.id) AS nth, i.body AS claim, ckp._record_kernel(i.body) AS kernel
      FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
           JOIN ckp.instances o ON o.body->>'type' = k.C||'Objection' AND o.body->>(k.C||'objectionState') = 'open'
           JOIN ckp.instances i ON i.body->>'@id' = o.body->>(k.C||'about') AND i.body->>'type' = k.C||'Decision'
     WHERE CASE WHEN o.body->>(k.C||'round') = '2' THEN ckp._asks(o.body) ? p_project
                WHEN o.body->>(k.C||'round') = '1' AND ckp._is_answered(o.body->>'@id') THEN ckp._record_kernel(o.body) = p_project
                ELSE ckp._record_kernel(i.body) = p_project END),
  concern AS (
    SELECT 1 AS rank, o.nth, jsonb_build_object('kind', 'waits-for-you', 'from', o.kernel, 'id', o.iri, 'topic', o.topic,
             'decision', o.words, 'reason', o.body->>'https://conceptkernel.org/ontology/v3.11/core#reason') AS body
      FROM open o WHERE o.kernel <> p_project AND o.way <> 'person' AND ckp._answer_of(o.iri, p_project) IS NULL
    UNION ALL
    SELECT 2, o.nth, jsonb_strip_nulls(jsonb_build_object('kind', 'contested', 'id', o.iri, 'topic', o.topic, 'decision', o.words,
             'by', (SELECT jsonb_agg(regexp_replace(n->>'voice', '^kernel:', '')) FROM jsonb_array_elements(o.a->'rejectedBy') n),
             'reason', (SELECT string_agg(n->>'reason', ' · ') FROM jsonb_array_elements(o.a->'rejectedBy') n)))
      FROM open o WHERE o.kernel = p_project AND cardinality(o.circle) > 0 AND o.a->>'state' = 'contested'
    UNION ALL
    SELECT 2, a.nth, jsonb_strip_nulls(jsonb_build_object('kind', 'disputed', 'id', a.about, 'objection', a.iri, 'need', a.need, 'from', NULLIF(a.kernel, p_project),
             'topic', a.claim->>'https://conceptkernel.org/ontology/v3.11/core#topic', 'decision', a.claim->>'http://www.w3.org/2000/01/rdf-schema#label',
             'reason', a.reason, 'restsOn', a.rests))
      FROM against a WHERE a.need <> 'person'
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
    'settled', (SELECT count(*) FROM topics),
    'waiting', (SELECT count(*) FROM d WHERE state = 'waiting'),
    'rules', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', iri, 'topic', topic, 'decision', words,
                'basis', basis, 'for', ckp._way(body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf'),
                'from', NULLIF(kernel, p_project))) || shown ORDER BY nth)
                FROM f WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#workingRule' = 'true'), '[]'::jsonb),
    'latest', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'reason' - 'quote' || shown ORDER BY nth DESC)
                FROM (SELECT * FROM f ORDER BY nth DESC LIMIT 3) x), '[]'::jsonb),
    'needsYou', COALESCE((SELECT jsonb_agg(ckp._decision(iri, p_project) - 'quote' ORDER BY nth DESC)
                FROM (SELECT iri, nth FROM person UNION SELECT a.about, ckp._nth(substring(a.about from '#(.*)$')) FROM against a WHERE a.need = 'person'
                       ORDER BY nth DESC LIMIT 3) x), '[]'::jsonb),
    'topics', COALESCE((SELECT jsonb_agg(topic ORDER BY nth DESC)
                FROM (SELECT * FROM topics ORDER BY nth DESC LIMIT 60) x), '[]'::jsonb),
    'moreTopics', (SELECT GREATEST(count(*) - 60, 0) FROM topics),
    'concerns', COALESCE((SELECT jsonb_agg(body ORDER BY rank, nth DESC)
                FROM (SELECT * FROM concern ORDER BY rank, nth DESC LIMIT 3) x), '[]'::jsonb),
    'moreConcerns', (SELECT GREATEST(count(*) - 3, 0) FROM concern));
$function$
;

CREATE OR REPLACE FUNCTION ckp._wave_knows(p_wave text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH made AS MATERIALIZED (
    SELECT m.iri, ckp._nth(m.id) AS nth, ckp._disputed(m.iri) AS disputed,
           -- as ckp._claim_short shows it, without reading all of each claim
           jsonb_build_object('id', m.iri, 'topic', m.body->'https://conceptkernel.org/ontology/v3.11/core#topic', 'decision', m.body->'http://www.w3.org/2000/01/rdf-schema#label',
                              'from', ckp._record_kernel(m.body)) AS shown,
           m.body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' = 'waiting' AS waits
      FROM (SELECT i.body->>'@id' AS iri, i.id, i.body FROM ckp.instances i WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#madeInWave' = p_wave
            UNION SELECT i.body->>'@id', i.id, i.body FROM ckp.instances i WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' = p_wave) m
     WHERE m.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
       AND m.body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' IN ('settled', 'waiting'))
  SELECT jsonb_build_object(
      'settled',  (SELECT count(*) FROM ckp._wave_claims(p_wave, 'settled')),
      'waiting',  (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(p_wave, 'waiting') w),
      'made',     (SELECT COALESCE(jsonb_agg(CASE WHEN x.waits THEN ckp._claim_short(x.iri) ELSE x.shown END ORDER BY x.nth DESC), '[]'::jsonb) FROM (SELECT * FROM made ORDER BY nth DESC LIMIT 50) x),
      'disputed', (SELECT COALESCE(jsonb_agg(CASE WHEN x.waits THEN ckp._claim_short(x.iri) ELSE x.shown END || jsonb_build_object('disputed', x.disputed) ORDER BY x.nth DESC), '[]'::jsonb)
                     FROM made x WHERE x.disputed IS NOT NULL))
    || COALESCE((SELECT jsonb_build_object('moreMade', count(*) - 50) FROM made HAVING count(*) > 50), '{}'::jsonb);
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
      'claims', ckp._wave_knows(v_wave));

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
      'waiting', (SELECT COALESCE(jsonb_agg(ckp._claim_short(w.iri)), '[]'::jsonb) FROM ckp._wave_claims(v_wave, 'waiting') w),
      'claims', ckp._wave_knows(v_wave));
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
      RETURN jsonb_build_object('ok', true, 'already', true, 'wave', v_w, 'seat', ckp._seat(v_mine.iri), 'claims', ckp._wave_knows(v_wave));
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
    RETURN jsonb_build_object('ok', true, 'wave', v_w, 'seat', ckp._seat(v_iri), 'claims', ckp._wave_knows(v_wave)) || COALESCE(v_left, '{}'::jsonb);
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
    PERFORM ckp._cast_vote('ckp://Proposal#'||v_pid, 'approve', NULLIF(btrim(p_payload->>'reason'), ''), ckp._sent_from(p_payload));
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
  IF v_body->>'type' IN (C||'Objection', C||'Answer') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', 'an objection is taken back with decision.concede, by the chat that raised it, and what was said to one stays');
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
    IF v_type = C||'Decision' THEN
      PERFORM ckp._end_objections(v_body->>'@id', 'the claim was withdrawn');
      PERFORM ckp._tell_workspaces(v_body->>'@id');
    END IF;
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
  v_sent      jsonb := ckp._sent_from(p_payload);   -- 0.6.5: the chat that says it, and its wave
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
    RETURN ckp._answer_decision(v_about, v_value, v_reason, v_sent) || COALESCE(v_you, '{}'::jsonb);
  END IF;

  -- 0.6.5: and the person answers an objection so.
  SELECT body INTO v_prop FROM ckp.instances WHERE body->>'@id' = v_about AND body->>'type' = C||'Objection';
  IF v_prop IS NOT NULL THEN RETURN ckp._person_says(v_prop, v_value, v_reason, v_sent); END IF;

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
  v_vid := ckp._cast_vote(v_about, v_value, v_reason, v_sent);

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
