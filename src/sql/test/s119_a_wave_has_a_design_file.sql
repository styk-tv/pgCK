-- s119_a_wave_has_a_design_file.sql — A WAVE SAYS WHERE ITS DESIGN FILE IS (0.6.6).
--
-- Part A: the place and the checksum are given when it is opened, or later.
-- Part B: every chat in the wave hears that the file is another one now, and nobody else does.
-- Part C: who may change it, and what is refused.
--
-- The door never opens the file. Same method as s104: every act goes through the function the bridge calls.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s119 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s119_event (k text, subject text, body jsonb);
-- p_who is the login after "local-": "ann-s119-one_a" is chat a of ann's workspace s119-one
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s119-[a-z]+)_')), true);
  INSERT INTO s119 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s119_event SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb FROM ckp.outbox WHERE seq > v_seq;
END $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s119 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's119 FAIL (%): wanted % — got % — events %', p_step, p_cond, v_r,
    (SELECT jsonb_agg(jsonb_build_array(subject, body)) FROM s119_event WHERE k = p_k AND subject ~ '\.wave$'); END IF;
  RAISE NOTICE 's119 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM s119 WHERE k = p_k $$;
-- a design of which only the last two characters of the checksum matter here
CREATE FUNCTION pg_temp.file(p_place text, p_end text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('design', jsonb_build_object('place', p_place, 'digest', 'sha256:'||repeat('0', 62)||p_end)) $$;
-- the notices about what a wave says, as "workspace:chat:what"
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(substring(subject from 's119-([a-z]+)\.wave$')||':'||(body->>'chat')||':'||COALESCE(body->>'what', body->>'state'), ' '
                             ORDER BY subject COLLATE "C", body->>'chat' COLLATE "C"), '-') FROM s119_event WHERE k = p_k AND subject LIKE '%.wave' $$;

-- ann has three workspaces; ben has one
INSERT INTO s119 SELECT 'ann', ckp.arrive('local-ann', 'human', NULL, NULL, NULL);
INSERT INTO s119 SELECT 'ben', ckp.arrive('local-ben', 'human', NULL, NULL, NULL);
INSERT INTO s119 SELECT 'in-'||w||c, ckp.arrive('local-ann-s119-'||w||'_'||c, 'bot', 'local-ann', 's119-'||w, 'x/s119-'||w)
  FROM (VALUES ('one','a'), ('one','b'), ('two','c'), ('two','c2'), ('three','d')) x(w, c);
INSERT INTO s119 SELECT 'in-ben', ckp.arrive('local-ben-s119-ben_e', 'bot', 'local-ben', 's119-ben', 'x/s119-ben');
SELECT pg_temp.act('hi-'||c, 'ann-s119-'||w||'_'||c, 'authority.mine', jsonb_build_object('threadName', 'Chat '||c, 'tool', 'claude-code'))
  FROM (VALUES ('one','a'), ('one','b'), ('two','c'), ('two','c2'), ('three','d')) x(w, c) \g /dev/null

-- ── A. a wave says where its file is ──────────────────────────────────────────
SELECT pg_temp.act('a1', 'ann-s119-one_a', 'authority.mine');
SELECT pg_temp.want('A1 a client can see that the door takes it', 'a1', $$r->'accepts'->'wave.open' ? 'design' AND r->'accepts'->'wave.update' @> '["wave","goal","design"]'$$);
SELECT pg_temp.act('a2', 'ann-s119-one_a', 'wave.open', '{"name":"s119 Plan","goal":"Build it"}' || pg_temp.file('file:docs/PLAN.md', 'a1'));
SELECT pg_temp.want('A2 given when it is opened, with who and when, and with the workspace in front', 'a2', $$r->>'ok' = 'true'
  AND r->'wave'->'design' @> jsonb_build_object('place', 's119-one/file:docs/PLAN.md', 'digest', 'sha256:'||repeat('0', 62)||'a1')
  AND r->'wave'->'design'->'by' = '{"workspace":"s119-one","chat":"a","name":"Chat a"}' AND r->'wave'->'design'->>'at' ~ '^20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ$'$$);
SELECT pg_temp.want('A3 nobody is in it yet, so nobody is told', 'a2', $$pg_temp.told('a2') = '-'$$);
SELECT pg_temp.want('A4 the record is one of the law and is proved', 'a2', $$(SELECT ckp.verify(i.id) AND i.body ? 'https://conceptkernel.org/ontology/v3.11/core#designPlace'
  FROM ckp.instances i WHERE i.body->>'@id' = r->'wave'->>'id')$$);
