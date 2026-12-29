-- s100_the_owner_decides.sql — A KERNEL HAS AN OWNER, AND A QUESTION GETS ITS ANSWER (0.5.5).
--
-- Part A: whoever proposed a decision may word it again while it waits.
-- Part B: a question an agent asked by itself is settled by the person's answer in the chat.
-- Part C: a working rule is read in full by every new chat of the workspaces it binds.
-- Part D: a kernel goes to a new owner when the present one says so, and only then.
-- Part E: a decision and every answer say which client they came through.
-- Part F: a type is changed only where it is declared.
-- Part G: a call does not wait for the JIT compiler.
--
-- Same method as s97 to s99: every act goes through the function the bridge calls, one per
-- statement. The events of an act are read in its own transaction, before the worker sends them.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s100 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s100_event (k text, subject text, body jsonb, headers jsonb);

CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s100 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s100_event SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers FROM ckp.outbox
   WHERE seq > v_seq AND subject LIKE '%.claim';
END $$;

CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'because of '||p_topic) || p_more $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s100 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.v(p_k text, p_value text, p_reason text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('about', pg_temp.id(p_k), 'value', p_value, 'reason', p_reason)) $$;
CREATE FUNCTION pg_temp.now_(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT d->>'state'||'/'||(d->>'basis') FROM (SELECT ckp._decision(pg_temp.id(p_k)) AS d) x $$;
-- who was told by an act, and of what state
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(split_part(subject, '.', 3)||' '||(body->>'state'), ', ' ORDER BY subject, body->>'state'), '')
    FROM s100_event WHERE k = p_k $$;

CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s100 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN
    RAISE EXCEPTION 's100 FAIL (%): wanted % — got % — told: %', p_step, p_cond, v_r, pg_temp.told(p_k); END IF;
  RAISE NOTICE 's100 PASS (%)', p_step;
END $$;

