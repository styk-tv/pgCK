-- s115_where_a_claim_applies.sql — A CLAIM SAYS WHERE IT APPLIES, AND ONE QUESTION GIVES ALL THAT ARE IN FORCE (0.6.5).
--
-- An agent that is about to change a function can only be told of a claim about it when the claim names the function.
-- And a list that ends after 50 hides the ones nobody finds.
-- Part A: places. Part B: the same words with other places. Part C: the wave a claim was made in.
-- Part D: everything in force.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's115 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's115 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE told (k text, subject text, body jsonb);
-- p_who is the login after "local-": "ada-s115-one_a" is chat a of ada's workspace s115-one
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0); v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.connection', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(substring(p_who from '^[a-z]+-(s115-[a-z]+)_'), 's115-one'), true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  INSERT INTO told SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb FROM ckp.outbox WHERE seq > v_seq AND subject ~ '\.(claim|wave|objection)$';
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->>'id', r->'decision'->>'id') FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'r') || p_more $$;
CREATE FUNCTION pg_temp.proved(p_iri text) RETURNS boolean LANGUAGE sql AS $$ SELECT ckp.verify(substring(p_iri from '#(.*)$')) $$;
-- one claim in the answer to "what is in force"
CREATE FUNCTION pg_temp.in_(p_k text, p_topic text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT x FROM jsonb_array_elements(pg_temp.r(p_k)->'decisions') x WHERE x->>'topic' = p_topic $$;

SELECT ckp.arrive('local-ada', 'human', NULL, NULL, NULL), ckp.arrive('local-bo', 'human', NULL, NULL, NULL) \g /dev/null
SELECT ckp.arrive('local-ada-s115-'||w||'_'||c, 'bot', 'local-ada', 's115-'||w, 'x/s115-'||w)
  FROM (VALUES ('one','a'), ('one','b'), ('two','c')) x(w, c) \g /dev/null
SELECT ckp.arrive('local-bo-s115-far_d', 'bot', 'local-bo', 's115-far', 'x/s115-far') \g /dev/null

-- ── A. places ─────────────────────────────────────────────────────────────────
SELECT pg_temp.act('a0', 'ada-s115-one_a', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('a client learns that this door knows them', r->'accepts'->'decision.record' ? 'places' AND r->'accepts' ? 'decision.in_force', r::text) FROM res WHERE k = 'a0';
SELECT pg_temp.act('a1', 'ada-s115-one_a', 'decision.record', pg_temp.d('door', 'One way in', '{"places":["function:ckp.dispatch"," file:compose/door.yml ","command:git tag","function:ckp.dispatch"]}')) \g /dev/null
SELECT pg_temp.ok('a claim keeps its places, each once', r->'decision'->'places' = '["function:ckp.dispatch", "file:compose/door.yml", "command:git tag"]' AND pg_temp.proved(r->>'id'), r::text) FROM res WHERE k = 'a1';
SELECT pg_temp.ok('they are text in the graph, not links', (SELECT count(*) FROM pgrdf.sparql(format(
  'SELECT ?p WHERE { GRAPH <urn:ckp:s115-one/instances> { <%s> <%s> ?p } }', pg_temp.id('a1'), pg_temp.c('place')))) = 3, NULL);
SELECT pg_temp.act('a2', 'ada-s115-one_a', 'decision.recall', '{"topic":"door"}') \g /dev/null
SELECT pg_temp.ok('recall shows them', r->'decisions'->0->'places' = pg_temp.r('a1')->'decision'->'places', r::text) FROM res WHERE k = 'a2';
SELECT pg_temp.act('a3-'||n, 'ada-s115-one_a', 'decision.record', pg_temp.d('bad-'||n, 'x', jsonb_build_object('places', p)))
  FROM (VALUES (1, '["ckp.dispatch"]'::jsonb), (2, '["url:https://x"]'), (3, '["function:"]'), (4, '["function:  "]'), (5, '"function:a"'), (6, '[7]'), (7, '["claim:door"]'),
               (8, jsonb_build_array('file:'||repeat('x', 300))), (9, (SELECT jsonb_agg('file:'||i) FROM generate_series(1, 17) i)), (10, '{"a":1}'), (11, '["file:a\nb"]'), (12, '["Two/file:a"]'), (13, '["a/b/file:a"]')) x(n, p) \g /dev/null
SELECT pg_temp.ok('anything else is refused, and nothing is written: '||k, r @> '{"ok":false,"refused":true,"error":"invalid_place","sqlstate":"22023"}' AND r ? 'hint'
  AND NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->>pg_temp.c('topic') = replace(k, 'a3-', 'bad-')), r::text) FROM res WHERE k LIKE 'a3-%' ORDER BY k;
SELECT pg_temp.act('a3b', 'ada-s115-one_a', 'decision.record', pg_temp.d('there', 'In the other repository', '{"places":["s115-two/file:README.md","function:src/x.ts##renew"]}')) \g /dev/null
SELECT pg_temp.ok('one can be in the repository of another workspace', r->'decision'->'places' = '["s115-two/file:README.md", "function:src/x.ts##renew"]', r::text) FROM res WHERE k = 'a3b';
SELECT pg_temp.act('a4', 'ada-s115-one_a', 'decision.record', pg_temp.d('plain', 'Nothing said', '{"places":null}')) \g /dev/null
SELECT pg_temp.ok('without them it says none', r->>'ok' = 'true' AND NOT r->'decision' ? 'places', r::text) FROM res WHERE k = 'a4';
SELECT pg_temp.act('a5', 'ada-s115-one_b', 'decision.record', pg_temp.d('door', 'One way in, and it is the verb', jsonb_build_object('replaces', pg_temp.id('a1')))) \g /dev/null
SELECT pg_temp.ok('a new text applies where the old one did', r->'decision'->'places' = pg_temp.r('a1')->'decision'->'places' AND r->'decision'->>'state' = 'settled', r::text) FROM res WHERE k = 'a5';
SELECT pg_temp.act('a6', 'ada-s115-one_a', 'decision.record', pg_temp.d('door', 'One way in, the verb', jsonb_build_object('replaces', pg_temp.id('a5'), 'places', '[]'::jsonb))) \g /dev/null
SELECT pg_temp.ok('unless it says that it applies nowhere', NOT r->'decision' ? 'places' AND r->>'ok' = 'true', r::text) FROM res WHERE k = 'a6';
SELECT pg_temp.act('a7', 'ada-s115-one_a', 'instance.create', jsonb_build_object('type', pg_temp.c('Decision'), pg_temp.c('place'), 'function:x')) \g /dev/null
SELECT pg_temp.ok('a claim is still not made by hand', r->>'ok' = 'false' AND r::text LIKE '%governed_record%', r::text) FROM res WHERE k = 'a7';

-- ── B. the same words with other places ───────────────────────────────────────
SELECT pg_temp.act('b1', 'ada-s115-one_b', 'decision.record', pg_temp.d('plain', 'Nothing said', '{"places":["file:README.md"]}')) \g /dev/null
SELECT pg_temp.ok('an old claim gets its places, by any chat of the workspace', r @> '{"ok":true,"already":true}' AND r->>'id' = pg_temp.id('a4')
  AND r->'decision'->'places' = '["file:README.md"]' AND pg_temp.proved(r->>'id'), r::text) FROM res WHERE k = 'b1';
SELECT pg_temp.act('b2', 'ada-s115-one_b', 'decision.record', pg_temp.d('plain', 'Nothing said')) \g /dev/null
SELECT pg_temp.ok('the same words without places leave them alone', r->>'already' = 'true' AND r->'decision'->'places' = '["file:README.md"]', r::text) FROM res WHERE k = 'b2';
SELECT pg_temp.act('b3', 'ada-s115-one_a', 'decision.record', pg_temp.d('pact', 'Both write it', '{"with":["s115-two"],"places":["file:a"]}')) \g /dev/null
SELECT pg_temp.act('b4', 'ada-s115-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.id('b3'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.act('b5', 'ada-s115-one_a', 'decision.record', pg_temp.d('pact', 'Both write it', '{"places":["file:b","file:c"]}')) \g /dev/null
SELECT pg_temp.ok('what was agreed stays agreed, nobody is asked again', r->>'already' = 'true' AND r->>'id' = pg_temp.id('b3') AND r->'decision'->>'state' = 'settled'
  AND r->'decision'->'places' = '["file:b", "file:c"]' AND NOT EXISTS (SELECT 1 FROM told WHERE k = 'b5'), r::text) FROM res WHERE k = 'b5';
SELECT pg_temp.act('b6', 'ada-s115-two_c', 'decision.record', pg_temp.d('pact', 'Both write it', '{"places":["file:z"]}')) \g /dev/null
SELECT pg_temp.ok('the other workspace does not move it, and is told so', r->'decision'->'places' = '["file:b", "file:c"]' AND r->>'hint' LIKE 's115-one %places%', r::text) FROM res WHERE k = 'b6';
SELECT pg_temp.act('b7', 'ada-s115-one_a', 'decision.record', pg_temp.d('draft', 'First words', '{"with":["s115-two"],"places":["file:a"]}')) \g /dev/null
SELECT pg_temp.act('b8', 'ada-s115-one_a', 'decision.record', pg_temp.d('draft', 'Better words', jsonb_build_object('replaces', pg_temp.id('b7')))) \g /dev/null
SELECT pg_temp.ok('a draft in new words keeps them too', r->'decision'->'places' = '["file:a"]' AND r->'decision'->>'state' = 'waiting', r::text) FROM res WHERE k = 'b8';
SELECT pg_temp.act('b9', 'ada-s115-one_a', 'decision.record', pg_temp.d('draft', 'Better words', '{"places":[]}')) \g /dev/null
SELECT pg_temp.ok('and an open one can lose them', NOT r->'decision' ? 'places' AND r->>'id' = pg_temp.id('b8') AND r->'decision'->>'state' = 'waiting', r::text) FROM res WHERE k = 'b9';
SELECT pg_temp.act('b10', 'ada-s115-one_a', 'decision.record', pg_temp.d('plain', 'Nothing said', '{"rule":true}')) \g /dev/null
SELECT pg_temp.ok('a claim made a rule keeps them', r->'decision'->'places' = '["file:README.md"]' AND r->'decision'->>'rule' = 'true' AND r->>'id' <> pg_temp.id('a4'), r::text) FROM res WHERE k = 'b10';

-- ── C. the wave it was made in ────────────────────────────────────────────────
SELECT pg_temp.ok('a chat in no wave makes claims of none', NOT pg_temp.r('a1')->'decision' ? 'madeIn', NULL);
SELECT pg_temp.act('c1', 'ada-s115-one_a', 'wave.open', '{"name":"s115 Wave"}') \g /dev/null
SELECT pg_temp.act('c2', 'ada-s115-one_a', 'wave.join', '{"wave":"s115 Wave","quote":"join it"}') \g /dev/null
SELECT pg_temp.act('c2b', 'ada-s115-two_c', 'wave.join', '{"wave":"s115 Wave","quote":"you too"}') \g /dev/null
SELECT pg_temp.act('c3', 'ada-s115-one_a', 'decision.record', pg_temp.d('inside', 'Made here')) \g /dev/null
SELECT pg_temp.ok('a claim says in which wave its chat was', r->'decision'->>'madeIn' = 's115 Wave' AND NOT r->'decision' ? 'wave', r::text) FROM res WHERE k = 'c3';
SELECT pg_temp.ok('and nobody is asked for it', r->'decision'->>'state' = 'settled' AND NOT r->'decision' ? 'with' AND NOT EXISTS (SELECT 1 FROM told WHERE k = 'c3'), r::text) FROM res WHERE k = 'c3';
SELECT pg_temp.act('c4', 'ada-s115-one_b', 'decision.record', pg_temp.d('beside', 'Made elsewhere')) \g /dev/null
SELECT pg_temp.ok('the chat beside it is in none', NOT r->'decision' ? 'madeIn', r::text) FROM res WHERE k = 'c4';
SELECT pg_temp.act('c5', 'ada-s115-one_a', 'decision.record', pg_temp.d('asked', 'Made for all', '{"wave":true}')) \g /dev/null
SELECT pg_temp.ok('one for the wave asks the others, as before', r->'decision'->'wave'->>'name' = 's115 Wave' AND r->'decision'->>'madeIn' = 's115 Wave' AND r->'decision'->>'state' = 'waiting', r::text) FROM res WHERE k = 'c5';
SELECT pg_temp.act('c6', 'ada-s115-one_b', 'decision.record', pg_temp.d('inside', 'Made here, better', jsonb_build_object('replaces', pg_temp.id('c3')))) \g /dev/null
SELECT pg_temp.ok('a new text by a chat in no wave is of none', NOT r->'decision' ? 'madeIn' AND r->>'ok' = 'true', r::text) FROM res WHERE k = 'c6';
SELECT pg_temp.act('c7', 'ada-s115-one_a', 'decision.record', pg_temp.d('mine', 'In small steps', '{"for":"person","quote":"tiny ones please"}')) \g /dev/null
SELECT pg_temp.ok('a claim for the person says it too', r->'decision'->>'madeIn' = 's115 Wave' AND r->'decision'->>'for' = 'person', r::text) FROM res WHERE k = 'c7';

-- ── D. everything in force ────────────────────────────────────────────────────
SELECT pg_temp.act('fill-'||n, 'ada-s115-one_b', 'decision.record', pg_temp.d('fill-'||n, 'Number '||n)) FROM generate_series(1, 55) n \g /dev/null
SELECT pg_temp.act('d1', 'ada-s115-one_b', 'decision.in_force') \g /dev/null
SELECT pg_temp.ok('all of them, without a limit', jsonb_array_length(r->'decisions') = (SELECT count(*) FROM ckp._claims_of('s115-one') WHERE state = 'settled') AND jsonb_array_length(r->'decisions') > 55
  AND r->>'kernel' = 's115-one', (jsonb_array_length(r->'decisions'))::text) FROM res WHERE k = 'd1';
SELECT pg_temp.ok('in the order of the ledger, newest first', (SELECT bool_and(seq < before) FROM (SELECT (x->>'seq')::bigint AS seq, lag((x->>'seq')::bigint) OVER (ORDER BY n) AS before
  FROM jsonb_array_elements(r->'decisions') WITH ORDINALITY y(x, n)) z WHERE before IS NOT NULL), NULL) FROM res WHERE k = 'd1';
SELECT pg_temp.ok('with the number of the whole ledger', (r->>'ledger')::bigint = (SELECT max(seq) FROM ckp.ledger) AND (r->>'ledger')::bigint >= (r->'decisions'->0->>'seq')::bigint, r->>'ledger') FROM res WHERE k = 'd1';
SELECT pg_temp.ok('each says what a client needs', pg_temp.in_('d1', 'pact') @> jsonb_build_object('id', pg_temp.id('b3'), 'decision', 'Both write it', 'reason', 'r', 'places', '["file:b","file:c"]'::jsonb,
  'for', 'workspace', 'basis', 'self-agreed', 'chat', 'a') AND pg_temp.in_('d1', 'pact')->>'at' LIKE '20%Z' AND NOT pg_temp.in_('d1', 'pact') ?| ARRAY['from', 'rule', 'madeIn', 'disputed', 'quote', 'quoted'], pg_temp.in_('d1', 'pact')::text);
SELECT pg_temp.ok('a rule is one, and the person''s is theirs', pg_temp.in_('d1', 'plain')->>'rule' = 'true' AND pg_temp.in_('d1', 'mine') @> '{"for":"person","madeIn":"s115 Wave","basis":"user-reported"}' AND NOT r::text LIKE '%tiny ones%',
  pg_temp.in_('d1', 'mine')::text) FROM res WHERE k = 'd1';
SELECT pg_temp.ok('nothing that waits or has ended', pg_temp.in_('d1', 'asked') IS NULL AND pg_temp.in_('d1', 'draft') IS NULL AND (SELECT count(*) FROM jsonb_array_elements(r->'decisions') x WHERE x->>'topic' = 'door') = 1, NULL) FROM res WHERE k = 'd1';
SELECT pg_temp.act('d2', 'ada-s115-two_c', 'decision.in_force') \g /dev/null
SELECT pg_temp.ok('the other workspace has what it agreed to, and the person''s', pg_temp.in_('d2', 'pact')->>'from' = 's115-one' AND pg_temp.in_('d2', 'mine') IS NOT NULL AND pg_temp.in_('d2', 'plain') IS NULL, r::text) FROM res WHERE k = 'd2';
SELECT pg_temp.act('d3', 'ada-s115-one_a', 'decision.record', pg_temp.d('mine', 'In big steps', '{"for":"workspace","quote":"big ones here"}')) \g /dev/null
SELECT pg_temp.act('d4', 'ada-s115-one_b', 'decision.in_force') \g /dev/null
SELECT pg_temp.ok('of two on one topic only the one that holds here', pg_temp.in_('d4', 'mine')->>'decision' = 'In big steps', pg_temp.in_('d4', 'mine')::text);
SELECT pg_temp.act('d5', 'bo-s115-far_d', 'decision.in_force', '{"workspace":"s115-one"}') \g /dev/null
SELECT pg_temp.ok('a stranger reads the workspace''s, not the person''s', r->>'kernel' = 's115-one' AND pg_temp.in_('d5', 'pact') IS NOT NULL AND NOT pg_temp.in_('d5', 'pact') ? 'from' AND pg_temp.in_('d5', 'mine')->>'for' = 'workspace'
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r->'decisions') x WHERE x->>'for' = 'person'), NULL) FROM res WHERE k = 'd5';
SELECT pg_temp.act('d6', 'ada-s115-one_a', 'decision.in_force', '{"workspace":"s115-nowhere"}') \g /dev/null
SELECT pg_temp.ok('a workspace that is not there is refused', r @> '{"ok":false,"error":"unknown_workspace"}', r::text) FROM res WHERE k = 'd6';
SELECT pg_temp.ok('it only looks', ckp._only_looks('decision.in_force'), NULL);
