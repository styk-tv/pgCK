-- s116_what_speaks_against_a_claim.sql — AN OBJECTION STANDS BESIDE A CLAIM UNTIL IT IS ANSWERED (0.6.5).
--
-- The chats of a workspace are one voice, so a chat that disagreed had no place for it: on an open claim its no was
-- gone with the next yes of another chat, and on one in force there was nothing but to replace it alone, unheard.
-- Part A: who can object, to what, and with what. Part B: an answer, and whether it is enough.
-- Part C: kept: another workspace, then the person. Part D: a claim that still waits.
-- Part E: a new text, and a claim that ends. Part F: a chat that comes later.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's116 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's116 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE told (n bigserial, k text, subject text, body jsonb, headers jsonb);
-- p_who is the login after "local-": "kay-s116-one_a" is chat a of kay's workspace s116-one, "kay" the person
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0); v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.connection', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s116-[a-z]+)'), 's116-one'), true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  INSERT INTO told (k, subject, body, headers) SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers FROM ckp.outbox WHERE seq > v_seq AND subject ~ '\.(claim|objection)$' ORDER BY seq;
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->'objection'->>'id', r->>'id') FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.proved(p_iri text) RETURNS boolean LANGUAGE sql AS $$ SELECT ckp.verify(substring(p_iri from '#(.*)$')) $$;
-- a claim by chat a of workspace one, unless it is said
CREATE FUNCTION pg_temp.claim(p_k text, p_more jsonb DEFAULT '{}', p_who text DEFAULT 'kay-s116-one_a') RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.record', jsonb_build_object('topic', p_k, 'decision', 'The claim '||p_k, 'reason', 'r') || p_more)->>'id' $$;
CREATE FUNCTION pg_temp.object(p_k text, p_claim text, p_who text DEFAULT 'kay-s116-one_b', p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.object', jsonb_build_object('about', p_claim, 'reason', 'It is not so', 'restsOn', '["function:ckp.dispatch"]'::jsonb) || p_more) $$;
CREATE FUNCTION pg_temp.answer(p_k text, p_objection text, p_who text DEFAULT 'kay-s116-one_a', p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, p_who, 'decision.answer', jsonb_build_object('objection', p_objection, 'reason', 'It is, look', 'restsOn', '["commit:2a38010"]'::jsonb) || p_more) $$;
CREATE FUNCTION pg_temp.now_(p_claim text) RETURNS jsonb LANGUAGE sql AS $$ SELECT ckp._decision(p_claim) $$;
-- who was told, as "workspace:chat:what", "*" when it is for every chat of it
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(substring(subject from 's116-([a-z]+)\.objection$')||':'||COALESCE(body->>'chat', '*')||':'||(body->>'what'), ' ' ORDER BY subject, body->>'chat'), '-')
    FROM told WHERE k = p_k AND subject LIKE '%.objection' $$;

SELECT ckp.arrive('local-kay', 'human', NULL, NULL, NULL), ckp.arrive('local-lou', 'human', NULL, NULL, NULL) \g /dev/null
SELECT ckp.arrive('local-kay-s116-'||w||'_'||c, 'bot', 'local-kay', 's116-'||w, 'x/s116-'||w)
  FROM (VALUES ('one','a'), ('one','b'), ('one','x'), ('two','c'), ('two','cc'), ('three','d')) x(w, c) \g /dev/null
SELECT ckp.arrive('local-lou-s116-sole_'||c, 'bot', 'local-lou', 's116-sole', 'x/s116-sole') FROM (VALUES ('e'), ('f'), ('g')) x(c) \g /dev/null

