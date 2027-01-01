-- s120_a_file_gives_no_more.sql — A FILE BRINGS BACK WHAT WAS LOST, AND NOTHING ELSE (0.6.6).
--
-- Part A: a type comes back with the agreement about it, and not only the word.
-- Part B: a made-up file, where nothing was lost, gives an agent no more than the agent could do directly.
-- Part C: a claim between workspaces holds for each of them with its own yes.
--
-- Same method as s118: every act goes through the function the bridge calls.
\set ON_ERROR_STOP 1
\set QUIET 1
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.ok(p_what text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's120 FAIL: % — got %', p_what, left(p_got, 3000); END IF; RAISE NOTICE 's120 PASS: %', p_what; END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s120-[a-z]+)_')), true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->>'proposal_iri', r->>'id') FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.claim(p_k text, p_who text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.record', jsonb_build_object('topic', p_k, 'decision', 'The claim '||p_k, 'reason', 'because of '||p_k) || p_more) $$;
CREATE FUNCTION pg_temp.rec(p_k text, p_iri text) RETURNS jsonb LANGUAGE sql AS $$ SELECT x FROM res, jsonb_array_elements(r->'records') x WHERE k = p_k AND x->'body'->>'@id' = p_iri $$;
CREATE FUNCTION pg_temp.sha(p jsonb) RETURNS text LANGUAGE sql AS $$ SELECT encode(sha256(convert_to(p::text, 'UTF8')), 'hex') $$;
-- a record made up: a copy of one, under another id, with what is given, made p_ago ago
CREATE FUNCTION pg_temp.made(p_from jsonb, p_n text, p_more jsonb, p_ago interval DEFAULT '0') RETURNS jsonb LANGUAGE sql AS $$
  SELECT (p_from - ARRAY['had', 'recorded', 'from', 'words']) || jsonb_build_object('id', k.t||'-'||p_n, 'body', b.b, 'digest', pg_temp.sha(b.b), 'times', jsonb_build_array(ckp._micros(clock_timestamp() - p_ago)::text))
    FROM (SELECT lower(substring(p_from->'body'->>'type' from '#(.*)$')) AS t, substring(p_from->'body'->>'type' from '#(.*)$') AS u) k
         CROSS JOIN LATERAL (SELECT jsonb_strip_nulls((p_from->'body') || jsonb_build_object('@id', 'ckp://'||k.u||'#'||k.t||'-'||p_n) || p_more) AS b) b $$;
CREATE FUNCTION pg_temp.try(p_k text, p_who text, p_recs jsonb, p_kernel text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'kernel.restore', jsonb_build_object('file', 'sha256:'||repeat('a', 64), 'records', CASE jsonb_typeof(p_recs) WHEN 'array' THEN p_recs ELSE jsonb_build_array(p_recs) END), p_kernel) $$;
CREATE FUNCTION pg_temp.why(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->'refused'->0->>'why', r->>'error', 'restored '||(r->>'restored')) FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.in_force(p_who text, p_topic text) RETURNS boolean LANGUAGE sql AS $$ SELECT pg_temp.act('in-force', p_who, 'decision.in_force')->'decisions' @> jsonb_build_array(jsonb_build_object('topic', p_topic)) $$;

SELECT ckp.arrive('local-zoe', 'human', NULL, NULL, NULL) \g /dev/null
CREATE FUNCTION pg_temp.come(VARIADIC p_w text[]) RETURNS void LANGUAGE sql AS $$ SELECT ckp.arrive('local-zoe-s120-'||w||'_a', 'bot', 'local-zoe', 's120-'||w, 'x/s120-'||w) FROM unnest(p_w) w $$;
SELECT pg_temp.come('one', 'two', 'three', 'jars') \g /dev/null

-- ── A. a type comes back with its agreement ───────────────────────────────────
\set me zoe-s120-jars_a
SELECT pg_temp.act('t1', :'me', 'kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s120-jars/type/Jar","label":"Jar","comment":"to keep things in"}}'),
       pg_temp.act('t2', :'me', 'kernel.propose_change', '{"op":"add_property","detail":{"targetClass":"urn:ckp:s120-jars/type/Jar","path":"urn:ckp:s120-jars/type/lid","minCount":1}}'),
       pg_temp.act('t3', :'me', 'kernel.propose_change', '{"op":"add_affordance","detail":{"verb":"jars.all","query":"SELECT ?s WHERE { ?s a <urn:ckp:s120-jars/type/Jar> }"}}'),
       pg_temp.act('t4', :'me', 'kernel.propose_change', '{"op":"add_class","requires_quorum":2,"detail":{"class":"urn:ckp:s120-jars/type/Box","label":"Box","comment":"not agreed yet"}}') \g /dev/null
