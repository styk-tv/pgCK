-- s98_workspace_memory.sql — A WORKSPACE REMEMBERS WHAT WAS DECIDED (0.5.3).
--
-- Part A: a decision is recorded, recalled by another chat, and unique per topic.
-- Part B: how it was agreed comes from the verified connection, never from the message.
-- Part C: a decision follows the kernel's rule, and nothing weaker replaces what is stronger.
-- Part D: nothing goes round the verbs.
-- Part E: the faults found on the first real door: a new kernel reads as healthy and as
-- just created, an adoption takes effect at once, the envelope is not stored.
--
-- Same method as s97: every act goes through the function the bridge calls, one per statement.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s98 (k text PRIMARY KEY, r jsonb);

CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s98 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
END $$;

CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'because of '||p_topic) || p_more $$;

CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s98 WHERE k = p_k $$;

-- the state a decision has now
CREATE FUNCTION pg_temp.now_(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT d->>'state'||'/'||(d->>'basis') FROM (SELECT ckp._decision(pg_temp.id(p_k)) AS d) x $$;

CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s98 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's98 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's98 PASS (%)', p_step;
END $$;

INSERT INTO s98 SELECT 'ann', ckp.arrive('local-ann', 'human', NULL, NULL, NULL);
INSERT INTO s98 SELECT 'one', ckp.arrive('local-ann-s98-one_claude', 'bot', 'local-ann', 's98-one', 'x/s98-one');
INSERT INTO s98 SELECT 'one2', ckp.arrive('local-ann-s98-one_codex', 'bot', 'local-ann', 's98-one', 'x/s98-one');
INSERT INTO s98 SELECT 'two', ckp.arrive('local-ann-s98-two_claude', 'bot', 'local-ann', 's98-two', 'x/s98-two');
INSERT INTO s98 SELECT 'bob', ckp.arrive('local-bob', 'human', NULL, NULL, NULL);

-- ── A. remembering ────────────────────────────────────────────────────────────
SELECT pg_temp.act('own', 'local-ann-s98-one_claude', 's98-one', 'decision.record',
  pg_temp.d('sequence-owner', 'Keep ck_substrate as sequence owner', '{"thread":"t-1","threadName":"schema","tool":"claude"}'));
SELECT pg_temp.want('A1 recorded and in force in one call', 'own',
  $$r->>'ok' = 'true' AND r->'decision' @> '{"state":"settled","basis":"self-agreed","by":"kernel:s98-one","thread":"t-1","threadName":"schema","tool":"claude"}'
    AND r->'agreement'->>'state' = 'settled'$$);
SELECT pg_temp.act('a2', 'local-ann-s98-one_codex', 's98-one', 'decision.recall', '{}');
SELECT pg_temp.want('A2 another tool of the same repo recalls it, reason and all', 'a2',
  $$r->'counts' = '{"settled":1,"waiting":0}' AND r->'decisions'->0 @> '{"topic":"sequence-owner","reason":"because of sequence-owner","threadName":"schema"}' AND r->>'more' = '0'$$);
SELECT pg_temp.act('a3', 'local-ann-s98-one_codex', 's98-one', 'decision.record', pg_temp.d('sequence-owner', 'Use postgres instead'));
SELECT pg_temp.want('A3 a second decision on the topic is refused and shows the first', 'a3',
  $$r->>'error' = 'topic_decided' AND r->>'sqlstate' = '55000' AND r->'current'->>'id' = pg_temp.id('own')$$);
SELECT pg_temp.act('a4', 'local-ann-s98-one_codex', 's98-one', 'decision.record',
  pg_temp.d('sequence-owner', 'Use a dedicated role') || jsonb_build_object('replaces', pg_temp.id('own')));
SELECT pg_temp.want('A4 naming it replaces it', 'a4', $$r->'decision'->>'state' = 'settled' AND pg_temp.now_('own') = 'replaced/self-agreed'$$);
SELECT pg_temp.act('mig', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('migration-order', 'Ship the migration before the client'));
SELECT pg_temp.act('a5', 'local-ann-s98-one_claude', 's98-one', 'decision.recall', '{"find":"client MIGRATION"}');
SELECT pg_temp.want('A5 found by words, in any order', 'a5', $$jsonb_array_length(r->'decisions') = 1 AND r->'decisions'->0->>'id' = pg_temp.id('mig')$$);
SELECT pg_temp.act('a6', 'local-ann-s98-one_claude', 's98-one', 'decision.recall', '{"limit":1}');
SELECT pg_temp.want('A6 newest first, and it says how many more', 'a6', $$r->'decisions'->0->>'id' = pg_temp.id('mig') AND r->>'more' = '1'$$);
SELECT pg_temp.act('a7', 'local-ann-s98-one_claude', 's98-one', 'decision.recall', '{"state":"replaced","topic":"sequence-owner"}');
SELECT pg_temp.want('A7 history on request', 'a7', $$jsonb_array_length(r->'decisions') = 1 AND r->'decisions'->0->>'id' = pg_temp.id('own')$$);
SELECT pg_temp.act('a8', 'local-ann-s98-two_claude', 's98-one', 'decision.recall', '{}');
SELECT pg_temp.want('A8 another workspace may read', 'a8', $$jsonb_array_length(r->'decisions') = 2$$);
SELECT pg_temp.act('a9', 'local-ann-s98-two_claude', 's98-one', 'decision.record', pg_temp.d('intruding', 'x'));
SELECT pg_temp.want('A9 and may not record', 'a9', $$r->>'error' = 'not_your_workspace' AND r->>'sqlstate' = '42501'$$);
SELECT pg_temp.act('a10', 'local-ann-s98-two_claude', 's98-two', 'decision.recall', '{}');
SELECT pg_temp.want('A10 its own memory is its own', 'a10', $$r->'counts' = '{"settled":0,"waiting":0}' AND r->'decisions' = '[]'$$);
SELECT pg_temp.act('a11', 'local-ann-s98-one_claude', 's98-one', 'decision.record', '{"topic":"No Good","decision":"x","reason":"y"}');
SELECT pg_temp.want('A11 a topic is a short name', 'a11', $$r->>'error' = 'invalid_topic'$$);
SELECT pg_temp.act('a12', 'local-ann-s98-one_claude', 's98-one', 'decision.record', '{"topic":"no-reason","decision":"x","reason":"  "}');
SELECT pg_temp.want('A12 a reason is required', 'a12', $$r->>'error' = 'reason_required'$$);
SELECT pg_temp.act('a13', 'local-ann-s98-one_claude', 's98-one', 'decision.record',
  pg_temp.d('quoting', E'Say "yes" \\ use <b>50%</b>\nand é') || '{"replaces":"ckp://Decision#none"}');
SELECT pg_temp.want('A13 replacing something unknown is refused', 'a13', $$r->>'error' = 'unknown_decision'$$);
SELECT pg_temp.act('a14', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('quoting', E'Say "yes" \\ use <b>50%</b>\nand é'));
SELECT pg_temp.want('A14 any text survives', 'a14', $$r->'decision'->>'decision' = E'Say "yes" \\ use <b>50%</b>\nand é'$$);
SELECT pg_temp.act('a15', 'local-ann-s98-one_codex', 's98-one', 'decision.record', pg_temp.d('quoting', E'  Say "yes" \\ use <b>50%</b>\nand é '));
SELECT pg_temp.want('A15 the same words again are a repeat, not a conflict', 'a15',
  $$r->>'ok' = 'true' AND r->>'already' = 'true' AND r->>'id' = pg_temp.id('a14') AND r->'decision'->>'state' = 'settled'$$);
SELECT pg_temp.act('a16', 'local-ann-s98-one_codex', 's98-one', 'decision.record',
  pg_temp.d('sequence-owner', 'Use a dedicated role') || jsonb_build_object('replaces', pg_temp.id('own')));
SELECT pg_temp.want('A16 also when the lost reply was to a replacement', 'a16', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('a4')$$);

-- ── B. how it was agreed ──────────────────────────────────────────────────────
SELECT pg_temp.act('b1', 'local-ann-s98-one_claude', 's98-one', 'decision.record',
  pg_temp.d('forged', 'x', '{"basis":"user-confirmed","state":"settled"}'));
SELECT pg_temp.want('B1 a message cannot claim the person agreed', 'b1', $$r->'decision'->>'basis' = 'self-agreed'$$);
SELECT pg_temp.act('b2', 'local-ann-s98-one_claude', 's98-one', 'decision.record',
  pg_temp.d('native-mode', 'Use native mode', '{"quote":"yes, native"}'));
SELECT pg_temp.want('B2 quoting them is recorded as that', 'b2',
  $$r->'decision' @> '{"basis":"user-reported","quote":"yes, native","state":"settled"}'$$);
SELECT pg_temp.act('b3', 'local-ann', 's98-one', 'decision.record', pg_temp.d('license', 'Apache 2'));
SELECT pg_temp.want('B3 their own login is a confirmation', 'b3', $$r->'decision' @> '{"basis":"user-confirmed","by":"person:local-ann"}'$$);
SELECT pg_temp.act('b4', 'local-ann', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('mig'), 'value', 'approve'));
SELECT pg_temp.want('B4 and they can confirm what agents settled', 'b4',
  $$r->>'ok' = 'true' AND r->'decision'->>'basis' = 'user-confirmed' AND r->'decision'->>'by' = 'kernel:s98-one'$$);