-- ── A. who can object, to what, and with what ─────────────────────────────────
SELECT pg_temp.act('a0', 'kay-s116-one_a', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('a client learns that this door knows it', r->'accepts' ?& ARRAY['decision.object', 'decision.answer', 'decision.concede'], r::text) FROM res WHERE k = 'a0';
SELECT pg_temp.claim('first') \g /dev/null
SELECT pg_temp.object('a1', pg_temp.id('first'), p_more => '{"restsOn":["function:ckp.dispatch","claim:door","test:s115"],"threadName":"The second"}') \g /dev/null
SELECT pg_temp.ok('another chat of the workspace objects', r->>'ok' = 'true' AND r->'objection' @> jsonb_build_object('about', pg_temp.id('first'), 'topic', 'first', 'reason', 'It is not so',
  'restsOn', '["function:ckp.dispatch","claim:door","test:s115"]'::jsonb, 'state', 'open', 'round', 1, 'workspace', 's116-one', 'chat', 'b', 'name', 'The second') AND pg_temp.proved(pg_temp.id('a1')), r::text) FROM res WHERE k = 'a1';
SELECT pg_temp.ok('the claim stays in force and is shown as disputed', r->'decision'->>'state' = 'settled' AND r->'decision'->'disputed' = jsonb_build_array(jsonb_build_object('id', pg_temp.id('a1'),
  'reason', 'It is not so', 'restsOn', '["function:ckp.dispatch","claim:door","test:s115"]'::jsonb, 'workspace', 's116-one', 'chat', 'b', 'name', 'The second', 'round', 1)), r::text) FROM res WHERE k = 'a1';
SELECT pg_temp.ok('only the chat that made the claim hears of it', pg_temp.told('a1') = 'one:a:raised' AND (SELECT body @> jsonb_build_object('id', pg_temp.id('a1'), 'about', pg_temp.id('first'), 'topic', 'first', 'reason', 'It is not so')
  AND headers->>'by' LIKE '%-s116-one_b' FROM told WHERE k = 'a1'), pg_temp.told('a1'));
SELECT pg_temp.act('a2', 'kay-s116-one_x', 'decision.recall', '{"topic":"first"}'), pg_temp.act('a3', 'kay-s116-one_x', 'decision.in_force'),
       pg_temp.act('a4', 'kay-s116-one_x', 'decision.recall', jsonb_build_object('id', pg_temp.id('first'))), pg_temp.act('a5', 'kay-s116-one_x', 'decision.recall', jsonb_build_object('id', pg_temp.id('a1'))) \g /dev/null
SELECT pg_temp.ok('so every answer that shows it says', (SELECT bool_and(d->'disputed'->0->>'id' = pg_temp.id('a1')) FROM (VALUES ('a2'), ('a3'), ('a4'), ('a5')) v(k) CROSS JOIN LATERAL (SELECT x AS d FROM jsonb_array_elements(pg_temp.r(v.k)->'decisions') x WHERE x->>'topic' = 'first') y), pg_temp.r('a3')::text);
SELECT pg_temp.ok('by its id one finds the whole dispute, by that of the objection too', pg_temp.r('a4')->'objections'->0->>'reason' = 'It is not so' AND pg_temp.r('a4')->'objections' = pg_temp.r('a5')->'objections'
  AND pg_temp.r('a5')->'decisions'->0->>'id' = pg_temp.id('first') AND NOT pg_temp.r('a2') ? 'objections', pg_temp.r('a5')::text);
SELECT pg_temp.object('a6', pg_temp.id('first')) \g /dev/null
SELECT pg_temp.ok('the same again is the same one', r @> '{"ok":true,"already":true}' AND pg_temp.id('a6') = pg_temp.id('a1') AND pg_temp.told('a6') = '-', r::text) FROM res WHERE k = 'a6';
SELECT pg_temp.object('a7', pg_temp.id('first'), p_more => '{"reason":"And something else"}') \g /dev/null
SELECT pg_temp.ok('one chat has one on a claim, and it waits for an answer', r @> '{"ok":true,"already":true}' AND r->'objection'->>'reason' = 'It is not so' AND r->>'hint' LIKE '%decision.concede%', r::text) FROM res WHERE k = 'a7';
SELECT pg_temp.object('a8', pg_temp.id('first'), 'kay-s116-one_a') \g /dev/null
SELECT pg_temp.ok('whoever made the claim replaces it instead', r @> '{"ok":false,"error":"own_claim"}', r::text) FROM res WHERE k = 'a8';
SELECT pg_temp.object('a9', pg_temp.id('first'), 'kay-s116-one_a', '{"thread":"a-after-clear"}') \g /dev/null
SELECT pg_temp.ok('a chat that was cleared is another one', r->>'ok' = 'true' AND r->'objection'->>'chat' = 'a-after-clear' AND jsonb_array_length(r->'decision'->'disputed') = 2, r::text) FROM res WHERE k = 'a9';
SELECT pg_temp.object('b0-'||n, pg_temp.id('first'), 'kay-s116-one_x', p) FROM (VALUES (1, '{"reason":" "}'::jsonb), (2, '{"restsOn":null}'), (3, '{"restsOn":[]}'), (4, '{"restsOn":["the code"]}'), (5, '{"restsOn":"file:a"}'),
  (6, jsonb_build_object('restsOn', (SELECT jsonb_agg('file:'||i) FROM generate_series(1, 9) i))), (7, '{"about":"ckp://Decision#none"}'), (8, '{"about":null}')) v(n, p) \g /dev/null
SELECT pg_temp.ok('without what it rests on it is refused: '||n, pg_temp.r('b0-'||n) @> jsonb_build_object('ok', false, 'error', e), pg_temp.r('b0-'||n)::text)
  FROM (VALUES (1, 'reason_required'), (2, 'invalid_rests_on'), (3, 'invalid_rests_on'), (4, 'invalid_rests_on'), (5, 'invalid_rests_on'), (6, 'invalid_rests_on'), (7, 'unknown_decision'), (8, 'unknown_decision')) v(n, e);
SELECT pg_temp.object('a10', pg_temp.id('first'), 'kay-s116-two_c') \g /dev/null
SELECT pg_temp.ok('a claim that does not hold for a workspace is not its to dispute', r @> '{"ok":false,"error":"not_asked"}' AND r->>'hint' LIKE '%s116-one%', r::text) FROM res WHERE k = 'a10';
SELECT pg_temp.claim('shared', '{"with":["s116-two"]}'), pg_temp.act('x', 'kay-s116-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.id('shared'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.object('a11', pg_temp.id('shared'), 'kay-s116-two_cc') \g /dev/null
SELECT pg_temp.ok('one it agreed to is', r->>'ok' = 'true' AND pg_temp.told('a11') = 'one:a:raised' AND pg_temp.now_(pg_temp.id('shared'))->>'state' = 'settled', r::text) FROM res WHERE k = 'a11';
SELECT pg_temp.claim('house', '{"for":"kernel"}'), pg_temp.object('a12', pg_temp.id('house'), 'lou-s116-sole_e') \g /dev/null
SELECT pg_temp.ok('and what a kernel asks of everybody, anybody can dispute', r->>'ok' = 'true', r::text) FROM res WHERE k = 'a12';
SELECT pg_temp.claim('mine', '{"for":"person","quote":"always"}'), pg_temp.object('a13', pg_temp.id('mine'), 'kay-s116-two_c'), pg_temp.object('a14', pg_temp.id('mine'), 'lou-s116-sole_e') \g /dev/null
SELECT pg_temp.ok('a person''s claim only those who work for them', pg_temp.r('a13')->>'ok' = 'true' AND pg_temp.r('a14')->>'error' = 'not_asked', pg_temp.r('a13')::text);
SELECT pg_temp.object('a15', pg_temp.id('first'), 'kay-s116-one'), pg_temp.object('a16', pg_temp.id('first'), 'kay') \g /dev/null
SELECT pg_temp.ok('only a chat can', pg_temp.r('a15')->>'error' = 'chat_unnamed' AND pg_temp.r('a16')->>'ok' = 'false' AND pg_temp.r('a16')->>'hint' LIKE '%kernel.vote%', pg_temp.r('a16')::text);
SELECT pg_temp.act('a17', 'kay-s116-one_b', 'instance.create', jsonb_build_object('type', pg_temp.c('Objection'), pg_temp.c('about'), pg_temp.id('first'))),
       pg_temp.act('a18', 'kay-s116-one_b', 'instance.retire', jsonb_build_object('id', pg_temp.id('a1'), 'reason', 'x')) \g /dev/null
SELECT pg_temp.ok('none is made or taken away by hand', pg_temp.r('a17')::text LIKE '%governed_record%' AND pg_temp.r('a17')::text LIKE '%decision.object%' AND pg_temp.r('a18')->>'error' = 'governed_record' AND pg_temp.r('a18')->>'hint' LIKE '%decision.concede%', pg_temp.r('a18')::text);

-- ── B. an answer, and whether it is enough ────────────────────────────────────
SELECT pg_temp.answer('b1', pg_temp.id('a1'), 'kay-s116-one_b') \g /dev/null
SELECT pg_temp.ok('nobody answers themselves', r @> '{"ok":false,"error":"own_objection"}' AND r->>'hint' LIKE '%decision.concede%', r::text) FROM res WHERE k = 'b1';
SELECT pg_temp.answer('b2', pg_temp.id('a1')) \g /dev/null
SELECT pg_temp.ok('the chat that made the claim answers', r->>'ok' = 'true' AND r->'objection'->'answers'->0 @> '{"reason":"It is, look","restsOn":["commit:2a38010"],"chat":"a","workspace":"s116-one"}', r::text) FROM res WHERE k = 'b2';
SELECT pg_temp.ok('and the one who objected says whether that is enough', r->'objection'->>'state' = 'open' AND (SELECT d->>'answered' FROM jsonb_array_elements(r->'decision'->'disputed') d WHERE d->>'id' = pg_temp.id('a1')) = 'true'
  AND pg_temp.told('b2') = 'one:b:answered' AND (SELECT body->>'reason' FROM told WHERE k = 'b2') = 'It is, look', r::text) FROM res WHERE k = 'b2';
SELECT pg_temp.answer('b3', pg_temp.id('a1')) \g /dev/null
SELECT pg_temp.ok('the same answer again is the same one', r->>'already' = 'true' AND jsonb_array_length(r->'objection'->'answers') = 1, r::text) FROM res WHERE k = 'b3';
SELECT pg_temp.act('b4', 'kay-s116-one_x', 'decision.concede', jsonb_build_object('objection', pg_temp.id('a1'))) \g /dev/null
SELECT pg_temp.ok('nobody else gives in for it', r @> '{"ok":false,"error":"not_your_objection"}', r::text) FROM res WHERE k = 'b4';
SELECT pg_temp.act('b5', 'kay-s116-one_b', 'decision.concede', jsonb_build_object('objection', pg_temp.id('a1'), 'reason', 'I had read the old one')) \g /dev/null
SELECT pg_temp.ok('it takes it back', r->'objection' @> '{"state":"conceded","stateReason":"I had read the old one"}' AND pg_temp.told('b5') = 'one:a:conceded' AND NOT r->'decision'->'disputed' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('a1'))), r::text) FROM res WHERE k = 'b5';
SELECT pg_temp.answer('b6', pg_temp.id('a9'), 'kay-s116-one_x') \g /dev/null
SELECT pg_temp.ok('the answer of a chat that did neither ends it', r->'objection'->>'state' = 'answered' AND NOT r->'decision' ? 'disputed' AND pg_temp.told('b6') = 'one:a:ended one:a-after-clear:answered', r::text) FROM res WHERE k = 'b6';
SELECT pg_temp.answer('b7', pg_temp.id('a9'), 'kay-s116-one_b'), pg_temp.answer('b8', 'ckp://Objection#none'), pg_temp.answer('b9', pg_temp.id('a11'), 'kay-s116-three_d'), pg_temp.answer('b10', pg_temp.id('a11'), p_more => '{"restsOn":[]}') \g /dev/null
SELECT pg_temp.ok('one that is over has no more answers', pg_temp.r('b7')->>'error' = 'objection_over' AND pg_temp.r('b8')->>'error' = 'unknown_objection', pg_temp.r('b7')::text);
SELECT pg_temp.ok('who does not hold to the claim has none', pg_temp.r('b9')->>'error' = 'not_asked' AND pg_temp.r('b10')->>'error' = 'invalid_rests_on', pg_temp.r('b9')::text);