SELECT pg_temp.ok('three changes have taken effect and one waits', pg_temp.r('t1')->>'state' = 'applied' AND pg_temp.r('t2')->>'state' = 'applied' AND pg_temp.r('t3')->>'state' = 'applied' AND pg_temp.r('t4')->>'state' = 'pending', pg_temp.r('t1')::text||pg_temp.r('t2')::text||pg_temp.r('t3')::text||pg_temp.r('t4')::text);
CREATE FUNCTION pg_temp.jar(p_k text, p_more jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT pg_temp.act(p_k, 'zoe-s120-jars_a', 'instance.create', '{"type":"urn:ckp:s120-jars/type/Jar","http://www.w3.org/2000/01/rdf-schema#label":"a jar"}' || p_more) $$;
SELECT pg_temp.ok('a jar needs its lid', pg_temp.jar('j1', '{"urn:ckp:s120-jars/type/lid":"red"}')->>'ok' = 'true' AND pg_temp.jar('j2', '{}')->>'ok' = 'false', pg_temp.r('j1')::text||pg_temp.r('j2')::text);
SELECT pg_temp.act('jars', :'me', 'kernel.copy') \g /dev/null
-- the whole kernel is lost, and the workspace comes to an empty place
CREATE FUNCTION pg_temp.lose(p_kernel text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ids text[] := ARRAY(SELECT i.id FROM ckp.instances i WHERE i.body->>pg_temp.c('producedBy') = 'urn:ckp:'||p_kernel||'/kernel/ck' OR i.body->>'@id' IN ('urn:ckp:'||p_kernel||'/kernel', 'urn:ckp:project:'||p_kernel)); v_g bigint; v_t text;
BEGIN
  DELETE FROM ckp.ledger WHERE instance_id = ANY (v_ids); DELETE FROM ckp.proof WHERE about = ANY (v_ids); DELETE FROM ckp.instances WHERE id = ANY (v_ids);
  DELETE FROM ckp.quotes WHERE regexp_replace(decision, '#.*', '') = ANY (v_ids); DELETE FROM ckp.chats WHERE workspace = p_kernel; DELETE FROM ckp.arrivals WHERE kernel = p_kernel;
  DELETE FROM ckp.kernel_epoch WHERE kernel = p_kernel; DELETE FROM ckp.plans WHERE kernel = p_kernel; DELETE FROM ckp.affordance_registry WHERE kernel = p_kernel;
  FOR v_g IN SELECT pgrdf.graph_id(x) FROM unnest(ARRAY['urn:ckp:'||p_kernel||'/kernel/ck', 'urn:ckp:'||p_kernel||'/instances', 'urn:ckp:'||p_kernel||'/composed']) x WHERE pgrdf.graph_id(x) IS NOT NULL LOOP PERFORM ckp._clear(v_g::int); END LOOP;
  FOREACH v_t IN ARRAY ARRAY['composed', 'rule_parts'] LOOP EXECUTE format('DELETE FROM ckp.%I t WHERE to_jsonb(t)::text LIKE %L', v_t, '%'||p_kernel||'%'); END LOOP;
END $$;
SELECT pg_temp.lose('s120-jars'), pg_temp.come('jars') \g /dev/null
SELECT pg_temp.ok('nobody knows a jar here', pg_temp.jar('j3', '{"urn:ckp:s120-jars/type/lid":"red"}')->>'ok' = 'false' AND ckp._epoch_of('s120-jars') = 0, pg_temp.r('j3')::text);
-- first a part without the type: what builds on it cannot take effect, and the reply says which and why
CREATE TEMP TABLE before AS SELECT max(seq) AS seq FROM ckp.outbox;
SELECT pg_temp.try('b1', :'me', pg_temp.rec('jars', pg_temp.id('t3'))) \g /dev/null
SELECT pg_temp.ok('what can take effect does, and nothing else is promised', r->>'restored' = '1' AND r->'inForceAgain' = jsonb_build_array(pg_temp.id('t3')) AND r->'notInForce' = '[]', r::text) FROM res WHERE k = 'b1';
SELECT pg_temp.try('b2', :'me', pg_temp.r('jars')->'records') \g /dev/null
SELECT pg_temp.ok('the others follow in the order of the file', r->'refused' = '[]' AND r->'inForceAgain' = jsonb_build_array(pg_temp.id('t1'), pg_temp.id('t2')) AND r->'notInForce' = '[]', r::text) FROM res WHERE k = 'b2';
SELECT pg_temp.ok('a jar is a jar again, and needs its lid', pg_temp.jar('j4', '{"urn:ckp:s120-jars/type/lid":"blue"}')->>'ok' = 'true' AND pg_temp.jar('j5', '{}')->>'ok' = 'false', pg_temp.r('j4')::text||pg_temp.r('j5')::text);
SELECT pg_temp.ok('the question can be asked again', pg_temp.act('j6', :'me', 'jars.all')->>'ok' = 'true', pg_temp.r('j6')::text);
SELECT pg_temp.ok('what waited still waits', (SELECT i.body->>pg_temp.c('proposalState') FROM ckp.instances i WHERE i.body->>'@id' = pg_temp.id('t4')) = 'pending' AND pg_temp.act('j7', :'me', 'instance.create', '{"type":"urn:ckp:s120-jars/type/Box"}')->>'ok' = 'false', pg_temp.r('j7')::text);
SELECT pg_temp.ok('the record says the truth: here it took effect at this epoch', i.body->>pg_temp.c('proposalState') = 'applied' AND (i.body->>pg_temp.c('appliedEpoch'))::int BETWEEN 1 AND ckp._epoch_of('s120-jars') AND ckp.verify(i.id) AND i.body ? pg_temp.c('restoredFrom'), i.body::text)
  FROM ckp.instances i WHERE i.body->>'@id' IN (pg_temp.id('t1'), pg_temp.id('t2'), pg_temp.id('t3'));
SELECT pg_temp.try('b3', :'me', pg_temp.r('jars')->'records') \g /dev/null
SELECT pg_temp.ok('a second time nothing is done', r->>'restored' = '0' AND r->'inForceAgain' = '[]' AND r->'notInForce' = '[]' AND ckp._epoch_of('s120-jars') = 3, r::text) FROM res WHERE k = 'b3';
SELECT pg_temp.ok('and nobody was told of each step', NOT EXISTS (SELECT 1 FROM ckp.outbox o, before b WHERE o.seq > b.seq AND convert_from(o.payload, 'UTF8') ~ '"type": "[^"]*#(Proposal|Epoch|Materialization)"'), (SELECT string_agg(o.subject, ' ') FROM ckp.outbox o, before b WHERE o.seq > b.seq));
-- one that cannot take effect: a module that is not in this database
SELECT pg_temp.try('b4', :'me', pg_temp.made(pg_temp.rec('jars', pg_temp.id('t1')), '1700000000000000101', jsonb_build_object(pg_temp.c('proposalOp'), 'adopt_module', 'proposalDetail', '{"module":"urn:ckp:module/s120-nowhere"}'::jsonb), '1 day')) \g /dev/null
SELECT pg_temp.ok('what cannot take effect is named with the reason', r->>'restored' = '1' AND r->'inForceAgain' = '[]' AND r->'notInForce'->0 @> '{"id":"ckp://Proposal#proposal-1700000000000000101","op":"adopt_module"}' AND r->'notInForce'->0 ?& ARRAY['why', 'hint', 'about'], r::text) FROM res WHERE k = 'b4';
SELECT max(seq) AS seq FROM ckp.outbox \gset heard_
SELECT pg_temp.try('b5', :'me', '[]'::jsonb) \g /dev/null
SELECT pg_temp.ok('and stays named for whoever asks with no record at all', jsonb_array_length(r->'notInForce') = 1 AND r->'notInForce'->0->>'why' = 'not-tried' AND r->>'restored' = '0', r::text) FROM res WHERE k = 'b5';
SELECT pg_temp.ok('which tells nobody anything', NOT EXISTS (SELECT 1 FROM ckp.outbox WHERE seq > :heard_seq));

-- ── B. nothing was lost ───────────────────────────────────────────────────────
SELECT pg_temp.claim('shared', 'zoe-s120-one_a', '{"with":["s120-two"]}'), pg_temp.act('v1', 'zoe-s120-two_a', 'kernel.vote', jsonb_build_object('about', pg_temp.id('shared'), 'value', 'approve')), pg_temp.claim('alone', 'zoe-s120-two_a'),
       pg_temp.act('w1', 'zoe-s120-one_a', 'wave.open', '{"name":"s120 wave"}'), pg_temp.act('w2', 'zoe-s120-one_a', 'wave.join', '{"wave":"s120 wave","quote":"do"}'),
       pg_temp.act('one', 'zoe-s120-one_a', 'kernel.copy'), pg_temp.act('two', 'zoe-s120-two_a', 'kernel.copy') \g /dev/null
SELECT x AS vote FROM jsonb_array_elements(pg_temp.r('two')->'records') x WHERE x->'body'->>'type' = pg_temp.c('Vote') \gset
SELECT x AS seat FROM jsonb_array_elements(pg_temp.r('one')->'records') x WHERE x->'body'->>'type' = pg_temp.c('Seat') \gset
CREATE FUNCTION pg_temp.said(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT (ckp._agreement(pg_temp.id(p_k)) - 'waitingFor')::text $$;
SELECT pg_temp.said('shared') AS shared, pg_temp.said('alone') AS alone \gset
SELECT pg_temp.try('n1', 'zoe-s120-two_a', pg_temp.made(:'vote', '1700000000000000201', jsonb_build_object(pg_temp.c('voteValue'), 'reject', pg_temp.c('reason'), 'a later no')));
SELECT pg_temp.ok('a no beside the yes, to a claim that was never lost', pg_temp.why('n1') = 'was-not-lost' AND pg_temp.said('shared') = :'shared', pg_temp.r('n1')::text);
SELECT pg_temp.try('n2', 'zoe-s120-one_a', pg_temp.made(:'vote', '1700000000000000202', jsonb_build_object(pg_temp.c('voteValue'), 'reject', pg_temp.c('about'), pg_temp.id('alone'), pg_temp.c('producedBy'), 'urn:ckp:s120-one/kernel/ck')));
SELECT pg_temp.ok('a no to a claim of others', pg_temp.why('n2') = 'was-not-lost' AND pg_temp.said('alone') = :'alone', pg_temp.r('n2')::text);
SELECT pg_temp.try('n3', 'zoe-s120-one_a', pg_temp.made(:'seat', '1700000000000000203', jsonb_build_object(pg_temp.c('seatChat'), 'local-zoe-s120-two_a', pg_temp.c('seatOf'), 'urn:ckp:s120-two/kernel')));
SELECT pg_temp.ok('a seat nobody gave, in a wave that was never lost', pg_temp.why('n3') = 'was-not-lost', pg_temp.r('n3')::text);
SELECT pg_temp.try('n4', 'zoe-s120-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('shared')), '1700000000000000204', jsonb_build_object(pg_temp.c('sharedWith'), NULL, pg_temp.c('replaces'), pg_temp.id('shared'))));
SELECT pg_temp.ok('a claim that takes the place of one the others agreed to', pg_temp.why('n4') = 'was-not-lost', pg_temp.r('n4')::text);
SELECT pg_temp.try('n5', 'zoe-s120-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('shared')), '1700000000000000205', jsonb_build_object(pg_temp.c('sharedWith'), NULL)));
SELECT pg_temp.ok('the same without saying so', pg_temp.why('n5') = 'was-not-lost' AND pg_temp.r('n5')->'refused'->0->>'hint' LIKE '%replaces%', pg_temp.r('n5')::text);
SELECT pg_temp.try('n6', 'zoe-s120-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('shared')), '1700000000000000206', jsonb_build_object(pg_temp.c('sharedWith'), NULL), '5 days'));
SELECT pg_temp.ok('one from before it comes back, and changes nothing that holds', pg_temp.why('n6') = 'restored 1' AND (SELECT d->>'id' FROM jsonb_array_elements(pg_temp.act('n6f', 'zoe-s120-one_a', 'decision.in_force')->'decisions') d WHERE d->>'topic' = 'shared' LIMIT 1) = pg_temp.id('shared'), pg_temp.r('n6f')::text);
-- of a claim that did come back
SELECT pg_temp.try('m0', 'zoe-s120-two_a', pg_temp.made(pg_temp.rec('two', pg_temp.id('alone')), '1700000000000000210', jsonb_build_object(pg_temp.c('topic'), 'old-one'), '2 days')) \g /dev/null
SELECT pg_temp.try('m1', 'zoe-s120-two_a', pg_temp.made(:'vote', '1700000000000000211', jsonb_build_object(pg_temp.c('voteValue'), 'reject', pg_temp.c('about'), 'ckp://Decision#decision-1700000000000000210'))) \g /dev/null
SELECT pg_temp.try('m2', 'zoe-s120-one_a', pg_temp.made(:'vote', '1700000000000000212', jsonb_build_object(pg_temp.c('voteValue'), 'reject', pg_temp.c('about'), 'ckp://Decision#decision-1700000000000000210', pg_temp.c('producedBy'), 'urn:ckp:s120-one/kernel/ck'), '3 days')) \g /dev/null
SELECT pg_temp.try('m3', 'zoe-s120-two_a', pg_temp.made(:'vote', '1700000000000000213', jsonb_build_object(pg_temp.c('about'), 'ckp://Decision#decision-1700000000000000210'), '3 days')) \g /dev/null
SELECT pg_temp.ok('a vote after it was over, or of whom it does not ask', pg_temp.why('m0') = 'restored 1' AND pg_temp.why('m1') = 'too-late' AND pg_temp.why('m2') = 'not-asked' AND pg_temp.why('m3') = 'restored 1', pg_temp.r('m0')::text||pg_temp.r('m1')::text||pg_temp.r('m2')::text||pg_temp.r('m3')::text);
-- an id that another workspace has
SELECT pg_temp.try('i1', 'zoe-s120-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('shared')), '1700000000000000220', jsonb_build_object(pg_temp.c('topic'), 'first', pg_temp.c('sharedWith'), NULL), '2 days')),
       pg_temp.try('i2', 'zoe-s120-two_a', pg_temp.made(pg_temp.rec('two', pg_temp.id('alone')), '1700000000000000220', jsonb_build_object(pg_temp.c('topic'), 'second'), '2 days')) \g /dev/null
SELECT pg_temp.ok('an id that is taken says by whom', pg_temp.why('i1') = 'restored 1' AND r->'refused'->0 @> '{"why":"differs","holder":"s120-one"}' AND r->'refused'->0->>'hint' LIKE '%s120-one%', r::text) FROM res WHERE k = 'i2';
-- where only the person agrees
SELECT pg_temp.act('h1', 'zoe', 'kernel.propose_change', '{"op":"set_kernel_policy","detail":{"field":"agreement","value":"human"}}', 's120-three'), pg_temp.claim('asked', 'zoe-s120-three_a'), pg_temp.act('three', 'zoe-s120-three_a', 'kernel.copy') \g /dev/null
SELECT pg_temp.ok('(here an agent is asked to wait)', ckp._agreement_rule('s120-three') = 'human' AND pg_temp.r('asked')->'decision'->>'state' = 'waiting', pg_temp.r('h1')::text||pg_temp.r('asked')::text);
SELECT pg_temp.made(pg_temp.rec('three', pg_temp.id('asked')), '1700000000000000230', jsonb_build_object(pg_temp.c('topic'), 'from-a-file', pg_temp.c('decisionState'), 'settled', pg_temp.c('basis'), 'user-confirmed'), '1 day') AS forged,
       pg_temp.made(pg_temp.rec('jars', pg_temp.id('t1')), '1700000000000000231', jsonb_build_object(pg_temp.c('about'), 'urn:ckp:s120-three/kernel/ck', pg_temp.c('producedBy'), 'urn:ckp:s120-three/kernel/ck', 'proposalDetail', '{"class":"urn:ckp:s120-three/type/Key","label":"Key","comment":"c"}'::jsonb), '1 day') AS change,
       pg_temp.made(pg_temp.rec('three', pg_temp.id('asked')), '1700000000000000232', jsonb_build_object(pg_temp.c('topic'), 'still-open'), '1 day') AS open \gset
SELECT pg_temp.try('h2', 'zoe-s120-three_a', jsonb_build_array(:'forged'::jsonb, :'change'::jsonb, :'open'::jsonb)) \g /dev/null
SELECT pg_temp.ok('no agent puts in force what needs the person', r->'refused' @> '[{"why":"needs-person","id":"decision-1700000000000000230"},{"why":"needs-person","id":"proposal-1700000000000000231"}]' AND r->>'restored' = '1' AND r->'notInForce' = '[]' AND NOT pg_temp.in_force('zoe-s120-three_a', 'from-a-file'), r::text) FROM res WHERE k = 'h2';
SELECT pg_temp.try('h3', 'zoe', jsonb_build_array(:'forged'::jsonb, :'change'::jsonb, :'open'::jsonb), 's120-three') \g /dev/null
SELECT pg_temp.ok('the person does, with their own login', r->>'restored' = '2' AND r->'refused' = '[]' AND jsonb_array_length(r->'inForceAgain') = 1 AND pg_temp.in_force('zoe-s120-three_a', 'from-a-file'), r::text) FROM res WHERE k = 'h3';

-- ── C. each with its own yes ──────────────────────────────────────────────────
SELECT pg_temp.try('s'||n, 'zoe-s120-one_a', pg_temp.made(pg_temp.rec('one', pg_temp.id('shared')), '170000000000000030'||n, jsonb_build_object(pg_temp.c('topic'), 'both-'||n), '1 day')) FROM generate_series(1, 2) n \g /dev/null
SELECT pg_temp.ok('it holds for whoever brought it back, and the other one is named', pg_temp.in_force('zoe-s120-one_a', 'both-1') AND r->'decisions'->0->'restored'->'missing' = '["s120-two"]' AND r->'decisions'->0->>'state' = 'settled', r::text)
  FROM (SELECT pg_temp.act('s3', 'zoe-s120-one_a', 'decision.recall', '{"topic":"both-1"}') AS r) x;
SELECT pg_temp.ok('for the other one it waits for its answer', NOT pg_temp.in_force('zoe-s120-two_a', 'both-1') AND r->'decisions'->0->>'state' = 'waiting', r::text) FROM (SELECT pg_temp.act('s4', 'zoe-s120-two_a', 'decision.recall', '{"topic":"both-1"}') AS r) x;
SELECT pg_temp.ok('and it is asked', r->'memory'->'concerns' @> '[{"kind":"waits-for-you","topic":"both-1"}]', r->>'memory') FROM (SELECT pg_temp.act('s5', 'zoe-s120-two_a', 'authority.mine') AS r) x;
SELECT pg_temp.act('s6', 'zoe-s120-two_a', 'kernel.vote', '{"about":"ckp://Decision#decision-1700000000000000301","value":"approve"}'), pg_temp.act('s7', 'zoe-s120-two_a', 'kernel.vote', '{"about":"ckp://Decision#decision-1700000000000000302","value":"reject","reason":"never agreed"}') \g /dev/null
SELECT pg_temp.ok('with its yes it holds for both', pg_temp.r('s6')->>'ok' = 'true' AND pg_temp.in_force('zoe-s120-two_a', 'both-1') AND NOT ckp._decision('ckp://Decision#decision-1700000000000000301', 's120-one')->'restored' ? 'missing', pg_temp.r('s6')::text);
SELECT pg_temp.ok('with its no it holds for the first one alone', pg_temp.r('s7')->>'ok' = 'true' AND NOT pg_temp.in_force('zoe-s120-two_a', 'both-2') AND pg_temp.in_force('zoe-s120-one_a', 'both-2'), pg_temp.r('s7')::text);
SELECT pg_temp.act('s8', 'zoe-s120-three_a', 'kernel.vote', '{"about":"ckp://Decision#decision-1700000000000000302","value":"reject","reason":"x"}') \g /dev/null
SELECT pg_temp.ok('whom it does not ask says nothing to it', pg_temp.r('s8')->>'error' = 'decision_not_waiting', pg_temp.r('s8')::text);
\echo s120 done