SELECT pg_temp.act('b5', 'local-ann-s98-one_codex', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('b2'), 'value', 'approve'));
SELECT pg_temp.want('B5 a bot agreeing with a settled one changes nothing', 'b5',
  $$r->>'already' = 'true' AND r->'vote' = 'null' AND pg_temp.now_('b2') = 'settled/user-reported'$$);
SELECT pg_temp.act('b6', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('forged', 'x', '{"quote":"yes, x"}'));
SELECT pg_temp.want('B6 the same words with their quote take over from the weaker record', 'b6',
  $$r->'decision' @> '{"state":"settled","basis":"user-reported","quote":"yes, x"}' AND NOT r ? 'already'
    AND r->'decision'->>'replaces' = pg_temp.id('b1') AND pg_temp.now_('b1') = 'replaced/self-agreed'$$);
SELECT pg_temp.act('b7', 'local-ann', 's98-one', 'decision.record', pg_temp.d('forged', 'x'));
SELECT pg_temp.want('B7 the same words from the person confirm it', 'b7',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('b6') AND r->'decision'->>'basis' = 'user-confirmed'$$);
SELECT pg_temp.act('b8', 'local-ann-s98-one_codex', 's98-one', 'decision.record', pg_temp.d('forged', 'x'));
SELECT pg_temp.want('B8 and an agent repeating them does not weaken it', 'b8',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('b6') AND r->'decision'->>'basis' = 'user-confirmed'$$);