-- ── C. kept: another workspace, then the person ───────────────────────────────
SELECT pg_temp.claim('keep'), pg_temp.object('c1', pg_temp.id('keep')), pg_temp.answer('c2', pg_temp.id('c1')) \g /dev/null
SELECT pg_temp.object('c3', pg_temp.id('keep'), p_more => '{"reason":"That commit is older","restsOn":["commit:f364451"]}') \g /dev/null
SELECT pg_temp.ok('kept, somebody else is to answer, and it says who', r @> '{"ok":false,"error":"ask_required"}' AND r->'workspaces' = '["s116-three", "s116-two"]' AND pg_temp.now_(pg_temp.id('keep'))->'disputed'->0->>'round' = '1', r::text) FROM res WHERE k = 'c3';
SELECT pg_temp.object('c4-'||n, pg_temp.id('keep'), p_more => jsonb_build_object('ask', a)) FROM (VALUES (1, 's116-one'), (2, 's116-nowhere')) v(n, a) \g /dev/null
SELECT pg_temp.ok('not its own workspace, and not one that is not there', r->>'error' = 'unknown_workspace', r::text) FROM res WHERE k LIKE 'c4-%';
SELECT pg_temp.object('c5', pg_temp.id('keep'), p_more => '{"reason":"That commit is older","restsOn":["commit:f364451"],"ask":"s116-two"}') \g /dev/null
SELECT pg_temp.ok('then it is kept', r->'objection' @> '{"state":"open","round":2,"asks":["s116-two"]}' AND r->'objection'->'answers'->1 @> '{"keeps":true,"reason":"That commit is older","chat":"b"}' AND NOT r->'decision'->'disputed'->0 ? 'answered', r::text) FROM res WHERE k = 'c5';
SELECT pg_temp.ok('the one who answered hears it, and the workspace that is asked', pg_temp.told('c5') = 'one:a:kept two:*:kept', pg_temp.told('c5'));
SELECT pg_temp.answer('c6', pg_temp.id('c1')), pg_temp.answer('c7', pg_temp.id('c1'), 'kay-s116-one_x') \g /dev/null
SELECT pg_temp.ok('the first workspace has had its turn', r->>'error' = 'not_asked' AND r->>'hint' LIKE '%s116-two%', r::text) FROM res WHERE k IN ('c6', 'c7');
SELECT pg_temp.act('c8', 'kay-s116-two_c', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('a new chat of the asked one finds it', r->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('kind', 'disputed', 'id', pg_temp.id('keep'), 'objection', pg_temp.id('c1'), 'need', 'answer', 'topic', 'keep', 'from', 's116-one')), r->'memory'->>'concerns') FROM res WHERE k = 'c8';
SELECT pg_temp.answer('c9', pg_temp.id('c1'), 'kay-s116-two_c', '{"reason":"Both are right, they differ in time"}') \g /dev/null
SELECT pg_temp.ok('its answer ends it', r->'objection'->>'state' = 'answered' AND NOT r->'decision' ? 'disputed' AND pg_temp.told('c9') = 'one:a:ended one:b:answered', r::text) FROM res WHERE k = 'c9';
SELECT pg_temp.object('c10', pg_temp.id('keep'), p_more => '{"reason":"Still not"}') \g /dev/null
SELECT pg_temp.ok('kept a second time it is the person''s', r->'objection' @> '{"state":"open","round":3,"asks":["person"]}' AND r->'decision'->>'state' = 'settled', r::text) FROM res WHERE k = 'c10';
SELECT pg_temp.answer('c11', pg_temp.id('c1'), 'kay-s116-two_c') \g /dev/null
SELECT pg_temp.ok('and nobody else answers', r->>'error' = 'person_answers', r::text) FROM res WHERE k = 'c11';
SELECT pg_temp.act('c12', 'kay-s116-one_x', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('a chat learns that the person is asked', r->'memory'->'needsYou' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('keep'), 'disputed', jsonb_build_array(jsonb_build_object('id', pg_temp.id('c1'), 'round', 3)))), r->'memory'->>'needsYou') FROM res WHERE k = 'c12';
SELECT pg_temp.act('c13', 'kay-s116-one_x', 'kernel.vote', jsonb_build_object('about', pg_temp.id('c1'), 'value', 'reject')) \g /dev/null
SELECT pg_temp.ok('an agent does not vote on it', r @> '{"ok":false,"error":"not_asked"}' AND r->>'hint' LIKE '%decision.answer%', r::text) FROM res WHERE k = 'c13';
SELECT pg_temp.act('c14', 'kay', 'kernel.vote', jsonb_build_object('about', pg_temp.id('c1'), 'value', 'reject', 'reason', 'leave it')) \g /dev/null
SELECT pg_temp.ok('the person turns it down, and the claim stands on their word', r->>'ok' = 'true' AND r->'decision' @> '{"state":"settled","basis":"user-confirmed"}' AND NOT r->'decision' ? 'disputed' AND r->'objection'->>'state' = 'ended'
  AND pg_temp.told('c14') = 'one:a:ended one:b:ended' AND (SELECT bool_and(body->>'reason' = 'leave it') FROM told WHERE k = 'c14' AND subject LIKE '%.objection') AND pg_temp.proved(pg_temp.id('keep')), r::text) FROM res WHERE k = 'c14';
