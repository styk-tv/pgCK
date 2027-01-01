-- s117 — chat.recall: what one chat did, or the chats of a workspace in one wave. Who picks up where a chat was
-- reads the claims it wrote, voted on, objected to and answered for, and how they stand now.
--
-- Part A: one chat. Part B: one wave. Part C: only what is new. Part D: who can ask, and for whom.
\set ON_ERROR_STOP on
SET client_min_messages = notice;

CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.ok(p_what text, p_ok boolean, p_got text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS TRUE THEN RAISE NOTICE 's117 PASS (%)', p_what; ELSE RAISE EXCEPTION 's117 FAIL (%): %', p_what, p_got; END IF; END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
-- "kay-s117-one_a" is chat a of workspace one, "kay" the person
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.connection', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s117-[a-z]+)'), 's117-one'), true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->'objection'->>'id', r->>'id') FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.claim(p_k text, p_who text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.record', jsonb_build_object('topic', p_k, 'decision', 'The claim '||p_k, 'reason', 'because of '||p_k) || p_more) $$;
-- the claim of a topic in a reply, and all of it as "topic:what,what"
CREATE FUNCTION pg_temp.of(p_k text, p_topic text) RETURNS jsonb LANGUAGE sql AS $$ SELECT x FROM res, jsonb_array_elements(r->'claims') x WHERE k = p_k AND x->>'topic' = p_topic $$;
CREATE FUNCTION pg_temp.did(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg((x->>'topic')||':'||(SELECT string_agg(d->>'what', ',' ORDER BY (d->>'seq')::bigint) FROM jsonb_array_elements(x->'did') d), ' ' ORDER BY x->>'topic'), '-')
    FROM res, jsonb_array_elements(r->'claims') x WHERE k = p_k $$;

SELECT ckp.arrive('local-kay', 'human', NULL, NULL, NULL), ckp.arrive('local-lou', 'human', NULL, NULL, NULL) \g /dev/null
SELECT ckp.arrive('local-kay-s117-'||w||'_'||c, 'bot', 'local-kay', 's117-'||w, 'x/s117-'||w)
  FROM (VALUES ('one','a'), ('one','b'), ('one','claude-code-0c0c0c0c-0000-4000-8000-000000000001'), ('two','c'), ('two','d')) x(w, c) \g /dev/null
SELECT ckp.arrive('local-lou-s117-far_e', 'bot', 'local-lou', 's117-far', 'x/s117-far') \g /dev/null

-- ── A. one chat ───────────────────────────────────────────────────────────────
SELECT pg_temp.act('a0', 'kay-s117-one_a', 'authority.mine', '{"threadName":"Alpha","tool":"claude-code"}') \g /dev/null
SELECT pg_temp.ok('a client learns that this door knows it', r->'accepts'->'chat.recall' = '["chat","wave","since"]', r->>'accepts') FROM res WHERE k = 'a0';
SELECT pg_temp.act('a1', 'kay-s117-one_a', 'chat.recall') \g /dev/null
SELECT pg_temp.ok('a chat that did nothing has nothing', r->>'ok' = 'true' AND r->'claims' = '[]' AND r->'chats'->0 @> '{"chat":"a","workspace":"s117-one","repository":"x/s117-one","name":"Alpha","tool":"claude-code"}' AND NOT r->'chats'->0 ? 'waves', r::text) FROM res WHERE k = 'a1';
SELECT pg_temp.claim('mine', 'kay-s117-one_a', '{"client":"try 1"}'), pg_temp.claim('theirs', 'kay-s117-one_b'), pg_temp.claim('shared', 'kay-s117-two_c', '{"with":["s117-one"]}'), pg_temp.claim('other', 'kay-s117-two_c', '{"with":["s117-one"]}') \g /dev/null
SELECT pg_temp.act('v1', 'kay-s117-one_a', 'kernel.vote', jsonb_build_object('about', pg_temp.id('shared'), 'value', 'reject', 'reason', 'not yet')) \g /dev/null
SELECT pg_temp.act('v2', 'kay-s117-one_a', 'kernel.vote', jsonb_build_object('about', pg_temp.id('shared'), 'value', 'approve', 'reason', 'now it is', 'thread', 'a', 'threadName', 'Alpha', 'tool', 'claude-code', 'client', 'try 2')) \g /dev/null
SELECT pg_temp.act('v3', 'kay-s117-one_b', 'kernel.vote', jsonb_build_object('about', pg_temp.id('other'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.act('o1', 'kay-s117-one_a', 'decision.object', jsonb_build_object('about', pg_temp.id('theirs'), 'reason', 'It is not so', 'restsOn', '["test:s117"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('o2', 'kay-s117-one_b', 'decision.object', jsonb_build_object('about', pg_temp.id('mine'), 'reason', 'Nor this', 'restsOn', '["test:s117"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('o3', 'kay-s117-one_a', 'decision.answer', jsonb_build_object('objection', pg_temp.id('o2'), 'reason', 'But it is', 'restsOn', '["commit:2a38010"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('a2', 'kay-s117-one_a', 'chat.recall') \g /dev/null
SELECT pg_temp.ok('it has each claim once, with all it did', pg_temp.did('a2') = 'mine:wrote,answered shared:voted,voted theirs:objected', pg_temp.did('a2'));
SELECT pg_temp.ok('the last one first', jsonb_path_query_array(r, '$.claims[*].topic') = '["mine","theirs","shared"]', r::text) FROM res WHERE k = 'a2';
SELECT pg_temp.ok('a claim has the names it has everywhere', pg_temp.of('a2', 'mine') @> jsonb_build_object('id', pg_temp.id('mine'), 'topic', 'mine', 'decision', 'The claim mine', 'reason', 'because of mine', 'state', 'settled', 'for', 'workspace')
  AND pg_temp.of('a2', 'shared') @> '{"from":"s117-two","state":"settled"}' AND NOT pg_temp.of('a2', 'mine') ? 'from', pg_temp.of('a2', 'mine')::text);
SELECT pg_temp.ok('a vote says what, and why', pg_temp.of('a2', 'shared')->'did'->0 @> '{"what":"voted","value":"reject","reason":"not yet"}' AND pg_temp.of('a2', 'shared')->'did'->1 @> '{"value":"approve","reason":"now it is"}', pg_temp.of('a2', 'shared')::text);
SELECT pg_temp.ok('an objection how it stands', pg_temp.of('a2', 'theirs')->'did'->0 @> jsonb_build_object('what', 'objected', 'objection', pg_temp.id('o1'), 'reason', 'It is not so', 'restsOn', '["test:s117"]'::jsonb, 'state', 'open'), pg_temp.of('a2', 'theirs')::text);
SELECT pg_temp.ok('and an answer to what', pg_temp.of('a2', 'mine')->'did'->1 @> jsonb_build_object('what', 'answered', 'objection', pg_temp.id('o2'), 'reason', 'But it is', 'restsOn', '["commit:2a38010"]'::jsonb) AND pg_temp.of('a2', 'mine')->'disputed'->0->>'id' = pg_temp.id('o2'), pg_temp.of('a2', 'mine')::text);
SELECT pg_temp.ok('the order hangs on no clock', bool_and((d->>'seq')::bigint > 0) AND (max((d->>'seq')::bigint) <= max((r->>'ledger')::bigint)), NULL) FROM res, jsonb_array_elements(r->'claims') c, jsonb_array_elements(c->'did') d WHERE k = 'a2';
SELECT pg_temp.ok('the client is the last one it came with', r->'chats'->0->>'client' = 'try 2', r->>'chats') FROM res WHERE k = 'a2';
SELECT pg_temp.ok('a vote is sealed with its chat', body @> jsonb_build_object(pg_temp.c('threadId'), 'a', pg_temp.c('threadName'), 'Alpha', pg_temp.c('threadTool'), 'claude-code', pg_temp.c('client'), 'try 2') AND ckp.verify(id) AND body->>pg_temp.c('conformsToShape') LIKE '%VoteShape', body::text)
  FROM ckp.instances WHERE body->>'@id' = 'ckp://Vote#'||regexp_replace(pg_temp.r('v2')->>'vote', '^.*#', '');
SELECT pg_temp.claim('mine-new', 'kay-s117-one_b', jsonb_build_object('topic', 'mine', 'replaces', pg_temp.id('mine'))), pg_temp.act('a3', 'kay-s117-one_b', 'chat.recall', '{"chat":"alpha"}'), pg_temp.act('a4', 'kay-s117-one_b', 'chat.recall', '{"chat":"a"}') \g /dev/null
SELECT pg_temp.act('a5', 'kay-s117-one_b', 'chat.recall', '{"chat":"b"}') \g /dev/null
SELECT pg_temp.ok('an objection stays with the text it was raised against, and says where it stands now', pg_temp.did('a5') LIKE 'mine:objected mine:wrote %' OR pg_temp.did('a5') LIKE 'mine:wrote mine:objected %', pg_temp.did('a5'));
SELECT pg_temp.ok('which is nowhere when whoever raised it wrote the new one', r->'claims' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('mine'), 'state', 'replaced', 'did', jsonb_build_array(jsonb_build_object('what', 'objected', 'state', 'ended')))), r::text) FROM res WHERE k = 'a5';
SELECT pg_temp.ok('another chat of the workspace asks for it, by its name or its id', r->>'ok' = 'true' AND pg_temp.did(k) = 'mine:wrote,answered shared:voted,voted theirs:objected', r::text) FROM res WHERE k IN ('a3', 'a4');
SELECT pg_temp.ok('and learns what has taken over since', pg_temp.of('a3', 'mine') @> jsonb_build_object('state', 'replaced', 'replacedBy', pg_temp.id('mine-new'), 'id', pg_temp.id('mine')) AND NOT pg_temp.of('a3', 'mine') ? 'disputed', pg_temp.of('a3', 'mine')::text);

SELECT pg_temp.claim('moved', 'kay-s117-two_c'), pg_temp.act('m1', 'kay-s117-two_d', 'decision.object', jsonb_build_object('about', pg_temp.id('moved'), 'reason', 'No', 'restsOn', '["test:s117"]'::jsonb)),
       pg_temp.act('m2', 'kay-s117-two_c', 'decision.answer', jsonb_build_object('objection', pg_temp.id('m1'), 'reason', 'Yes', 'restsOn', '["test:s117"]'::jsonb)),
       pg_temp.claim('moved-on', 'kay-s117-two_c', jsonb_build_object('topic', 'moved', 'replaces', pg_temp.id('moved'))), pg_temp.act('m3', 'kay-s117-two_d', 'chat.recall'), pg_temp.act('m4', 'kay-s117-two_c', 'chat.recall') \g /dev/null
SELECT pg_temp.ok('with a new text it says which one it is held against now', jsonb_array_length(r->'claims') = 1 AND r->'claims'->0 @> jsonb_build_object('id', pg_temp.id('moved'), 'state', 'replaced', 'replacedBy', pg_temp.id('moved-on'))
  AND r->'claims'->0->'did'->0 @> jsonb_build_object('what', 'objected', 'state', 'open', 'movedTo', pg_temp.id('moved-on')), r::text) FROM res WHERE k = 'm3';
SELECT pg_temp.ok('and an answer stays with the text it was given for', r->'claims' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('moved'), 'did', jsonb_build_array(jsonb_build_object('what', 'wrote'), jsonb_build_object('what', 'answered'))))
  AND (SELECT jsonb_array_length(x->'did') FROM jsonb_array_elements(r->'claims') x WHERE x->>'id' = pg_temp.id('moved-on')) = 1, r::text) FROM res WHERE k = 'm4';

-- by the id of its client or as it signed in, and after it was cleared
SELECT pg_temp.claim('first', 'kay-s117-one_claude-code-0c0c0c0c-0000-4000-8000-000000000001', '{"thread":"0c0c0c0c-0000-4000-8000-000000000001"}'),
       pg_temp.act('v4', 'kay-s117-one_claude-code-0c0c0c0c-0000-4000-8000-000000000001', 'kernel.vote', jsonb_build_object('about', pg_temp.id('other'), 'value', 'approve', 'reason', 'again')),
       pg_temp.claim('second', 'kay-s117-one_claude-code-0c0c0c0c-0000-4000-8000-000000000001', '{"thread":"0d0d0d0d-0000-4000-8000-000000000002"}') \g /dev/null
SELECT pg_temp.act('n'||n, 'kay-s117-one_a', 'chat.recall', jsonb_build_object('chat', c)) FROM (VALUES (1, '0c0c0c0c-0000-4000-8000-000000000001'), (2, '0d0d0d0d-0000-4000-8000-000000000002'), (3, 'claude-code-0c0c0c0c-0000-4000-8000-000000000001')) v(n, c) \g /dev/null
SELECT pg_temp.ok('the id of its client finds it, also what it did without saying it', pg_temp.did('n1') = 'first:wrote' OR pg_temp.did('n1') = 'first:wrote other:voted', pg_temp.did('n1'));
SELECT pg_temp.ok('after it was cleared it is another one, in the same place', pg_temp.did('n2') = 'second:wrote' AND pg_temp.r('n2')->'chats'->0 @> '{"chat":"0d0d0d0d-0000-4000-8000-000000000002","session":"claude-code-0c0c0c0c-0000-4000-8000-000000000001"}', pg_temp.r('n2')::text);
SELECT pg_temp.ok('and as it signed in it is both', pg_temp.did('n3') LIKE 'first:wrote%second:wrote', pg_temp.did('n3'));

-- ── B. one wave ───────────────────────────────────────────────────────────────
SELECT pg_temp.act('b1', 'kay-s117-one_a', 'wave.open', '{"name":"s117 Wave"}'), pg_temp.act('b2', 'kay-s117-one_a', 'wave.join', '{"wave":"s117 Wave","quote":"join it","task":"the door"}'), pg_temp.act('b3', 'kay-s117-two_c', 'wave.join', '{"wave":"s117 Wave","quote":"you too","task":"the client"}') \g /dev/null
SELECT pg_temp.claim('in-it', 'kay-s117-one_a'), pg_temp.claim('beside', 'kay-s117-one_b'), pg_temp.claim('asked', 'kay-s117-two_c', '{"wave":true}') \g /dev/null
SELECT pg_temp.act('b4', 'kay-s117-one_a', 'kernel.vote', jsonb_build_object('about', pg_temp.id('asked'), 'value', 'approve')), pg_temp.act('b5', 'kay-s117-one_a', 'decision.object', jsonb_build_object('about', pg_temp.id('beside'), 'reason', 'No', 'restsOn', '["file:README.md"]'::jsonb)) \g /dev/null
SELECT pg_temp.act('b6', 'kay-s117-one_b', 'chat.recall', '{"wave":"s117 Wave"}'), pg_temp.act('b7', 'kay-s117-two_c', 'chat.recall', '{"wave":"s117 Wave"}'), pg_temp.act('b8', 'kay-s117-one_b', 'chat.recall', '{"wave":"s117 wave","chat":"a"}'), pg_temp.act('b9', 'kay-s117-one_a', 'chat.recall') \g /dev/null
SELECT pg_temp.ok('what the chats of this workspace did while they were in it', pg_temp.did('b6') = 'asked:voted beside:objected in-it:wrote' AND pg_temp.did('b7') = 'asked:wrote', pg_temp.did('b6')||' / '||pg_temp.did('b7'));
SELECT pg_temp.ok('and which one did', pg_temp.of('b6', 'in-it')->'did'->0->>'chat' = 'a' AND jsonb_array_length(pg_temp.r('b6')->'chats') = 1, pg_temp.r('b6')->>'chats');
SELECT pg_temp.ok('with its seat and its task', pg_temp.r('b6')->'chats'->0 @> '{"chat":"a","name":"Alpha","waves":[{"name":"s117 Wave","state":"open","seat":"taken","task":"the door"}]}' AND pg_temp.r('b9')->'chats'->0->'waves'->0->>'task' = 'the door', pg_temp.r('b6')->>'chats');
SELECT pg_temp.ok('of one chat in it', pg_temp.did('b8') = pg_temp.did('b6') AND NOT pg_temp.of('b8', 'in-it')->'did'->0 ? 'chat', pg_temp.did('b8'));
SELECT pg_temp.ok('without it the chat has the rest too', pg_temp.did('b9') = 'asked:voted beside:objected in-it:wrote mine:wrote,answered shared:voted,voted theirs:objected', pg_temp.did('b9'));
SELECT pg_temp.ok('no words of the person in it', NOT r::text LIKE '%join it%' AND NOT r::text LIKE '%you too%', NULL) FROM res WHERE k IN ('b6', 'b7', 'b8', 'b9');

-- ── C. only what is new ───────────────────────────────────────────────────────
SELECT pg_temp.act('c1', 'kay-s117-one_a', 'chat.recall', jsonb_build_object('since', r->'ledger')) FROM res WHERE k = 'b9' \g /dev/null
SELECT pg_temp.ok('nothing has changed', r->'claims' = '[]' AND r->>'ledger' = pg_temp.r('b9')->>'ledger' AND r->'chats'->0->>'chat' = 'a', r::text) FROM res WHERE k = 'c1';
SELECT pg_temp.act('c2', 'kay-s117-one_b', 'decision.answer', jsonb_build_object('objection', pg_temp.id('b5'), 'reason', 'Yes', 'restsOn', '["file:README.md"]'::jsonb)),
       pg_temp.act('c3', 'kay-s117-one_b', 'instance.retire', jsonb_build_object('id', pg_temp.id('in-it'), 'reason', 'no use')) \g /dev/null
SELECT pg_temp.act('c4', 'kay-s117-one_a', 'chat.recall', jsonb_build_object('since', r->'ledger')) FROM res WHERE k = 'b9' \g /dev/null
SELECT pg_temp.ok('what others did to its claims and objections is new', pg_temp.did('c4') = 'beside:objected in-it:wrote' AND pg_temp.of('c4', 'in-it') @> '{"state":"withdrawn","stateReason":"no use"}'
  AND pg_temp.of('c4', 'beside')->'disputed'->0 @> '{"answered":true,"answers":[{"reason":"Yes","chat":"b"}]}', r::text) FROM res WHERE k = 'c4';
SELECT pg_temp.act('c5', 'kay-s117-one_a', 'chat.recall', '{"since":"yesterday"}') \g /dev/null
SELECT pg_temp.ok('since is a number of the ledger', r @> '{"ok":false,"error":"invalid_param","param":"since"}', r::text) FROM res WHERE k = 'c5';

-- ── D. who can ask, and for whom ──────────────────────────────────────────────
SELECT pg_temp.act('d1', 'lou-s117-far_e', 'chat.recall', '{"chat":"a"}', 's117-one'), pg_temp.act('d2', 'kay-s117-one_a', 'chat.recall', '{"chat":"nobody"}'), pg_temp.act('d3', 'kay-s117-one_a', 'chat.recall', '{"wave":"nowhere"}'),
       pg_temp.act('d4', 'kay', 'chat.recall', '{}'), pg_temp.act('d5', 'kay', 'chat.recall', '{"chat":"a"}') \g /dev/null
SELECT pg_temp.ok('nobody from outside', pg_temp.r('d1')->>'error' = 'not_your_workspace', pg_temp.r('d1')::text);
SELECT pg_temp.ok('a chat that is not there, with those that are', r->>'error' = 'chat_unknown' AND jsonb_path_exists(r, '$.chats[*] ? (@.name == "Alpha")'), r::text) FROM res WHERE k = 'd2';
SELECT pg_temp.ok('a wave that is not there', r->>'error' = 'wave_unknown', r::text) FROM res WHERE k = 'd3';
SELECT pg_temp.ok('the person says which chat', pg_temp.r('d4') @> '{"ok":false,"error":"missing_param","param":"chat"}' AND pg_temp.r('d5')->>'ok' = 'true' AND jsonb_array_length(pg_temp.r('d5')->'claims') = 6, pg_temp.r('d5')::text);
SELECT pg_temp.ok('it only looks', ckp._only_looks('chat.recall'), NULL);
