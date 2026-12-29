-- s102_only_the_named_person.sql — ONLY THE PERSON A KERNEL NAMES IS ITS PERSON (0.5.6).
--
-- As on a door with realm logins: a workspace's bot has an account of its own, its token names no
-- person, and people sign in beside it. Until 0.5.5 every one of them counted as the kernel's person.
--
-- Part A: while a kernel names nobody, nobody can speak as its person, whatever its rule is.
-- Part B: its owner names the first person alone, under every rule; from then on only they hand it on.
-- Part C: what a chat and a login are told, so that somebody can act on it.
-- Part D: a kernel nobody owns gets its person inside the database.
--
-- Same method as s97 to s101: every act goes through the function the bridge calls.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s102 (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s102 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
END $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s102 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's102 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's102 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(r->>'id', r->>'proposal_iri') FROM s102 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.v(p_k text, p_value text DEFAULT 'approve', p_reason text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('about', pg_temp.id(p_k), 'value', p_value, 'reason', p_reason)) $$;
CREATE FUNCTION pg_temp.d(p_topic text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', 'About '||p_topic, 'reason', 'r') || p_more $$;
CREATE FUNCTION pg_temp.to_(p_who text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', 'set_kernel_policy', 'detail',
    jsonb_build_object('field', 'owner', 'value', 'urn:ckp:participant:'||p_who)) $$;
CREATE FUNCTION pg_temp.rule(p_rule text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', 'set_kernel_policy', 'detail', jsonb_build_object('field', 'agreement', 'value', p_rule)) $$;
CREATE FUNCTION pg_temp.type(p_kernel text, p_name text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', 'add_class', 'detail', jsonb_build_object('class', 'urn:ckp:'||p_kernel||'/type/'||p_name,
    'properties', jsonb_build_array(jsonb_build_object('path', 'urn:ckp:'||p_kernel||'/type/title')))) $$;
-- what is still missing for the proposal or the decision of an act
CREATE FUNCTION pg_temp.waits(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT ckp._agreement(pg_temp.id(p_k))->'waitingFor' $$;
CREATE FUNCTION pg_temp.person(p_kernel text) RETURNS text LANGUAGE sql AS $$
  SELECT substring(ckp._kernel_person(p_kernel) from 'participant:(.*)$') $$;

-- two people, and one kernel for each rule
INSERT INTO s102 SELECT 'ida', ckp.arrive('ida', 'human', NULL, NULL, NULL);
INSERT INTO s102 SELECT 'jon', ckp.arrive('jon', 'human', NULL, NULL, NULL);
INSERT INTO s102 SELECT 'k'||n, ckp.arrive('bot-'||n, 'bot', NULL, 's102-k'||n, 'x/k'||n) FROM generate_series(1, 5) n;
SELECT pg_temp.act('r2', 'bot-2', 's102-k2', 'kernel.propose_change', pg_temp.rule('bot+bot'));
SELECT pg_temp.act('r3', 'bot-3', 's102-k3', 'kernel.propose_change', pg_temp.rule('bot+human'));
SELECT pg_temp.act('r4', 'bot-4', 's102-k4', 'kernel.propose_change', pg_temp.rule('human'));

-- ── A. nobody is its person ───────────────────────────────────────────────────
SELECT pg_temp.want('A0 five kernels, none names a person', 'r4',
  $$r->>'state' = 'applied' AND (SELECT count(ckp._kernel_person('s102-k'||n)) = 0 FROM generate_series(1, 5) n)$$);
SELECT pg_temp.act('t1', 'bot-1', 's102-k1', 'kernel.propose_change', pg_temp.type('s102-k1', 'Note'));
SELECT pg_temp.want('A1 under bot nothing changes for its own agent', 't1', $$r->>'state' = 'applied'$$);
SELECT pg_temp.act('t2', 'bot-2', 's102-k2', 'kernel.propose_change', pg_temp.type('s102-k2', 'Note'));
SELECT pg_temp.act('t3', 'bot-3', 's102-k3', 'kernel.propose_change', pg_temp.type('s102-k3', 'Note'));
SELECT pg_temp.act('t4', 'bot-4', 's102-k4', 'kernel.propose_change', pg_temp.type('s102-k4', 'Note'));
SELECT pg_temp.want('A2 bot+bot waits for another workspace, as before', 't2',
  $$r->'agreement'->'waitingFor' = '["other-bot"]' AND NOT r->'agreement' ? 'hint'$$);
SELECT pg_temp.want('A3 bot+human waits for a named person', 't3', $$r->'agreement'->'waitingFor' = '["named-person"]'$$);
SELECT pg_temp.want('A4 human as well', 't4', $$r->'agreement'->'waitingFor' = '["named-person"]'$$);
SELECT pg_temp.want('A5 and it says how to name one', 't4',
  $$r->'agreement'->>'hint' LIKE 'kernel s102-k4 names no person yet.%"field":"owner"%'$$);
SELECT pg_temp.act('v2', 'ida', 's102-k2', 'kernel.vote', pg_temp.v('t2'));
SELECT pg_temp.act('v3', 'ida', 's102-k3', 'kernel.vote', pg_temp.v('t3'));
SELECT pg_temp.act('v4', 'ida', 's102-k4', 'kernel.vote', pg_temp.v('t4'));
SELECT pg_temp.want('A6 whoever signs in settles nothing', 'v4',
  $$r->>'state' = 'pending' AND pg_temp.waits('t2') = '["other-bot"]' AND pg_temp.waits('t3') = '["named-person"]'
    AND pg_temp.waits('t4') = '["named-person"]'$$);
SELECT pg_temp.act('p1', 'ida', 's102-k1', 'kernel.propose_change', pg_temp.rule('human'));
SELECT pg_temp.want('A7 nor do they change the rule', 'p1', $$r->>'state' = 'pending' AND ckp._agreement_rule('s102-k1') = 'bot'$$);
SELECT pg_temp.act('n1', 'bot-1', 's102-k1', 'instance.create', '{"type":"urn:ckp:s102-k1/type/Note","title":"a"}');
SELECT pg_temp.act('n2', 'ida', 's102-k1', 'instance.update', jsonb_build_object('id', pg_temp.id('n1'), 'patch', '{"title":"b"}'::jsonb));
SELECT pg_temp.want('A8 nor its records', 'n2', $$r->>'error' = 'not_your_record' AND r->>'kernel' = 's102-k1'$$);
SELECT pg_temp.act('d1', 'ida', 's102-k1', 'decision.record', pg_temp.d('mine'));
SELECT pg_temp.want('A9 nor decide in its name', 'd1', $$r->>'error' = 'not_your_workspace'$$);
SELECT pg_temp.act('d2', 'bot-1', 's102-k1', 'decision.record', pg_temp.d('blue', '{"quote":"blue please"}'));
SELECT pg_temp.act('d3', 'ida', 's102-k1', 'decision.recall', '{"topic":"blue"}');
SELECT pg_temp.want('A10 nor read the words said there', 'd3',
  $$r->'decisions'->0 @> '{"topic":"blue","quoted":true}' AND NOT r->'decisions'->0 ? 'quote'$$);
SELECT pg_temp.act('d4', 'ida', 's102-k1', 'kernel.vote', pg_temp.v('d2', 'reject', 'no'));
SELECT pg_temp.want('A11 nor end what was decided', 'd4', $$r->>'error' = 'decision_not_waiting'$$);
SELECT pg_temp.act('d5', 'ida', 's102-k1', 'instance.retire', jsonb_build_object('id', pg_temp.id('d2'), 'reason', 'not mine'));
SELECT pg_temp.want('A12 nor withdraw it', 'd5', $$r->>'error' = 'governed_record'$$);

-- ── C. what a chat and a login are told while it waits ────────────────────────
SELECT pg_temp.act('q1', 'bot-1', 's102-k1', 'decision.record', pg_temp.d('serious', '{"ask":true}'));
SELECT pg_temp.want('C1 a question for the person waits for a named one', 'q1',
  $$r->'agreement' @> '{"state":"waiting","waitingFor":["named-person"]}' AND r->'agreement' ? 'hint'$$);
SELECT pg_temp.act('q2', 'ida', 's102-k1', 'kernel.vote', pg_temp.v('q1'));
SELECT pg_temp.want('C2 the answer of somebody else is kept, and they are told who they are here', 'q2',
  $$r->>'ok' = 'true' AND r->'decision'->>'state' = 'waiting'
    AND r->'you' @> '{"participant":"urn:ckp:participant:ida","role":"other-person"}'
    AND r->'you'->>'hint' LIKE '%"value":"urn:ckp:participant:ida"%'$$);
SELECT pg_temp.want('C3 the same on a proposal', 'v4',
  $$r->'you'->>'participant' = 'urn:ckp:participant:ida' AND r->'you'->>'hint' LIKE '%kernel s102-k4 names no person yet%'$$);
SELECT pg_temp.act('q3', 'bot-1', 's102-k1', 'authority.mine', '{}');
SELECT pg_temp.want('C4 a new chat reads that it waits, and that nobody is named', 'q3',
  $$r->'memory'->'needsYou'->0->>'topic' = 'serious' AND r->'kernel'->>'owner' = 'urn:ckp:participant:bot-1'
    AND r->'kernel'->>'person' IS NULL$$);
SELECT pg_temp.act('q4', 'bot-2', 's102-k2', 'instance.retire', '{"id":"urn:ckp:s102-k2/kernel","reason":"done"}');
SELECT pg_temp.want('C5 retiring says it too', 'q4', $$r->>'error' = 'governed_record' AND r->>'hint' LIKE '%names no person yet%'$$);
SELECT pg_temp.act('c1', 'bot-1', 's102-k1', 'decision.record', pg_temp.d('both', '{"with":["s102-k2"]}'));
SELECT pg_temp.act('c2', 'bot-2', 's102-k2', 'kernel.vote', pg_temp.v('c1', 'reject', 'not so'));
SELECT pg_temp.want('C6 a no between workspaces waits for that one, or for a named person', 'c2',
  $$r->'agreement' @> '{"state":"contested","waitingFor":["workspace:s102-k2","named-person"]}' AND NOT r ? 'you'$$);

-- ── B. the first person ───────────────────────────────────────────────────────
SELECT pg_temp.act('f0', 'ida', 's102-k5', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.want('B1 they can ask for it, and it waits for the owner alone', 'f0',
  $$r->'agreement'->'waitingFor' = '["owner"]' AND pg_temp.person('s102-k5') IS NULL$$);
SELECT pg_temp.act('f0a', 'bot-1', 's102-k5', 'kernel.vote', pg_temp.v('f0'));
SELECT pg_temp.want('B2 another workspace''s yes does not replace that', 'f0a',
  $$pg_temp.waits('f0') = '["owner"]' AND pg_temp.person('s102-k5') IS NULL$$);
SELECT pg_temp.act('f0b', 'bot-5', 's102-k5', 'kernel.vote', pg_temp.v('f0', 'reject'));
SELECT pg_temp.want('B3 the owner''s no ends it', 'f0b', $$r->>'state' = 'rejected' AND pg_temp.person('s102-k5') IS NULL$$);
SELECT pg_temp.act('f1', 'bot-1', 's102-k1', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.act('f2', 'bot-2', 's102-k2', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.act('f3', 'bot-3', 's102-k3', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.act('f4', 'bot-4', 's102-k4', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.want('B4 the owner names them alone, under each of the four rules', 'f4',
  $$(SELECT bool_and(s.r->>'state' = 'applied' AND pg_temp.person('s102-k'||n) = 'ida') FROM generate_series(1, 4) n JOIN s102 s ON s.k = 'f'||n)
    AND (SELECT string_agg(ckp._agreement_rule('s102-k'||n), ' ' ORDER BY n) = 'bot bot+bot bot+human human' FROM generate_series(1, 4) n)$$);
SELECT pg_temp.want('B5 what they said before counts now', 'f4',
  $$ckp._agreement(pg_temp.id('t4'))->>'state' = 'settled' AND ckp._agreement(pg_temp.id('t3'))->>'state' = 'settled'
    AND ckp._agreement(pg_temp.id('q1'))->>'state' = 'settled'$$);
SELECT pg_temp.act('g1', 'bot-4', 's102-k4', 'kernel.apply', jsonb_build_object('about', pg_temp.id('t4')));
SELECT pg_temp.want('B6 and is enacted when somebody asks', 'g1', $$r->>'ok' = 'true' AND r->>'state' = 'applied'$$);
SELECT pg_temp.act('g2', 'bot-4', 's102-k4', 'kernel.propose_change', pg_temp.to_('jon'));
SELECT pg_temp.want('B7 the agent cannot replace them', 'g2',
  $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.person('s102-k4') = 'ida'$$);
SELECT pg_temp.act('g3', 'jon', 's102-k4', 'kernel.vote', pg_temp.v('g2'));
SELECT pg_temp.want('B8 nor whoever would come next, who is told that somebody else is named', 'g3',
  $$pg_temp.waits('g2') = '["person"]' AND r->'you'->>'hint' LIKE '%Only the person kernel s102-k4 names%'
    AND r->'you'->>'hint' NOT LIKE '%ida%'$$);
SELECT pg_temp.act('g4', 'jon', 's102-k1', 'instance.update', jsonb_build_object('id', pg_temp.id('n1'), 'patch', '{"title":"c"}'::jsonb));
SELECT pg_temp.want('B9 nor may they touch its records', 'g4', $$r->>'error' = 'not_your_record'$$);
SELECT pg_temp.act('g5', 'ida', 's102-k1', 'instance.update', jsonb_build_object('id', pg_temp.id('n1'), 'patch', '{"title":"c"}'::jsonb));
SELECT pg_temp.want('B10 the named person may', 'g5', $$r->>'ok' = 'true'$$);
SELECT pg_temp.act('g6', 'ida', 's102-k4', 'kernel.vote', pg_temp.v('g2'));
SELECT pg_temp.want('B11 and hands the kernel on', 'g6',
  $$r->>'state' = 'applied' AND pg_temp.person('s102-k4') = 'jon' AND NOT r ? 'you'$$);
SELECT pg_temp.act('g7', 'bot-4', 's102-k4', 'kernel.propose_change', pg_temp.type('s102-k4', 'Later'));
SELECT pg_temp.want('B12 their agent still speaks for the workspace, and the rule now finds a person', 'g7',
  $$r->'agreement'->'waitingFor' = '["person"]' AND NOT r->'agreement' ? 'hint'
    AND (SELECT w.role = 'own-bot' FROM ckp._voice('urn:ckp:participant:bot-4', 's102-k4') w)$$);

-- ── D. nobody owns it ─────────────────────────────────────────────────────────
-- as made by an old version: the project names no owner
UPDATE ckp.instances SET body = body - 'https://conceptkernel.org/ontology/v3.11/core#ownedBy'
 WHERE body->>'@id' = 'urn:ckp:project:s102-k5';
SELECT pg_temp.act('o1', 'bot-5', 's102-k5', 'kernel.propose_change', pg_temp.to_('ida'));
SELECT pg_temp.want('D1 nobody at the door can name its person, and the reply says where it is done', 'o1',
  $$r->>'ok' = 'false' AND r->>'error' = 'not_owner' AND r->>'hint' LIKE '%inside the database%'$$);
SELECT set_config('ckp.requester', 'svc:operator', false), set_config('ckp.project', 's102-k5', false);
INSERT INTO s102 SELECT 'o2', ckp._set_owner('s102-k5', 'urn:ckp:participant:ida');
SELECT pg_temp.want('D2 there it works', 'o2', $$r->>'ok' = 'true' AND pg_temp.person('s102-k5') = 'ida'$$);
\echo s102_only_the_named_person: PASS