SELECT pg_temp.claim('wrong'), pg_temp.object('c15', pg_temp.id('wrong')), pg_temp.answer('c16', pg_temp.id('c15')), pg_temp.object('c17', pg_temp.id('wrong'), p_more => '{"ask":"person"}') \g /dev/null
SELECT pg_temp.ok('the person can be asked at once', r->'objection' @> '{"round":3,"asks":["person"]}', r::text) FROM res WHERE k = 'c17';
SELECT pg_temp.act('c18', 'lou', 'kernel.vote', jsonb_build_object('about', pg_temp.id('c15'), 'value', 'approve')), pg_temp.act('c19', 'kay', 'kernel.vote', jsonb_build_object('about', pg_temp.id('c15'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('another person''s word is not theirs', pg_temp.r('c18')->>'error' = 'not_asked', pg_temp.r('c18')::text);
SELECT pg_temp.ok('they say that it is right, and the claim is out of force', r->'decision'->>'state' = 'rejected' AND r->'objection'->>'state' = 'ended' AND pg_temp.proved(pg_temp.id('c15')), r::text) FROM res WHERE k = 'c19';
SELECT pg_temp.ok('and every chat of the workspace hears that', pg_temp.told('c19') = 'one:a:ended one:b:ended' AND (SELECT body @> jsonb_build_object('id', pg_temp.id('wrong'), 'state', 'rejected', 'vote', '{"by":"person:local-kay","value":"reject"}'::jsonb) FROM told WHERE k = 'c19' AND subject = 'event.kernel.s116-one.claim'),
  (SELECT jsonb_agg(body) FROM told WHERE k = 'c19')::text);
SELECT pg_temp.act('c20', 'kay', 'kernel.vote', jsonb_build_object('about', pg_temp.id('c15'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('once', r->>'error' = 'objection_over', r::text) FROM res WHERE k = 'c20';
SELECT pg_temp.claim('small', p_who => 'lou-s116-sole_e'), pg_temp.object('c21', pg_temp.id('small'), 'lou-s116-sole_f'), pg_temp.answer('c22', pg_temp.id('c21'), 'lou-s116-sole_e'), pg_temp.object('c23', pg_temp.id('small'), 'lou-s116-sole_f') \g /dev/null
SELECT pg_temp.ok('with one workspace there is nobody between the chats and the person', r->'objection' @> '{"round":3,"asks":["person"]}', r::text) FROM res WHERE k = 'c23';
SELECT pg_temp.object('c24', pg_temp.id('shared'), 'kay-s116-two_cc'), pg_temp.answer('c25', pg_temp.id('a11')), pg_temp.object('c26', pg_temp.id('shared'), 'kay-s116-two_cc', '{"ask":"s116-three"}') \g /dev/null
SELECT pg_temp.ok('of two that share a claim neither is the third', pg_temp.r('c24')->>'already' = 'true' AND r->'objection' @> '{"round":2,"asks":["s116-three"]}', r::text) FROM res WHERE k = 'c26';
SELECT pg_temp.answer('c27', pg_temp.id('a11'), 'kay-s116-three_d') \g /dev/null
SELECT pg_temp.ok('the third one answers although the claim does not bind it', r->'objection'->>'state' = 'answered', r::text) FROM res WHERE k = 'c27';

-- ── D. a claim that still waits ───────────────────────────────────────────────
SELECT pg_temp.claim('open', '{"with":["s116-two"]}'), pg_temp.object('d1', pg_temp.id('open')) \g /dev/null
SELECT pg_temp.act('d2', 'kay-s116-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.id('open'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('everybody has agreed, and it waits for the answer', r->'decision'->>'state' = 'waiting' AND r->'agreement' @> '{"state":"waiting","waitingFor":["objection"]}', r::text) FROM res WHERE k = 'd2';
SELECT pg_temp.answer('d3', pg_temp.id('d1'), 'kay-s116-one_x') \g /dev/null
SELECT pg_temp.ok('answered, it is settled at once', r->'decision'->>'state' = 'settled' AND EXISTS (SELECT 1 FROM told WHERE k = 'd3' AND subject = 'event.kernel.s116-two.claim' AND body->>'state' = 'settled'), r::text) FROM res WHERE k = 'd3';
SELECT pg_temp.claim('open-two', '{"with":["s116-two"]}'), pg_temp.object('d4', pg_temp.id('open-two')), pg_temp.act('x', 'kay-s116-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.id('open-two'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.act('d5', 'kay-s116-one_b', 'decision.concede', jsonb_build_object('objection', pg_temp.id('d4'))) \g /dev/null
SELECT pg_temp.ok('or taken back', r->'decision'->>'state' = 'settled' AND r->'objection'->>'state' = 'conceded', r::text) FROM res WHERE k = 'd5';
SELECT pg_temp.claim('open-three', '{"ask":true}'), pg_temp.object('d6', pg_temp.id('open-three')), pg_temp.act('d7', 'kay', 'kernel.vote', jsonb_build_object('about', pg_temp.id('open-three'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('the person settles it over the objection', r->'decision'->>'state' = 'settled' AND NOT r->'decision' ? 'disputed' AND pg_temp.told('d7') = 'one:a:ended one:b:ended', r::text) FROM res WHERE k = 'd7';
SELECT pg_temp.claim('open-four', '{"with":["s116-two"]}'), pg_temp.object('d8', pg_temp.id('open-four'), 'kay-s116-two_c'), pg_temp.act('d9', 'kay-s116-two_cc', 'kernel.vote', jsonb_build_object('about', pg_temp.id('open-four'), 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('a yes of the chat beside it does not wipe it out', r->'decision'->>'state' = 'waiting' AND r->'decision'->'disputed'->0->>'chat' = 'c', r::text) FROM res WHERE k = 'd9';

-- ── E. a new text, and a claim that ends ──────────────────────────────────────
SELECT pg_temp.claim('text'), pg_temp.object('e1', pg_temp.id('text')) \g /dev/null
SELECT pg_temp.act('e2', 'kay-s116-one_a', 'decision.record', jsonb_build_object('topic', 'text', 'decision', 'Better words', 'reason', 'r', 'replaces', pg_temp.id('text'))) \g /dev/null
SELECT pg_temp.ok('on a new text it stays open', r->'decision'->>'state' = 'settled' AND r->'decision'->'disputed'->0->>'id' = pg_temp.id('e1') AND NOT pg_temp.now_(pg_temp.id('text')) ? 'disputed', r::text) FROM res WHERE k = 'e2';
SELECT pg_temp.ok('until the one who raised it has looked', pg_temp.told('e2') = 'one:b:replaced' AND (SELECT body @> jsonb_build_object('id', pg_temp.id('e1'), 'about', pg_temp.r('e2')->>'id', 'replaces', pg_temp.id('text'), 'decision', 'Better words') FROM told WHERE k = 'e2'), pg_temp.told('e2'));
SELECT pg_temp.act('e3', 'kay-s116-one_b', 'decision.recall', jsonb_build_object('id', pg_temp.id('e1'))) \g /dev/null
SELECT pg_temp.ok('it says which text it was about', r->'objections'->0 @> jsonb_build_object('about', pg_temp.r('e2')->>'id', 'raisedAbout', pg_temp.id('text')), r::text) FROM res WHERE k = 'e3';
SELECT pg_temp.object('e3b', pg_temp.r('e2')->>'id', p_more => '{"reason":"Nor is this"}'), pg_temp.act('e3c', 'kay-s116-one_x', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('it can keep it against the new text', r->>'error' = 'ask_required' AND r->'objection'->>'round' = '1', r::text) FROM res WHERE k = 'e3b';
SELECT pg_temp.ok('and its workspace is told that it has to look', r->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('e1'), 'id', pg_temp.r('e2')->>'id', 'need', 'enough')), r->'memory'->>'concerns') FROM res WHERE k = 'e3c';
SELECT pg_temp.act('e4', 'kay-s116-one_b', 'decision.record', jsonb_build_object('topic', 'text', 'decision', 'My own words', 'reason', 'r', 'replaces', pg_temp.r('e2')->>'id')) \g /dev/null
SELECT pg_temp.ok('whoever objects and writes it anew has no objection left, and the other chat hears of it', NOT r->'decision' ? 'disputed' AND pg_temp.told('e4') = 'one:a:replaced', r::text||pg_temp.told('e4')) FROM res WHERE k = 'e4';
SELECT pg_temp.act('e5', 'kay-s116-one_b', 'decision.record', jsonb_build_object('topic', 'text', 'decision', 'My own, shorter', 'reason', 'r', 'replaces', pg_temp.r('e4')->>'id')) \g /dev/null
SELECT pg_temp.ok('who replaces their own disturbs nobody', r->>'ok' = 'true' AND pg_temp.told('e5') = '-', pg_temp.told('e5')) FROM res WHERE k = 'e5';
SELECT pg_temp.claim('gone'), pg_temp.object('e6', pg_temp.id('gone')), pg_temp.act('e7', 'kay-s116-one_a', 'instance.retire', jsonb_build_object('id', pg_temp.id('gone'), 'reason', 'no use')) \g /dev/null
SELECT pg_temp.ok('a claim that is withdrawn takes it along', r->>'ok' = 'true' AND pg_temp.told('e7') = 'one:b:ended' AND ckp._objection(pg_temp.id('e6'))->>'state' = 'ended' AND pg_temp.proved(pg_temp.id('e6')), r::text) FROM res WHERE k = 'e7';
SELECT pg_temp.object('e8', pg_temp.id('gone')), pg_temp.object('e9', pg_temp.id('text')) \g /dev/null
SELECT pg_temp.ok('to one that is over nobody objects', pg_temp.r('e8')->>'error' = 'decision_over' AND pg_temp.r('e9')->>'error' = 'decision_over' AND pg_temp.r('e9')->>'hint' LIKE '%'||(pg_temp.r('e5')->>'id')||'%', pg_temp.r('e9')::text);
SELECT pg_temp.claim('draft', '{"with":["s116-two"]}'), pg_temp.object('e10', pg_temp.id('draft')) \g /dev/null
SELECT pg_temp.act('e11', 'kay-s116-one_a', 'decision.record', jsonb_build_object('topic', 'draft', 'decision', 'Other words', 'reason', 'r', 'replaces', pg_temp.id('draft'))) \g /dev/null
SELECT pg_temp.ok('a draft in new words keeps it', r->'decision'->'disputed'->0->>'id' = pg_temp.id('e10') AND r->'decision'->>'state' = 'waiting' AND pg_temp.told('e11') = 'one:b:replaced', r::text) FROM res WHERE k = 'e11';
SELECT pg_temp.act('e12', 'kay-s116-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.r('e11')->>'id', 'value', 'approve')) \g /dev/null
SELECT pg_temp.ok('and waits for it', r->'agreement'->'waitingFor' = '["objection"]', r::text) FROM res WHERE k = 'e12';

-- ── F. a chat that comes later ────────────────────────────────────────────────
SELECT pg_temp.claim('later', p_who => 'lou-s116-sole_e'), pg_temp.object('f1', pg_temp.id('later'), 'lou-s116-sole_f'), pg_temp.act('f2', 'lou-s116-sole_g', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('it finds what is disputed in its workspace', r->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('kind', 'disputed', 'id', pg_temp.id('later'), 'objection', pg_temp.id('f1'), 'need', 'answer', 'topic', 'later', 'reason', 'It is not so')), r->'memory'->>'concerns') FROM res WHERE k = 'f2';
SELECT pg_temp.answer('f3', pg_temp.id('f1'), 'lou-s116-sole_e'), pg_temp.act('f4', 'lou-s116-sole_g', 'authority.mine') \g /dev/null
SELECT pg_temp.act('f5', 'lou-s116-sole_g', 'decision.in_force'), pg_temp.act('f6', 'lou-s116-sole_g', 'decision.recall', '{"topic":"later"}') \g /dev/null
SELECT pg_temp.ok('once answered, it says that somebody has to say whether that is enough', r->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('kind', 'disputed', 'id', pg_temp.id('later'), 'objection', pg_temp.id('f1'), 'need', 'enough')), r->'memory'->>'concerns') FROM res WHERE k = 'f4';
SELECT pg_temp.ok('who reads the claim reads both sides', bool_and(r->'decisions'->0->'disputed'->0 @> '{"reason":"It is not so","answers":[{"reason":"It is, look","restsOn":["commit:2a38010"],"chat":"e"}]}'), string_agg(r::text, ' ')) FROM res WHERE k IN ('f5', 'f6');
SELECT pg_temp.claim('ours', '{"with":["s116-two"]}'), pg_temp.act('f7', 'kay-s116-two_c', 'kernel.vote', jsonb_build_object('about', pg_temp.id('ours'), 'value', 'approve')), pg_temp.object('f8', pg_temp.id('ours'), 'kay-s116-two_c'),
       pg_temp.act('f9', 'kay-s116-two_cc', 'authority.mine'), pg_temp.answer('f10', pg_temp.id('f8')), pg_temp.act('f11', 'kay-s116-two_cc', 'authority.mine'), pg_temp.act('f12', 'kay-s116-one_x', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('the turn goes from one workspace to the other', NOT pg_temp.r('f9')->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('f8'))) AND NOT pg_temp.r('f12')->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('f8')))
  AND pg_temp.r('f11')->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('f8'), 'need', 'enough', 'from', 's116-one')), pg_temp.r('f11')->'memory'->>'concerns');
-- ── G. a wave shows what it has brought, and what is disputed of it ─────────
SELECT pg_temp.act('g1', 'kay-s116-one_a', 'wave.open', '{"name":"s116 Wave"}'), pg_temp.act('g2', 'kay-s116-one_a', 'wave.join', '{"wave":"s116 Wave","quote":"join it"}') \g /dev/null
SELECT pg_temp.ok('a new one has brought nothing', r->'claims' = '{"settled":0,"waiting":[],"made":[],"disputed":[]}', r::text) FROM res WHERE k = 'g2';
SELECT pg_temp.claim('in-it'), pg_temp.claim('for-all', '{"wave":true}'), pg_temp.claim('old-text'), pg_temp.claim('beside', p_who => 'kay-s116-one_b') \g /dev/null
SELECT pg_temp.claim('new-text', jsonb_build_object('topic', 'old-text', 'replaces', pg_temp.id('old-text'))), pg_temp.object('g3', pg_temp.id('in-it')) \g /dev/null
SELECT pg_temp.act('g4', 'kay-s116-two_c', 'wave.join', '{"wave":"s116 Wave","quote":"you too"}'), pg_temp.act('g5', 'kay-s116-two_c', 'wave.join', '{"wave":"s116 Wave","task":"t"}'), pg_temp.act('g6', 'kay-s116-one_a', 'wave.status') \g /dev/null
SELECT pg_temp.ok('who joins, and who looks, reads what its chats have claimed, newest first', r->>'ok' = 'true' AND jsonb_path_query_array(r, '$.claims.made[*].id') = jsonb_build_array(pg_temp.id('new-text'), pg_temp.id('for-all'), pg_temp.id('in-it'))
  AND r->'claims'->'settled' = '1' AND r->'claims'->'made'->0 @> '{"topic":"old-text","decision":"The claim new-text","from":"s116-one"}', r::text) FROM res WHERE k IN ('g4', 'g5', 'g6');
SELECT pg_temp.ok('and what is disputed of it, with the reason', jsonb_array_length(r->'claims'->'disputed') = 1 AND r->'claims'->'disputed'->0 @> jsonb_build_object('id', pg_temp.id('in-it'), 'topic', 'in-it',
  'disputed', jsonb_build_array(jsonb_build_object('id', pg_temp.id('g3'), 'reason', 'It is not so', 'chat', 'b'))), r->>'claims') FROM res WHERE k IN ('g4', 'g6');
SELECT pg_temp.act('g7', 'kay-s116-one_b', 'decision.concede', jsonb_build_object('objection', pg_temp.id('g3'))), pg_temp.act('g8', 'kay-s116-one_a', 'wave.close', '{"wave":"s116 Wave","reason":"done"}') \g /dev/null
SELECT pg_temp.ok('closing it says the same', jsonb_array_length(r->'claims'->'made') = 3 AND r->'claims'->'disputed' = '[]' AND r->'waiting' = '[]', r::text) FROM res WHERE k = 'g8';
-- ── H. somebody else finds that the objection is right ────────────────────────
SELECT pg_temp.claim('right'), pg_temp.object('h1', pg_temp.id('right')), pg_temp.answer('h2', pg_temp.id('h1'), 'kay-s116-one_x', '{"agrees":true,"reason":"I see it too"}') \g /dev/null
SELECT pg_temp.ok('a chat beside them agrees with it, and that ends nothing', r->'objection' @> '{"state":"open","round":1,"answers":[{"agrees":true,"reason":"I see it too","chat":"x"}]}' AND r->'decision'->>'state' = 'settled'
  AND NOT r->'decision'->'disputed'->0 ? 'answered' AND pg_temp.told('h2') = 'one:a:agreed', r::text) FROM res WHERE k = 'h2';
SELECT pg_temp.answer('h3', pg_temp.id('h1'), p_more => '{"agrees":true}') \g /dev/null
SELECT pg_temp.ok('the one who made the claim changes it instead', r->>'error' = 'own_claim' AND r->>'hint' LIKE '%replaces%', r::text) FROM res WHERE k = 'h3';
SELECT pg_temp.answer('h4', pg_temp.id('h1')), pg_temp.object('h5', pg_temp.id('right'), p_more => '{"reason":"Still not","ask":"s116-two"}'), pg_temp.answer('h6', pg_temp.id('h1'), 'kay-s116-two_c', '{"agrees":true,"reason":"It is as they say"}') \g /dev/null
SELECT pg_temp.ok('an event says how the objection stands, so nobody has to ask', (SELECT body @> '{"what":"answered","state":"open","round":1}' FROM told WHERE k = 'h4') AND (SELECT bool_and(body @> '{"what":"kept","state":"open","round":2,"asks":["s116-two"]}') FROM told WHERE k = 'h5')
  AND (SELECT bool_and(body @> '{"state":"answered"}') FROM told WHERE k = 'b6'), (SELECT jsonb_agg(body) FROM told WHERE k IN ('h4', 'h5'))::text);
SELECT pg_temp.ok('the one that was asked finds it right, and it is for the workspace of the claim again', r->'objection' @> '{"state":"open","round":2,"asks":["s116-one"]}' AND pg_temp.told('h6') = 'one:a:agreed', r::text) FROM res WHERE k = 'h6';
SELECT pg_temp.object('h7', pg_temp.id('right'), p_more => '{"reason":"See"}'), pg_temp.act('h8', 'kay-s116-one_x', 'authority.mine'), pg_temp.act('h9', 'kay-s116-two_cc', 'authority.mine'), pg_temp.answer('h10', pg_temp.id('h1'), 'kay-s116-two_cc') \g /dev/null
SELECT pg_temp.ok('it knows that it has to change something', pg_temp.r('h8')->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('h1'), 'need', 'change')) AND NOT pg_temp.r('h9')->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('objection', pg_temp.id('h1')))
  AND pg_temp.r('h7')->>'already' = 'true' AND pg_temp.r('h10')->>'error' = 'not_asked', pg_temp.r('h8')->'memory'->>'concerns');
SELECT pg_temp.answer('h11', pg_temp.id('h1'), p_more => '{"reason":"It holds all the same"}'), pg_temp.act('h12', 'kay-s116-one_x', 'authority.mine') \g /dev/null
SELECT pg_temp.ok('when it does not, the person is asked', r->'objection' @> '{"state":"open","round":3,"asks":["person"]}' AND pg_temp.told('h11') = 'one:b:answered' AND pg_temp.r('h12')->'memory'->'needsYou' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('right'))), r::text) FROM res WHERE k = 'h11';
SELECT pg_temp.act('h13', 'kay-s116-one_a', 'decision.record', jsonb_build_object('topic', 'right', 'decision', 'As they say', 'reason', 'two of us saw it', 'replaces', pg_temp.id('right'))) \g /dev/null
SELECT pg_temp.ok('a new text leaves nothing for the person, and the two sides look first', r->'decision'->'disputed'->0 @> '{"round":1,"answered":true}' AND NOT r->'decision'->'disputed'->0 ? 'asks' AND pg_temp.told('h13') = 'one:b:replaced', r::text) FROM res WHERE k = 'h13';
SELECT pg_temp.act('h14', 'kay-s116-one_b', 'decision.concede', jsonb_build_object('objection', pg_temp.id('h1'), 'reason', 'that is it')) \g /dev/null
SELECT pg_temp.ok('and it is over', r->'objection'->>'state' = 'conceded' AND NOT r->'decision' ? 'disputed', r::text) FROM res WHERE k = 'h14';

-- ── I. one chat, by its own id and as it signed in ────────────────────────────
SELECT ckp.arrive('local-kay-s116-one_claude-code-0a0a0a0a-0000-4000-8000-000000000001', 'bot', 'local-kay', 's116-one', 'x/s116-one') \g /dev/null
SELECT pg_temp.claim('named', '{"thread":"0a0a0a0a-0000-4000-8000-000000000001"}', 'kay-s116-one_claude-code-0a0a0a0a-0000-4000-8000-000000000001') \g /dev/null
SELECT pg_temp.object('i1', pg_temp.id('named'), 'kay-s116-one_claude-code-0a0a0a0a-0000-4000-8000-000000000001'), pg_temp.object('i2', pg_temp.id('named')) \g /dev/null
SELECT pg_temp.answer('i3', pg_temp.id('i2'), 'kay-s116-one_claude-code-0a0a0a0a-0000-4000-8000-000000000001'), pg_temp.object('i4', pg_temp.id('named'), 'kay-s116-one_claude-code-0a0a0a0a-0000-4000-8000-000000000001', '{"thread":"0b0b0b0b-0000-4000-8000-000000000002"}') \g /dev/null
SELECT pg_temp.ok('are the same one', pg_temp.r('i1')->>'error' = 'own_claim' AND pg_temp.r('i3')->'objection'->>'state' = 'open', pg_temp.r('i3')::text);
SELECT pg_temp.ok('after it was cleared it is another one', r->>'ok' = 'true' AND r->'objection'->>'chat' = '0b0b0b0b-0000-4000-8000-000000000002', r::text) FROM res WHERE k = 'i4';

SELECT pg_temp.ok('all of it is proved', bool_and(ckp.verify(id)), string_agg(id, ' ') FILTER (WHERE NOT ckp.verify(id))) FROM ckp.instances WHERE body->>'type' IN (pg_temp.c('Objection'), pg_temp.c('Answer'), pg_temp.c('Decision'), pg_temp.c('Vote'));
SELECT pg_temp.ok('and judged by the law', bool_and(body->>pg_temp.c('conformsToShape') LIKE '%ObjectionShape' OR body->>pg_temp.c('conformsToShape') LIKE '%AnswerShape'), string_agg(body->>pg_temp.c('conformsToShape'), ' ')) FROM ckp.instances WHERE body->>'type' IN (pg_temp.c('Objection'), pg_temp.c('Answer'));
