-- pgck 0.5.7 -> 0.5.8
--
-- A chat joins a wave by name, and everybody in the wave sees who works on what.

DROP FUNCTION IF EXISTS ckp._tell_workspaces(text, jsonb, text, text[]);


CREATE TABLE IF NOT EXISTS ckp.chats (
  chat       text PRIMARY KEY,
  workspace  text NOT NULL,
  session    text NOT NULL,
  person     text,
  name       text,
  tool       text,
  first_seen timestamp with time zone NOT NULL DEFAULT now(),
  last_seen  timestamp with time zone NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS chats_workspace_idx ON ckp.chats (workspace);
CREATE INDEX IF NOT EXISTS instances_wave_idx ON ckp.instances ((body->>'@id')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave';
CREATE INDEX IF NOT EXISTS instances_in_wave_idx ON ckp.instances ((body->>'https://conceptkernel.org/ontology/v3.11/core#inWave')) WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' IS NOT NULL;
CREATE INDEX IF NOT EXISTS instances_seat_chat_idx ON ckp.instances ((body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat';

INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES
  ('pgck','wave.open',            'input.kernel.pgck.action.wave.open',            'instance'),
  ('pgck','wave.invite',          'input.kernel.pgck.action.wave.invite',          'instance'),
  ('pgck','wave.join',            'input.kernel.pgck.action.wave.join',            'instance'),
  ('pgck','wave.leave',           'input.kernel.pgck.action.wave.leave',           'instance'),
  ('pgck','wave.close',           'input.kernel.pgck.action.wave.close',           'instance'),
  ('pgck','wave.status',          'input.kernel.pgck.action.wave.status',          'instance')
ON CONFLICT (kernel, verb) DO NOTHING;

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('governed_record',            '42501', 'kernels, projects, votes, proposals, decisions, waves and seats change only through the verbs that govern them'),
  ('no_person',                  '55000', 'a claim for the person and a wave need a kernel that names its person. The reply''s `hint` says how to name one'),
  ('wave_exists',                '55000', 'a name is used once. The reply''s `wave` says who has it: join that one, or take another name'),
  ('wave_unknown',               '42704', 'your user has no wave of this name. The reply''s `waves` are the open ones; wave.open makes a new one'),
  ('wave_closed',                '55000', 'this wave is over. The reply''s `wave` says why'),
  ('wave_needs_word',            '42501', 'a chat joins a wave, or is invited to one, on the word of the user. Put what they said in `quote`'),
  ('chat_unknown',               '42704', 'no chat of this workspace has this name or session. The reply''s `chats` are the ones seen last'),
  ('chat_ambiguous',             '42704', 'more than one chat has this name. Send the `chat` of one of the reply''s `chats`'),
  ('chat_unnamed',               '42501', 'only a chat takes a seat, and this login names none. The reply''s `hint` says what to do'),
  ('not_your_wave',              '42501', 'a wave is closed by the workspace that opened it'),
  ('not_your_seat',              '42501', 'a seat is given up by its own workspace, and an invitation is also taken back by the workspace that gave it'),
  ('no_seat',                    '55000', 'this chat is in no wave. It joins one with wave.join, on the word of the user'),
  ('invalid_wave',               '22023', 'a claim of the wave asks the workspaces that have a seat, so it names none itself and is not one of the person'),
  ('too_long',                   '22023', 'the reply''s `field` has more characters than its `limit`'),
  ('not_your_workspace',         '42501', 'only the workspace itself, or its person, does this for it. Everyone may read its decisions'),
  ('not_asked',                  '42501', 'a no stops a claim, so only those it asks can say one. The reply''s `hint` says who they are')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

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
  -- times for each new kernel. 0.5.8: OFFSET 0, or the planner counts every graph first.
  SELECT array_agg(DISTINCT g.iri) INTO v_hits FROM (
    SELECT x.iri, x.graph_id FROM pgrdf._pgrdf_graphs x
     WHERE lower(x.iri) = lower(format('urn:ckp:%s/kernel/ck', v_raw)) OFFSET 0) g
   WHERE pgrdf.count_quads(g.graph_id) > 0;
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
    res := ckp.surface_check(v_proj);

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
    IF v_prop->>(C||'wayOf') LIKE 'urn:ckp:participant:%' THEN v_rule := ckp._person_rule(v_rule); END IF;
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
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b . ?b sh:path ckp:inWave } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._claims_of(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb, nth bigint, way text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.ts_created, i.body->>(C||'decisionState'), i.body->>(C||'topic'),
         i.body->>'http://www.w3.org/2000/01/rdf-schema#label', i.body->>(C||'basis'), o.kernel, ckp._circle(i.body),
         i.body->>(C||'decisionState') = 'settled'
           OR ((o.kernel = p_project OR o.way = 'person') AND i.body->>(C||'decisionState') = 'waiting'),
         i.body, ckp._nth(i.id), o.way
    -- OFFSET 0: asked once, not once for every claim
    FROM (SELECT ckp._kernel_person(p_project) AS iri OFFSET 0) me
         CROSS JOIN LATERAL (
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:'||p_project||'/kernel/ck'
          UNION ALL
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith' ? ('urn:ckp:'||p_project||'/kernel')
          UNION ALL
          SELECT x.id, x.body, x.ts_created FROM ckp.instances x
           WHERE x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf' = me.iri
             AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' <> 'urn:ckp:'||p_project||'/kernel/ck') i
         CROSS JOIN (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel,
                                    CASE WHEN ckp._way(i.body->>(C||'wayOf')) = 'kernel'
                                          AND i.body->>(C||'wayOf') <> 'urn:ckp:'||p_project||'/kernel' THEN 'workspace'
                                         ELSE ckp._way(i.body->>(C||'wayOf')) END AS way) o
   -- after a handover the former person's way is not that of the new one
   WHERE o.way <> 'person' OR i.body->>(C||'wayOf') = me.iri;
$function$
;

CREATE OR REPLACE FUNCTION ckp._workspace_answers(p_name text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT EXISTS (SELECT 1 FROM ckp.instances
                  WHERE body->>'@id' = 'urn:ckp:'||p_name||'/kernel'
                    AND body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel'
                    AND NOT body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch');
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

CREATE OR REPLACE FUNCTION ckp._make_record(p_kernel text, p_id text, p_body jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_was text := current_setting('ckp.project', true);
BEGIN
  PERFORM set_config('ckp.project', p_kernel, true), set_config('ckp.governed_act', 'on', true);
  PERFORM ckp.seal(p_id, p_body);
  PERFORM set_config('ckp.governed_act', '', true), set_config('ckp.project', COALESCE(v_was, ''), true);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._move_record(p_iri text, p_type text, p_change jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_id   text;
  v_body jsonb;
BEGIN
  SELECT id, body INTO v_id, v_body FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = p_type;
  PERFORM ckp._make_record(ckp._record_kernel(v_body), v_id, jsonb_strip_nulls(v_body || p_change));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._move_decision(p_iri text, p_change jsonb)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ckp._move_record(p_iri, 'https://conceptkernel.org/ontology/v3.11/core#Decision', p_change);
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
   WHERE (d.body ? (C||'sharedWith') OR p_left IS NOT NULL OR ckp._way(d.body->>(C||'wayOf')) = 'person') AND t.workspace IS NOT NULL;
$function$
;

CREATE OR REPLACE FUNCTION ckp._settle_decision(p_iri text, p_agreement jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C     text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_yes boolean;   -- the kernel's person has approved it
BEGIN
  SELECT COALESCE(bool_or(w.role = 'person'), false) INTO v_yes
    FROM jsonb_array_elements(p_agreement->'approvedBy') a
         CROSS JOIN (SELECT ckp._record_kernel(body) AS kernel FROM ckp.instances WHERE body->>'@id' = p_iri AND body->>'type' = C||'Decision') d
         CROSS JOIN LATERAL ckp._voice(a->>'by', d.kernel) w;
  PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'settled')
    || CASE WHEN v_yes THEN jsonb_build_object(C||'basis', 'user-confirmed') ELSE '{}'::jsonb END);
  PERFORM ckp._takes_over(p_iri);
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
  IF lower(COALESCE(p_payload->>'wave', 'false')) <> 'false' THEN
    IF lower(p_payload->>'wave') <> 'true' OR cardinality(v_with) > 0 OR v_for = 'person' THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '22023', 'error', 'invalid_wave',
        'hint', CASE WHEN v_for = 'person' THEN 'a claim for the person holds in all their workspaces as it is, so it is not one of a wave'
                     WHEN cardinality(v_with) > 0 THEN 'send wave: true, and the workspaces of the wave are asked. To ask others, send `with` alone'
                     ELSE 'wave is true: the claim is for the wave this chat is in' END);
    END IF;
    SELECT s.wave INTO v_wave FROM ckp._seats(NULL, ckp._login()) s WHERE s.state = 'taken' LIMIT 1;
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
                                'decision', ckp._decision(v_same.iri), 'agreement', ckp._agreement(v_same.iri));
    ELSIF (v_same.kernel <> v_proj AND v_same.way <> 'person')
          OR ((SELECT w.voice FROM ckp._voice(v_same.body->>(C||'createdBy'), v_proj) w) IS DISTINCT FROM v_voice
              AND NOT (v_same.way = 'person' AND v_role = 'own-bot')) THEN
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

  v_vid := ckp._cast_vote(p_iri, p_value, p_reason, p_client);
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

CREATE OR REPLACE FUNCTION ckp._utc(p_ts timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT to_char(p_ts AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
$function$
;

CREATE OR REPLACE FUNCTION ckp._login()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN ckp._session() IS NOT NULL THEN current_setting('ckp.connection', true)
              ELSE current_setting('ckp.requester', true) END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._note_chat(p_name text, p_tool text, p_was text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_a ckp.arrivals := ckp._arrival();
BEGIN
  IF ckp._session() IS NULL OR v_a.kernel IS NULL OR v_a.kind <> 'bot' OR v_a.conflict IS NOT NULL THEN RETURN; END IF;
  INSERT INTO ckp.chats AS c (chat, workspace, session, person, name, tool)
  VALUES (ckp._login(), v_a.kernel, ckp._session(), v_a.person,
          NULLIF(left(btrim(p_name), 200), ''), NULLIF(left(btrim(p_tool), 60), ''))
  ON CONFLICT (chat) DO UPDATE SET workspace = EXCLUDED.workspace, person = EXCLUDED.person,
    name = COALESCE(EXCLUDED.name, c.name), tool = COALESCE(EXCLUDED.tool, c.tool), last_seen = now();
  IF p_was IS NOT NULL THEN
    UPDATE ckp.chats SET name = NULL
     WHERE chat = current_setting('ckp.requester', true)||'_'||btrim(p_was) AND chat <> ckp._login();
  END IF;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._chat_shown(p_login text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN c.chat IS NULL AND a.kind = 'human' THEN '{"person": true}'::jsonb
              ELSE jsonb_strip_nulls(jsonb_build_object('workspace', COALESCE(c.workspace, a.kernel),
                     'chat', COALESCE(c.session, substring(p_login from '_([A-Za-z0-9-]+)$')), 'name', c.name)) END
    FROM (SELECT p_login AS login WHERE p_login IS NOT NULL) l
         LEFT JOIN ckp.chats c ON c.chat = l.login
         LEFT JOIN ckp.arrivals a ON a.participant = ckp._participant(ckp._identity(l.login));
$function$
;

CREATE OR REPLACE FUNCTION ckp._wave(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',       i.body->>'@id',
      'name',     i.body->>'http://www.w3.org/2000/01/rdf-schema#label',
      'goal',     i.body->>(C||'goal'),
      'state',    i.body->>(C||'waveState'),
      'from',     ckp._record_kernel(i.body),
      'at',       ckp._utc(i.ts_created),
      'closedAt', CASE WHEN i.body->>(C||'waveState') = 'closed' THEN ckp._utc(i.ts_updated) END,
      'reason',   i.body->>(C||'reason')))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave'
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._find_wave(p_person text, p_ref text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id' FROM ckp.instances i
   WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave'
     AND i.body ? 'https://conceptkernel.org/ontology/v3.11/core#waveState'
     AND (lower(i.body->>'http://www.w3.org/2000/01/rdf-schema#label') = lower(btrim(p_ref)) OR i.body->>'@id' = btrim(p_ref) OR i.id = btrim(p_ref))
     AND ckp._kernel_person(ckp._record_kernel(i.body)) = p_person
   ORDER BY i.ts_created LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._seats(p_wave text, p_chat text)
 RETURNS TABLE(iri text, id text, wave text, chat text, workspace text, state text, inviter text, from_ text, nth bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave',
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat',
         substring(i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatOf' from '^urn:ckp:([a-z0-9-]+)/kernel$'),
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatState',
         i.body->>'https://conceptkernel.org/ontology/v3.11/core#invitedBy',
         ckp._chat_shown(i.body->>'https://conceptkernel.org/ontology/v3.11/core#invitedBy')->>'workspace', ckp._nth(i.id)
    FROM (SELECT x.id, x.body FROM ckp.instances x
           WHERE p_wave IS NOT NULL AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' = p_wave
             AND x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat'
             AND (p_chat IS NULL OR x.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat' = p_chat)
          UNION ALL
          SELECT x.id, x.body FROM ckp.instances x
           WHERE p_wave IS NULL AND x.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat' = p_chat
             AND x.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Seat') i;
$function$
;

CREATE OR REPLACE FUNCTION ckp._wave_asks(p_wave text, p_from text)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(array_agg(n.workspace ORDER BY n.nth), ARRAY[]::text[])
    FROM (SELECT s.workspace, min(s.nth) AS nth FROM ckp._seats(p_wave, NULL) s
           WHERE s.state = 'taken' AND s.workspace <> p_from GROUP BY s.workspace) n
   WHERE ckp._workspace_answers(n.workspace) AND ckp._kernel_person(n.workspace) = ckp._kernel_person(p_from);
$function$
;

CREATE OR REPLACE FUNCTION ckp._seat(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_strip_nulls(jsonb_build_object(
      'id',        i.body->>'@id',
      'state',     i.body->>(C||'seatState'),
      'workspace', s.workspace, 'chat', s.chat, 'name', c.name, 'tool', c.tool,
      'task',      (SELECT q.quote FROM ckp.quotes q WHERE q.decision = i.id||'#task'),
      'mine',      CASE WHEN i.body->>(C||'seatChat') = ckp._login() THEN true END,
      'basis',     i.body->>(C||'basis'),
      'quote',     CASE WHEN s.reads THEN w.words END,
      'quoted',    CASE WHEN NOT s.reads AND w.words IS NOT NULL THEN true END,
      'invitedBy', ckp._chat_shown(i.body->>(C||'invitedBy')),
      -- since when it is as it is, or was before it ended
      'at',        ckp._utc((SELECT max(l.ts) FROM ckp.ledger l WHERE l.instance_id = i.id
                               AND (e.at IS NULL OR l.seq < (SELECT max(m.seq) FROM ckp.ledger m WHERE m.instance_id = i.id)))),
      'lastSeen',  ckp._utc(c.last_seen),
      'reason',    i.body->>(C||'reason'),
      'endedAt',   ckp._utc(e.at),
      'endedBy',   ckp._chat_shown(i.body->>(C||'endedBy'))))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         JOIN ckp.instances i ON i.body->>'@id' = p_iri AND i.body->>'type' = C||'Seat'
         LEFT JOIN ckp.chats c ON c.chat = i.body->>(C||'seatChat')
         CROSS JOIN LATERAL (SELECT substring(i.body->>(C||'seatOf') from '^urn:ckp:([a-z0-9-]+)/kernel$') AS workspace) o
         CROSS JOIN LATERAL (SELECT o.workspace, substring(i.body->>(C||'seatChat') from '_([A-Za-z0-9-]+)$') AS chat,
                                    ckp._reads_quotes(o.workspace)
                                    OR ckp._reads_quotes(ckp._chat_shown(i.body->>(C||'invitedBy'))->>'workspace') AS reads) s
         CROSS JOIN LATERAL (SELECT (SELECT q.quote FROM ckp.quotes q WHERE q.decision = i.id) AS words) w
         CROSS JOIN LATERAL (SELECT CASE WHEN i.body->>(C||'seatState') IN ('left', 'ended') THEN i.ts_updated END AS at) e
   LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._claim_short(p_iri text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object('id', d->'id', 'topic', d->'topic', 'decision', d->'decision', 'from', d->'from')
         || CASE WHEN d->>'state' = 'waiting' THEN jsonb_build_object('waitingFor', ckp._agreement(p_iri)->'waitingFor') ELSE '{}'::jsonb END
    FROM (SELECT ckp._decision(p_iri, '') AS d) x;
$function$
;

CREATE OR REPLACE FUNCTION ckp._wave_claims(p_wave text, p_state text)
 RETURNS TABLE(iri text, id text, body jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.body FROM ckp.instances i
   WHERE i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' = p_wave
     AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision'
     AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#decisionState' = p_state
   ORDER BY ckp._nth(i.id);
$function$
;

CREATE OR REPLACE FUNCTION ckp._my_wave()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH s AS MATERIALIZED (SELECT * FROM ckp._seats(NULL, CASE WHEN ckp._session() IS NOT NULL THEN ckp._login() END) x
                           WHERE x.state IN ('offered', 'taken'))
  SELECT jsonb_build_object(
    'wave', (SELECT ckp._wave(s.wave) || jsonb_build_object(
                      'seat', (SELECT jsonb_strip_nulls(jsonb_build_object('id', t->'id', 'task', t->'task', 'at', t->'at'))
                                 FROM (SELECT ckp._seat(s.iri) AS t) z),
                      'seats', (SELECT count(*) FROM ckp._seats(s.wave, NULL) o WHERE o.state = 'taken'))
               FROM s WHERE s.state = 'taken' LIMIT 1),
    'invitations', COALESCE((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('id', t->'id',
                        'wave', ckp._wave(n.wave) - ARRAY['state', 'from', 'at'], 'task', t->'task', 'quote', t->'quote',
                        'invitedBy', t->'invitedBy', 'at', t->'at')) ORDER BY n.nth DESC)
                     FROM (SELECT * FROM s WHERE s.state = 'offered' ORDER BY s.nth DESC LIMIT 5) n
                          CROSS JOIN LATERAL (SELECT ckp._seat(n.iri) AS t) z), '[]'::jsonb),
    'moreInvitations', (SELECT GREATEST(count(*) - 5, 0) FROM s WHERE s.state = 'offered'));
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_chat(p_seat text, p_login text, p_answer boolean)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (seq, ledger_seq, subject, payload, headers)
  SELECT n.seq, (SELECT max(l.seq) FROM ckp.ledger l WHERE l.instance_id = s.id), format('event.kernel.%s.wave', c.workspace),
         convert_to((jsonb_build_object('id', p_seat, 'chat', c.session, 'state', s.state,
             'wave', (SELECT jsonb_build_object('id', w->'id', 'name', w->'name') FROM (SELECT ckp._wave(s.wave) AS w) x))
           || CASE WHEN p_answer THEN jsonb_build_object('seat', ckp._chat_shown(s.chat)) ELSE '{}'::jsonb END)::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', n.seq::text, 'Content-Type', 'application/json',
                            'Nats-Msg-Id', format('wave-%s-%s', pg_current_xact_id(), n.seq),
                            'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM ckp.chats c
         JOIN LATERAL (SELECT i.id, i.body->>'https://conceptkernel.org/ontology/v3.11/core#inWave' AS wave,
                              i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatChat' AS chat,
                              i.body->>'https://conceptkernel.org/ontology/v3.11/core#seatState' AS state
                         FROM ckp.instances i WHERE i.body->>'@id' = p_seat LIMIT 1) s ON true
         CROSS JOIN LATERAL (SELECT nextval('ckp.outbox_seq_seq') AS seq WHERE c.chat IS NOT NULL) n
   WHERE c.chat = p_login AND p_login <> ckp._login();   -- nobody is told what they did themselves
$function$
;

CREATE OR REPLACE FUNCTION ckp._release(p_wave text, p_workspace text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_settled jsonb := '[]'::jsonb;
  v_circle  text[];
  v_a       jsonb;
  r         record;
BEGIN
  IF EXISTS (SELECT 1 FROM ckp._seats(p_wave, NULL) s WHERE s.workspace = p_workspace AND s.state = 'taken') THEN
    RETURN v_settled;
  END IF;
  FOR r IN SELECT * FROM ckp._wave_claims(p_wave, 'waiting') LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||(r.body->>(C||'topic')), 0));
    SELECT ckp._circle(i.body) INTO v_circle FROM ckp.instances i
     WHERE i.id = r.id AND i.body->>(C||'decisionState') = 'waiting';
    CONTINUE WHEN v_circle IS NULL OR p_workspace <> ALL (v_circle) OR ckp._answer_of(r.iri, p_workspace) IS NOT NULL
      OR EXISTS (SELECT 1 FROM ckp._claims_of(p_workspace) d
                  WHERE d.iri = r.body->>(C||'replaces') AND d.state = 'settled' AND d.way <> 'person');
    v_circle := array_remove(v_circle, p_workspace);
    PERFORM ckp._move_decision(r.iri, jsonb_build_object(C||'sharedWith',
      (SELECT jsonb_agg('urn:ckp:'||n.name||'/kernel' ORDER BY n.ord) FROM unnest(v_circle) WITH ORDINALITY n(name, ord))));
    v_a := ckp._agreement(r.iri);
    IF v_a->>'state' = 'settled' THEN PERFORM ckp._settle_decision(r.iri, v_a); END IF;
    PERFORM ckp._tell_workspaces(r.iri, p_left => p_workspace);
    IF v_a->>'state' = 'settled' THEN v_settled := v_settled || ckp._claim_short(r.iri); END IF;
  END LOOP;
  RETURN v_settled;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._give_up(p_seat text, p_state text, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C      text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_seat record;
BEGIN
  SELECT s.* INTO v_seat FROM (SELECT body->>(C||'inWave') AS wave FROM ckp.instances
                                WHERE body->>'@id' = p_seat AND body->>'type' = C||'Seat' LIMIT 1) w
         CROSS JOIN LATERAL ckp._seats(w.wave, NULL) s WHERE s.iri = p_seat;
  PERFORM ckp._move_record(p_seat, C||'Seat', jsonb_build_object(
    C||'seatState', p_state, C||'reason', p_reason, C||'endedBy', ckp._login()));
  PERFORM ckp._tell_chat(p_seat, v_seat.chat, false);
  IF p_state = 'ended' THEN RETURN '[]'::jsonb; END IF;
  IF v_seat.state = 'offered' THEN
    PERFORM ckp._tell_chat(p_seat, v_seat.inviter, true);
    RETURN '[]'::jsonb;
  END IF;
  RETURN ckp._release(v_seat.wave, v_seat.workspace);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._new_seat(p_wave jsonb, p_chat text, p_workspace text, p_state text, p_basis text, p_quote text, p_task text, p_inviter text, p_client text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C    text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_id text := 'seat-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
BEGIN
  PERFORM ckp._make_record(p_wave->>'from', v_id, jsonb_strip_nulls(jsonb_build_object(
    'type', C||'Seat', '@id', 'ckp://Seat#'||v_id, C||'inWave', p_wave->>'id', C||'seatOf', 'urn:ckp:'||p_workspace||'/kernel',
    C||'seatChat', p_chat, C||'seatState', p_state, C||'basis', p_basis, C||'invitedBy', p_inviter,
    C||'quoted', CASE WHEN p_quote IS NOT NULL THEN true END, C||'client', p_client)));
  PERFORM ckp._keep_quote(v_id, p_quote), ckp._keep_quote(v_id||'#task', p_task);
  RETURN 'ckp://Seat#'||v_id;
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
                 WHERE s.state IN ('offered', 'taken') OR s.iri IN (SELECT had.iri FROM had)),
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

CREATE OR REPLACE FUNCTION ckp.arrive(p_sub text, p_kind text, p_person text, p_kernel text, p_repository text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
 SET jit TO 'off'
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
  -- 0.5.8 — what ends a wave or a seat is a verb of its own, because others are told of it.
  IF v_body->>'type' = C||'Seat' OR (v_body->>'type' = 'https://conceptkernel.org/ontology/v3.11/wave#Wave' AND v_body ? (C||'waveState')) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'governed_record', 'id', v_id,
      'hint', 'a wave is closed with wave.close, and a seat is given up with wave.leave');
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

CREATE OR REPLACE FUNCTION ckp.verify(p_instance_id text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_body JSONB;
  v_identity_key TEXT := COALESCE(
    NULLIF(current_setting('ckp.identity_key', true), ''),
    (SELECT v FROM ckp.config WHERE k='identity_key')
  );
  v_recompute TEXT;
  v_ledger_seq BIGINT;
  v_ledger_sha TEXT;
  v_ledger_sig TEXT;
  v_prev_seq BIGINT;
  v_expected_prev BIGINT;
  v_proof_method TEXT;
  v_proof_digest TEXT;
  v_expected_sig TEXT;
BEGIN
  IF v_identity_key IS NULL OR v_identity_key = '' THEN
    RETURN false;
  END IF;

  SELECT body INTO v_body FROM ckp.instances WHERE id = p_instance_id;
  IF v_body IS NULL THEN
    RETURN false;
  END IF;

  SELECT seq, body_sha256, sig, prev_seq
  INTO v_ledger_seq, v_ledger_sha, v_ledger_sig, v_prev_seq
  FROM ckp.ledger
  WHERE instance_id = p_instance_id
  ORDER BY seq DESC
  LIMIT 1;

  -- 0.4.66 — VERIFY THE BYTE-PROOF, BY NAME. This took the LAST proof row and
  -- demanded it be hmac+sha256 — true exactly as long as ckp.proof held one row
  -- per fact. 0.4.65's obligations made proofs PLURAL (that was the point), the
  -- obligation row lands after the hmac row, and the first obligation-guarded
  -- fact on the bench (pass-1786830306955914000) verified FALSE seconds after
  -- sealing cleanly. The writer moved and this reader did not — caught by the
  -- mechanism's own debut, the day it shipped. The byte-proof is selected by
  -- METHOD now; obligation rows are attestations of agreed checks, never
  -- substitutes for the bytes.
  SELECT method, digest
  INTO v_proof_method, v_proof_digest
  FROM ckp.proof
  WHERE about = p_instance_id AND method = 'hmac+sha256'
  ORDER BY id DESC
  LIMIT 1;

  IF v_ledger_seq IS NULL
     OR v_ledger_sha IS NULL
     OR v_ledger_sig IS NULL
     OR v_proof_method IS NULL
     OR v_proof_digest IS NULL THEN
    RETURN false;
  END IF;

  -- 0.5.4: the words beside a decision are part of what is proved: there when the record says
  -- so, absent when it does not, and unchanged. 0.5.8: those beside a seat too, and its task.
  IF v_body->>'type' IN ('https://conceptkernel.org/ontology/v3.11/core#Decision', 'https://conceptkernel.org/ontology/v3.11/core#Seat') AND (
       EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = p_instance_id)
         <> COALESCE((v_body->>'https://conceptkernel.org/ontology/v3.11/core#quoted')::boolean, false)
       OR EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision IN (p_instance_id, p_instance_id||'#task')
                     AND q.sig IS DISTINCT FROM ckp._quote_sig(q.decision, q.quote))) THEN
    RETURN false;
  END IF;

  v_recompute := encode(digest(convert_to(v_body::text,'UTF8'),'sha256'),'hex');
  v_expected_sig := encode(hmac(v_recompute, v_identity_key, 'sha256'),'hex');
  SELECT max(seq) INTO v_expected_prev FROM ckp.ledger WHERE seq < v_ledger_seq;

  RETURN v_prev_seq IS NOT DISTINCT FROM v_expected_prev
     AND v_proof_method = 'hmac+sha256'
     AND v_recompute = v_ledger_sha
     AND v_ledger_sha = v_proof_digest
     AND v_ledger_sig = v_expected_sig;
END;
$function$
;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
