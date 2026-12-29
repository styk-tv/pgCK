-- pgck 0.5.6 -> 0.5.7
--
-- A repeated question stays a question, and a claim says whose way it is.

DROP FUNCTION IF EXISTS ckp._tell_workspaces(text, jsonb, text);
DROP FUNCTION IF EXISTS ckp._claims_of(text);

CREATE INDEX IF NOT EXISTS instances_way_idx ON ckp.instances ((body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf')) WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision';

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('invalid_for',                '22023', 'a claim is for the person, the workspace or the kernel. The reply''s `hint` says why this one cannot be what was asked'),
  ('no_person',                  '55000', 'a claim for the person needs a kernel that names its person. The reply''s `hint` says how to name one')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'procedural'
 WHERE plane IS NULL AND sqlstate IN ('22004','42501','42601','55000','2BP01');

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
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b . ?b sh:path ckp:wayOf } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._way(p_iri text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_iri IS NULL THEN 'workspace' WHEN p_iri LIKE 'urn:ckp:participant:%' THEN 'person' ELSE 'kernel' END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._person_rule(p_rule text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT CASE WHEN p_rule IN ('human', 'bot+human') THEN 'human' ELSE 'bot' END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._acts_for(p_person text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(ckp._me() = p_person OR (SELECT a.person = p_person AND a.conflict IS NULL FROM ckp._arrival() a), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp._workspaces_of(p_person text)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(array_agg(k.name ORDER BY k.name), ARRAY[]::text[])
    FROM (SELECT DISTINCT substring(i.body->>'@id' from '^urn:ckp:([a-z0-9-]+)/kernel$') AS name
            FROM ckp.instances i
           WHERE i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel'
             AND NOT i.body ? 'https://conceptkernel.org/ontology/v3.11/core#retiredAtEpoch') k
   WHERE k.name IS NOT NULL AND ckp._kernel_person(k.name) = p_person;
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
    FROM (SELECT ckp._kernel_person(p_project) AS iri) me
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

CREATE OR REPLACE FUNCTION ckp._claims_seen(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb, nth bigint, way text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT c.* FROM ckp._claims_of(p_project) c
         CROSS JOIN (SELECT COALESCE((SELECT w.role IN ('own-bot', 'person') FROM ckp._voice(ckp._me(), p_project) w), false)
                         OR ckp._acts_for(ckp._kernel_person(p_project)) AS theirs OFFSET 0) v
   WHERE c.way <> 'person' OR v.theirs;
$function$
;

CREATE OR REPLACE FUNCTION ckp._layers(p_project text, p_all boolean DEFAULT false)
 RETURNS TABLE(iri text, holds boolean, shown jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH c AS MATERIALIZED (
    SELECT x.iri, x.topic, x.words, x.basis, x.way, x.nth, x.body FROM ckp._claims_seen(p_project) x WHERE NOT p_all AND x.state = 'settled'
    UNION ALL
    SELECT x.iri, x.topic, x.words, x.basis, x.way, x.nth, x.body FROM ckp._claims_of(p_project) x WHERE p_all AND x.state = 'settled'),
  r AS (
    SELECT c.iri, c.topic, c.words, c.way, count(*) OVER t AS n,
           ckp._way(c.body->>'https://conceptkernel.org/ontology/v3.11/core#wayOf') AS says,
           row_number() OVER (PARTITION BY c.topic ORDER BY c.basis = 'self-agreed',
                              array_position(ARRAY['kernel', 'workspace', 'person'], c.way), c.nth DESC) AS place
      FROM c WINDOW t AS (PARTITION BY c.topic)),
  first AS (SELECT * FROM r WHERE r.n > 1 AND r.place = 1)
  SELECT r.iri, r.place = 1 OR r.way = f.way,
         CASE WHEN r.place = 1
              THEN COALESCE((SELECT jsonb_build_object('over', jsonb_agg(jsonb_build_object('for', o.says, 'id', o.iri, 'decision', o.words) ORDER BY o.place))
                               FROM r o WHERE o.topic = r.topic AND o.way <> r.way AND o.words <> r.words HAVING count(*) > 0), '{}'::jsonb)
              WHEN r.way <> f.way AND r.words <> f.words
              THEN jsonb_build_object('under', jsonb_build_object('for', f.says, 'id', f.iri, 'decision', f.words))
              ELSE '{}'::jsonb END
    FROM r JOIN first f ON f.topic = r.topic;
$function$
;

CREATE OR REPLACE FUNCTION ckp._outranked(p_project text, p_topic text, p_words text, p_way text, p_basis text, p_replaces text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM ckp._claims_of(p_project) d
           CROSS JOIN (SELECT ARRAY['self-agreed', 'user-reported', 'user-confirmed'] AS strength,
                              ARRAY['person', 'workspace', 'kernel'] AS close) a
     WHERE d.state = 'settled' AND array_position(a.strength, d.basis) > array_position(a.strength, p_basis)
       AND (d.iri IS NOT DISTINCT FROM p_replaces
            OR (d.topic = p_topic AND d.words <> p_words AND array_position(a.close, d.way) < array_position(a.close, p_way))));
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

CREATE OR REPLACE FUNCTION ckp._hears_of(p_body jsonb)
 RETURNS text[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT ckp._circle(p_body)
         || CASE WHEN ckp._way(p_body->>(C||'wayOf')) = 'person' AND p_body->>(C||'decisionState') <> 'waiting'
                 THEN array_remove(ckp._workspaces_of(p_body->>(C||'wayOf')),
                                   substring(p_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/')) END
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k;
$function$
;

CREATE OR REPLACE FUNCTION ckp._tell_workspaces(p_iri text, p_vote jsonb DEFAULT NULL, p_rewords text DEFAULT NULL, p_but text[] DEFAULT '{}')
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
           'rewords', p_rewords, 'rule', CASE WHEN d.body->>(C||'workingRule') = 'true' THEN true END))::text, 'UTF8'),
         jsonb_build_object('Ck-Seq', l.seq::text, 'Content-Type', 'application/json',
           -- the stream drops a second message with the same id, and the record's own event has the ledger's
           'Nats-Msg-Id', format('claim-%s-%s-%s', pg_current_xact_id(), t.workspace, substring(p_iri from '[0-9]+$')),
           'by', concat_ws('_', ckp._me(), ckp._session()))
    FROM (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
         CROSS JOIN LATERAL (SELECT i.id, i.body, substring(i.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') AS kernel
                               FROM ckp.instances i WHERE i.body->>'@id' = p_iri AND i.body->>'type' = C||'Decision') d
         CROSS JOIN LATERAL (
           SELECT DISTINCT u.name FROM unnest(ckp._hears_of(d.body) || CASE WHEN p_vote IS NOT NULL THEN d.kernel END) u(name)
            WHERE u.name <> ALL (p_but)) t(workspace)
         -- 0.5.7: the number of the vote, or of the claim itself. A client takes a second message with
         -- the same Ck-Seq on one subject for a repeat, and one act can change two claims.
         CROSS JOIN LATERAL (SELECT max(g.seq) AS seq FROM ckp.ledger g WHERE g.instance_id = COALESCE(p_vote->>'id', d.id)) l
   WHERE (d.body ? (C||'sharedWith') OR ckp._way(d.body->>(C||'wayOf')) = 'person') AND t.workspace IS NOT NULL;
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
                               FROM ckp._claims_of(n.name) d LEFT JOIN ckp._layers(n.name, true) y ON y.iri = d.iri
                              WHERE d.state = 'settled' AND d.iri <> ALL (p_except) AND y.holds IS NOT FALSE
                                -- of two that differ on one topic, only the one that holds is read
                                AND NOT (d.topic = p_topic AND (d.kernel = n.name OR d.way = 'person'))
                                AND d.body->>'https://conceptkernel.org/ontology/v3.11/core#workingRule' = 'true') u
   WHERE u.used + length(p_text) > 1000
   ORDER BY n.ord LIMIT 1;
$function$
;

CREATE OR REPLACE FUNCTION ckp._cannot_agree(p_circle text[], p_topic text, p_basis text, p_except text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  STRENGTH text[] := ARRAY['self-agreed', 'user-reported', 'user-confirmed'];
  v_role   text;
  v_name   text;
  r        record;
BEGIN
  FOREACH v_name IN ARRAY p_circle LOOP
    SELECT w.role INTO v_role FROM ckp._voice(ckp._me(), v_name) w;
    CONTINUE WHEN v_role IS NULL OR v_role NOT IN ('own-bot', 'person');
    FOR r IN SELECT * FROM ckp._claims_of(v_name) c
              WHERE c.topic = p_topic AND c.iri <> ALL (p_except) AND c.state IN ('settled', 'waiting') AND c.way <> 'kernel' LOOP
      IF r.way = 'person' THEN
        -- it would stand above what the person said for all their workspaces
        IF v_role = 'own-bot' AND r.state = 'settled' AND array_position(STRENGTH, r.basis) > array_position(STRENGTH, p_basis) THEN
          RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'your_user_decides',
            'topic', p_topic, 'workspace', v_name, 'current', ckp._decision(r.iri));
        END IF;
      ELSIF (r.state = 'settled' AND cardinality(r.circle) > 0)
         OR (r.kernel <> v_name AND ckp._answer_of(r.iri, v_name)) THEN
        -- others hold to that one too, so it changes only with them
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
          'topic', p_topic, 'workspace', v_name, 'current', ckp._decision(r.iri), 'agreement', ckp._agreement(r.iri));
      ELSIF v_role = 'own-bot' AND r.kernel = v_name
            AND array_position(STRENGTH, r.basis) > array_position(STRENGTH, p_basis) THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501', 'error', 'your_user_decides',
          'topic', p_topic, 'workspace', v_name, 'current', ckp._decision(r.iri));
      END IF;
    END LOOP;
  END LOOP;
  RETURN NULL;
END;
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
    -- whoever hears of the new one reads there which one it replaces
    PERFORM ckp._tell_workspaces(v_iri, p_but => CASE WHEN v_iri = v_body->>(C||'replaces')
      THEN ckp._hears_of(v_body) || substring(v_body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/') ELSE '{}' END);
  END LOOP;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._differs(p_project text, p_iri text DEFAULT NULL)
 RETURNS TABLE(here text, there text, workspace text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  WITH mine AS MATERIALIZED (
    SELECT * FROM ckp._claims_of(p_project) c WHERE c.state IN ('settled', 'waiting') AND c.way <> 'person'),
  linked AS (
    SELECT DISTINCT n.name FROM mine m CROSS JOIN LATERAL unnest(m.circle || m.kernel) n(name)
     WHERE n.name <> p_project AND (m.kernel = p_project OR n.name = m.kernel))
  SELECT DISTINCT m.iri, t.iri, t.kernel
    FROM linked l CROSS JOIN LATERAL ckp._claims_of(l.name) t
         JOIN mine m ON m.topic = t.topic AND m.words <> t.words
   WHERE m.held AND t.kernel <> p_project AND t.state IN ('settled', 'waiting') AND t.way <> 'person'
     -- what a kernel asks of everybody there is no difference to how another workspace works
     AND (m.way <> 'kernel' OR l.name = ANY (m.circle)) AND (t.way <> 'kernel' OR p_project = ANY (t.circle))
     AND t.iri IS DISTINCT FROM m.body->>'https://conceptkernel.org/ontology/v3.11/core#replaces'
     AND m.iri IS DISTINCT FROM t.body->>'https://conceptkernel.org/ontology/v3.11/core#replaces'
     AND CASE WHEN p_iri IS NOT NULL THEN m.iri = p_iri AND (t.held OR p_project = ANY (t.circle))
              -- what one of the two has already put to the other is being settled
              ELSE t.held AND NOT (t.state = 'waiting' AND p_project = ANY (t.circle))
                          AND NOT (m.state = 'waiting' AND l.name = ANY (m.circle)) END;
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
                   OR v_for <> d.way
                   OR v_standing <> (COALESCE(d.body->>(C||'workingRule'), 'false') = 'true'))));
  -- 0.5.7: what was said about one project does not make it the person's way everywhere
  IF v_draft.iri IS NOT NULL AND v_draft.words = v_text AND NOT (COALESCE(v_for, v_draft.way) = 'person' AND v_draft.way <> 'person') THEN
    v_quote := COALESCE(v_quote, (SELECT q.quote FROM ckp.quotes q WHERE q.decision = v_draft.id));
    IF array_position(STRENGTH, v_basis) < array_position(STRENGTH, v_draft.basis) THEN v_basis := v_draft.basis; END IF;
  END IF;
  IF v_draft.iri IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('ckp.decision:'||v_draft.topic, 0));
    v_replaces := (SELECT d.iri FROM ckp._claims_of(v_proj) d
                    WHERE d.iri = v_draft.body->>(C||'replaces') AND d.state = 'settled');
    IF NOT p_payload ? 'with' THEN v_with := v_draft.circle; END IF;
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
                              'with', to_jsonb(v_with));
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
      SELECT COALESCE(bool_or(w.role = 'person'), false) INTO v_yes
        FROM jsonb_array_elements(v_a->'approvedBy') a CROSS JOIN LATERAL ckp._voice(a->>'by', v_proj) w;
      PERFORM ckp._move_decision(p_iri, jsonb_build_object(C||'decisionState', 'settled')
        || CASE WHEN v_yes THEN jsonb_build_object(C||'basis', 'user-confirmed') ELSE '{}'::jsonb END);
      PERFORM ckp._takes_over(p_iri);
    END IF;
  END IF;
  PERFORM ckp._tell_workspaces(p_iri, jsonb_build_object('id', v_vid, 'by', regexp_replace(v_voice, '^kernel:', ''),
                                                         'value', p_value, 'reason', p_reason));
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
    SELECT body->>'@id' INTO v_iri FROM ckp.instances WHERE (body->>'@id' = v_id OR id = v_id) AND body->>'type' = C||'Decision';
    IF v_iri IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42704', 'error', 'unknown_decision', 'id', v_id,
        'hint', 'no decision has this id. decision.recall without `id` lists them, and `topic` or `find` narrows it');
    END IF;
    RETURN jsonb_build_object('ok', true, 'kernel', v_proj, 'counts', v_counts, 'more', 0,
      'decisions', jsonb_build_array(ckp._decision(v_iri, v_proj)
        || COALESCE((SELECT y.shown FROM ckp._layers(v_proj) y WHERE y.iri = v_iri), '{}'::jsonb)), 'agreement', ckp._agreement(v_iri));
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
                FROM (SELECT * FROM person ORDER BY nth DESC LIMIT 3) x), '[]'::jsonb),
    'topics', COALESCE((SELECT jsonb_agg(topic ORDER BY nth DESC)
                FROM (SELECT * FROM topics ORDER BY nth DESC LIMIT 60) x), '[]'::jsonb),
    'moreTopics', (SELECT GREATEST(count(*) - 60, 0) FROM topics),
    'concerns', COALESCE((SELECT jsonb_agg(body ORDER BY rank, nth DESC)
                FROM (SELECT * FROM concern ORDER BY rank, nth DESC LIMIT 3) x), '[]'::jsonb),
    'moreConcerns', (SELECT GREATEST(count(*) - 3, 0) FROM concern));
$function$
;

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
