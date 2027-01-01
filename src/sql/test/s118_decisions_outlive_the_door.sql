-- s118 — kernel.copy and kernel.restore: a door can be lost with everything that was decided on it. A workspace keeps
-- a copy on its own side and puts it back on a new one.
--
-- Part A: what a copy has. Part B: the door is lost, and two files bring everything back. Part C: a file says no yes
-- for the person. Part D: a file that was changed, or is not one's own. Part E: afterwards life goes on. Part F: a file
-- without the words a person said, as one may be kept in a repository, and then the full one.
\set ON_ERROR_STOP on
SET client_min_messages = notice;

CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.ok(p_what text, p_ok boolean, p_got text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS TRUE THEN RAISE NOTICE 's118 PASS (%)', p_what; ELSE RAISE EXCEPTION 's118 FAIL (%): %', p_what, p_got; END IF; END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
-- "kay-s118-one_a" is chat a of workspace one, "kay" the person, "was-kay" the login of workspace one before there were keys
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb; v_sub text := CASE WHEN p_who LIKE 'was-%' THEN p_who ELSE 'local-'||p_who END;
BEGIN
  PERFORM set_config('ckp.requester', ckp._identity(v_sub), true), set_config('ckp.connection', v_sub, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s118-[a-z]+)'), 's118-one'), true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->'objection'->>'id', r->'wave'->>'id', r->>'id') FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.claim(p_k text, p_who text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.record', jsonb_build_object('topic', p_k, 'decision', 'The claim '||p_k, 'reason', 'because of '||p_k) || p_more) $$;
CREATE FUNCTION pg_temp.vote(p_k text, p_who text, p_claim text, p_value text DEFAULT 'approve') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'kernel.vote', jsonb_build_object('about', pg_temp.id(p_claim), 'value', p_value, 'reason', 'as I see it')) $$;
-- a record of a copy, by the topic of the claim
CREATE FUNCTION pg_temp.rec(p_k text, p_iri text) RETURNS jsonb LANGUAGE sql AS $$ SELECT x FROM res, jsonb_array_elements(r->'records') x WHERE k = p_k AND x->'body'->>'@id' = p_iri $$;
CREATE FUNCTION pg_temp.sha(p jsonb) RETURNS text LANGUAGE sql AS $$ SELECT encode(sha256(convert_to(p::text, 'UTF8')), 'hex') $$;
-- a whole copy, put back the way a client does it
CREATE FUNCTION pg_temp.back(p_k text, p_who text, p_copy text, p_kernel text DEFAULT NULL, p_by int DEFAULT 50) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_recs jsonb := pg_temp.r(p_copy)->'records'; v_n int := 0; i int := 0;
BEGIN
  WHILE i < jsonb_array_length(v_recs) LOOP
    PERFORM pg_temp.act(p_k||'-'||v_n, p_who, 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat(CASE WHEN p_copy LIKE '%two' THEN '2' ELSE '1' END, 64), 'chats', pg_temp.r(p_copy)->'chats',
      'records', (SELECT jsonb_agg(x ORDER BY n) FROM jsonb_array_elements(v_recs) WITH ORDINALITY e(x, n) WHERE n > i AND n <= i + p_by)), p_kernel);
    i := i + p_by; v_n := v_n + 1;
  END LOOP;
END $$;
CREATE FUNCTION pg_temp.sum_of(p_k text, p_what text) RETURNS int LANGUAGE sql AS $$
  SELECT COALESCE(sum(CASE jsonb_typeof(r->p_what) WHEN 'number' THEN (r->>p_what)::int ELSE jsonb_array_length(r->p_what) END), 0)::int FROM res WHERE k LIKE p_k||'-%' $$;

SELECT ckp.arrive('was-kay', 'bot', NULL, 's118-one', 'x/s118-one') \g /dev/null
SELECT ckp.arrive('local-kay', 'human', NULL, NULL, NULL), ckp.arrive('local-lou', 'human', NULL, NULL, NULL) \g /dev/null
SELECT ckp.arrive('local-kay-s118-'||w||'_'||c, 'bot', 'local-kay', 's118-'||w, 'x/s118-'||w) FROM (VALUES ('one','a'), ('one','b'), ('two','c'), ('three','d')) x(w, c) \g /dev/null
SELECT ckp.arrive('local-lou-s118-far_e', 'bot', 'local-lou', 's118-far', 'x/s118-far') \g /dev/null
-- who owns what came from the first login is the person now, as on a door that had keys later
SELECT ckp._make_record('s118-one', i.id, i.body || jsonb_build_object(pg_temp.c('ownedBy'), 'urn:ckp:participant:local-kay'))
  FROM ckp.instances i CROSS JOIN (SELECT set_config('ckp.requester', 'was-kay', false), set_config('ckp.connection', 'was-kay', false)) s WHERE i.id = 'urn:ckp:project:s118-one' \g /dev/null