-- ── C. the rule, and strength ─────────────────────────────────────────────────
SELECT pg_temp.act('weak', 'local-ann-s98-one_claude', 's98-one', 'decision.record',
  pg_temp.d('license', 'MIT') || jsonb_build_object('replaces', pg_temp.id('b3')));
SELECT pg_temp.want('C1 replacing what they confirmed waits for them', 'weak',
  $$r->'decision'->>'state' = 'waiting' AND r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('b3') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('c2', 'local-ann-s98-one_codex', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('weak'), 'value', 'approve'));
SELECT pg_temp.want('C2 bots cannot settle it', 'c2', $$r->'decision'->>'state' = 'waiting'$$);
SELECT pg_temp.act('c3', 'local-ann-s98-one_codex', 's98-one', 'decision.record', pg_temp.d('license', 'GPL'));
SELECT pg_temp.want('C3 while it waits, the topic shows the open question', 'c3',
  $$r->>'error' = 'topic_decided' AND r->'current'->>'id' = pg_temp.id('weak')$$);
SELECT pg_temp.act('c4', 'local-ann-s98-one_codex', 's98-one', 'authority.mine', '{}');
SELECT pg_temp.want('C4 a new chat sees that it needs them', 'c4',
  $$r->'memory'->>'waiting' = '1' AND r->'memory'->'needsYou'->0->>'id' = pg_temp.id('weak') AND jsonb_array_length(r->'memory'->'latest') = 3$$);
SELECT pg_temp.act('c5', 'local-ann', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('weak'), 'value', 'approve'));
SELECT pg_temp.want('C5 their yes settles it and replaces the old one', 'c5',
  $$r->'decision' @> '{"state":"settled","basis":"user-confirmed"}' AND pg_temp.now_('b3') = 'replaced/user-confirmed'$$);
