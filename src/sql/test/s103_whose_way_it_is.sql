-- s103_whose_way_it_is.sql — A CLAIM IS THE PERSON'S, THE WORKSPACE'S OR THE KERNEL'S (0.5.7).
--
-- Part A: the person's holds in all their workspaces, and only with their words or their yes.
-- Part B: where a workspace does it differently, that is on purpose, and the closer one holds.
-- Part C: the kernel's holds for everybody, for what they do there.
-- Part D: a claim changes from one of the three to another.
-- Part E: working rules of a person, and who may speak for a person at all.
--
-- Same method as s97 to s102: every act goes through the function the bridge calls.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s103 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s103_event (k text, subject text, body jsonb);
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s103 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s103_event SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb FROM ckp.outbox
   WHERE seq > v_seq AND subject LIKE '%.claim';
END $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s103 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's103 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's103 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s103 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'r') || p_more $$;
CREATE FUNCTION pg_temp.v(p_k text, p_value text DEFAULT 'approve') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', pg_temp.id(p_k), 'value', p_value, 'reason', 'r') $$;
CREATE FUNCTION pg_temp.now_(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT (d->>'for')||'/'||(d->>'state')||'/'||(d->>'basis') FROM (SELECT ckp._decision(pg_temp.id(p_k)) AS d) x $$;
-- who was told by an act
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(DISTINCT substring(subject from 's103-([a-z]+)\.claim$'), ' '), '-') FROM s103_event WHERE k = p_k $$;
-- one topic as a list shows it: "for text [over for,…] [under for]"
CREATE FUNCTION pg_temp.see(p_r jsonb, p_topic text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(concat_ws(' ', d->>'for', d->>'decision',
           'over '||(SELECT string_agg(o->>'for', ',') FROM jsonb_array_elements(d->'over') o), 'under '||(d->'under'->>'for')), ' | ' ORDER BY d->>'for'), '-')
    FROM jsonb_array_elements(p_r) d WHERE d->>'topic' = p_topic $$;