SELECT pg_temp.act('a5', 'ann-s119-one_b', 'wave.open', '{"name":"s119 Plan"}' || pg_temp.file('file:docs/OTHER.md', 'b1'));
SELECT pg_temp.want('A5 opening it again changes nothing, and the reply says what would', 'a5', $$r->>'already' = 'true' AND r->'wave'->'design' = pg_temp.r('a2')->'wave'->'design' AND r->>'hint' LIKE '%wave.update%'$$);
SELECT pg_temp.act('a6', 'ann-s119-one_b', 'wave.open', '{"name":"s119 Bare"}');
SELECT pg_temp.want('A6 a wave without one is as before', 'a6', $$r->>'ok' = 'true' AND NOT r->'wave' ? 'design'$$);

-- ── B. the file changes ───────────────────────────────────────────────────────
SELECT pg_temp.act('b1'||c, 'ann-s119-'||w||'_'||c, 'wave.join', '{"wave":"s119 Plan","quote":"join it"}') FROM (VALUES ('one','a'), ('two','c'), ('two','c2')) x(w, c);
SELECT pg_temp.want('B1 who joins sees it', 'b1c', $$r->'wave'->'design' = pg_temp.r('a2')->'wave'->'design'$$);
SELECT pg_temp.act('b2', 'ann-s119-one_a', 'wave.invite', '{"wave":"s119 Plan","workspace":"s119-three","chat":"d","quote":"and three"}');
SELECT pg_temp.act('b3', 'ann-s119-two_c', 'wave.update', pg_temp.file('file:docs/PLAN.md', 'c1'));
SELECT pg_temp.want('B2 a chat of another workspace names its own file, and the wave of this chat is meant', 'b3', $$r->>'ok' = 'true' AND NOT r ? 'already'
  AND r->'wave' @> '{"name":"s119 Plan","goal":"Build it","from":"s119-one","state":"open","design":{"place":"s119-two/file:docs/PLAN.md","by":{"workspace":"s119-two","chat":"c"}}}'$$);
SELECT pg_temp.want('B3 every other chat in the wave hears it once, and who is only invited sees it when it joins', 'b3', $$pg_temp.told('b3') = 'one:a:design two:c2:design'$$);
SELECT pg_temp.want('B4 the notice says which wave, which file and who', 'b3', $$(SELECT bool_and(e.body->>'name' = 's119 Plan' AND e.body->'wave'->>'id' = r->'wave'->>'id'
  AND e.body->'wave'->'design' = r->'wave'->'design') FROM s119_event e WHERE e.k = 'b3' AND e.subject LIKE '%.wave')$$);
SELECT pg_temp.want('B5 it has nothing in it that an older client takes for a lost seat', 'b3', $$NOT EXISTS (SELECT 1 FROM s119_event e WHERE e.k = 'b3' AND e.subject LIKE '%.wave' AND (e.body ? 'state' OR e.body->'wave' ? 'name'))$$);
SELECT pg_temp.act('b6', 'ann-s119-two_c2', 'wave.update', pg_temp.file('s119-two/file:docs/PLAN.md', 'c1'));
SELECT pg_temp.want('B6 the same file again changes nothing and tells nobody', 'b6', $$r->>'already' = 'true' AND r->'wave'->'design' = pg_temp.r('b3')->'wave'->'design' AND pg_temp.told('b6') = '-'$$);
SELECT pg_temp.act('b7', 'ann-s119-one_a', 'wave.update', '{"wave":"s119 plan"}' || pg_temp.file('s119-two/file:docs/PLAN.md', 'c2'));
SELECT pg_temp.want('B7 another text in the same file is another checksum', 'b7', $$r->'wave'->'design'->>'digest' LIKE '%c2' AND r->'wave'->'design'->'by'->>'chat' = 'a' AND pg_temp.told('b7') = 'two:c:design two:c2:design'$$);
SELECT pg_temp.act('b8', 'ann-s119-two_c', 'wave.update', '{"goal":"Build it well"}');
SELECT pg_temp.want('B8 what it is for can change too', 'b8', $$r->'wave'->>'goal' = 'Build it well' AND r->'wave'->'design' = pg_temp.r('b7')->'wave'->'design' AND pg_temp.told('b8') = 'one:a:goal two:c2:goal'$$);
SELECT pg_temp.act('b9', 'ann-s119-three_d', 'wave.status', '{"wave":"s119 Plan"}');
SELECT pg_temp.want('B9 whoever looks sees the last one, and every seat is as it was', 'b9', $$r->'wave' = pg_temp.r('b8')->'wave' AND (SELECT count(*) FROM jsonb_array_elements(r->'seats')) = 4$$);