SELECT pg_temp.act('ask', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('rename', 'Rename the table', '{"ask":true}'));
SELECT pg_temp.want('C6 an agent can ask for them', 'ask', $$r->'decision'->>'state' = 'waiting' AND r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('c7', 'local-ann', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('ask'), 'value', 'reject'));
SELECT pg_temp.want('C7 their no ends it', 'c7', $$r->'decision'->>'state' = 'rejected' AND r->'agreement'->>'state' = 'rejected'$$);
SELECT pg_temp.act('c8', 'local-ann-s98-one_claude', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('ask'), 'value', 'approve'));
SELECT pg_temp.want('C8 and stays ended', 'c8', $$r->>'error' = 'decision_not_waiting'$$);
SELECT pg_temp.act('c9', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('rename', 'Keep the table name'));
SELECT pg_temp.want('C9 the topic is free again', 'c9', $$r->'decision'->>'state' = 'settled'$$);

SELECT pg_temp.act('c10', 'local-ann', 's98-hum', 'kernel.germinate', '{"project":"s98-hum","agreement":"human"}');
INSERT INTO s98 SELECT 'hum', ckp.arrive('local-ann-s98-hum_claude', 'bot', 'local-ann', 's98-hum', 'x/s98-hum');
SELECT pg_temp.act('h1', 'local-ann-s98-hum_claude', 's98-hum', 'decision.record', pg_temp.d('payroll-day', 'The 25th', '{"quote":"the 25th"}'));
SELECT pg_temp.want('C10 a human-only kernel waits for its person, quote or not', 'h1', $$r->'agreement' @> '{"rule":"human","waitingFor":["person"]}'$$);
SELECT pg_temp.act('h2', 'local-bob', 's98-hum', 'kernel.vote', jsonb_build_object('about', pg_temp.id('h1'), 'value', 'approve'));
SELECT pg_temp.want('C11 for its own person', 'h2', $$r->'decision'->>'state' = 'waiting'$$);
SELECT pg_temp.act('h3', 'local-ann', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('h1'), 'value', 'approve'));
SELECT pg_temp.want('C12 who may answer from any kernel; it stays where it belongs', 'h3',
  $$r->'decision'->>'state' = 'settled' AND (SELECT body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:s98-hum/kernel/ck'
     FROM ckp.instances WHERE body->>'@id' = pg_temp.id('h1'))$$);

SELECT pg_temp.act('t1', 'local-ann-s98-two_claude', 's98-two', 'kernel.propose_change',
  '{"about":"urn:ckp:s98-two/kernel/ck","op":"set_kernel_policy","detail":{"field":"agreement","value":"bot+bot"}}');
