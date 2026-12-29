-- s100_the_owner_decides.sql — A KERNEL HAS AN OWNER, AND A QUESTION GETS ITS ANSWER (0.5.5).
--
-- Part A: whoever proposed a decision may word it again while it waits.
-- Part B: a question an agent asked by itself is settled by the person's answer in the chat.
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

SELECT 's100 PASS: the owner decides';