-- ── C. who, and what is refused ───────────────────────────────────────────────
SELECT pg_temp.act('c1', 'ann-s119-three_d', 'wave.update', '{"wave":"s119 Plan"}' || pg_temp.file('file:docs/PLAN.md', 'd1'));
SELECT pg_temp.want('C1 a chat that is only invited changes nothing', 'c1', $$r->>'error' = 'no_seat' AND r->>'hint' LIKE '%wave.join%'$$);
SELECT pg_temp.act('c2', 'ann-s119-one_b', 'wave.update', pg_temp.file('file:docs/PLAN.md', 'd1'));
SELECT pg_temp.want('C2 nor does one that is in no wave', 'c2', $$r->>'error' = 'no_seat'$$);
SELECT pg_temp.act('c3', 'ann', 'wave.update', '{"wave":"s119 Plan"}' || pg_temp.file('file:docs/PLAN.md', 'd2'), 's119-one');
SELECT pg_temp.want('C3 the person does, and all the chats hear it', 'c3', $$r->'wave'->'design' @> '{"place":"s119-one/file:docs/PLAN.md","by":{"person":true}}' AND pg_temp.told('c3') = 'one:a:design two:c:design two:c2:design'$$);
SELECT pg_temp.act('c4', 'ben-s119-ben_e', 'wave.update', '{"wave":"s119 Plan"}' || pg_temp.file('file:x.md', 'd3'));
SELECT pg_temp.want('C4 another person has no wave of this name', 'c4', $$r->>'error' = 'wave_unknown'$$);
SELECT pg_temp.act('c5', 'ann-s119-one_a', 'wave.update', '{}');
SELECT pg_temp.want('C5 something has to be given', 'c5', $$r @> '{"error":"missing_param","param":"design"}'$$);
SELECT pg_temp.act('c6'||n, 'ann-s119-one_a', 'wave.update', jsonb_build_object('design', d)) FROM (VALUES
  (1, '"docs/PLAN.md"'::jsonb), (2, '{"place":"file:docs/PLAN.md"}'), (3, jsonb_build_object('digest', 'sha256:'||repeat('0', 64))),
  (4, jsonb_build_object('place', 'file:docs/PLAN.md', 'digest', repeat('0', 64))), (5, jsonb_build_object('place', 'command:cat x', 'digest', 'sha256:'||repeat('0', 64))),
  (6, jsonb_build_object('place', 'docs/PLAN.md', 'digest', 'sha256:'||repeat('0', 64))), (7, jsonb_build_object('place', 'file:docs/', 'digest', 'sha256:'||repeat('0', 64))),
  (8, jsonb_build_object('place', E'file:a\nb', 'digest', 'sha256:'||repeat('0', 64))), (9, jsonb_build_object('place', 'file:a', 'digest', 'sha256:'||repeat('0', 64), 'text', 'the plan itself'))) x(n, d);
SELECT pg_temp.want('C6 a file and its checksum, nothing else, and never the text', 'c61', $$(SELECT count(*) FILTER (WHERE s.r->>'error' = 'invalid_design' AND s.r->>'hint' LIKE '%sha256:%') FROM s119 s WHERE s.k ~ '^c6\d$') = 9$$);
SELECT pg_temp.act('c7', 'ann-s119-one_a', 'wave.update', pg_temp.file('s119-nowhere/file:x.md', 'd4'));
SELECT pg_temp.want('C7 in a workspace that is there', 'c7', $$r @> '{"error":"unknown_workspace","workspace":"s119-nowhere"}'$$);
SELECT pg_temp.act('c8', 'ann-s119-one_a', 'wave.update', jsonb_build_object('goal', repeat('x', 201)));
SELECT pg_temp.want('C8 a goal has its length', 'c8', $$r @> '{"error":"too_long","field":"goal"}'$$);
SELECT pg_temp.act('c9', 'ann-s119-one_a', 'wave.close', '{"wave":"s119 Plan","reason":"done"}');
SELECT pg_temp.want('C9 closed, it still says where its file was', 'c9', $$r->'wave'->>'state' = 'closed' AND r->'wave'->'design' = pg_temp.r('c3')->'wave'->'design'$$);
SELECT pg_temp.act('c10', 'ann', 'wave.update', '{"wave":"s119 Plan"}' || pg_temp.file('file:docs/PLAN.md', 'd5'), 's119-one');
SELECT pg_temp.want('C10 and stays as it ended', 'c10', $$r->>'error' = 'wave_closed'$$);
SELECT pg_temp.want('C11 every one of these records is proved', 'c9', $$(SELECT bool_and(ckp.verify(i.id)) AND count(*) >= 6 FROM ckp.instances i
  WHERE i.body->>'type' ~ '#(Wave|Seat)$' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' LIKE 'urn:ckp:s119-%')$$);
SELECT pg_temp.act('c12', 'ann-s119-one_a', 'kernel.copy');
SELECT pg_temp.want('C12 and a copy of the workspace has it', 'c12', $$(SELECT count(*) FROM jsonb_array_elements(r->'records') x
  WHERE x->'body'->>'https://conceptkernel.org/ontology/v3.11/core#designPlace' = 's119-one/file:docs/PLAN.md') = 1$$);