SELECT pg_temp.act('t2', 'local-ann-s98-two_claude', 's98-two', 'decision.record', pg_temp.d('wire-format', 'JSON'));
SELECT pg_temp.want('C13 bot+bot waits for another workspace', 't2', $$r->'agreement' @> '{"rule":"bot+bot","waitingFor":["other-bot"]}'$$);
SELECT pg_temp.act('t3', 'local-ann-s98-one_claude', 's98-one', 'kernel.vote', jsonb_build_object('about', pg_temp.id('t2'), 'value', 'approve'));
SELECT pg_temp.want('C14 whose yes settles it, as agents agreeing', 't3', $$r->'decision' @> '{"state":"settled","basis":"self-agreed","by":"kernel:s98-two"}'$$);
SELECT pg_temp.act('q1', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('budget', 'Ten a month', '{"ask":true}'));
SELECT pg_temp.act('q2', 'local-ann-s98-one_claude', 's98-one', 'decision.record', pg_temp.d('budget', 'Ten a month', '{"ask":true}'));
SELECT pg_temp.want('C15 asking twice is one question', 'q2',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('q1') AND r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('q3', 'local-ann', 's98-one', 'decision.record', pg_temp.d('budget', 'Ten a month'));
SELECT pg_temp.want('C16 the person saying the same settles it', 'q3',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('q1') AND r->'decision' @> '{"state":"settled","basis":"user-confirmed"}'$$);

-- ── D. nothing goes round ─────────────────────────────────────────────────────
SELECT pg_temp.act('d1', 'local-ann-s98-one_claude', 's98-one', 'instance.create',
  '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision","label":"x","reason":"y","topic":"sneaky","basis":"user-confirmed","decisionState":"settled"}');
SELECT pg_temp.want('D1 no plain create', 'd1', $$r->>'ok' = 'false' AND r->>'error' LIKE '%governed_record%'$$);
SELECT pg_temp.act('d2', 'local-ann-s98-one_claude', 's98-one', 'instance.update',
  jsonb_build_object('id', pg_temp.id('b2'), 'patch', '{"basis":"user-confirmed"}'::jsonb));
SELECT pg_temp.want('D2 no plain update', 'd2', $$r->>'ok' = 'false' AND pg_temp.now_('b2') = 'settled/user-reported'$$);
SELECT pg_temp.act('d3', 'local-ann-s98-one_claude', 's98-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('b4'), 'reason', 'tidy'));
SELECT pg_temp.act('d3b', 'local-ann-s98-one_claude', 's98-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('mig'), 'reason', 'tidy'));
SELECT pg_temp.want('D3 a bot cannot withdraw what they confirmed', 'd3b', $$r->>'error' = 'governed_record' AND pg_temp.now_('mig') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('d4', 'local-ann-s98-two_claude', 's98-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('b2'), 'reason', 'tidy'));
SELECT pg_temp.want('D4 nor another workspace anything', 'd4', $$r->>'error' = 'governed_record'$$);
SELECT pg_temp.act('d5', 'local-ann-s98-one_codex', 's98-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('b2'), 'reason', 'it was wrong'));
SELECT pg_temp.want('D5 the workspace withdraws its own, and the reason for it survives', 'd5',
  $$r->>'ok' = 'true' AND ckp._decision(pg_temp.id('b2')) @> '{"state":"withdrawn","reason":"because of native-mode","withdrawn":"it was wrong"}'$$);
SELECT pg_temp.act('d6', 'local-ann', 's98-two', 'instance.retire', jsonb_build_object('id', pg_temp.id('mig'), 'reason', 'changed my mind'));
SELECT pg_temp.want('D6 they withdraw what they confirmed', 'd6',
  $$r->>'ok' = 'true' AND pg_temp.now_('mig') = 'withdrawn/user-confirmed' AND (SELECT count(*) = 0 FROM ckp.instances
     WHERE body->>'type' LIKE '%#Decision' AND body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:s98-two/kernel/ck'
       AND body->>'@id' = pg_temp.id('mig'))$$);
SELECT pg_temp.act('d7', '', 's98-one', 'decision.record', pg_temp.d('nobody', 'x'));
SELECT pg_temp.want('D7 nobody records nothing', 'd7', $$r->>'ok' = 'false'$$);

-- ── E. the faults of the first real door ──────────────────────────────────────
-- boot declares routed verbs for a name that only has an empty graph, and pins its digests
SELECT pgrdf.add_graph('urn:ckp:s98-early/kernel/ck') \g /dev/null
INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane)
  VALUES ('s98-early', 'surface.check', 'input.kernel.s98-early.action.surface.check', 'instance');
SELECT ckp.declare_routed_affordances() \g /dev/null
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'@id' = 'urn:ckp:s98-early/epoch/0') THEN
    RAISE EXCEPTION 's98 FAIL (E0): the premise is gone — boot no longer pins an empty kernel'; END IF; END $$;
INSERT INTO s98 SELECT 'early', ckp.arrive('local-ann-s98-early_claude', 'bot', 'local-ann', 's98-early', 'x/s98-early');
INSERT INTO s98 SELECT 'early2', ckp.arrive('local-ann-s98-early_claude', 'bot', 'local-ann', 's98-early', 'x/s98-early');
SELECT pg_temp.act('e1', 'local-ann-s98-early_claude', 's98-early', 'surface.check', '{}');
SELECT pg_temp.want('E1 a new kernel is healthy', 'e1', $$r->>'state' = 'germinated' AND r->>'healthy' = 'true' AND r->'findings' = '[]'$$);
SELECT pg_temp.act('e2', 'local-ann-s98-early_claude', 's98-early', 'authority.mine', '{}');
SELECT pg_temp.want('E2 and reads as just created after a second connection', 'e2', $$r->'kernel'->>'created' = 'now'$$);

SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
  @prefix xsd: <http://www.w3.org/2001/XMLSchema#> . @prefix t: <https://example.org/s98#> .
  t:Thing a rdfs:Class . t:ThingShape a sh:NodeShape ; sh:targetClass t:Thing ;
    sh:property [ sh:path t:size ; sh:minCount 1 ; sh:datatype xsd:integer ] .',
  pgrdf.add_graph('urn:ckp:module:s98'), 'https://example.org/s98#') \g /dev/null
SELECT pg_temp.act('e3', 'local-ann-s98-one_claude', 's98-one', 'instance.create',
  jsonb_build_object('type', 'https://conceptkernel.org/ontology/v3.11/core#Adoption', 'adopts', 'urn:ckp:module:s98',
    'intoProject', 'urn:ckp:project:s98-one', 'intoEpoch', 0, 'sourceDigest', repeat('a', 64),
    'action', 'instance.create', 'timestamp', '2026-12-29T00:00:00Z'));
SELECT pg_temp.want('E3 adopting is sealed, and the envelope is not', 'e3',
  $$r->>'ok' = 'true' AND NOT EXISTS (SELECT 1 FROM ckp.instances i, jsonb_object_keys(i.body) k
     WHERE i.id = r->>'id' AND k ~ '#(action|timestamp)$') AND COALESCE(r->>'warnings', '') NOT LIKE '%undeclared_key%'$$);
SELECT pg_temp.act('e4', 'local-ann-s98-one_claude', 's98-one', 'surface.declared', '{"type":"https://example.org/s98#Thing"}');
SELECT pg_temp.want('E4 its fields are declared in the next call', 'e4', $$r->'declared' = '{"size":"https://example.org/s98#size"}'$$);
SELECT pg_temp.act('e5', 'local-ann-s98-one_claude', 's98-one', 'instance.create', '{"type":"https://example.org/s98#Thing","size":3,"timestamp":"mine"}');
SELECT pg_temp.want('E5 and short names work at once; a field of your own called timestamp is kept', 'e5',
  $$r->>'ok' = 'true' AND (SELECT body->>'https://example.org/s98#timestamp' = 'mine' FROM ckp.instances WHERE id = r->>'id')$$);
SELECT pg_temp.act('e6', 'local-ann-s98-one_claude', 's98-one', 'instance.create',
  '{"type":"https://example.org/s98#Thing","size":4,"session":"forged","https://conceptkernel.org/ontology/v3.11/core#session":"forged"}');
SELECT pg_temp.want('E6 a message cannot say which chat it came from', 'e6',
  $$r->>'ok' = 'true' AND (SELECT body->>'https://conceptkernel.org/ontology/v3.11/core#session' = 'claude' FROM ckp.instances WHERE id = r->>'id')$$);

-- a closed class refuses every field it does not list, and the door's own stamps are not its business
SELECT pg_temp.act('e7', 'local-ann-s98-one_claude', 's98-one', 'kernel.propose_change', '{"about":"urn:ckp:s98-one/kernel/ck",
  "op":"add_class","detail":{"class":"https://example.org/s98-one#Shut","closed":true,"properties":[{"path":"https://example.org/s98-one#size"}]}}');
SELECT pg_temp.act('e7b', 'local-ann-s98-one_claude', 's98-one', 'instance.create', '{"type":"https://example.org/s98-one#Shut","size":1}');
SELECT pg_temp.want('E7 a chat can write to a closed class', 'e7b', $$r->>'ok' = 'true'$$);
SELECT pg_temp.act('e7c', 'local-ann-s98-one_claude', 's98-one', 'instance.create', '{"type":"https://example.org/s98-one#Shut","size":1,"https://example.org/s98-one#other":2}');
SELECT pg_temp.want('E7a its record says which chat it was, in the store and in the graph', 'e7b',
  $$(SELECT body->>'https://conceptkernel.org/ontology/v3.11/core#session' = 'claude' FROM ckp.instances WHERE id = r->>'id')
    AND EXISTS (SELECT 1 FROM pgrdf.sparql(
      'SELECT ?s WHERE { GRAPH ?g { ?s <https://conceptkernel.org/ontology/v3.11/core#session> "claude" ; a <https://example.org/s98-one#Shut> } }'))$$);
SELECT pg_temp.want('E7b and it is still closed', 'e7c', $$r->>'ok' = 'false' AND r::text LIKE '%Closed%'$$);

SELECT pg_temp.act('e8', 'local-ann-s98-one_claude', 's98-one', 'kernel.propose_change',
  '{"about":"urn:ckp:s98-one/kernel/ck","op":"add_class","detail":{"iri":"https://example.org/s98-one#Typo"}}');
SELECT pg_temp.want('E8 adding a class without naming it is refused, not applied to nothing', 'e8',
  $$r->>'ok' = 'false' AND r->>'detail' LIKE '%detail.class%'$$);

SELECT 's98 PASS: workspace memory';