-- ── everything a workspace can record ─────────────────────────────────────────
SELECT pg_temp.act('hi', 'kay-s118-one_a', 'authority.mine', '{"threadName":"Alpha","tool":"claude-code"}'), pg_temp.act('hi2', 'kay-s118-two_c', 'authority.mine', '{"threadName":"Gamma","tool":"claude-code"}') \g /dev/null
SELECT pg_temp.ok('a client learns that this door knows it, and which door it is', r->'accepts' ?& ARRAY['kernel.copy', 'kernel.restore'] AND r->>'door' ~ '^[0-9a-f-]{36}$', r->>'accepts') FROM res WHERE k = 'hi';
SELECT pg_temp.claim('early', 'was-kay') \g /dev/null
SELECT pg_temp.act('wave', 'kay-s118-one_a', 'wave.open', '{"name":"s118 wave","goal":"to see"}') \g /dev/null
SELECT pg_temp.act('sit1', 'kay-s118-one_a', 'wave.join', '{"wave":"s118 wave","quote":"zebra one","task":"giraffe law"}') \g /dev/null
SELECT pg_temp.act('sit2', 'kay-s118-two_c', 'wave.join', '{"wave":"s118 wave","quote":"zebra two","task":"giraffe tests"}') \g /dev/null
SELECT pg_temp.claim('mine', 'kay-s118-one_a', '{"places":["file:src/a.sql","function:f"],"thread":"a","threadName":"Alpha","tool":"claude-code"}') \g /dev/null
SELECT pg_temp.claim('said', 'kay-s118-one_a', '{"quote":"zebra words","for":"person"}'), pg_temp.claim('typed', 'kay') \g /dev/null
SELECT pg_temp.claim('shared', 'kay-s118-one_a', '{"with":["s118-two"]}'), pg_temp.vote('v1', 'kay-s118-two_c', 'shared', 'reject') \g /dev/null
SELECT pg_temp.vote('v2', 'kay-s118-two_c', 'shared') \g /dev/null
SELECT pg_temp.claim('open', 'kay-s118-one_b', '{"with":["s118-two"]}'), pg_temp.claim('asked', 'kay-s118-one_a', '{"ask":true}') \g /dev/null
SELECT pg_temp.vote('v3', 'kay', 'asked') \g /dev/null
SELECT pg_temp.claim('moved', 'kay-s118-one_a') \g /dev/null
SELECT pg_temp.act('moved2', 'kay-s118-one_b', 'decision.record', jsonb_build_object('topic', 'moved', 'decision', 'It is otherwise', 'reason', 'measured', 'replaces', pg_temp.id('moved'))) \g /dev/null
SELECT pg_temp.claim('theirs', 'kay-s118-two_c', '{"with":["s118-one"]}'), pg_temp.vote('v4', 'kay-s118-one_a', 'theirs') \g /dev/null
-- raised by two, answered by one, kept by two: it stands. Each word is in the file of whoever said it.
SELECT pg_temp.act('o1', 'kay-s118-two_c', 'decision.object', jsonb_build_object('about', pg_temp.id('shared'), 'reason', 'It is not so', 'restsOn', '["test:s118"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('o2', 'kay-s118-one_a', 'decision.answer', jsonb_build_object('objection', pg_temp.id('o1'), 'reason', 'But it is', 'restsOn', '["test:s118"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('o3', 'kay-s118-two_c', 'decision.object', jsonb_build_object('about', pg_temp.id('shared'), 'reason', 'Still not', 'restsOn', '["test:s118"]'::jsonb, 'ask', 's118-three')) \g /dev/null
SELECT pg_temp.act('p1', 'kay-s118-one_a', 'kernel.propose_change', '{"op":"add_class","requires_quorum":2,"detail":{"class":"urn:ckp:s118-one/type/Bed","label":"Bed","comment":"to sleep in"}}') \g /dev/null
SELECT pg_temp.act('sit3', 'kay-s118-two_c', 'wave.leave', '{"reason":"done"}') \g /dev/null
SELECT pg_temp.ok('all of that was recorded', bool_and(r->>'ok' = 'true'), string_agg(k||': '||r::text, E'\n') FILTER (WHERE r->>'ok' IS DISTINCT FROM 'true')) FROM res;
-- these happened at other times, and not all at once
UPDATE ckp.ledger l SET ts = l.ts - interval '3 days' + l.seq * interval '1 minute' FROM ckp.instances i WHERE i.id = l.instance_id AND i.body->>pg_temp.c('producedBy') LIKE 'urn:ckp:s118-%' AND i.body->>'type' !~ '#(Kernel|Project)$';
UPDATE ckp.instances i SET ts_created = x.a, ts_updated = x.b FROM (SELECT l.instance_id, min(l.ts) AS a, max(l.ts) AS b FROM ckp.ledger l GROUP BY 1) x WHERE x.instance_id = i.id AND i.body->>pg_temp.c('producedBy') LIKE 'urn:ckp:s118-%';

-- ── A. what a copy has ────────────────────────────────────────────────────────
CREATE FUNCTION pg_temp.look(p_k text) RETURNS void LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k||'-r1', 'kay-s118-one_b', 'decision.recall', '{"all":true,"limit":100}'), pg_temp.act(p_k||'-r2', 'kay-s118-two_c', 'decision.recall', '{"all":true,"limit":100}'),
         pg_temp.act(p_k||'-f1', 'kay-s118-one_b', 'decision.in_force'), pg_temp.act(p_k||'-f2', 'kay-s118-two_c', 'decision.in_force'), pg_temp.act(p_k||'-w1', 'kay-s118-one_b', 'wave.status', '{"wave":"s118 wave"}'),
         pg_temp.act(p_k||'-w2', 'kay-s118-two_c', 'wave.status', '{"wave":"s118 wave"}'), pg_temp.act(p_k||'-c1', 'kay-s118-one_b', 'chat.recall', '{"chat":"a"}'), pg_temp.act(p_k||'-pr', 'kay-s118-one_b', 'proposal.recall'),
         pg_temp.act(p_k||'-r3', 'lou-s118-far_e', 'decision.recall', '{"from":"s118-one","all":true,"limit":100}') $$;
SELECT pg_temp.act('one', 'kay-s118-one_b', 'kernel.copy'), pg_temp.act('two', 'kay-s118-two_c', 'kernel.copy'), pg_temp.look('old') \g /dev/null
CREATE FUNCTION pg_temp.has(p_k text, p_own boolean) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(n||' '||t, ', ' ORDER BY t) FROM (SELECT substring(x->'body'->>'type' from '#(.*)$') AS t, count(*) AS n FROM res, jsonb_array_elements(r->'records') x WHERE k = p_k AND p_own = (NOT x ? 'from') GROUP BY 1) y $$;
SELECT pg_temp.ok('a copy has what the workspace recorded', pg_temp.has('one', true) = '1 Answer, 9 Decision, 1 Kernel, 1 Project, 1 Proposal, 2 Seat, 3 Vote, 1 Wave', pg_temp.has('one', true));
SELECT pg_temp.ok('and what others said to it or agreed with it, marked', pg_temp.has('one', false) = '1 Answer, 1 Decision, 1 Objection, 2 Vote' AND pg_temp.rec('one', pg_temp.id('theirs'))->>'from' = 's118-two', pg_temp.has('one', false));
SELECT pg_temp.ok('the other one has its own half', pg_temp.has('two', true) = '1 Answer, 1 Decision, 1 Kernel, 1 Objection, 1 Project, 2 Vote' AND pg_temp.has('two', false) = '1 Answer, 2 Decision, 1 Seat, 1 Vote, 1 Wave', pg_temp.has('two', true)||' / '||pg_temp.has('two', false));
SELECT pg_temp.ok('in the order of the ledger', jsonb_path_query_array(r, '$.records[*].seq') = (SELECT jsonb_agg(x->'seq' ORDER BY (x->>'seq')::numeric) FROM jsonb_array_elements(r->'records') x), r->>'ledger') FROM res WHERE k = 'one';
SELECT pg_temp.ok('each with the digest it has here', count(*) = count(*) FILTER (WHERE x->>'digest' = pg_temp.sha(x->'body') AND EXISTS (SELECT 1 FROM ckp.ledger l WHERE l.instance_id = x->>'id' AND l.seq = (x->>'last')::bigint AND l.body_sha256 = x->>'digest')), NULL)
  FROM res, jsonb_array_elements(r->'records') x WHERE k = 'one';
SELECT pg_temp.ok('with every time it was written', jsonb_array_length(pg_temp.rec('one', pg_temp.id('moved'))->'times') = 2 AND jsonb_array_length(pg_temp.rec('one', pg_temp.id('moved'))->'had') = 1 AND NOT pg_temp.rec('one', pg_temp.id('mine')) ? 'had', pg_temp.rec('one', pg_temp.id('moved'))->>'times');
SELECT pg_temp.ok('the words of the person for whom they are shown', pg_temp.rec('one', pg_temp.id('said'))->'words' = '{"quote":"zebra words"}'
  AND (SELECT jsonb_agg(x->'words' ORDER BY x->'seq') = '[{"task":"giraffe law","quote":"zebra one"},{"task":"giraffe tests"}]' FROM res, jsonb_array_elements(r->'records') x WHERE k = 'one' AND x->'body'->>'type' = pg_temp.c('Seat'))
  AND (SELECT x->'words' = '{"task":"giraffe tests","quote":"zebra two"}' FROM res, jsonb_array_elements(r->'records') x WHERE k = 'two' AND x->'body'->>'type' = pg_temp.c('Seat')), NULL);
SELECT pg_temp.ok('and the names of its chats', r->'chats'->0 @> '{"chat":"local-kay-s118-one_a","name":"Alpha","tool":"claude-code"}' AND r->>'chats' NOT LIKE '%Gamma%', r->>'chats') FROM res WHERE k = 'one';
SELECT pg_temp.act('p1a', 'kay-s118-one_b', 'kernel.copy', '{"limit":5}') \g /dev/null
SELECT pg_temp.act('p1b', 'kay-s118-one_b', 'kernel.copy', jsonb_build_object('after', pg_temp.r('p1a')->>'next')) \g /dev/null
SELECT pg_temp.ok('in parts it is the same', jsonb_array_length(pg_temp.r('p1a')->'records') = 5 AND pg_temp.r('p1a')->'records' || (pg_temp.r('p1b')->'records') = pg_temp.r('one')->'records' AND NOT pg_temp.r('p1b') ? 'next', pg_temp.r('p1a')->>'next');
SELECT pg_temp.act('p2', 'kay-s118-one_b', 'kernel.copy', jsonb_build_object('since', (pg_temp.rec('one', pg_temp.id('theirs'))->>'last')::bigint)) \g /dev/null
SELECT pg_temp.ok('or only what is new', jsonb_array_length(r->'records') = (SELECT count(*) FROM jsonb_array_elements(pg_temp.r('one')->'records') x WHERE (x->>'last')::bigint > (pg_temp.rec('one', pg_temp.id('theirs'))->>'last')::bigint) AND r->'records' <> '[]', r->>'records') FROM res WHERE k = 'p2';
SELECT pg_temp.act('n1', 'lou-s118-far_e', 'kernel.copy', '{}', 's118-one'), pg_temp.act('n2', 'kay-s118-two_c', 'kernel.copy', '{}', 's118-one'), pg_temp.act('n3', 'kay', 'kernel.copy'), pg_temp.act('n4', 'kay-s118-one_a', 'kernel.copy', '{"since":"x"}') \g /dev/null
SELECT pg_temp.ok('it is for the workspace and its person', pg_temp.r('n1')->>'error' = 'not_your_workspace' AND pg_temp.r('n2')->>'error' = 'not_your_workspace' AND jsonb_path_query_array(pg_temp.r('n3'), '$.records[*].digest') = jsonb_path_query_array(pg_temp.r('one'), '$.records[*].digest') AND pg_temp.r('n4') @> '{"error":"invalid_param","param":"since"}', pg_temp.r('n1')::text||pg_temp.r('n2')::text||pg_temp.r('n4')::text);
SELECT pg_temp.ok('it only looks', ckp._only_looks('kernel.copy') AND NOT ckp._only_looks('kernel.restore'), NULL);

-- ── B. the door is lost ───────────────────────────────────────────────────────
CREATE FUNCTION pg_temp.lose() RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ids text[] := ARRAY(SELECT i.id FROM ckp.instances i WHERE i.body->>pg_temp.c('producedBy') LIKE 'urn:ckp:s118-%' AND i.body->>'type' !~ '#(Kernel|Project)$');
BEGIN
  DELETE FROM ckp.ledger WHERE instance_id = ANY (v_ids); DELETE FROM ckp.proof WHERE about = ANY (v_ids); DELETE FROM ckp.instances WHERE id = ANY (v_ids);
  DELETE FROM ckp.quotes WHERE regexp_replace(decision, '#.*', '') = ANY (v_ids); DELETE FROM ckp.chats WHERE workspace LIKE 's118-%'; DELETE FROM ckp.arrivals WHERE participant = 'urn:ckp:participant:was-kay';
  UPDATE ckp.config SET v = gen_random_uuid()::text WHERE k = 'door_id';
END $$;
SELECT pg_temp.lose() \g /dev/null
SELECT pg_temp.act('e1', 'kay-s118-one_a', 'decision.recall', '{"all":true}') \g /dev/null
SELECT pg_temp.ok('nothing is left', r->'decisions' = '[]', r::text) FROM res WHERE k = 'e1';
CREATE TEMP TABLE before AS SELECT max(seq) AS seq FROM ckp.outbox;
-- The other workspace first. Nothing it says needs the claims to be here.
SELECT pg_temp.back('b2', 'kay-s118-two_c', 'two'), pg_temp.back('b1', 'kay-s118-one_a', 'one', NULL, 4), pg_temp.back('b3', 'kay-s118-two_c', 'two') \g /dev/null
SELECT pg_temp.ok('each brings back its own', pg_temp.sum_of('b2', 'restored') = 5 AND pg_temp.sum_of('b1', 'restored') = 17 AND pg_temp.sum_of('b2', 'refused') + pg_temp.sum_of('b1', 'refused') = 0, pg_temp.r('b2-0')::text||pg_temp.r('b1-0')::text);
SELECT pg_temp.ok('and names what waits for the file of another', pg_temp.r('b2-0')->'waitsFor'->0->>'workspace' = 's118-one' AND jsonb_array_length(pg_temp.r('b2-0')->'waitsFor'->0->'ids') = 6 AND pg_temp.sum_of('b1', 'waitsFor') = 0 AND pg_temp.r('b3-0')->'waitsFor' = '[]', pg_temp.r('b2-0')->>'waitsFor');
SELECT pg_temp.ok('a second time there is nothing to do', pg_temp.r('b3-0') @> '{"restored":0,"already":5,"refused":[]}', pg_temp.r('b3-0')::text);
SELECT pg_temp.ok('every one proves, and says where it came from', count(*) = 22 AND bool_and(ckp.verify(i.id) AND i.body->>pg_temp.c('restoredFrom') = 'sha256:'||repeat(CASE WHEN ckp._record_kernel(i.body) = 's118-two' THEN '2' ELSE '1' END, 64)), count(*)::text)
  FROM ckp.instances i WHERE i.body->>pg_temp.c('producedBy') LIKE 'urn:ckp:s118-%' AND i.body->>'type' !~ '#(Kernel|Project)$';
SELECT pg_temp.look('new') \g /dev/null
-- the same answers as before, in the same order. Only what says that it came back is new, and who may be lowered is part C.
CREATE FUNCTION pg_temp.plain(p jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT regexp_replace(regexp_replace(regexp_replace(regexp_replace(replace(p::text, 'person:local-kay', 'kernel:s118-one'), ', "restored": \{[^{}]*\}', '', 'g'), '"(seq|ledger|lastSeen|req)": ("[^"]*"|[0-9.]+)(, )?', '', 'g'), 'user-confirmed', 'user-reported', 'g'), 'urn:ckp:participant:[a-z0-9-]+', 'x', 'g') $$;
SELECT pg_temp.ok('it all reads as before: '||o.k, pg_temp.plain(o.r) = pg_temp.plain(n.r), E'\n'||pg_temp.plain(o.r)||E'\n'||pg_temp.plain(n.r))
  FROM res o JOIN res n ON n.k = replace(o.k, 'old-', 'new-') WHERE o.k LIKE 'old-%' AND o.k <> 'old-pr' ORDER BY o.k;
SELECT pg_temp.ok('the objection that was kept still stands', jsonb_path_query_first(r, '$.decisions[*] ? (@.topic == "shared").disputed[0]') - 'answers' ? 'id' AND NOT jsonb_path_query_first(r, '$.decisions[*] ? (@.topic == "shared").disputed[0]') ? 'answered', r::text) FROM res WHERE k = 'new-r1';
SELECT pg_temp.act('one-b', 'kay-s118-one_b', 'kernel.copy') \g /dev/null
SELECT pg_temp.ok('a copy of it is the copy it came from', (SELECT jsonb_agg(x - ARRAY['seq', 'last', 'had', 'recorded', 'from'] ORDER BY n) FROM jsonb_array_elements(pg_temp.r('one')->'records') WITH ORDINALITY e(x, n) WHERE x->'body'->>'type' !~ '#(Kernel|Project)$')
  = (SELECT jsonb_agg(x - ARRAY['seq', 'last', 'had', 'recorded', 'from'] ORDER BY n) FROM jsonb_array_elements(r->'records') WITH ORDINALITY e(x, n) WHERE x->'body'->>'type' !~ '#(Kernel|Project)$'), NULL) FROM res WHERE k = 'one-b';
SELECT pg_temp.ok('with what it came from', pg_temp.rec('one-b', pg_temp.id('mine'))->'recorded' @> jsonb_build_object('digest', pg_temp.rec('one', pg_temp.id('mine'))->'digest', 'from', 'sha256:'||repeat('1', 64)) AND NOT pg_temp.rec('one-b', pg_temp.id('mine')) ? 'had', pg_temp.rec('one-b', pg_temp.id('mine'))->>'recorded');
SELECT pg_temp.ok('its place is between two entries, by its old time', (x->>'seq')::numeric % 1 > 0 AND (SELECT count(*) FROM ckp.ledger l WHERE l.stands IS NOT NULL) = 22, x->>'seq') FROM (SELECT pg_temp.rec('one-b', pg_temp.id('mine')) AS x) y;
SELECT pg_temp.ok('one notice for each call that wrote something', count(*) FILTER (WHERE subject LIKE 'event.kernel.s118-%.restored') = count(*) AND count(*) = (SELECT count(*) FROM res WHERE k ~ '^b[123]-' AND (r->>'restored')::int > 0), string_agg(subject, ' '))
  FROM ckp.outbox, before b WHERE outbox.seq > b.seq AND subject LIKE '%s118%';

-- ── C. no file says yes for the person ────────────────────────────────────────
SELECT pg_temp.ok('what the person had confirmed is reported now', (SELECT jsonb_agg(x ORDER BY x) FROM res, jsonb_array_elements_text(r->'lowered') x WHERE k LIKE 'b1-%')
  = (SELECT jsonb_agg(x ORDER BY x) FROM unnest(ARRAY[substring(pg_temp.id('typed') from '#(.*)'), substring(pg_temp.id('asked') from '#(.*)'), substring(COALESCE(pg_temp.r('v3')->>'vote', '') from '(vote-.*)$')]) x), (SELECT jsonb_agg(r->'lowered')::text FROM res WHERE k LIKE 'b1-%'));
CREATE FUNCTION pg_temp.b(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT body FROM ckp.instances WHERE body->>'@id' = pg_temp.id(p_k) $$;
SELECT pg_temp.ok('and the record says what the file said', b->>pg_temp.c('basis') = 'user-reported' AND b->>pg_temp.c('recordedBasis') = 'user-confirmed' AND b->>pg_temp.c('createdBy') = 'urn:ckp:participant:local-kay-s118-one' AND b->>pg_temp.c('recordedBy') = 'urn:ckp:participant:local-kay', b::text) FROM (SELECT pg_temp.b('typed') AS b) x;
SELECT pg_temp.ok('a reader sees it', x->'restored'->>'basis' = 'user-confirmed' AND x->>'basis' = 'user-reported' AND x->'restored' ?& ARRAY['from', 'at'], x::text) FROM (SELECT ckp._decision(pg_temp.id('typed'), 's118-one') AS x) y;
SELECT pg_temp.ok('a login nobody knows here any more speaks for the workspace, as it did', ckp._decision(pg_temp.id('early'), 's118-one')->>'by' = 'kernel:s118-one' AND pg_temp.b('early')->>pg_temp.c('recordedBy') = 'urn:ckp:participant:was-kay', pg_temp.b('early')::text);
SELECT pg_temp.back('c1', 'kay', 'one', 's118-one') \g /dev/null
SELECT pg_temp.ok('the person puts it back themselves, and it is confirmed again', pg_temp.r('c1-0') @> '{"restored":0,"lowered":[],"refused":[]}' AND jsonb_array_length(pg_temp.r('c1-0')->'raised') = 3
  AND pg_temp.b('typed')->>pg_temp.c('basis') = 'user-confirmed' AND pg_temp.b('typed')->>pg_temp.c('createdBy') = 'urn:ckp:participant:local-kay' AND NOT pg_temp.b('typed') ?| ARRAY[pg_temp.c('recordedBasis'), pg_temp.c('recordedBy')], pg_temp.r('c1-0')::text);
SELECT pg_temp.look('conf') \g /dev/null
SELECT pg_temp.ok('the order and the times are what they were: '||o.k, replace(pg_temp.plain(o.r), 'user-confirmed', 'user-reported') = pg_temp.plain(n.r), E'\n'||pg_temp.plain(o.r)||E'\n'||pg_temp.plain(n.r)) FROM res o JOIN res n ON n.k = replace(o.k, 'new-', 'conf-') WHERE o.k IN ('new-r1', 'new-f2', 'new-w1');
SELECT pg_temp.ok('it still proves', ckp.verify(substring(pg_temp.id('typed') from '#(.*)')), NULL);

-- ── D. not a file of this workspace, or not as it was ─────────────────────────
CREATE FUNCTION pg_temp.try(p_k text, p_who text, p_rec jsonb, p_kernel text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat('a', 64), 'records', jsonb_build_array(p_rec)), p_kernel) $$;
-- a record made up: a copy of one, under another id, with what is given
CREATE FUNCTION pg_temp.made(p_from jsonb, p_n text, p_more jsonb, p_without text[] DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT (p_from - ARRAY['had', 'recorded', 'from']) || jsonb_build_object('id', k.t||'-'||p_n, 'body', b.b, 'digest', pg_temp.sha(b.b))
    FROM (SELECT lower(substring(p_from->'body'->>'type' from '#(.*)$')) AS t, substring(p_from->'body'->>'type' from '#(.*)$') AS u) k CROSS JOIN LATERAL (SELECT ((p_from->'body') - p_without) || jsonb_build_object('@id', 'ckp://'||k.u||'#'||k.t||'-'||p_n) || p_more AS b) b $$;
CREATE FUNCTION pg_temp.why(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->'refused'->0->>'why', r->>'error', 'restored '||(r->>'restored')) FROM res WHERE k = p_k $$;
SELECT pg_temp.try('d1', 'kay-s118-one_a', jsonb_set(pg_temp.rec('one', pg_temp.id('mine')), '{body,http://www.w3.org/2000/01/rdf-schema#label}', '"Something else"')) \g /dev/null
SELECT pg_temp.ok('changed in one place, it is refused there', pg_temp.why('d1') = 'damaged', pg_temp.r('d1')::text);
SELECT pg_temp.try('d2', 'kay-s118-one_a', (SELECT x || jsonb_build_object('digest', pg_temp.sha(x->'body')) FROM (SELECT jsonb_set(pg_temp.rec('one', pg_temp.id('mine')), '{body,http://www.w3.org/2000/01/rdf-schema#label}', '"Something else"') AS x) y)) \g /dev/null
SELECT pg_temp.ok('nothing that is here is overwritten', pg_temp.why('d2') = 'differs' AND pg_temp.b('mine')->>'http://www.w3.org/2000/01/rdf-schema#label' = 'The claim mine', pg_temp.r('d2')::text);
SELECT pg_temp.try('d3', 'lou-s118-far_e', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000003', '{}'), 's118-one'), pg_temp.try('d4', 'kay-s118-two_c', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000004', '{}')) \g /dev/null
SELECT pg_temp.ok('nobody writes for another workspace', pg_temp.why('d3') = 'not_your_workspace' AND pg_temp.r('d4')->'waitsFor'->0->>'workspace' = 's118-one' AND pg_temp.r('d4')->>'restored' = '0', pg_temp.r('d4')::text);
-- the workspace's own agent makes up what would count as another's yes
SELECT pg_temp.try('d5', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', 'ckp://Vote#'||regexp_replace(pg_temp.r('v4')->>'vote', '^.*#', '')), '1700000000000000005',
  jsonb_build_object(pg_temp.c('about'), pg_temp.id('open'), pg_temp.c('createdBy'), 'urn:ckp:participant:local-kay-s118-two', pg_temp.c('participant'), 'urn:ckp:participant:local-kay-s118-two'))) \g /dev/null
SELECT pg_temp.ok('a made-up vote of another is one''s own', pg_temp.why('d5') = 'restored 1' AND ckp._answer_of(pg_temp.id('open'), 's118-two') IS NULL AND ckp._agreement(pg_temp.id('open'))->'waitingFor' = '["workspace:s118-two"]', ckp._agreement(pg_temp.id('open'))::text);
SELECT pg_temp.try('d6', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000006',
  jsonb_build_object(pg_temp.c('topic'), 'forged', pg_temp.c('basis'), 'user-confirmed', pg_temp.c('createdBy'), 'urn:ckp:participant:local-kay', pg_temp.c('wayOf'), 'urn:ckp:participant:local-kay', pg_temp.c('sharedWith'), '["urn:ckp:s118-two/kernel"]'::jsonb))) \g /dev/null
SELECT pg_temp.ok('a made-up confirmation is a report, and who has not agreed is named', x->>'basis' = 'user-reported' AND x->'restored'->'missing' = '["s118-two"]' AND pg_temp.r('d6')->'lowered' <> '[]', x::text) FROM (SELECT ckp._decision('ckp://Decision#decision-1700000000000000006', 's118-one') AS x) y;
SELECT pg_temp.try('d7', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000007', jsonb_build_object(pg_temp.c('wayOf'), 'urn:ckp:participant:local-lou'))),
       pg_temp.try('d8', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000008', jsonb_build_object(pg_temp.c('wayOf'), 'urn:ckp:s118-two/kernel'))),
       pg_temp.try('d9', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000009', jsonb_build_object(pg_temp.c('createdBy'), 'urn:ckp:participant:x> . <urn:y> <urn:z> <urn:w'))),
       pg_temp.try('d10', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000010', '{}', ARRAY[pg_temp.c('reason')])),
       pg_temp.try('d11', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000011', '{}') || '{"times":[99999999999999999]}'),
       pg_temp.try('d12', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000012', jsonb_build_object('type', pg_temp.c('Kernel')))),
       pg_temp.try('d13', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('mine')), '1700000000000000013', '{}') || '{"id":"decision-1700000000000000014"}') \g /dev/null
SELECT pg_temp.ok('each is refused for its own reason', string_agg(pg_temp.why('d'||n), ' ' ORDER BY n) = 'of-another-person of-another-kernel damaged does-not-fit damaged not-of-a-copy not-of-a-copy', string_agg(pg_temp.r('d'||n)::text, E'\n' ORDER BY n)) FROM generate_series(7, 13) n;
SELECT pg_temp.ok('and the door records as before', pg_temp.claim('after', 'kay-s118-one_a')->>'ok' = 'true' AND ckp.verify(substring(pg_temp.id('after') from '#(.*)')), pg_temp.r('after')::text);
SELECT s.iri AS seat FROM ckp._seats(pg_temp.id('wave'), 'local-kay-s118-one_a') s \gset
SELECT pg_temp.try('d20', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', :'seat'), '1700000000000000020', jsonb_build_object(pg_temp.c('inWave'), 'ckp://Wave#wave-1700000000000000001'))),
       pg_temp.try('d21', 'kay-s118-one_a', pg_temp.made(pg_temp.rec('one', :'seat'), '1700000000000000021', '{}')) \g /dev/null
SELECT pg_temp.ok('a seat needs its wave, and a chat has one', pg_temp.why('d20') = 'wave-missing' AND pg_temp.why('d21') = 'chat-has-a-seat', pg_temp.r('d20')::text||pg_temp.r('d21')::text);
SELECT pg_temp.act('d22', 'kay-s118-one_a', 'kernel.restore', '{"file":"x","records":[]}'), pg_temp.act('d23', 'kay-s118-one_a', 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat('a', 64), 'records', '[1]'::jsonb)) \g /dev/null
SELECT pg_temp.ok('what it cannot read it says', pg_temp.r('d22') @> '{"error":"invalid_param","param":"file"}' AND pg_temp.r('d23') @> '{"error":"invalid_param","param":"records"}', pg_temp.r('d23')::text);
SELECT pg_temp.act('d24', 'kay-s118-one_a', 'instance.create', jsonb_build_object('type', 'https://conceptkernel.org/ontology/v3.11/wave#Wave', 'http://www.w3.org/2000/01/rdf-schema#label', 'a note', pg_temp.c('restoredFrom'), 'sha256:'||repeat('a', 64), pg_temp.c('recordedBasis'), 'user-confirmed')) \g /dev/null
SELECT pg_temp.ok('nobody says of their own record that it came back', NOT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.body->>'http://www.w3.org/2000/01/rdf-schema#label' = 'a note' AND i.body ?| ARRAY[pg_temp.c('restoredFrom'), pg_temp.c('recordedBasis')]), pg_temp.r('d24')::text);

-- ── E. life goes on ───────────────────────────────────────────────────────────
SELECT pg_temp.vote('x1', 'kay-s118-two_c', 'open') \g /dev/null
SELECT pg_temp.ok('a claim that waited is settled when the other one agrees', pg_temp.b('open')->>pg_temp.c('decisionState') = 'settled' AND pg_temp.b('open') ? pg_temp.c('restoredFrom') AND ckp.verify(substring(pg_temp.id('open') from '#(.*)')), pg_temp.r('x1')::text);
SELECT pg_temp.act('one-c', 'kay-s118-one_b', 'kernel.copy') \g /dev/null
SELECT pg_temp.ok('then its digest is its own, and the one of the file is among the earlier', x->>'digest' = pg_temp.sha(x->'body') AND x->'body' ? pg_temp.c('restoredFrom') AND x->'had' ? (pg_temp.rec('one', pg_temp.id('open'))->>'digest') AND jsonb_array_length(x->'times') = jsonb_array_length(pg_temp.rec('one', pg_temp.id('open'))->'times') + 1, x::text) FROM (SELECT pg_temp.rec('one-c', pg_temp.id('open')) AS x) y;
SELECT pg_temp.try('x2', 'kay-s118-one_a', pg_temp.rec('one', pg_temp.id('open'))) \g /dev/null
SELECT pg_temp.ok('the old file changes nothing of it', pg_temp.r('x2')->>'already' = '1' AND pg_temp.b('open')->>pg_temp.c('decisionState') = 'settled', pg_temp.r('x2')::text);
SELECT pg_temp.act('x3', 'kay-s118-one_a', 'instance.retire', jsonb_build_object('id', pg_temp.id('mine'), 'reason', 'not any more')) \g /dev/null
SELECT pg_temp.ok('a claim that came back can be withdrawn', pg_temp.b('mine')->>pg_temp.c('decisionState') = 'withdrawn' AND pg_temp.b('mine') ?& ARRAY[pg_temp.c('restoredFrom'), pg_temp.c('recordedAt'), pg_temp.c('recordedDigest')], pg_temp.r('x3')::text);
SELECT pg_temp.claim('mine', 'kay-s118-one_a') \g /dev/null
SELECT pg_temp.act('x4', 'kay-s118-one_a', 'decision.in_force') \g /dev/null
SELECT pg_temp.ok('what is recorded now stands after everything that came back', r->'decisions'->0->>'topic' = 'mine' AND (r->'decisions'->0->>'seq')::numeric % 1 = 0, r->'decisions'->>0) FROM res WHERE k = 'x4';
-- a second loss: one file now has records that came back before and were changed since
SELECT pg_temp.act('one-d', 'kay-s118-one_b', 'kernel.copy') \g /dev/null
SELECT pg_temp.lose(), pg_temp.act('hi3', 'kay-s118-one_b', 'authority.mine') \g /dev/null
SELECT pg_temp.claim('moved', 'kay-s118-one_b') \g /dev/null
SELECT pg_temp.back('y1', 'kay-s118-one_b', 'one-d') \g /dev/null
SELECT pg_temp.ok('it comes back a second time', pg_temp.sum_of('y1', 'refused') = 0 AND pg_temp.sum_of('y1', 'restored') = (SELECT count(*) FROM jsonb_array_elements(pg_temp.r('one-d')->'records') x WHERE NOT x ? 'from' AND x->'body'->>'type' !~ '#(Kernel|Project)$'), pg_temp.r('y1-0')::text);
SELECT pg_temp.ok('two on one topic are named, and the newer one counts', r->'sameTopic' @> jsonb_build_array(jsonb_build_object('topic', 'moved', 'here', pg_temp.id('moved')))
  AND (SELECT d->>'id' FROM jsonb_array_elements(pg_temp.act('y2', 'kay-s118-one_b', 'decision.recall', '{"topic":"moved"}')->'decisions') d WHERE d->>'state' = 'settled' LIMIT 1) = pg_temp.id('moved'), r->>'sameTopic') FROM res WHERE k = 'y1-0';
SELECT pg_temp.act('y3', 'kay-s118-one_b', 'wave.status', '{"wave":"s118 wave"}') \g /dev/null
SELECT pg_temp.ok('the wave has its seats, its times and its names', (SELECT jsonb_agg(s - ARRAY['lastSeen', 'mine', 'quote', 'quoted'] ORDER BY s->>'chat') FROM jsonb_array_elements(r->'seats') s WHERE s->>'chat' = 'a')
  = (SELECT jsonb_agg(s - ARRAY['lastSeen', 'mine', 'quote', 'quoted'] ORDER BY s->>'chat') FROM jsonb_array_elements(pg_temp.r('old-w1')->'seats') s WHERE s->>'chat' = 'a'), r->>'seats') FROM res WHERE k = 'y3';

-- ── F. the words a person said may be missing in a file ───────────────────────
SELECT pg_temp.lose(), pg_temp.act('hi4', 'kay-s118-one_b', 'authority.mine') \g /dev/null
INSERT INTO res SELECT k||'-short', r || jsonb_build_object('records', (SELECT jsonb_agg(x - 'words' ORDER BY n) FROM jsonb_array_elements(r->'records') WITH ORDINALITY e(x, n))) FROM res WHERE k = 'one';
CREATE FUNCTION pg_temp.idof(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT substring(pg_temp.id(p_k) from '#(.*)$') $$;
SELECT x->>'id' AS sid FROM res, jsonb_array_elements(r->'records') x WHERE k = 'one' AND x->'body'->>'type' = pg_temp.c('Seat') AND x->'words' ? 'quote' \gset
SELECT pg_temp.back('z1', 'kay-s118-one_b', 'one-short') \g /dev/null
SELECT pg_temp.ok('a file without the words brings back the rest, and says whose words are missing', pg_temp.sum_of('z1', 'restored') = 17 AND pg_temp.sum_of('z1', 'refused') = 0
  AND (SELECT jsonb_agg(w ORDER BY w) FROM jsonb_array_elements_text(r->'withoutWords') w) = (SELECT jsonb_agg(w ORDER BY w) FROM unnest(ARRAY[pg_temp.idof('said'), :'sid']) w), r->>'withoutWords') FROM res WHERE k = 'z1-0';
SELECT pg_temp.ok('they do not prove without them', NOT ckp.verify(pg_temp.idof('said')) AND NOT ckp.verify(:'sid') AND ckp.verify(pg_temp.idof('early')), NULL);
CREATE TEMP TABLE was AS SELECT i.id, i.body, l.n FROM ckp.instances i CROSS JOIN LATERAL (SELECT count(*) AS n FROM ckp.ledger g WHERE g.instance_id = i.id) l WHERE i.body->>pg_temp.c('producedBy') = 'urn:ckp:s118-one/kernel/ck';
SELECT pg_temp.back('z2', 'kay-s118-one_b', 'one') \g /dev/null
SELECT pg_temp.ok('the full file adds the words', pg_temp.r('z2-0') @> '{"restored":0,"already":17,"refused":[],"withoutWords":[]}', pg_temp.r('z2-0')::text);
SELECT pg_temp.ok('and now they prove', ckp.verify(pg_temp.idof('said')) AND ckp.verify(:'sid'), NULL);
SELECT pg_temp.ok('nothing else was written', NOT EXISTS (SELECT 1 FROM was w JOIN ckp.instances i USING (id) WHERE i.body <> w.body OR w.n <> (SELECT count(*) FROM ckp.ledger g WHERE g.instance_id = w.id)), NULL);
SELECT pg_temp.act('z3', 'kay-s118-one_b', 'kernel.copy') \g /dev/null
SELECT pg_temp.ok('a copy has them again', (SELECT jsonb_agg(x->'words' ORDER BY x->>'id') FROM res, jsonb_array_elements(r->'records') x WHERE k = 'z3' AND NOT x ? 'from') = (SELECT jsonb_agg(x->'words' ORDER BY x->>'id') FROM res, jsonb_array_elements(r->'records') x WHERE k = 'one' AND NOT x ? 'from'), NULL);
-- words that are here are not replaced, and what was made here gets none from a file
SELECT pg_temp.act('z4', 'kay-s118-one_b', 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat('a', 64), 'records', jsonb_build_array(pg_temp.rec('one', pg_temp.id('said')) || '{"words":{"quote":"zebra other"}}', pg_temp.rec('one', pg_temp.id('early')) || '{"words":{"quote":"zebra made up"}}'))) \g /dev/null
SELECT pg_temp.ok('a file does not replace words, nor add them where none were said', (SELECT q.quote FROM ckp.quotes q WHERE q.decision = pg_temp.idof('said')) = 'zebra words' AND NOT EXISTS (SELECT 1 FROM ckp.quotes q WHERE q.decision = pg_temp.idof('early')) AND ckp.verify(pg_temp.idof('early')), pg_temp.r('z4')::text);
\echo s118 done
