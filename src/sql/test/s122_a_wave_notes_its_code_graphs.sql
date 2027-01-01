-- s122_a_wave_notes_its_code_graphs.sql — A WAVE NOTES WHICH GRAPH OF THE CODE BELONGS TO IT (0.6.6).
--
-- Part A: a workspace notes the graph of a commit, made at the start of a wave, at its end or for a release.
-- Part B: who may, what is refused, and that only the command writes such a note.
-- Part C: a copy of the workspace has its notes, and a file brings them back.
--
-- The graph itself lies in a database of its own. The door never looks into it. Same method as s119.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s122 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s122_event (k text, subject text);
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s122-[a-z]+)_')), true);
  INSERT INTO s122 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s122_event SELECT p_k, subject FROM ckp.outbox WHERE seq > v_seq;
END $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s122 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's122 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's122 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM s122 WHERE k = p_k $$;
-- the note about a graph: its moment, and a letter that stands for the commit, the address and the checksum
CREATE FUNCTION pg_temp.graph(p_moment text, p_x text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('graph', jsonb_build_object('moment', p_moment, 'commit', repeat(p_x, 40), 'address', 'https://example.org/id/plan/build/'||p_x,
                                                        'digest', 'sha256:'||repeat(p_x, 64))) $$;

INSERT INTO s122 SELECT 'ann', ckp.arrive('local-ann', 'human', NULL, NULL, NULL);
INSERT INTO s122 SELECT 'ben', ckp.arrive('local-ben', 'human', NULL, NULL, NULL);
INSERT INTO s122 SELECT 'in-'||w||c, ckp.arrive('local-ann-s122-'||w||'_'||c, 'bot', 'local-ann', 's122-'||w, 'x/s122-'||w)
  FROM (VALUES ('one','a'), ('two','c'), ('two','c2'), ('three','d')) x(w, c);
INSERT INTO s122 SELECT 'in-ben', ckp.arrive('local-ben-s122-ben_e', 'bot', 'local-ben', 's122-ben', 'x/s122-ben');
SELECT pg_temp.act('hi-'||c, 'ann-s122-'||w||'_'||c, 'authority.mine', jsonb_build_object('threadName', 'Chat '||c, 'tool', 'claude-code'))
  FROM (VALUES ('one','a'), ('two','c'), ('two','c2'), ('three','d')) x(w, c) \g /dev/null
SELECT pg_temp.act('open', 'ann-s122-one_a', 'wave.open', '{"name":"s122 Plan","goal":"Build it"}') \g /dev/null
SELECT pg_temp.act('join-'||c, 'ann-s122-'||w||'_'||c, 'wave.join', '{"wave":"s122 Plan","quote":"join it"}')
  FROM (VALUES ('one','a'), ('two','c'), ('two','c2')) x(w, c) \g /dev/null

-- ── A. the graph of a commit ──────────────────────────────────────────────────
SELECT pg_temp.want('A1 a client can see that the door takes it', 'hi-a', $$r->'accepts'->'wave.update' ? 'graph'$$);
SELECT pg_temp.act('a2', 'ann-s122-one_a', 'wave.status');
SELECT pg_temp.want('A2 a wave without one says so', 'a2', $$r->'graphs' = '[]'$$);
SELECT pg_temp.act('a3', 'ann-s122-one_a', 'wave.update', pg_temp.graph('start', 'a'));
SELECT pg_temp.want('A3 noted, with the workspace, who and when', 'a3', $$r->>'ok' = 'true' AND NOT r ? 'already'
  AND r->'graph' @> (pg_temp.graph('start', 'a')->'graph' || '{"workspace":"s122-one","by":{"workspace":"s122-one","chat":"a","name":"Chat a"}}')
  AND r->'graph'->>'at' ~ '^20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ$' AND r->'graph'->>'id' LIKE 'ckp://CodeGraph#codegraph-%'$$);
SELECT pg_temp.want('A4 it is a record of its workspace, one of the law, and proved', 'a3', $$(SELECT ckp.verify(i.id) AND ckp._record_kernel(i.body) = 's122-one'
  AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#conformsToShape' IS NOT NULL FROM ckp.instances i WHERE i.body->>'@id' = r->'graph'->>'id')$$);
SELECT pg_temp.want('A5 the wave is as it was, and nobody is called because of it', 'a3', $$r->'wave' = pg_temp.r('open')->'wave'
  AND NOT EXISTS (SELECT 1 FROM s122_event e WHERE e.k = 'a3' AND e.subject LIKE '%.wave')$$);
SELECT pg_temp.act('a6', 'ann-s122-one_a', 'wave.update', pg_temp.graph('start', 'a'));
SELECT pg_temp.want('A6 the same again changes nothing', 'a6', $$r->>'already' = 'true' AND r->'graph' = pg_temp.r('a3')->'graph'$$);
SELECT pg_temp.act('a7', 'ann-s122-two_c', 'wave.update', pg_temp.graph('start', 'b'));
SELECT pg_temp.act('a8', 'ann-s122-two_c2', 'wave.update', pg_temp.graph('start', 'c'));
SELECT pg_temp.want('A7 a workspace has one graph for each moment: another chat of it puts a wrong one right', 'a8', $$r->'graph'->>'id' = pg_temp.r('a7')->'graph'->>'id'
  AND r->'graph'->>'commit' = repeat('c', 40) AND r->'graph'->'by'->>'chat' = 'c2'$$);
SELECT pg_temp.act('a9', 'ann-s122-one_a', 'wave.update', '{"goal":"Build it well"}' || pg_temp.graph('end', 'd'));
SELECT pg_temp.want('A8 together with something else', 'a9', $$r->'wave'->>'goal' = 'Build it well' AND r->'graph'->>'moment' = 'end' AND NOT r ? 'already'$$);
SELECT pg_temp.act('a10', 'ann-s122-one_a', 'wave.update', pg_temp.graph('release', 'd'));
SELECT pg_temp.act('a11', 'ann-s122-three_d', 'wave.status', '{"wave":"s122 Plan"}');
SELECT pg_temp.want('A9 whoever looks sees them all, by workspace and from the start on', 'a11', $$(SELECT string_agg(x->>'workspace'||':'||(x->>'moment')||':'||left(x->>'commit', 1), ' ' ORDER BY n)
  FROM jsonb_array_elements(r->'graphs') WITH ORDINALITY g(x, n)) = 's122-one:start:a s122-one:end:d s122-one:release:d s122-two:start:c'$$);

-- ── B. who, and what is refused ───────────────────────────────────────────────
SELECT pg_temp.act('b1', 'ann-s122-three_d', 'wave.update', '{"wave":"s122 Plan"}' || pg_temp.graph('start', 'e'));
SELECT pg_temp.want('B1 a chat without a seat notes nothing', 'b1', $$r->>'error' = 'no_seat'$$);
SELECT pg_temp.act('b2', 'ben-s122-ben_e', 'wave.update', '{"wave":"s122 Plan"}' || pg_temp.graph('start', 'e'));
SELECT pg_temp.want('B2 another person has no wave of this name', 'b2', $$r->>'error' = 'wave_unknown'$$);
SELECT pg_temp.act('b3', 'ann', 'wave.update', '{"wave":"s122 Plan"}' || pg_temp.graph('start', 'e'), 's122-three');
SELECT pg_temp.want('B3 the person does it for the kernel they speak to', 'b3', $$r->'graph' @> '{"workspace":"s122-three","by":{"person":true}}'$$);
SELECT pg_temp.act('b4'||n, 'ann-s122-one_a', 'wave.update', jsonb_build_object('graph', g)) FROM (VALUES
  (1, '"start"'::jsonb), (2, pg_temp.graph('middle', 'a')->'graph'), (3, (pg_temp.graph('start', 'a')->'graph') - 'commit'), (4, (pg_temp.graph('start', 'a')->'graph') - 'digest'),
  (5, (pg_temp.graph('start', 'a')->'graph') - 'address'), (6, pg_temp.graph('start', 'a')->'graph' || '{"commit":"main"}'), (7, pg_temp.graph('start', 'a')->'graph' || '{"digest":"abc"}'),
  (8, pg_temp.graph('start', 'a')->'graph' || '{"address":"https://example.org/a> <b"}'), (9, pg_temp.graph('start', 'a')->'graph' || '{"text":"<a> <b> <c> ."}'),
  (10, pg_temp.graph('start', 'a')->'graph' || '{"address":"urn:ckp:s122-one/kernel/ck"}'), (11, pg_temp.graph('start', 'a')->'graph' || '{"address":17}'),
  (12, pg_temp.graph('start', 'a')->'graph' || jsonb_build_object('address', 'https://example.org/'||repeat('x', 500)))) x(n, g);
SELECT pg_temp.want('B4 a moment, a commit, an address that is not one of the door and a checksum, nothing else', 'b41',
  $$(SELECT count(*) FILTER (WHERE s.r->>'error' = 'invalid_graph' AND s.r->>'hint' LIKE '%sha256:%') FROM s122 s WHERE s.k ~ '^b4\d+$') = 12$$);
SELECT pg_temp.act('b5', 'ann-s122-one_a', 'instance.create', jsonb_build_object('type', 'https://conceptkernel.org/ontology/v3.11/core#CodeGraph',
  'inWave', pg_temp.r('open')->'wave'->'id', 'graphMoment', 'start', 'graphCommit', repeat('f', 40), 'graphAddress', 'https://example.org/f', 'graphDigest', 'sha256:'||repeat('f', 64)));
SELECT pg_temp.want('B5 no other command writes one', 'b5', $$r->>'ok' = 'false' AND r::text LIKE '%wave.update%'$$);
SELECT pg_temp.act('b6', 'ann-s122-one_a', 'instance.retire', jsonb_build_object('id', pg_temp.r('a3')->'graph'->'id', 'reason', 'wrong'));
SELECT pg_temp.want('B6 or takes one away', 'b6', $$r->>'error' = 'governed_record' AND r->>'hint' LIKE '%wave.update%'$$);

-- ── C. it outlives the door ───────────────────────────────────────────────────
SELECT pg_temp.act('close', 'ann-s122-one_a', 'wave.close', '{"wave":"s122 Plan","reason":"done"}') \g /dev/null
SELECT pg_temp.act('c1', 'ann', 'wave.update', pg_temp.graph('end', 'e') || '{"wave":"s122 Plan"}', 's122-one');
SELECT pg_temp.want('C1 a closed wave takes none', 'c1', $$r->>'error' = 'wave_closed'$$);
SELECT pg_temp.act('c2', 'ann-s122-two_c', 'wave.status', '{"wave":"s122 Plan"}');
SELECT pg_temp.want('C2 and still shows what it had', 'c2', $$jsonb_array_length(r->'graphs') = 5$$);
SELECT pg_temp.act('c3', 'ann-s122-two_c', 'kernel.copy');
CREATE TEMP TABLE s122_file AS SELECT x AS rec FROM s122, jsonb_array_elements(r->'records') x WHERE k = 'c3' AND x->'body'->>'type' LIKE '%#CodeGraph';
SELECT pg_temp.want('C3 a copy has those of its own workspace', 'c3', $$(SELECT count(*) = 1 AND bool_and(NOT rec ? 'from' AND rec->'body'->>'https://conceptkernel.org/ontology/v3.11/core#graphCommit' = repeat('c', 40)) FROM s122_file)$$);
-- lost: the record and what belongs to it go away underneath the door
DELETE FROM ckp.ledger WHERE instance_id IN (SELECT rec->>'id' FROM s122_file); DELETE FROM ckp.proof WHERE about IN (SELECT rec->>'id' FROM s122_file);
DELETE FROM ckp.instances WHERE id IN (SELECT rec->>'id' FROM s122_file);
SELECT pg_temp.act('c4', 'ann-s122-two_c', 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat('0', 64), 'records', (SELECT jsonb_agg(rec) FROM s122_file)));
SELECT pg_temp.want('C4 and the file brings it back', 'c4', $$r @> '{"ok":true,"restored":1,"refused":[]}'$$);
SELECT pg_temp.act('c5', 'ann-s122-two_c', 'wave.status', '{"wave":"s122 Plan"}');
SELECT pg_temp.want('C5 as it was, with the same id, the same chat and the same time', 'c5', $$r->'graphs' = pg_temp.r('c2')->'graphs'$$);
SELECT pg_temp.want('C6 every one of these records is proved', 'c5', $$(SELECT bool_and(ckp.verify(i.id)) AND count(*) = 5 FROM ckp.instances i
  WHERE i.body->>'type' LIKE '%#CodeGraph' AND i.body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' LIKE 'urn:ckp:s122-%')$$);
\echo s122 PASS — a wave notes its code graphs