-- one person with three workspaces
INSERT INTO s100 SELECT 'eve',   ckp.arrive('local-eve', 'human', NULL, NULL, NULL);
INSERT INTO s100 SELECT 'one',   ckp.arrive('local-eve-s100-one_claude', 'bot', 'local-eve', 's100-one', 'x/s100-one');
INSERT INTO s100 SELECT 'two',   ckp.arrive('local-eve-s100-two_claude', 'bot', 'local-eve', 's100-two', 'x/s100-two');
INSERT INTO s100 SELECT 'three', ckp.arrive('local-eve-s100-three_claude', 'bot', 'local-eve', 's100-three', 'x/s100-three');
CREATE FUNCTION pg_temp.words(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT quote FROM ckp.quotes WHERE decision = substring(pg_temp.id(p_k) from '#(.*)$') $$;

-- ── A. worded again while it waits ────────────────────────────────────────────
SELECT pg_temp.act('a1', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('door', 'The door is red', '{"with":["s100-two"],"quote":"make it zebrared"}'));
SELECT pg_temp.act('a1n', 'local-eve-s100-two_claude', 's100-two', 'kernel.vote', pg_temp.v('a1', 'reject', 'not red'));
SELECT pg_temp.act('a2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('door', 'The door is blue'));
SELECT pg_temp.want('A1 a second text on an open topic says how to change the first', 'a2',
  $$r->>'error' = 'topic_decided' AND r->>'hint' LIKE '%replaces: '||pg_temp.id('a1')||'%'$$);
SELECT pg_temp.act('a3', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('door', 'The door is blue', jsonb_build_object('replaces', pg_temp.id('a1'))));
SELECT pg_temp.want('A2 with the id the new text takes its place, with the same workspaces', 'a3',
  $$r->>'ok' = 'true' AND r->'decision' @> '{"state":"waiting","with":["s100-two"],"basis":"self-agreed"}' AND pg_temp.now_('a1') LIKE 'withdrawn/%'$$);
SELECT pg_temp.want('A3 the words said about the old text do not move', 'a3', $$pg_temp.words('a3') IS NULL AND pg_temp.words('a1') = 'make it zebrared'$$);
SELECT pg_temp.want('A4 one notice, and it says which one it rewords', 'a3',
  $$pg_temp.told('a3') = 's100-two waiting' AND (SELECT body->>'rewords' FROM s100_event WHERE k = 'a3') = pg_temp.id('a1')$$);
SELECT pg_temp.act('a4', 'local-eve-s100-two_claude', 's100-two', 'kernel.vote', pg_temp.v('a1', 'approve'));
SELECT pg_temp.want('A5 the old text cannot be agreed to any more', 'a4', $$r->>'error' = 'decision_not_waiting'$$);
SELECT pg_temp.act('a5', 'local-eve-s100-two_claude', 's100-two', 'kernel.vote', pg_temp.v('a3', 'approve'));
SELECT pg_temp.want('A6 the no did not come along, and a yes settles the new one', 'a5', $$pg_temp.now_('a3') = 'settled/self-agreed'$$);

-- it replaces the one in force, and still does when it is worded again
SELECT pg_temp.act('b1', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('door', 'The door is grey', jsonb_build_object('replaces', pg_temp.id('a3'))));
SELECT pg_temp.act('b2', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('door', 'The door is white', jsonb_build_object('replaces', pg_temp.id('b1'), 'quote', 'zebrawhite then')));
SELECT pg_temp.want('A7 the one in force stays until the last text is agreed', 'b2',
  $$pg_temp.now_('a3') = 'settled/self-agreed' AND r->'decision'->>'replaces' = pg_temp.id('a3') AND pg_temp.words('b2') = 'zebrawhite then'$$);
SELECT pg_temp.act('b3', 'local-eve-s100-two_claude', 's100-two', 'kernel.vote', pg_temp.v('b2', 'approve'));
SELECT pg_temp.want('A8 and is then replaced', 'b3', $$pg_temp.now_('b2') = 'settled/user-reported' AND pg_temp.now_('a3') LIKE 'replaced/%'$$);

-- others named, or no longer
SELECT pg_temp.act('c1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('roof', 'Flat', '{"with":["s100-two"]}'));
SELECT pg_temp.act('c2', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('roof', 'Flat', jsonb_build_object('replaces', pg_temp.id('c1'), 'with', '["s100-three"]'::jsonb)));
SELECT pg_temp.want('A9 the same text for other workspaces: both hear of it', 'c2',
  $$r->'decision'->'with' = '["s100-three"]' AND pg_temp.told('c2') = 's100-three waiting, s100-two withdrawn'$$);
SELECT pg_temp.act('c3', 'local-eve-s100-two_claude', 's100-two', 'decision.record',
  pg_temp.d('roof', 'Pitched', jsonb_build_object('replaces', pg_temp.id('c2'))));
SELECT pg_temp.want('A10 only whoever proposed it can word it again', 'c3', $$r->>'error' = 'unknown_decision'$$);
SELECT pg_temp.act('c4', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('roof', 'Flat', jsonb_build_object('replaces', pg_temp.id('c2'))));
SELECT pg_temp.want('A11 sent twice after a lost reply, it is still one', 'c4', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('c2')$$);

-- ── B. the answer in the chat ─────────────────────────────────────────────────
SELECT pg_temp.act('d1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('lamp', 'One lamp', '{"ask":true}'));
SELECT pg_temp.want('B1 a question waits for the person', 'd1', $$r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('d2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('lamp', 'One lamp', '{"quote":"zebrayes"}'));
SELECT pg_temp.want('B2 their words settle it, as reported by an agent', 'd2',
  $$r->>'id' = pg_temp.id('d1') AND pg_temp.now_('d1') = 'settled/user-reported' AND pg_temp.words('d1') = 'zebrayes'
    AND ckp.verify(substring(pg_temp.id('d1') from '#(.*)$'))$$);
SELECT pg_temp.act('e1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('rug', 'A red rug', '{"ask":true}'));
SELECT pg_temp.act('e2', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('rug', 'A green rug', jsonb_build_object('replaces', pg_temp.id('e1'))));
SELECT pg_temp.want('B3 another text without their words is still the question', 'e2', $$r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('e3', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('rug', 'No rug', jsonb_build_object('replaces', pg_temp.id('e2'), 'quote', 'zebrano rug')));
SELECT pg_temp.want('B4 with them it is the answer', 'e3', $$pg_temp.now_('e3') = 'settled/user-reported' AND pg_temp.now_('e2') LIKE 'withdrawn/%'$$);

-- what the person confirmed changes only with their own yes
SELECT pg_temp.act('f0', 'local-eve', 's100-one', 'kernel.vote', pg_temp.v('e3', 'approve'));
SELECT pg_temp.act('f1', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('rug', 'Two rugs', jsonb_build_object('replaces', pg_temp.id('e3'), 'quote', 'zebratwo')));
SELECT pg_temp.want('B5 it replaces what they confirmed, so it waits', 'f1', $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('e3') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('f2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('rug', 'Two rugs', '{"quote":"zebratwo, really"}'));
SELECT pg_temp.want('B6 and saying it again in the chat is not enough', 'f2', $$pg_temp.now_('f1') = 'waiting/user-reported' AND pg_temp.now_('e3') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('f3', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('rug', 'Three rugs', jsonb_build_object('replaces', pg_temp.id('f1'), 'quote', 'zebrathree')));
SELECT pg_temp.want('B7 nor is another text', 'f3', $$pg_temp.now_('f3') = 'waiting/user-reported' AND pg_temp.now_('e3') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('f4', 'local-eve', 's100-one', 'kernel.vote', pg_temp.v('f3', 'approve'));
SELECT pg_temp.want('B8 their yes is', 'f4', $$pg_temp.now_('f3') = 'settled/user-confirmed' AND pg_temp.now_('e3') LIKE 'replaced/%'$$);

-- under a rule that names the person, only they can answer
INSERT INTO s100 SELECT 'strict', ckp.arrive('local-eve-s100-strict_claude', 'bot', 'local-eve', 's100-strict', 'x/s100-strict');
SELECT pg_temp.act('g0', 'local-eve-s100-strict_claude', 's100-strict', 'kernel.propose_change',
  '{"op":"set_kernel_policy","detail":{"field":"agreement","value":"human"}}');
SELECT pg_temp.act('g1', 'local-eve-s100-strict_claude', 's100-strict', 'decision.record', pg_temp.d('lock', 'Lock it'));
SELECT pg_temp.act('g2', 'local-eve-s100-strict_claude', 's100-strict', 'decision.record', pg_temp.d('lock', 'Lock it', '{"quote":"zebralock"}'));
SELECT pg_temp.want('B9 where the rule names the person, their words are kept and it waits on', 'g2',
  $$pg_temp.now_('g1') = 'waiting/user-reported' AND pg_temp.words('g1') = 'zebralock' AND r->'agreement'->'waitingFor' = '["person"]'$$);
-- a shared one waits for the others all the same
SELECT pg_temp.act('h1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('path', 'Gravel', '{"ask":true,"with":["s100-two"]}'));
SELECT pg_temp.act('h2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('path', 'Gravel', '{"quote":"zebragravel"}'));
SELECT pg_temp.want('B10 the person has answered, the other workspace has not', 'h2', $$r->'agreement'->'waitingFor' = '["workspace:s100-two"]'$$);
SELECT pg_temp.want('B11 none of it has left the workspace', 'h2', $$NOT EXISTS (SELECT 1 FROM s100_event WHERE body::text LIKE '%zebra%')$$);

-- the same call again gives the same answer: what asks for the person's own yes keeps asking
SELECT pg_temp.act('aq1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('gate', 'A gate', '{"ask":true,"quote":"zebragate"}'));
SELECT pg_temp.want('B12 asked with their words, it waits for their own yes', 'aq1', $$r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('aq2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('gate', 'A gate', '{"ask":true,"quote":"zebragate"}'));
SELECT pg_temp.want('B13 sent twice after a lost reply, it still does', 'aq2',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('aq1') AND r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('aq1') = 'waiting/user-reported'$$);
SELECT pg_temp.act('aq3', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('hedge', 'A hedge', '{"ask":true}'));
SELECT pg_temp.act('aq4', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('hedge', 'A hedge', '{"ask":true,"quote":"zebrahedge"}'));
SELECT pg_temp.want('B14 their words added to the question are kept, and it waits on', 'aq4',
  $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('aq3') = 'waiting/user-reported' AND pg_temp.words('aq3') = 'zebrahedge'$$);
SELECT pg_temp.act('aq5', 'local-eve', 's100-one', 'kernel.vote', pg_temp.v('aq1', 'approve'));
SELECT pg_temp.want('B15 their own yes settles it', 'aq5', $$pg_temp.now_('aq1') = 'settled/user-confirmed'$$);
SELECT pg_temp.act('aq6', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('hedge', 'A hedge', '{"quote":"zebrahedge"}'));
SELECT pg_temp.want('B16 and so does recording the answer without asking again', 'aq6', $$pg_temp.now_('aq3') = 'settled/user-reported'$$);

-- ── C. working rules ──────────────────────────────────────────────────────────
CREATE FUNCTION pg_temp.rules(p_kernel text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(x->>'topic'||COALESCE('<'||(x->>'from'), ''), ' ' ORDER BY n), '-')
    FROM jsonb_array_elements(ckp._memory(p_kernel)->'rules') WITH ORDINALITY t(x, n) $$;
SELECT pg_temp.act('k1', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('ask-first', 'Ask before digging', '{"rule":true}'));
SELECT pg_temp.want('C1 a rule is in force and marked', 'k1', $$r->'decision' @> '{"state":"settled","rule":true}' AND pg_temp.rules('s100-one') = 'ask-first'$$);
SELECT pg_temp.act('k2', 'local-eve-s100-one_codex', 's100-one', 'authority.mine', '{}');
SELECT pg_temp.want('C2 another chat reads its text at the start', 'k2',
  $$r->'memory'->'rules'->0 @> '{"topic":"ask-first","decision":"Ask before digging","basis":"self-agreed"}'$$);
SELECT pg_temp.act('k3', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('path', 'Gravel', '{"rule":true}'));
SELECT pg_temp.want('C3 a shared one that is still open is marked in place, and waits', 'k3',
  $$r->'decision' @> '{"state":"waiting","rule":true,"with":["s100-two"],"basis":"user-reported"}' AND pg_temp.words('k3') = 'zebragravel'
    AND pg_temp.now_('h1') LIKE 'withdrawn/%' AND pg_temp.rules('s100-one') = 'ask-first' AND pg_temp.rules('s100-two') = '-'$$);
SELECT pg_temp.act('k4', 'local-eve-s100-two_claude', 's100-two', 'kernel.vote', pg_temp.v('k3', 'approve'));
SELECT pg_temp.want('C4 agreed, it binds both', 'k4', $$pg_temp.rules('s100-one') = 'ask-first path' AND pg_temp.rules('s100-two') = 'path<s100-one'$$);
SELECT pg_temp.act('k5', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('ask-first', 'Ask before digging deep', jsonb_build_object('replaces', pg_temp.id('k1'))));
SELECT pg_temp.want('C5 a rule with a new text is still a rule', 'k5', $$r->'decision' @> '{"state":"settled","rule":true}' AND pg_temp.rules('s100-one') = 'path ask-first'$$);
SELECT pg_temp.act('k6', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('long', repeat('x', 972), '{"rule":true}'));
SELECT pg_temp.want('C6 what does not fit is refused, with the numbers and the way out', 'k6',
  $$r @> '{"error":"rules_too_long","limit":1000,"used":29,"length":972,"workspace":"s100-one"}' AND r->>'hint' LIKE '%path, ask-first%rule: false%'$$);
SELECT pg_temp.act('k7', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('long', repeat('x', 971), '{"rule":true}'));
SELECT pg_temp.want('C7 one character less fits', 'k7', $$r->'decision'->>'state' = 'settled'$$);
SELECT pg_temp.act('k8', 'local-eve-s100-three_claude', 's100-three', 'decision.record', pg_temp.d('three', 'One more', '{"rule":true,"with":["s100-one"]}'));
SELECT pg_temp.want('C8 nor may another workspace overfill it', 'k8', $$r @> '{"error":"rules_too_long","workspace":"s100-one"}'$$);
SELECT pg_temp.act('k9', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('long', repeat('x', 971), '{"rule":false}'));
SELECT pg_temp.want('C9 the mark comes off, the decision stays', 'k9', $$r->'decision'->>'state' = 'settled' AND NOT r->'decision' ? 'rule' AND pg_temp.rules('s100-one') = 'path ask-first'$$);
SELECT pg_temp.act('l1', 'local-eve-s100-three_claude', 's100-three', 'decision.record', pg_temp.d('three', 'One more', '{"rule":true,"with":["s100-one"]}'));
SELECT pg_temp.act('l2', 'local-eve-s100-one_claude', 's100-one', 'decision.record', pg_temp.d('long', repeat('x', 971), '{"rule":true}'));
SELECT pg_temp.act('l3', 'local-eve-s100-one_claude', 's100-one', 'kernel.vote', pg_temp.v('l1', 'approve'));
SELECT pg_temp.want('C10 the space may be gone when the yes comes', 'l3', $$r->>'error' = 'rules_too_long' AND pg_temp.now_('l1') LIKE 'waiting/%'$$);

-- ── D. a kernel changes hands ─────────────────────────────────────────────────
-- s100-old belongs to a bot account of a realm. The same workspace also signs in with eve's key.
INSERT INTO s100 SELECT 'old',   ckp.arrive('realm-old', 'bot', NULL, 's100-old', NULL);
INSERT INTO s100 SELECT 'local', ckp.arrive('local-eve-s100-old_claude', 'bot', 'local-eve', 's100-old', 'x/s100-old');
INSERT INTO s100 SELECT 'mal',   ckp.arrive('local-mal', 'human', NULL, NULL, NULL);
CREATE FUNCTION pg_temp.to_(p_who text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', 'set_kernel_policy', 'detail',
    jsonb_build_object('field', 'owner', 'value', 'urn:ckp:participant:'||p_who)) $$;
CREATE FUNCTION pg_temp.owner() RETURNS text LANGUAGE sql AS $$
  SELECT substring(ckp._kernel_owner('s100-old') from 'participant:(.*)$') $$;
CREATE FUNCTION pg_temp.p(p_k text, p_value text DEFAULT 'approve') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', r->>'proposal_iri', 'value', p_value) FROM s100 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.project() RETURNS jsonb LANGUAGE sql AS $$
  SELECT to_jsonb(i) FROM ckp.instances i WHERE body->>'@id' = 'urn:ckp:project:s100-old' $$;

SELECT pg_temp.act('m1', 'realm-old', 's100-old', 'decision.record', pg_temp.d('old', 'From before'));
SELECT pg_temp.act('m2', 'local-eve-s100-old_claude', 's100-old', 'kernel.propose_change', pg_temp.to_('local-eve'));
SELECT pg_temp.want('D1 a new login cannot take the kernel, it can only ask', 'm2',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["owner"]' AND pg_temp.owner() = 'realm-old'$$);
SELECT pg_temp.act('m3', 'local-eve', 's100-old', 'kernel.vote', pg_temp.p('m2'));
SELECT pg_temp.want('D2 nor can the person who would get it', 'm3',
  $$r->'agreement'->'waitingFor' = '["owner"]' AND pg_temp.owner() = 'realm-old'$$);
SELECT pg_temp.act('m4', 'realm-old', 's100-old', 'kernel.propose_change', pg_temp.to_('local-evee'));
SELECT pg_temp.want('D3 a name nobody signs in with is refused, and nothing is recorded', 'm4',
  $$r->>'error' = 'unknown_person' AND r->>'refused' = 'true' AND NOT r ? 'proposal' AND pg_temp.owner() = 'realm-old'$$);
SELECT pg_temp.act('m5', 'realm-old', 's100-old', 'kernel.propose_change', pg_temp.to_('realm-old'));
SELECT pg_temp.want('D4 nor is a bot a person', 'm5', $$r->>'error' = 'unknown_person'$$);
SELECT pg_temp.act('m6', 'realm-old', 's100-old', 'kernel.vote', pg_temp.p('m2'));
SELECT pg_temp.want('D5 with the owner''s yes it is theirs', 'm6',
  $$r->>'state' = 'applied' AND pg_temp.owner() = 'local-eve' AND ckp._kernel_person('s100-old') = 'urn:ckp:participant:local-eve'$$);
SELECT pg_temp.want('D6 the rule, the records and who created it stay', 'm6',
  $$ckp._agreement_rule('s100-old') = 'bot' AND pg_temp.now_('m1') = 'settled/self-agreed' AND ckp.verify('urn:ckp:project:s100-old')
    AND pg_temp.project()->'body'->>'https://conceptkernel.org/ontology/v3.11/core#createdBy' = 'urn:ckp:participant:realm-old'$$);
SELECT pg_temp.act('m7', 'local-eve-s100-old_claude', 's100-old', 'authority.mine', '{}');
SELECT pg_temp.want('D7 the workspace is told whose it is', 'm7',
  $$r->'kernel' @> '{"owner":"urn:ckp:participant:local-eve","person":"urn:ckp:participant:local-eve"}' AND r->'you'->>'voice' = 'kernel:s100-old'$$);
SELECT pg_temp.act('m8', 'realm-old', 's100-old', 'decision.record', pg_temp.d('later', 'From the old login'));
SELECT pg_temp.want('D8 the old login is still the same workspace', 'm8', $$r->'decision' @> '{"state":"settled","by":"kernel:s100-old"}'$$);

-- once a person owns it, only their own yes hands it on
SELECT pg_temp.act('n1', 'realm-old', 's100-old', 'kernel.propose_change', pg_temp.to_('local-mal'));
SELECT pg_temp.want('D9 the old login cannot hand it on', 'n1', $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.owner() = 'local-eve'$$);
SELECT pg_temp.act('n2', 'local-eve-s100-old_claude', 's100-old', 'kernel.vote', pg_temp.p('n1'));
SELECT pg_temp.act('n3', 'local-mal', 's100-old', 'kernel.vote', pg_temp.p('n1'));
SELECT pg_temp.want('D10 nor can their agent, nor whoever would get it', 'n3', $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.owner() = 'local-eve'$$);
SELECT pg_temp.act('n4', 'local-eve', 's100-old', 'kernel.vote', pg_temp.p('n1'));
SELECT pg_temp.want('D11 they can', 'n4', $$r->>'state' = 'applied' AND pg_temp.owner() = 'local-mal'$$);
SELECT pg_temp.act('n5', 'local-eve-s100-old_claude', 's100-old', 'authority.mine', '{}');
SELECT pg_temp.want('D12 and their agent no longer speaks for it', 'n5', $$r->'you'->>'voice' = 'kernel:s100-old@local-eve'$$);

-- the kernel's own rule applies as well
SELECT pg_temp.act('p1', 'local-mal', 's100-old', 'kernel.propose_change', '{"op":"set_kernel_policy","detail":{"field":"agreement","value":"bot+human"}}');
SELECT pg_temp.act('p2', 'local-mal', 's100-old', 'kernel.propose_change', pg_temp.to_('local-eve'));
SELECT pg_temp.want('D13 the kernel''s rule is asked too', 'p2', $$r->'agreement'->'waitingFor' = '["own-bot"]' AND pg_temp.owner() = 'local-mal'$$);
SELECT pg_temp.act('p3', 'local-mal', 's100-old', 'instance.update',
  '{"id":"urn:ckp:project:s100-old","patch":{"ownedBy":"urn:ckp:participant:local-eve"}}');
SELECT pg_temp.want('D14 a plain update is refused and names the way', 'p3',
  $$r->>'error' = 'ownership_not_patchable' AND r->>'hint' LIKE '%set_kernel_policy%' AND pg_temp.owner() = 'local-mal'$$);

-- ── E. through which client ───────────────────────────────────────────────────
SELECT pg_temp.act('q1', 'local-eve-s100-one_claude', 's100-one', 'decision.record',
  pg_temp.d('gate', 'A gate', '{"with":["s100-two"],"client":"client-a 1.0"}'));
SELECT pg_temp.act('q2', 'local-eve-s100-two_codex', 's100-two', 'kernel.vote', pg_temp.v('q1', 'approve') || '{"client":"client-b 2.0"}');
SELECT pg_temp.act('q3', 'local-eve-s100-one_claude', 's100-one', 'decision.recall', '{"topic":"gate"}');
SELECT pg_temp.want('E1 a decision names it', 'q3', $$r->'decisions'->0->>'client' = 'client-a 1.0'$$);
SELECT pg_temp.want('E2 and so does each answer', 'q2',
  $$r->'agreement'->'approvedBy' @> '[{"voice":"kernel:s100-one","client":"client-a 1.0"},{"voice":"kernel:s100-two","client":"client-b 2.0"}]'$$);
SELECT pg_temp.act('q4', 'local-eve-s100-one_claude', 's100-one', 'kernel.propose_change',
  '{"op":"set_kernel_policy","detail":{"field":"agreement","value":"bot+bot"},"client":"client-a 1.0"}');
SELECT pg_temp.want('E3 a proposal is an answer too', 'q4', $$r->'agreement'->'approvedBy'->0->>'client' = 'client-a 1.0'$$);
SELECT pg_temp.act('q5', 'local-eve-s100-two_codex', 's100-two', 'decision.record', pg_temp.d('fence', 'A fence'));
SELECT pg_temp.want('E4 who does not say is not made up', 'q5', $$r->>'ok' = 'true' AND NOT r->'decision' ? 'client'$$);

-- ── F. a type is changed only where it is declared ────────────────────────────
SELECT pgrdf.parse_turtle('@prefix owl: <http://www.w3.org/2002/07/owl#> . <https://example.org/s100#Thing> a owl:Class .',
                          pgrdf.add_graph('urn:ckp:module:s100'), 'urn:x') > 0;
CREATE FUNCTION pg_temp.change(p_op text, p_type text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', p_op, 'detail', CASE p_op
    WHEN 'add_class' THEN jsonb_build_object('class', p_type, 'properties', '[{"path":"urn:ckp:s100-three/type/size"}]'::jsonb)
    WHEN 'add_property' THEN jsonb_build_object('targetClass', p_type, 'path', 'urn:ckp:s100-three/type/size')
    ELSE jsonb_build_object('targetClass', p_type, 'map', '{"open":["closed"]}'::jsonb) END) $$;
DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#'; r record; v jsonb;
  v_before bigint := (SELECT count(*) FROM ckp.instances);
  v_tried  bigint := (SELECT last_value FROM ckp.ledger_seq_seq);   -- counts what was undone, too
BEGIN
  FOR r IN SELECT op, t.type, t.home FROM unnest(ARRAY['add_class', 'add_property', 'set_transition_map']) op,
             (VALUES (C||'Vote', 'urn:ckp:core'), (C||'Decision', 'urn:ckp:core'), (C||'NotYetThere', 'urn:ckp:core'),
                     ('https://example.org/s100#Thing', 'urn:ckp:module:s100'),
                     ('urn:ckp:s100-one/type/Ship', 'urn:ckp:s100-one/kernel/ck')) t(type, home) LOOP
    PERFORM pg_temp.act('r-'||r.op||r.type, 'local-eve-s100-three_claude', 's100-three', 'kernel.propose_change', pg_temp.change(r.op, r.type));
    SELECT s.r INTO v FROM s100 s WHERE k = 'r-'||r.op||r.type;
    IF v->>'error' IS DISTINCT FROM 'type_declared_elsewhere' OR v->>'declaredIn' <> r.home OR v ? 'proposal'
       OR v->>'hint' NOT LIKE '%urn:ckp:s100-three/type/%' THEN
      RAISE EXCEPTION 's100 FAIL (F1): % on % — got %', r.op, r.type, v; END IF;
  END LOOP;
  IF (SELECT count(*) FROM ckp.instances) <> v_before THEN RAISE EXCEPTION 's100 FAIL (F1): a refused change left a record'; END IF;
  IF (SELECT last_value FROM ckp.ledger_seq_seq) <> v_tried THEN RAISE EXCEPTION 's100 FAIL (F1): it was written and undone before the no'; END IF;
  RAISE NOTICE 's100 PASS (F1 the law, a module and another project are refused, for every way to change a type)';
END $$;
SELECT pg_temp.act('t1', 'local-eve-s100-three_claude', 's100-three', 'kernel.propose_change', pg_temp.change('add_class', 'urn:ckp:s100-three/type/Ship'));
SELECT pg_temp.want('F2 its own type is made', 't1', $$r->>'state' = 'applied'$$);
SELECT pg_temp.act('t2', 'local-eve-s100-three_claude', 's100-three', 'kernel.propose_change', pg_temp.change('add_property', 'https://example.org/open#Ship'));
SELECT pg_temp.want('F3 and a public name that nobody here declares', 't2', $$r->>'state' = 'applied'$$);
SELECT pg_temp.act('t3', 'local-eve-s100-three_claude', 's100-three', 'decision.record', pg_temp.d('still', 'It still decides'));
SELECT pg_temp.want('F4 and it decides as before', 't3', $$r->'decision'->>'state' = 'settled'$$);

-- ── G. nothing behind the door waits for the JIT compiler ─────────────────────
DO $$
DECLARE v text;
BEGIN
  SELECT string_agg(f, ', ') INTO v FROM unnest(ARRAY['ckp.dispatch(text,jsonb)', 'ckp.arrive(text,text,text,text,text)']) f
   WHERE NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = f::regprocedure AND 'jit=off' = ANY(p.proconfig));
  IF v IS NOT NULL THEN RAISE EXCEPTION 's100 FAIL (G1): % runs with the JIT compiler', v; END IF;
  RAISE NOTICE 's100 PASS (G1 a call and a sign-in run without it)';
END $$;

SELECT 's100 PASS: the owner decides';
