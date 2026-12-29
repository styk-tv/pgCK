-- pgck 0.5.3 -> 0.5.4
--
-- Workspaces settle things together: a decision can name others with `with`, and is in force
-- when each of them has agreed.
--
-- A person's words leave the record and are given only to the workspace they were said in.
-- ckp.boot() moves the ones that are there. It also loads the law this version needs; until
-- then decision.record answers law_without_decisions.

DROP FUNCTION IF EXISTS ckp._cast_vote(text, text);
DROP FUNCTION IF EXISTS ckp._decision(text);
DROP FUNCTION IF EXISTS ckp._answer_decision(text, text);

-- 0.5.4 — what a person said, kept apart from the decision it stands behind. No record,
-- graph or event has the words, so none can give them away.
CREATE TABLE IF NOT EXISTS ckp.quotes (
  decision text PRIMARY KEY,
  quote    text NOT NULL,
  sig      text NOT NULL
);
-- 0.5.4 — the decisions that name a workspace.
CREATE INDEX IF NOT EXISTS instances_shared_idx ON ckp.instances
  USING gin ((body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith'))
  WHERE body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision';

INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('type_required',            '22004', 'send `type`: the full IRI of the class'),
  ('ttl_required',             '22004', 'send `ttl`: the Turtle text to load'),
  ('id_required',              '22004', 'send `id`: the record to change, by its id or its @id'),
  ('reason_required',          '22004', 'send `reason`: why. It is stored with the act, and others read it'),
  ('missing_param',            '22004', 'the verb needs this parameter'),
  ('edge_type_required',       '22004', 'send `type`: the class of the link this kernel declares'),
  ('message_type_required',    '22004', 'send `type`: the class of the message this kernel declares'),
  ('project required',                     '22004', 'send `project`: the name of the workspace'),
  ('kernel name required',                 '22004', 'send `name`: the name of the kernel'),
  ('kernel and title required',            '22004', 'send `kernel` and `task.title`'),
  ('source, predicate, target required',   '22004', 'send `source`, `predicate` and `target`: which record is linked, how, and to what'),
  ('from, to, body required',              '22004', 'send `from`, `to` and `body`'),
  ('invalid_vote_value',       '22023', 'send `value`: approve or reject'),
  ('invalid_requires_quorum',  '22023', '`requires_quorum` is a whole number of 1 or more, and at least what this project asks for'),
  ('invalid_term',             '22023', 'send `term`: the text to look for, at least one character'),
  ('invalid_type',             '22023', '`type` is the full IRI of a class'),
  ('invalid_operator',         '22023', 'the `op` of a filter is one of the names in `allowed`'),
  ('invalid_filter_key',       '22023', 'the `key` of a filter is a property name or a full IRI'),
  ('invalid_numeric_value',    '22023', 'this comparison needs a number in `value`'),
  ('invalid_from',             '22023', '`from` names the record to start at, by its id or its @id'),
  ('invalid_patch',            '22023', 'send `patch`: an object with the properties to change'),
  ('invalid_param',            '22023', 'this parameter has a form the verb does not accept'),
  ('invalid_trigger',          '22023', '`trigger` is one of batch, on_seal, governance-manual'),
  ('invalid_profile',          '22023', '`profile` is one of rdfs, owl-rl'),
  ('invalid_to_state',         '22023', 'send `to_state`: the name of the next state'),
  ('type_is_a_curie',          '22023', 'write the type as a full IRI. Prefixes are not expanded here'),
  ('type_must_be_iri',         '22023', '`type` is the full IRI of the class, as the kernel declares it'),
  ('detail_projects_nothing',  '22023', '`detail` lacks what this operation changes, so nothing would happen'),
  ('no self-loops (v3.7 Edge rule)', '22023', '`source` and `target` are the same record'),
  ('unknown_instance',         '42704', 'no record has this id. Use the id or the @id a reply gave you'),
  ('unknown_affordance',       '42704', 'this kernel has no such verb. authority.mine names the kernel you speak to'),
  ('unknown_derived_affordance','42704', 'no calculated verb of this name is registered here. One is added with kernel.propose_change {op: add_affordance}'),
  ('unknown_query_affordance', '42704', 'no query verb of this name is registered here. One is added with kernel.propose_change {op: add_affordance}'),
  ('undeclared_predicate',     '42704', 'this kernel declares no such link. Use one it declares, or add it with kernel.propose_change {op: add_property}'),
  ('undeclared_filter_key',    '42704', 'the type has no such property. Use one it declares'),
  ('undeclared_patch_key',     '42704', 'the type has no such property. Use one it declares, or add it with kernel.propose_change {op: add_property}'),
  ('unresolved_shape',         '42704', 'the kernel''s law does not say what this type may contain. surface.declared shows what it says'),
  ('type_not_readable_here',   '42704', 'this kernel does not know the type. Ask the kernel that declares it, or adopt its module'),
  ('no_plan',                  '42704', 'the verb is declared but nothing is registered to run for it'),
  ('instance not found',       '42704', 'no record has this id'),
  ('proposal_not_pending',     '55000', 'this proposal is no longer open. Make a new one'),
  ('already_retired',          '55000', 'this record was retired before, for the reason shown in `reason`'),
  ('quorum_not_met',           '55000', 'more parties have to approve before it can take effect'),
  ('invalid_transition',       '55000', 'the type does not allow this change of state. surface.declared shows which ones it does'),
  ('snapshot_not_granted',     '42501', 'a full copy needs the snapshot grant. The operator gives it'),
  ('fence_violation',          '42501', 'the text changes terms only the core law may define. Remove the ones in `forbidden_predicates`'),
  ('shape_violation',          '23514', 'the content does not fit what the law asks of this type'),
  ('parse_error',              '42601', 'the text is not valid Turtle'),
  ('governance_plane_unavailable','55000', 'this verb needs the governance part of the door, which is not installed here'),
  ('unknown_workspace',          '42704', 'this door has no other workspace of that name. Use the name it connects with'),
  ('too_many_workspaces',        '22023', 'one decision is shared with at most eight workspaces'),
  ('your_user_decides',          '42501', 'your user stood behind what your workspace holds on this topic, in the reply''s `current`. Ask them: only their word replaces it'),
  ('type_not_admitted',          '42704', 'this kernel does not know the type. surface.declared lists what it knows. Adopt the module that has it, or add it with kernel.propose_change {op: add_class}'),
  ('unknown_decision',           '42704', '`replaces` names a decision in force in this workspace, by its id. decision.recall lists them'),
  ('law_without_decisions',      '55000', 'the loaded law is older than this version of the door. The operator runs CALL ckp.boot() once')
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

CREATE OR REPLACE FUNCTION ckp._dispatch_safe(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_out jsonb;
BEGIN
  v_out := ckp.dispatch(p_verb, p_payload);
  RETURN v_out;
EXCEPTION
  WHEN OTHERS THEN
    -- The refusal is the RESULT. Carry the clause the gate named, plus SQLSTATE
    -- so a caller can tell a shape refusal from a transport fault, and keep the
    -- verb so a Trace-Id correlation still resolves. Never re-raise: re-raising
    -- is what killed the worker.
    --
    -- 0.4.71 — RESET THE ENGINE'S TERM CACHE after the aborted subtransaction.
    -- Any term FIRST-interned inside the abort is poisoned: it stores but SHACL
    -- cannot see it, so a caller's RETRY reusing the same fresh IRIs refuses
    -- with "MinCount not satisfied" on a field its body demonstrably carries.
    -- Measured three times on this wave (s56's flake class, s64's build, and
    -- pgck's own reconciliation seal taking three attempts); the suites carry
    -- per-file resets, but door callers had no protection until here — the
    -- catch block is the one place that KNOWS an abort just happened. Guarded:
    -- engines without the remedy skip silently, and a reset failure must never
    -- eat the refusal we owe the caller.
    BEGIN
      IF to_regprocedure('pgrdf.shmem_reset()') IS NOT NULL THEN
        PERFORM pgrdf.shmem_reset();
      END IF;
    EXCEPTION WHEN OTHERS THEN NULL;
    END;
    RETURN jsonb_build_object(
      'ok',      false,
      'refused', true,
      'verb',    p_verb,
      'sqlstate', SQLSTATE,
      'error',   SQLERRM
    ) || jsonb_strip_nulls(jsonb_build_object('hint', ckp._raised_hint(SQLERRM)));
END;
$function$;

CREATE OR REPLACE FUNCTION ckp._refusal_names(p_res jsonb, p_hint text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT string_agg(n.name||': '||n.val, '; ' ORDER BY n.ord) FROM (
    SELECT f.name, f.ord, CASE jsonb_typeof(p_res->f.name)
             WHEN 'array' THEN (SELECT string_agg(x.e, ', ' ORDER BY x.o)
                                         || CASE WHEN count(*) < jsonb_array_length(p_res->f.name)
                                                 THEN format(' and %s more', jsonb_array_length(p_res->f.name) - count(*)) ELSE '' END
                                  FROM jsonb_array_elements_text(p_res->f.name) WITH ORDINALITY x(e, o) WHERE x.o <= 40)
             ELSE p_res->>f.name END AS val
      FROM unnest(ARRAY['key', 'param', 'predicate', 'type', 'verb', 'op', 'value', 'term', 'state', 'to_state', 'from',
                        'to', 'trigger', 'profile', 'topic', 'workspace', 'with', 'kernel', 'module', 'about', 'replaces',
                        'id', 'field', 'floor', 'approvals', 'quorum', 'forbidden_predicates', 'allowed', 'declared',
                        'detail']) WITH ORDINALITY f(name, ord)
     WHERE jsonb_typeof(p_res->f.name) IN ('string', 'number', 'array')
    UNION ALL
    SELECT 'violations', 99, ckp._report_summary(jsonb_build_object('results', p_res->'violations'))
     WHERE jsonb_typeof(p_res->'violations') = 'array') n
   WHERE NULLIF(n.val, '') IS NOT NULL AND position(n.val IN COALESCE(p_hint, '')) = 0;
$function$
;

CREATE OR REPLACE FUNCTION ckp._raised_hint(p_error text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_hint text;
  v_what text := substring(p_error from 'fails the composed shape gate: (.*)$');
BEGIN
  SELECT teaches INTO v_hint FROM ckp.refusal_registry
   WHERE code = CASE WHEN v_what IS NOT NULL THEN 'shape_violation'
                     WHEN p_error LIKE 'ckp.seal: type % is not admitted%' THEN 'type_not_admitted'
                     ELSE substring(p_error from '^ckp[.]seal: ([a-z_]+) —') END;
  BEGIN
    v_what := ckp._report_summary(jsonb_build_object('results', v_what::jsonb));
  EXCEPTION WHEN OTHERS THEN
    NULL;   -- already in words
  END;
  RETURN NULLIF(concat_ws(' — ', v_hint, v_what), '');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._refusal_envelope(p_res jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
  r       ckp.refusal_registry%ROWTYPE;
  v_hint  text;
BEGIN
  IF p_res IS NULL
     OR p_res->>'ok' IS DISTINCT FROM 'false'
     OR COALESCE((p_res->>'delegate')::boolean, false) THEN
    RETURN p_res;
  END IF;
  SELECT * INTO r FROM ckp.refusal_registry WHERE code = p_res->>'error';
  IF NOT FOUND THEN
    v_hint := ckp._raised_hint(p_res->>'error');
    -- fault-shaped: not in the closed set, stays unflagged
    IF v_hint IS NULL THEN RETURN p_res; END IF;
    RETURN jsonb_build_object('hint', v_hint) || p_res || '{"refused": true}';
  END IF;
  v_hint := COALESCE(p_res->>'hint', r.teaches);
  RETURN p_res || jsonb_build_object('refused', true,
             'sqlstate', COALESCE(p_res->>'sqlstate', r.sqlstate),
             'hint', concat_ws(' — ', v_hint, ckp._refusal_names(p_res, v_hint)));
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
  END IF;
  IF v_rule IS NULL THEN RETURN NULL; END IF;

  WITH latest AS (
    SELECT DISTINCT ON (w.voice) w.voice, w.role, i.yes, i.by, i.reason
      FROM ckp._said(p_about) i
      CROSS JOIN LATERAL ckp._voice(i.by, v_project) w
     ORDER BY w.voice, i.ts DESC, i.id DESC)
  SELECT COALESCE(jsonb_agg(jsonb_build_object('voice', voice, 'by', by) ORDER BY voice) FILTER (WHERE yes), '[]'::jsonb),
         COALESCE(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('voice', voice, 'by', by, 'reason', reason)) ORDER BY voice)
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

CREATE OR REPLACE FUNCTION ckp._cast_vote(p_about text, p_value text, p_reason text DEFAULT NULL)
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
    C||'reason',    p_reason)));
  RETURN v_vid;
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
     SELECT ?b WHERE { GRAPH <urn:ckp:core> { ckp:DecisionShape sh:property ?b . ?b sh:path ckp:sharedWith } } LIMIT 1'));
EXCEPTION WHEN OTHERS THEN
  RETURN false;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._said(p_about text)
 RETURNS TABLE(by text, yes boolean, reason text, ts timestamp with time zone, id text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>(C||'createdBy'), i.body->>(C||'voteValue') = 'approve', i.body->>(C||'reason'), i.ts_created, i.id
    FROM ckp.instances i, (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
   WHERE i.body->>'type' = C||'Vote' AND i.body->>(C||'about') = p_about
  UNION ALL
  SELECT i.body->>(C||'createdBy'), true, NULL, i.ts_created, i.id
    FROM ckp.instances i, (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS C) k
   WHERE i.body->>'type' = C||'Decision' AND i.body->>'@id' = p_about;
$function$
;

CREATE OR REPLACE FUNCTION ckp._circle(p_body jsonb)
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(array_agg(substring(x.iri from '^urn:ckp:([a-z0-9-]+)/kernel$') ORDER BY x.n), ARRAY[]::text[])
    FROM jsonb_array_elements_text(CASE
           jsonb_typeof(p_body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith')
           WHEN 'array'  THEN p_body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith'
           WHEN 'string' THEN jsonb_build_array(p_body->'https://conceptkernel.org/ontology/v3.11/core#sharedWith')
           ELSE '[]'::jsonb END) WITH ORDINALITY x(iri, n);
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
           ORDER BY w.voice, s.ts DESC, s.id DESC) l;
$function$
;

CREATE OR REPLACE FUNCTION ckp._claims_of(p_project text)
 RETURNS TABLE(iri text, id text, ts timestamp with time zone, state text, topic text, words text,
               basis text, kernel text, circle text[], held boolean, body jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT i.body->>'@id', i.id, i.ts_created, i.body->>(C||'decisionState'), i.body->>(C||'topic'),
         i.body->>'http://www.w3.org/2000/01/rdf-schema#label', i.body->>(C||'basis'), o.kernel, ckp._circle(i.body),
         i.body->>(C||'decisionState') = 'settled' OR (o.kernel = p_project AND i.body->>(C||'decisionState') = 'waiting'),
         i.body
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

CREATE OR REPLACE FUNCTION ckp._workspace_exists(p_name text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT EXISTS (SELECT 1 FROM ckp.instances
                  WHERE body->>'@id' = 'urn:ckp:'||p_name||'/kernel'
                    AND body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel');
$function$
;

CREATE OR REPLACE FUNCTION ckp._quote_sig(p_id text, p_quote text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT encode(hmac(p_id||chr(10)||p_quote, COALESCE(NULLIF(current_setting('ckp.identity_key', true), ''),
                       (SELECT v FROM ckp.config WHERE k = 'identity_key')), 'sha256'), 'hex');
$function$
;

CREATE OR REPLACE FUNCTION ckp._keep_quote(p_id text, p_quote text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.quotes (decision, quote, sig)
  SELECT p_id, p_quote, ckp._quote_sig(p_id, p_quote) WHERE p_quote IS NOT NULL
  ON CONFLICT (decision) DO UPDATE SET quote = EXCLUDED.quote, sig = EXCLUDED.sig;
$function$
;

CREATE OR REPLACE FUNCTION ckp._reads_quotes(p_project text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  SELECT COALESCE((SELECT w.role IN ('own-bot', 'person') FROM ckp._voice(ckp._me(), p_project) w), false);
$function$
;

CREATE OR REPLACE FUNCTION ckp._quotes_apart()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C       text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj  text := current_setting('ckp.project', true);
  v_req   text := current_setting('ckp.requester', true);
  v_graph text;
  v_n     int  := 0;
  r       record;
BEGIN
  FOR r IN SELECT id, body FROM ckp.instances
            WHERE body->>'type' = C||'Decision' AND body ? (C||'quote') ORDER BY ts_created, id LOOP
    PERFORM ckp._keep_quote(r.id, r.body->>(C||'quote'));
    PERFORM set_config('ckp.requester', 'svc:pgck', true), set_config('ckp.governed_act', 'on', true),
            set_config('ckp.project', substring(r.body->>(C||'producedBy') from '^urn:ckp:([a-z0-9-]+)/'), true);
    PERFORM ckp.seal(r.id, (r.body - (C||'quote')) || jsonb_build_object(C||'quoted', true));
    v_n := v_n + 1;
  END LOOP;
  PERFORM set_config('ckp.requester', COALESCE(v_req, ''), true), set_config('ckp.governed_act', '', true),
          set_config('ckp.project', COALESCE(v_proj, ''), true);
  FOR v_graph IN SELECT DISTINCT j->>'g' FROM pgrdf.sparql(
                   format('SELECT ?g WHERE { GRAPH ?g { ?s <%squote> ?o } }', C)) j LOOP
    PERFORM pgrdf.sparql(format('DELETE WHERE { GRAPH <%s> { ?s <%squote> ?o } }', v_graph, C));
  END LOOP;
  UPDATE ckp.outbox SET payload = convert_to((convert_from(payload, 'UTF8')::jsonb - (C||'quote'))::text, 'UTF8')
   WHERE subject LIKE 'event.kernel.%.Decision.sealed' AND convert_from(payload, 'UTF8')::jsonb ? (C||'quote');
  RETURN v_n;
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

CREATE OR REPLACE FUNCTION ckp._tell_workspaces(p_iri text, p_vote jsonb DEFAULT NULL)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
  INSERT INTO ckp.outbox (ledger_seq, subject, payload, headers)
  SELECT l.seq, format('event.kernel.%s.claim', t.workspace),
         convert_to(jsonb_strip_nulls(jsonb_build_object(
           'id', p_iri, 'from', d.kernel, 'topic', d.body->>(C||'topic'), 'state', d.body->>(C||'decisionState'),
           'decision', d.body->>'http://www.w3.org/2000/01/rdf-schema#label', 'vote', p_vote))::text, 'UTF8'),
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
              WHERE c.topic = p_topic AND c.iri <> ALL (p_except) AND c.state IN ('settled', 'waiting') LOOP
      IF (r.state = 'settled' AND cardinality(r.circle) > 0)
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
  LOOP
    PERFORM ckp._move_decision(v_iri, jsonb_build_object(C||'decisionState', 'replaced'));
    PERFORM ckp._tell_workspaces(v_iri);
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
    SELECT * FROM ckp._claims_of(p_project) c WHERE c.state IN ('settled', 'waiting')),
  linked AS (
    SELECT DISTINCT n.name FROM mine m CROSS JOIN LATERAL unnest(m.circle || m.kernel) n(name)
     WHERE n.name <> p_project AND (m.kernel = p_project OR n.name = m.kernel))
  SELECT DISTINCT m.iri, t.iri, t.kernel
    FROM linked l CROSS JOIN LATERAL ckp._claims_of(l.name) t
         JOIN mine m ON m.topic = t.topic AND m.words <> t.words
   WHERE m.held AND t.kernel <> p_project AND t.state IN ('settled', 'waiting')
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
  v_current  text;
  v_voice    text;
  v_role     text;
  v_rule     text;
  v_basis    text;
  v_ask      boolean := lower(COALESCE(p_payload->>'ask', '')) = 'true';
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

  -- The same words again are not a conflict. From the same voice it is a repeat, usually
  -- because a reply was lost. From another voice it is that voice agreeing.
  SELECT * INTO v_same FROM ckp._claims_of(v_proj) d
   WHERE d.topic = v_topic AND d.state IN ('settled', 'waiting') AND d.words = v_text
   ORDER BY d.state DESC, d.kernel = v_proj DESC, d.ts DESC LIMIT 1;
  IF v_same.iri IS NOT NULL THEN
    IF v_same.kernel = v_proj AND v_same.state = 'settled' AND NOT v_with <@ v_same.circle THEN
      -- the same words, now with others: a new decision takes over, and whoever stood behind
      -- these words still does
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
      v_res := ckp._answer_decision(v_same.iri, 'approve', NULL);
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
   WHERE d.topic = v_topic AND d.iri IS DISTINCT FROM v_old.iri
     AND (d.held OR (d.state = 'waiting' AND ckp._answer_of(d.iri, v_proj)))
   ORDER BY d.state DESC, d.ts DESC LIMIT 1;   -- a waiting one first: that is the open question
  IF v_current IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000', 'error', 'topic_decided',
      'topic', v_topic, 'current', ckp._decision(v_current), 'agreement', ckp._agreement(v_current));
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
    v_res := ckp._cannot_agree(v_with, v_topic, v_basis, ARRAY[COALESCE(v_old.iri, '')]);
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
    C||'threadId',   NULLIF(btrim(p_payload->>'thread'), ''),
    C||'threadName', NULLIF(btrim(p_payload->>'threadName'), ''),
    C||'threadTool', NULLIF(btrim(p_payload->>'tool'), ''))));
  PERFORM set_config('ckp.governed_act', '', true);
  PERFORM ckp._keep_quote(v_id, v_quote);
  IF v_settled THEN PERFORM ckp._takes_over(v_iri); END IF;
  PERFORM ckp._tell_workspaces(v_iri);
  RETURN jsonb_build_object('ok', true, 'id', v_iri, 'decision', ckp._decision(v_iri), 'agreement', ckp._agreement(v_iri))
      || COALESCE((SELECT jsonb_build_object('differs', jsonb_agg(jsonb_build_object('from', x.workspace, 'id', t.d->>'id',
                     'topic', t.d->>'topic', 'decision', t.d->>'decision', 'state', t.d->>'state') ORDER BY t.d->>'id' DESC))
                     FROM ckp._differs(v_proj, v_iri) x CROSS JOIN LATERAL (SELECT ckp._decision(x.there) AS d) t
                    HAVING count(*) > 0), '{}'::jsonb);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp._answer_decision(p_iri text, p_value text, p_reason text)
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
    IF v_a IS NOT NULL THEN RETURN v_a; END IF;
  END IF;

  v_vid := ckp._cast_vote(p_iri, p_value, p_reason);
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
    SELECT d.iri, d.ts, d.id FROM ckp._claims_of(v_proj) d
     WHERE d.state = ANY (CASE WHEN v_state = 'all' THEN STATES
             WHEN v_state IS NULL THEN ARRAY['waiting', 'settled'] ELSE ARRAY[v_state] END)
       AND (v_topic IS NULL OR d.topic = v_topic)
       AND (v_words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(v_words) w WHERE position(w IN lower(concat_ws(' ',
             d.topic, d.words, d.body->>(C||'reason'),
             CASE WHEN (SELECT r.ok FROM reads r WHERE r.kernel = d.kernel)
                  THEN COALESCE((SELECT q.quote FROM ckp.quotes q WHERE q.decision = d.id), d.body->>(C||'quote')) END))) = 0))),
  page AS (SELECT * FROM hit ORDER BY ts DESC, id DESC LIMIT v_limit)
  SELECT (SELECT count(*) FROM hit),
         COALESCE(jsonb_agg(ckp._decision(iri, v_proj) ORDER BY ts DESC, id DESC), '[]'::jsonb)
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
              THEN 'a decision is withdrawn by the workspace that made it or by its person, and one the person confirmed only by them. A workspace it is shared with records another one that replaces it'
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
  -- so, absent when it does not, and unchanged.
  IF v_body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Decision' AND (
       EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = p_instance_id)
         <> COALESCE((v_body->>'https://conceptkernel.org/ontology/v3.11/core#quoted')::boolean, false)
       OR EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = p_instance_id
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
    RETURN ckp._answer_decision(v_about, v_value, v_reason);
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
  v_vid := ckp._cast_vote(v_about, v_value, v_reason);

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
