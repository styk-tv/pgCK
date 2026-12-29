-- pgck 0.5.6 -> 0.5.7
--
-- A repeated question stays a question, and a claim says whose way it is.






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
      -- 0.5.7 — a call that asks keeps asking, so the same call sent twice gives one answer.
      PERFORM ckp._keep_quote(v_same.id, v_quote);
      PERFORM ckp._move_decision(v_same.iri, jsonb_build_object(C||'quoted', true,
        C||'basis', STRENGTH[GREATEST(array_position(STRENGTH, v_basis), array_position(STRENGTH, v_same.basis))],
        C||'needsPerson', (v_ask AND v_role <> 'person') OR EXISTS (SELECT 1 FROM ckp._claims_of(v_proj) d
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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
