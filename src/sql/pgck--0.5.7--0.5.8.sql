-- pgck 0.5.7 -> 0.5.8
--
-- A chat joins a wave by name, and everybody in the wave sees who works on what.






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

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