CREATE FUNCTION pg_temp.policy(p_value text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', 'set_kernel_policy', 'detail', jsonb_build_object('field', 'agreement', 'value', p_value)) $$;

-- kim has five workspaces with a key of their own; lee has one
INSERT INTO s103 SELECT 'kim', ckp.arrive('local-kim', 'human', NULL, NULL, NULL);
INSERT INTO s103 SELECT 'lee', ckp.arrive('local-lee', 'human', NULL, NULL, NULL);
INSERT INTO s103 SELECT 'k-'||n, ckp.arrive('local-kim-s103-'||n||'_c', 'bot', 'local-kim', 's103-'||n, 'x/s103-'||n)
  FROM unnest(ARRAY['one','two','strict','pair','late']) n;
INSERT INTO s103 SELECT 'k-lee', ckp.arrive('local-lee-s103-lee_c', 'bot', 'local-lee', 's103-lee', 'x/s103-lee');
SELECT pg_temp.act('p1', 'local-kim-s103-strict_c', 's103-strict', 'kernel.propose_change', pg_temp.policy('human'));
SELECT pg_temp.act('p2', 'local-kim-s103-pair_c', 's103-pair', 'kernel.propose_change', pg_temp.policy('bot+bot'));

-- ── A. the person's ───────────────────────────────────────────────────────────
SELECT pg_temp.act('a1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('tests', 'Tests first', '{"for":"person","quote":"zebra tests"}'));
SELECT pg_temp.want('A1 with their words it is in force', 'a1',
  $$r->'decision' @> '{"for":"person","state":"settled","basis":"user-reported","quote":"zebra tests"}' AND NOT r->'decision' ? 'over'
    AND ckp.verify(substring(r->>'id' from '#(.*)$'))$$);
SELECT pg_temp.want('A2 all their workspaces hear of it, and nobody else', 'a1', $$pg_temp.told('a1') = 'late pair strict two'
    AND NOT EXISTS (SELECT 1 FROM s103_event WHERE k = 'a1' AND (body->>'for' <> 'person' OR body::text LIKE '%zebra%'))$$);
SELECT pg_temp.act('a2', 'local-kim-s103-two_c', 's103-two', 'decision.recall', '{"topic":"tests"}');
SELECT pg_temp.want('A3 another workspace of theirs has it, with the words', 'a2',
  $$r->'decisions'->0 @> '{"for":"person","from":"s103-one","quote":"zebra tests"}' AND r->'counts'->>'settled' = '1'$$);
SELECT pg_temp.act('a3', 'local-kim-s103-two_c', 's103-two', 'authority.mine', '{}');
SELECT pg_temp.want('A4 and so does every new chat there', 'a3',
  $$pg_temp.see(r->'memory'->'latest', 'tests') = 'person Tests first' AND r->'memory'->'topics' = '["tests"]' AND r->'memory'->>'settled' = '1'
    AND r->'memory'->'concerns' = '[]'$$);
SELECT pg_temp.act('a4', 'local-lee-s103-lee_c', 's103-lee', 'decision.recall', '{"workspace":"s103-one"}');
SELECT pg_temp.want('A5 other people do not get it with the workspace', 'a4', $$r->'decisions' = '[]' AND r->'counts'->>'settled' = '0'$$);
SELECT pg_temp.act('a5', 'local-lee-s103-lee_c', 's103-one', 'authority.mine', '{}');
SELECT pg_temp.want('A6 nor at the start', 'a5', $$r->'memory' @> '{"settled":0,"latest":[],"topics":[]}'$$);
SELECT pg_temp.act('a6', 'local-lee-s103-lee_c', 's103-lee', 'decision.recall', jsonb_build_object('id', pg_temp.id('a1')));
SELECT pg_temp.want('A7 by its id it can be read, without the words', 'a6',
  $$r->'decisions'->0 @> '{"for":"person","decision":"Tests first","quoted":true}' AND r::text NOT LIKE '%zebra%'$$);

SELECT pg_temp.act('b1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('tea', 'Green tea', '{"for":"person"}'));
SELECT pg_temp.want('A8 without their words it asks them by itself', 'b1', $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.told('b1') = '-'$$);
SELECT pg_temp.act('b2', 'local-kim-s103-one_c', 's103-one', 'authority.mine', '{}');
SELECT pg_temp.act('b3', 'local-kim-s103-two_c', 's103-two', 'authority.mine', '{}');
SELECT pg_temp.want('A9 the question is shown where it was asked', 'b2', $$pg_temp.see(r->'memory'->'needsYou', 'tea') = 'person Green tea'$$);
SELECT pg_temp.want('A10 and in no other chat', 'b3', $$r->'memory' @> '{"needsYou":[],"concerns":[]}' AND r->'memory'->'needsYou' = '[]' AND r->'memory'->'concerns' = '[]'$$);
SELECT pg_temp.act('b4', 'local-kim', 's103-one', 'kernel.vote', pg_temp.v('b1'));
SELECT pg_temp.want('A11 their yes settles it everywhere', 'b4', $$pg_temp.now_('b1') = 'person/settled/user-confirmed' AND pg_temp.told('b4') = 'late one pair strict two'$$);
SELECT pg_temp.act('b5', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('cake', 'No cake', '{"for":"person"}'));
SELECT pg_temp.act('b6', 'local-kim-s103-two_c', 's103-two', 'decision.record', pg_temp.d('cake', 'No cake', '{"quote":"zebra no cake"}'));
SELECT pg_temp.want('A12 so does their answer in a chat of another workspace', 'b6',
  $$r->>'id' = pg_temp.id('b5') AND pg_temp.now_('b5') = 'person/settled/user-reported'$$);
SELECT pg_temp.act('b7', 'local-kim-s103-two_c', 's103-two', 'decision.record', pg_temp.d('cake', 'No cake', '{"for":"person","quote":"zebra no cake"}'));
SELECT pg_temp.want('A13 the same again from there is no second one', 'b7', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('b5')$$);

SELECT pg_temp.act('c1', 'local-kim-s103-two_c', 's103-two', 'decision.record', pg_temp.d('tests', 'Tests last', '{"for":"person","quote":"zebra last"}'));
SELECT pg_temp.want('A14 one text for each topic', 'c1', $$r->>'error' = 'topic_decided' AND r->'current' @> '{"for":"person","decision":"Tests first"}'$$);
SELECT pg_temp.act('c2', 'local-kim-s103-two_c', 's103-two', 'decision.record',
  pg_temp.d('tests', 'Tests last', jsonb_build_object('replaces', pg_temp.id('a1'), 'quote', 'zebra last')));
SELECT pg_temp.want('A15 any workspace of theirs replaces it with their words, and it stays the person''s', 'c2',
  $$pg_temp.now_('c2') = 'person/settled/user-reported' AND NOT r->'decision' ? 'with' AND pg_temp.now_('a1') LIKE 'person/replaced/%'$$);
SELECT pg_temp.act('c3', 'local-kim-s103-two_c', 's103-two', 'decision.record',
  pg_temp.d('tea', 'Black tea', jsonb_build_object('replaces', pg_temp.id('b1'), 'quote', 'zebra black')));
SELECT pg_temp.want('A16 what they confirmed changes only with their own yes', 'c3', $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('b1') LIKE '%/settled/%'$$);
SELECT pg_temp.act('c4', 'local-kim', 's103-two', 'kernel.vote', pg_temp.v('c3', 'reject'));
SELECT pg_temp.act('c5', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('milk', 'Oat milk', '{"for":"person","quote":"zebra oat","with":["s103-two"]}'));
SELECT pg_temp.want('A17 it names no workspaces', 'c5', $$r->>'error' = 'invalid_for' AND r->>'hint' LIKE '%all workspaces of the person%'$$);
SELECT pg_temp.act('c6', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('milk', 'Oat milk', '{"for":"team"}'));
SELECT pg_temp.want('A18 and there are only the three', 'c6', $$r @> '{"error":"invalid_for","for":"team"}'$$);
SELECT pg_temp.act('c7', 'local-kim-s103-strict_c', 's103-strict', 'decision.record', pg_temp.d('milk', 'Oat milk', '{"for":"person","quote":"zebra oat"}'));
SELECT pg_temp.want('A19 a kernel that lets only the person decide keeps to that', 'c7', $$r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('c8', 'local-kim-s103-pair_c', 's103-pair', 'decision.record', pg_temp.d('milk', 'Oat milk', '{"quote":"zebra oat"}'));
SELECT pg_temp.want('A20 answered elsewhere, it is still that kernel''s question', 'c8', $$pg_temp.now_('c7') = 'person/waiting/user-reported'$$);
SELECT pg_temp.act('c9', 'local-kim-s103-pair_c', 's103-pair', 'decision.record', pg_temp.d('sugar', 'No sugar', '{"for":"person","quote":"zebra sugar"}'));
SELECT pg_temp.want('A21 a second bot has no say in it', 'c9', $$pg_temp.now_('c9') = 'person/settled/user-reported'$$);
SELECT pg_temp.act('ca', 'local-kim', 's103-one', 'decision.record', pg_temp.d('salt', 'Less salt', '{"for":"person"}'));
SELECT pg_temp.want('A22 the person says it themselves', 'ca', $$pg_temp.now_('ca') = 'person/settled/user-confirmed'$$);

-- ── B. a workspace does it differently ────────────────────────────────────────
SELECT pg_temp.act('d1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('sugar', 'Some sugar'));
SELECT pg_temp.want('B1 not by accident', 'd1', $$r->>'error' = 'topic_decided' AND r->'current'->>'for' = 'person' AND r->>'hint' LIKE '%for: workspace%'$$);
SELECT pg_temp.act('d2', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('sugar', 'Some sugar', '{"for":"workspace"}'));
SELECT pg_temp.want('B2 agents alone do not go over the person', 'd2', $$r->'agreement'->'waitingFor' = '["person"]' AND r->'decision'->>'for' = 'workspace'$$);
SELECT pg_temp.act('d3', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('sugar', 'Some sugar', '{"quote":"zebra some"}'));
SELECT pg_temp.want('B3 the person''s words for this project do', 'd3', $$pg_temp.now_('d2') = 'workspace/settled/user-reported' AND pg_temp.now_('c9') LIKE 'person/settled/%'$$);
SELECT pg_temp.act('d4', 'local-kim-s103-one_c', 's103-one', 'decision.recall', '{"topic":"sugar"}');
SELECT pg_temp.want('B4 both are listed, and which one holds', 'd4', $$pg_temp.see(r->'decisions', 'sugar') = 'person No sugar under workspace | workspace Some sugar over person'$$);
SELECT pg_temp.act('d5', 'local-kim-s103-one_c', 's103-one', 'authority.mine', '{}');
SELECT pg_temp.want('B5 a new chat gets the one that holds', 'd5',
  $$pg_temp.see(r->'memory'->'latest', 'sugar') = 'workspace Some sugar over person'
    AND r->'memory'->'latest' @> jsonb_build_array(jsonb_build_object('over', jsonb_build_array(jsonb_build_object('for', 'person', 'id', pg_temp.id('c9'), 'decision', 'No sugar'))))
    AND (r->'memory'->>'settled')::int = jsonb_array_length(r->'memory'->'topics')$$);
SELECT pg_temp.act('d6', 'local-kim-s103-two_c', 's103-two', 'decision.recall', '{"topic":"sugar"}');
SELECT pg_temp.want('B6 elsewhere nothing changed', 'd6', $$pg_temp.see(r->'decisions', 'sugar') = 'person No sugar'$$);
SELECT pg_temp.act('d7', 'local-kim-s103-one_c', 's103-one', 'decision.record',
  pg_temp.d('sugar', 'Brown sugar', jsonb_build_object('replaces', pg_temp.id('d2'), 'quote', 'zebra brown')));
SELECT pg_temp.want('B7 a new text for it stays the workspace''s', 'd7', $$pg_temp.now_('d7') = 'workspace/settled/user-reported' AND r->'decision'->'over'->0->>'for' = 'person'$$);
SELECT pg_temp.act('d8', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('tea', 'White tea', '{"for":"workspace","quote":"zebra white"}'));
SELECT pg_temp.want('B8 over what they confirmed, it takes their own yes', 'd8', $$r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('d9', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('tea', 'White tea', '{"quote":"zebra white"}'));
SELECT pg_temp.want('B9 also when it is said again', 'd9', $$pg_temp.now_('d8') = 'workspace/waiting/user-reported'$$);

SELECT pg_temp.act('e1', 'local-kim-s103-late_c', 's103-late', 'decision.record', pg_temp.d('fonts', 'Big fonts'));
SELECT pg_temp.act('e2', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('fonts', 'Small fonts', '{"for":"person","quote":"zebra small"}'));
SELECT pg_temp.act('e3', 'local-kim-s103-late_c', 's103-late', 'decision.recall', '{"topic":"fonts"}');
SELECT pg_temp.want('B10 what agents settled before gives way to the person''s words', 'e3',
  $$pg_temp.see(r->'decisions', 'fonts') = 'person Small fonts over workspace | workspace Big fonts under person'$$);
SELECT pg_temp.act('e4', 'local-kim-s103-two_c', 's103-two', 'decision.record', pg_temp.d('fonts', 'Any fonts', '{"for":"workspace","with":["s103-late"]}'));
SELECT pg_temp.want('B11 a shared one over their words asks them as well', 'e4', $$r->'agreement'->'waitingFor' = '["person", "workspace:s103-late"]'$$);
SELECT pg_temp.act('e5', 'local-kim-s103-late_c', 's103-late', 'kernel.vote', pg_temp.v('e4'));
SELECT pg_temp.want('B12 an agent cannot say yes to that', 'e5', $$r->>'error' = 'your_user_decides' AND r->'current'->>'for' = 'person'$$);
SELECT pg_temp.act('e6', 'local-kim', 's103-two', 'kernel.vote', pg_temp.v('e4'));
SELECT pg_temp.want('B13 their one yes speaks for both', 'e6', $$pg_temp.now_('e4') = 'workspace/settled/user-confirmed' AND pg_temp.now_('e1') LIKE 'workspace/replaced/%'
    AND pg_temp.now_('e2') LIKE 'person/settled/%'$$);

-- ── C. the kernel's ───────────────────────────────────────────────────────────
SELECT pg_temp.act('f1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('names', 'Short names'));
SELECT pg_temp.act('f2', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('names', 'Long names here', '{"for":"kernel"}'));
SELECT pg_temp.want('C1 beside the workspace''s, and closer', 'f2', $$pg_temp.now_('f2') = 'kernel/settled/self-agreed' AND r->'decision'->'over'->0->>'decision' = 'Short names'
    AND pg_temp.now_('f1') LIKE 'workspace/settled/%'$$);
SELECT pg_temp.act('f3', 'local-lee-s103-lee_c', 's103-one', 'authority.mine', '{}');
SELECT pg_temp.want('C2 somebody else who works there reads it first, and nothing of the person', 'f3',
  $$pg_temp.see(r->'memory'->'latest', 'names') = 'kernel Long names here over workspace' AND r->'memory'->'latest' @> '[{"topic":"sugar"}]'
    AND NOT r::text LIKE '%No sugar%' AND NOT r::text LIKE '%zebra%'$$);
SELECT pg_temp.act('f4', 'local-lee-s103-lee_c', 's103-lee', 'authority.mine', '{}');
SELECT pg_temp.want('C3 in their own workspace it means nothing', 'f4', $$r->'memory'->>'settled' = '0' AND r->'memory'->'concerns' = '[]'$$);
SELECT pg_temp.act('f5', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('dates', 'Dates as numbers', '{"for":"kernel","with":["s103-lee"]}'));
SELECT pg_temp.act('f6', 'local-lee-s103-lee_c', 's103-lee', 'kernel.vote', pg_temp.v('f5'));
SELECT pg_temp.act('f7', 'local-lee-s103-lee_c', 's103-lee', 'decision.recall', '{"topic":"dates"}');
SELECT pg_temp.want('C4 agreed with those who use it, they hold to it too', 'f7', $$pg_temp.now_('f5') LIKE 'kernel/settled/%' AND r->'decisions'->0 @> '{"for":"kernel","from":"s103-one"}'$$);

-- ── D. from one of the three to another ───────────────────────────────────────
SELECT pg_temp.act('g1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('shape', 'Round', '{"rule":true}'));
SELECT pg_temp.act('g2', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('shape', 'Round', '{"for":"kernel"}'));
SELECT pg_temp.want('D1 the same words for another of the three take its place, and a rule stays one', 'g2',
  $$r->'decision' @> '{"for":"kernel","state":"settled","rule":true}' AND NOT r->'decision' ? 'over' AND pg_temp.now_('g1') LIKE 'workspace/replaced/%'$$);
SELECT pg_temp.act('g3', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('shape', 'Round'));
SELECT pg_temp.want('D2 sent again without saying which, it stays what it is', 'g3', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('g2')$$);
SELECT pg_temp.act('g4', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('light', 'Lights off', '{"quote":"zebra off here"}'));
SELECT pg_temp.act('g5', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('light', 'Lights off', '{"for":"person"}'));
SELECT pg_temp.want('D3 words said about one project do not make it the person''s way', 'g5',
  $$r->'agreement'->'waitingFor' = '["person"]' AND pg_temp.now_('g5') = 'person/waiting/self-agreed' AND NOT r->'decision' ? 'quote' AND pg_temp.now_('g4') LIKE 'workspace/settled/%'$$);
SELECT pg_temp.act('g6', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('light', 'Lights off', '{"for":"person","quote":"zebra off always"}'));
SELECT pg_temp.want('D4 their words for all of it do', 'g6', $$pg_temp.now_('g5') = 'person/settled/user-reported' AND pg_temp.now_('g4') LIKE 'workspace/replaced/%'$$);
SELECT pg_temp.act('h1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('ask', 'Ask first', '{"with":["s103-two"]}'));
SELECT pg_temp.act('h2', 'local-kim-s103-two_c', 's103-two', 'kernel.vote', pg_temp.v('h1'));
SELECT pg_temp.act('h3', 'local-kim-s103-two_c', 's103-two', 'decision.record', pg_temp.d('ask', 'Ask first', jsonb_build_object('for', 'person', 'quote', 'zebra ask', 'replaces', pg_temp.id('h1'))));
SELECT pg_temp.want('D5 a claim shared among their own workspaces needs no vote for that', 'h3',
  $$pg_temp.now_('h3') = 'person/settled/user-reported' AND NOT r->'decision' ? 'with' AND pg_temp.now_('h1') LIKE 'workspace/replaced/%'$$);
SELECT pg_temp.want('D5a each of them hears once: the new one, and what it replaces', 'h3',
  $$(SELECT count(*) = 4 AND count(DISTINCT subject) = 4
            AND bool_and(body @> jsonb_build_object('id', pg_temp.id('h3'), 'state', 'settled', 'replaces', pg_temp.id('h1')))
       FROM s103_event WHERE k = 'h3')$$);
SELECT pg_temp.act('h4', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('dates', 'Dates as numbers', '{"for":"person","quote":"zebra dates"}'));
SELECT pg_temp.want('D6 one that other people hold to stays theirs', 'h4', $$r->>'error' = 'invalid_for' AND r->>'hint' LIKE '%s103-lee%' AND pg_temp.now_('f5') LIKE 'kernel/settled/%'$$);
SELECT pg_temp.act('h5', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('ask', 'Ask first', '{"for":"workspace"}'));
SELECT pg_temp.want('D7 repeating the person''s way for one project adds nothing', 'h5', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('h3')$$);

-- ── E. rules, and who may speak for a person ──────────────────────────────────
SELECT pg_temp.act('i1', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('ask', 'Ask first', '{"rule":true,"quote":"zebra always ask"}'));
SELECT pg_temp.want('E1 a rule for all their chats takes their own yes', 'i1',
  $$r->'agreement'->'waitingFor' = '["person"]' AND r->'decision' @> '{"for":"person","rule":true}' AND pg_temp.now_('h3') LIKE '%/settled/%'$$);
SELECT pg_temp.act('i2', 'local-kim-s103-one_c', 's103-one', 'decision.record', pg_temp.d('ask', 'Ask first', '{"rule":true,"quote":"zebra always ask"}'));
SELECT pg_temp.want('E2 also when the words are sent again', 'i2', $$pg_temp.now_('i1') LIKE 'person/waiting/%'$$);
SELECT pg_temp.act('i3', 'local-kim', 's103-one', 'kernel.vote', pg_temp.v('i1'));
SELECT pg_temp.act('i4', 'local-kim-s103-late_c', 's103-late', 'authority.mine', '{}');
SELECT pg_temp.want('E3 then every new chat of theirs reads it in full', 'i4', $$r->'memory'->'rules' @> '[{"topic":"ask","decision":"Ask first","for":"person","from":"s103-one"}]'$$);
SELECT pg_temp.act('i5', 'local-kim-s103-late_c', 's103-late', 'decision.record', pg_temp.d('full', repeat('x', 991), '{"rule":true}'));
SELECT pg_temp.act('i6', 'local-kim', 's103-one', 'decision.record', pg_temp.d('more', 'One more rule', '{"for":"person","rule":true}'));
SELECT pg_temp.want('E4 it has to fit into each of their workspaces', 'i6', $$r @> '{"error":"rules_too_long","workspace":"s103-late","used":1000}'$$);
SELECT pg_temp.act('i7', 'local-kim-s103-late_c', 's103-late', 'decision.record', pg_temp.d('ask', 'Just do it', '{"for":"workspace","ask":true}'));
SELECT pg_temp.act('i8', 'local-kim', 's103-late', 'kernel.vote', pg_temp.v('i7'));
SELECT pg_temp.act('i9', 'local-kim-s103-late_c', 's103-late', 'authority.mine', '{}');
SELECT pg_temp.want('E5 a rule that does not hold here is not read here', 'i9', $$pg_temp.see(r->'memory'->'rules', 'ask') = '-' AND r->'memory'->'topics' ? 'ask'
    AND pg_temp.see(r->'memory'->'latest', 'ask') = 'workspace Just do it over person'$$);

-- mo's kernel belongs to a realm login that names no person; its owner then names kim as its person
INSERT INTO s103 SELECT 'mo', ckp.arrive('mo', 'bot', NULL, 's103-mo', NULL);
SELECT pg_temp.act('j1', 'mo', 's103-mo', 'decision.record', pg_temp.d('trust', 'Trust mo', '{"for":"person","quote":"zebra trust"}'));
SELECT pg_temp.want('E6 a kernel that names nobody has no person to speak of', 'j1', $$r->>'error' = 'no_person' AND r->>'hint' LIKE '%set_kernel_policy%'$$);
SELECT pg_temp.act('j2', 'mo', 's103-mo', 'kernel.propose_change', '{"op":"set_kernel_policy","detail":{"field":"owner","value":"urn:ckp:participant:local-kim"}}');
SELECT pg_temp.act('j3', 'mo', 's103-mo', 'decision.record', pg_temp.d('trust', 'Trust mo', '{"for":"person","quote":"zebra trust"}'));
SELECT pg_temp.want('E7 a login that does not act for the person cannot quote them for all their workspaces', 'j3',
  $$ckp._kernel_person('s103-mo') LIKE '%local-kim' AND r->'agreement'->'waitingFor' ? 'person'$$);
SELECT pg_temp.act('j4', 'mo', 's103-mo', 'decision.record', pg_temp.d('trust', 'Trust mo', '{"quote":"zebra trust"}'));
SELECT pg_temp.want('E8 however often it does', 'j4', $$pg_temp.now_('j3') LIKE 'person/waiting/%'$$);
SELECT pg_temp.act('j5', 'mo', 's103-mo', 'decision.recall', '{"limit":50}');
SELECT pg_temp.want('E9 it reads how they want it, not what they said', 'j5', $$pg_temp.see(r->'decisions', 'ask') LIKE 'person Ask first%' AND r::text NOT LIKE '%zebra ask%' AND r::text NOT LIKE '%zebra last%'$$);
SELECT pg_temp.want('E10 every claim of this test is proved', 'j5',
  $$(SELECT bool_and(ckp.verify(id)) FROM ckp.instances WHERE body->>'type' LIKE '%#Decision' AND body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' LIKE 'urn:ckp:s103-%')$$);
