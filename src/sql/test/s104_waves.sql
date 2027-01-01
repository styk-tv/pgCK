-- s104_waves.sql — A CHAT JOINS A WAVE BY NAME (0.5.8).
--
-- Part A: a wave is opened once, by name, and nobody is in it yet.
-- Part B: a chat takes a seat on the person's word.
-- Part C: or it is invited from another chat, and answers there.
-- Part D: one wave for each chat.
-- Part E: a claim of the wave asks the workspaces that have a seat, and who leaves is released.
-- Part F: closing ends the seats and releases nobody.
--
-- Same method as s97 to s103: every act goes through the function the bridge calls.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s104 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s104_event (k text, subject text, body jsonb, seq text);
-- p_who is the login after "local-": "kay-s104-one_a" is chat a of kay's workspace s104-one
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', COALESCE(p_kernel, substring(p_who from '^[a-z]+-(s104-[a-z]+)_')), true);
  INSERT INTO s104 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s104_event SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers->>'Ck-Seq' FROM ckp.outbox WHERE seq > v_seq;
END $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s104 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's104 FAIL (%): wanted % — got % — events %', p_step, p_cond, v_r,
    (SELECT jsonb_agg(jsonb_build_array(subject, body)) FROM s104_event WHERE k = p_k AND subject ~ '\.(wave|claim)$'); END IF;
  RAISE NOTICE 's104 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM s104 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.seat(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->'seat'->>'id' FROM s104 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s104 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.proved(p_iri text) RETURNS boolean LANGUAGE sql AS $$ SELECT ckp.verify(substring(p_iri from '#(.*)$')) $$;
CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{"wave":true}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'r') || p_more $$;
CREATE FUNCTION pg_temp.v(p_k text, p_value text DEFAULT 'approve') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', pg_temp.id(p_k), 'value', p_value, 'reason', 'r') $$;
-- the notices an act sent to chats, as "workspace:chat:state"
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(substring(subject from 's104-([a-z]+)\.wave$')||':'||(body->>'chat')||':'||(body->>'state'), ' ' ORDER BY subject, body->>'chat'), '-')
    FROM s104_event WHERE k = p_k AND subject LIKE '%.wave' $$;
-- who sits in a wave, as "workspace:chat:state"
CREATE FUNCTION pg_temp.seats(p_r jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(substring(s->>'workspace' from 's104-(.*)')||':'||(s->>'chat')||':'||(s->>'state'), ' '
                             ORDER BY s->>'workspace', s->>'chat'), '-') FROM jsonb_array_elements(p_r->'seats') s $$;
CREATE FUNCTION pg_temp.now_(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT (d->>'state')||' '||COALESCE((SELECT string_agg(substring(w from 's104-(.*)'), ',' ORDER BY w) FROM jsonb_array_elements_text(d->'with') w), '-')
    FROM (SELECT ckp._decision(pg_temp.id(p_k)) AS d) x $$;

-- kay has three workspaces; lou has one
INSERT INTO s104 SELECT 'kim', ckp.arrive('local-kay', 'human', NULL, NULL, NULL);
INSERT INTO s104 SELECT 'lee', ckp.arrive('local-lou', 'human', NULL, NULL, NULL);
INSERT INTO s104 SELECT 'in-'||w||c, ckp.arrive('local-kay-s104-'||w||'_'||c, 'bot', 'local-kay', 's104-'||w, 'x/s104-'||w)
  FROM (VALUES ('one','a'), ('one','b'), ('two','c'), ('two','c2'), ('three','d'), ('three','d2')) x(w, c);
INSERT INTO s104 SELECT 'in-lee', ckp.arrive('local-lou-s104-lee_e', 'bot', 'local-lou', 's104-lee', 'x/s104-lee');

-- ── A. opening ────────────────────────────────────────────────────────────────
SELECT pg_temp.act('a1', 'kay-s104-one_a', 'authority.mine', '{"threadName":"Alpha","tool":"claude-code"}');
SELECT pg_temp.want('A1 a new chat is in no wave', 'a1', $$r->'wave' = 'null' AND r->'invitations' = '[]' AND r->'moreInvitations' = '0'$$);
SELECT pg_temp.act('a2', 'kay-s104-one_a', 'wave.open', '{"name":"s104 Wave","goal":"Join by name"}');
SELECT pg_temp.want('A2 a wave is opened by name', 'a2', $$r->>'ok' = 'true' AND NOT r ? 'already' AND pg_temp.proved(r->'wave'->>'id')
  AND r->'wave' @> '{"name":"s104 Wave","goal":"Join by name","state":"open","from":"s104-one"}' AND r->'wave'->>'at' LIKE '20%Z'$$);
SELECT pg_temp.act('a3', 'kay-s104-one_b', 'wave.open', '{"name":"s104 wave"}');
SELECT pg_temp.want('A3 again from its workspace gives the same one', 'a3', $$r->>'already' = 'true' AND r->'wave' = pg_temp.r('a2')->'wave'$$);
SELECT pg_temp.act('a4', 'kay-s104-two_c', 'wave.open', '{"name":"s104 Wave","goal":"Something else"}');
SELECT pg_temp.want('A4 a name is used once', 'a4', $$r @> '{"ok":false,"error":"wave_exists"}' AND r->'wave'->>'from' = 's104-one' AND r->>'hint' LIKE '%wave.join%'$$);
SELECT pg_temp.act('a5', 'lou-s104-lee_e', 'wave.open', '{"name":"s104 Wave"}');
SELECT pg_temp.want('A5 another person has names of their own', 'a5', $$r->>'ok' = 'true' AND r->'wave'->>'id' <> pg_temp.r('a2')->'wave'->>'id'$$);
SELECT pg_temp.act('a6', 'kay-s104-one_a', 'wave.open', jsonb_build_object('name', repeat('x', 61)));
SELECT pg_temp.want('A6 a name has at most 60 characters', 'a6', $$r @> '{"error":"too_long","field":"name","limit":60,"length":61}'$$);
SELECT pg_temp.act('a7', 'kay-s104-one_a', 'wave.open', '{}');
SELECT pg_temp.want('A7 and there is one', 'a7', $$r @> '{"error":"missing_param","param":"name"}'$$);
SELECT pg_temp.act('a8', 'kay-s104-one_a', 'instance.create', '{"type":"https://conceptkernel.org/ontology/v3.11/wave#Wave",
  "http://www.w3.org/2000/01/rdf-schema#label":"by hand","https://conceptkernel.org/ontology/v3.11/core#waveState":"open"}');
SELECT pg_temp.want('A8 a wave is not made by hand', 'a8', $$r->>'ok' = 'false' AND r::text LIKE '%governed_record%' AND r::text LIKE '%wave.open%'$$);
SELECT pg_temp.act('a9', 'kay-s104-one_a', 'instance.create', '{"type":"https://conceptkernel.org/ontology/v3.11/wave#Wave",
  "http://www.w3.org/2000/01/rdf-schema#label":"a note on the board"}');
SELECT pg_temp.want('A9 a note on a board still is', 'a9', $$r->>'ok' = 'true'$$);

-- ── B. joining ────────────────────────────────────────────────────────────────
SELECT pg_temp.act('b1', 'kay-s104-one_a', 'wave.join', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('B1 not without the person''s word', 'b1', $$r @> '{"ok":false,"error":"wave_needs_word"}' AND r->>'hint' LIKE '%quote%'$$);
SELECT pg_temp.act('b2', 'kay-s104-one_a', 'wave.join', '{"wave":"S104 wave","quote":"zebra join","task":"giraffe law","client":"t 1"}');
SELECT pg_temp.want('B2 the chat has a seat', 'b2', $$r->>'ok' = 'true' AND r->'wave'->>'name' = 's104 Wave' AND NOT r ? 'left' AND NOT r ? 'already'
  AND r->'seat' @> '{"state":"taken","workspace":"s104-one","chat":"a","name":"Alpha","tool":"claude-code","task":"giraffe law","mine":true,"basis":"user-reported","quote":"zebra join"}'
  AND NOT r->'seat' ? 'invitedBy' AND r->'seat'->>'lastSeen' LIKE '20%Z' AND pg_temp.proved(r->'seat'->>'id')$$);
SELECT pg_temp.want('B3 no record and no event has the words or the task', 'b2',
  $$NOT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.body::text ~ 'zebra join|giraffe') AND NOT EXISTS (SELECT 1 FROM s104_event e WHERE e.body::text ~ 'zebra join|giraffe')
    AND NOT EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?o WHERE { GRAPH ?g { ?s ?p ?o } FILTER(CONTAINS(STR(?o), "giraffe")) }'))$$);
SELECT pg_temp.act('b4', 'kay-s104-one_a', 'wave.join', '{"wave":"s104 Wave","task":"giraffe verbs","threadName":"Alpha 2"}');
SELECT pg_temp.want('B4 joining again says what it does now', 'b4', $$r->>'already' = 'true' AND pg_temp.seat('b2') = r->'seat'->>'id' AND NOT r ? 'left'
  AND r->'seat' @> '{"task":"giraffe verbs","name":"Alpha 2","quote":"zebra join"}' AND pg_temp.proved(r->'seat'->>'id')$$);
SELECT pg_temp.act('b5', 'kay-s104-two_c', 'wave.join', '{"wave":"s104 Wafe","quote":"join"}');
SELECT pg_temp.want('B5 a name nobody opened is said, with the open ones', 'b5', $$r->>'error' = 'wave_unknown' AND r->'waves' = '["s104 Wave"]'$$);
SELECT pg_temp.act('b6', 'kay', 'wave.join', '{"wave":"s104 Wave"}', 's104-one');
SELECT pg_temp.want('B6 only a chat takes a seat', 'b6', $$r->>'error' = 'chat_unnamed' AND r->>'hint' LIKE '%wave.invite%'$$);
SELECT pg_temp.act('b7', 'lou-s104-lee_e', 'wave.join', jsonb_build_object('wave', pg_temp.r('a2')->'wave'->>'id', 'quote', 'join'));
SELECT pg_temp.want('B7 other people''s waves are not found', 'b7', $$r->>'error' = 'wave_unknown'$$);
SELECT pg_temp.act('b8', 'kay-s104-two_c', 'wave.join', jsonb_build_object('wave', pg_temp.r('a2')->'wave'->>'id', 'quote', 'zebra two', 'task', 'tests', 'threadName', 'Gamma'));
SELECT pg_temp.want('B8 joining by its id', 'b8', $$r->'seat' @> '{"state":"taken","workspace":"s104-two","chat":"c"}'$$);
SELECT pg_temp.act('b9', 'kay-s104-two_c', 'wave.status');
SELECT pg_temp.want('B9 everybody in it sees who does what', 'b9', $$pg_temp.seats(r) = 'one:a:taken two:c:taken' AND r->'claims' = '{"settled":0,"waiting":[],"made":[],"disputed":[]}'
  AND (SELECT count(*) FROM jsonb_array_elements(r->'seats') s WHERE s->>'mine' = 'true' AND s->>'chat' = 'c' AND s->>'quote' = 'zebra two') = 1
  AND (SELECT s->>'task' = 'giraffe verbs' AND s->>'quoted' = 'true' AND NOT s ? 'quote' AND NOT s ? 'mine' FROM jsonb_array_elements(r->'seats') s WHERE s->>'chat' = 'a')$$);
SELECT pg_temp.act('b10', 'kay-s104-three_d', 'wave.status');
SELECT pg_temp.want('B10 a chat without a wave sees the open ones', 'b10', $$NOT r ? 'wave' AND jsonb_array_length(r->'waves') = 1 AND r->'waves'->0 @> '{"name":"s104 Wave","seats":2}'$$);
SELECT pg_temp.act('b11', 'kay-s104-one_a', 'authority.mine');
SELECT pg_temp.want('B11 the start of a chat says which wave it is in', 'b11', $$r->'wave' @> '{"name":"s104 Wave","goal":"Join by name","state":"open","from":"s104-one","seats":2}'
  AND r->'wave'->'seat'->>'id' = pg_temp.seat('b2') AND r->'wave'->'seat'->>'task' = 'giraffe verbs'$$);
SELECT pg_temp.act('b12', 'kay-s104-one_a', 'wave.join', jsonb_build_object('wave', 's104 Wave', 'task', repeat('x', 301)));
SELECT pg_temp.want('B12 a task has at most 300 characters', 'b12', $$r @> '{"error":"too_long","field":"task","limit":300,"length":301}'$$);

-- ── C. inviting ───────────────────────────────────────────────────────────────
SELECT pg_temp.act('c0', 'kay-s104-one_b', 'authority.mine', '{"threadName":"Beta"}');
SELECT pg_temp.act('c0b', 'kay-s104-three_d', 'authority.mine', '{"threadName":"Beta"}');
SELECT pg_temp.act('c1', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","chat":"Bertha","quote":"q"}');
SELECT pg_temp.want('C1 a chat nobody knows, with the ones there are', 'c1', $$r->>'error' = 'chat_unknown' AND jsonb_array_length(r->'chats') = 2
  AND r->'chats' @> '[{"workspace":"s104-one","chat":"b","name":"Beta"}]'$$);
SELECT pg_temp.act('c2', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","chat":"Beta"}');
SELECT pg_temp.want('C2 no agent invites on its own', 'c2', $$r->>'error' = 'wave_needs_word'$$);
SELECT pg_temp.act('c3', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","chat":"beta","task":"giraffe check","quote":"zebra beta"}');
SELECT pg_temp.want('C3 an invitation is a seat that is offered', 'c3', $$r->'seat' @> '{"state":"offered","workspace":"s104-one","chat":"b","name":"Beta","task":"giraffe check",
  "quote":"zebra beta","basis":"user-reported","invitedBy":{"workspace":"s104-one","chat":"a","name":"Alpha 2"}}' AND pg_temp.proved(r->'seat'->>'id')$$);
SELECT pg_temp.want('C4 the notice names the invitation, the wave and the chat, nothing else', 'c3', $$pg_temp.told('c3') = 'one:b:offered'
  AND (SELECT e.body = jsonb_build_object('id', pg_temp.seat('c3'), 'chat', 'b', 'state', 'offered', 'wave', jsonb_build_object('id', r->'wave'->>'id', 'name', 's104 Wave'))
         FROM s104_event e WHERE e.k = 'c3' AND e.subject LIKE '%.wave')$$);
SELECT pg_temp.act('c5', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","chat":"beta","task":"giraffe again","quote":"zebra beta 2"}');
SELECT pg_temp.want('C5 the same chat twice is one invitation, with the new task', 'c5', $$r->>'already' = 'true' AND r->'seat'->>'id' = pg_temp.seat('c3')
  AND r->'seat' @> '{"task":"giraffe again","quote":"zebra beta 2","state":"offered"}' AND pg_temp.told('c5') = '-'$$);
SELECT pg_temp.act('c6', 'kay-s104-one_b', 'authority.mine');
SELECT pg_temp.want('C6 the invited chat finds it at its start', 'c6', $$r->'wave' = 'null' AND jsonb_array_length(r->'invitations') = 1 AND r->'moreInvitations' = '0'
  AND r->'invitations'->0->>'id' = pg_temp.seat('c3') AND r->'invitations'->0->'wave' @> '{"name":"s104 Wave","goal":"Join by name"}'
  AND r->'invitations'->0 @> '{"task":"giraffe again","quote":"zebra beta 2","invitedBy":{"chat":"a"}}'$$);
SELECT pg_temp.act('c7', 'kay-s104-one_a', 'authority.mine');
SELECT pg_temp.want('C7 and no other chat does', 'c7', $$r->'invitations' = '[]'$$);
SELECT pg_temp.act('c8', 'kay-s104-one_b', 'wave.join', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('C8 it needs no other word to join', 'c8', $$r->'seat' @> '{"state":"taken","task":"giraffe again","quote":"zebra beta 2","mine":true}'
  AND r->'seat'->>'id' = pg_temp.seat('c3') AND pg_temp.proved(r->'seat'->>'id')$$);
SELECT pg_temp.want('C9 the chat that invited it hears so', 'c8', $$pg_temp.told('c8') = 'one:a:taken'
  AND (SELECT e.body->'seat' = '{"workspace":"s104-one","chat":"b","name":"Beta"}' FROM s104_event e WHERE e.k = 'c8' AND e.subject LIKE '%.wave')$$);
SELECT pg_temp.act('c10', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-three","chat":"Beta","task":"look","quote":"zebra three"}');
SELECT pg_temp.want('C10 a chat of another workspace', 'c10', $$pg_temp.told('c10') = 'three:d:offered' AND r->'seat'->>'workspace' = 's104-three'$$);
SELECT pg_temp.act('c11', 'kay-s104-two_c', 'wave.status', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('C11 the words go to the two of them, the others learn there are some', 'c11', $$pg_temp.seats(r) = 'one:a:taken one:b:taken three:d:offered two:c:taken'
  AND (SELECT s->>'quoted' = 'true' AND NOT s ? 'quote' AND s->>'task' = 'look' FROM jsonb_array_elements(r->'seats') s WHERE s->>'chat' = 'd')$$);
SELECT pg_temp.act('c12', 'kay-s104-three_d', 'wave.leave', '{"wave":"s104 Wave","reason":"busy"}');
SELECT pg_temp.want('C12 it can say no, and the chat that invited it hears that', 'c12', $$r->'seat' @> '{"state":"left","reason":"busy","endedBy":{"chat":"d"}}'
  AND r->'seat'->>'endedAt' LIKE '20%Z' AND r->'settled' = '[]' AND pg_temp.told('c12') = 'one:a:left'$$);
SELECT pg_temp.act('c13', 'kay', 'wave.invite', '{"wave":"s104 Wave","chat":"d"}', 's104-three');
SELECT pg_temp.want('C13 the person themselves needs no quote', 'c13', $$r->'seat' @> '{"state":"offered","basis":"user-confirmed","invitedBy":{"person":true}}' AND pg_temp.told('c13') = 'three:d:offered'$$);
SELECT pg_temp.act('c14', 'kay-s104-three_d', 'wave.join', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('C14 and the chat joins on that', 'c14', $$r->'seat' @> '{"state":"taken","basis":"user-confirmed"}' AND NOT r->'seat' ? 'quote' AND pg_temp.told('c14') = '-'$$);
SELECT pg_temp.act('c15', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-lee","chat":"e","quote":"q"}');
SELECT pg_temp.want('C15 not a workspace of somebody else', 'c15', $$r->>'error' = 'unknown_workspace' AND r->>'hint' LIKE '%one person%'$$);
SELECT pg_temp.act('c16', 'kay-s104-three_d2', 'authority.mine', '{"threadName":"Beta"}');
SELECT pg_temp.act('c17', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-three","chat":"Beta","quote":"q"}');
SELECT pg_temp.want('C17 two chats of one name are both named', 'c17', $$r->>'error' = 'chat_ambiguous' AND jsonb_array_length(r->'chats') = 2$$);
SELECT pg_temp.act('c18', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-three","chat":"d2","quote":"q"}');
SELECT pg_temp.act('c19', 'kay-s104-two_c', 'wave.leave', '{"wave":"s104 Wave","workspace":"s104-three","chat":"d2","reason":"no"}');
SELECT pg_temp.want('C19 others do not take it back', 'c19', $$r->>'error' = 'not_your_seat'$$);
SELECT pg_temp.act('c20', 'kay-s104-one_b', 'wave.leave', '{"wave":"s104 Wave","workspace":"s104-three","chat":"d2","reason":"not needed"}');
SELECT pg_temp.want('C20 the workspace that gave it does, and both chats hear', 'c20', $$r->'seat' @> '{"state":"left","reason":"not needed"}' AND pg_temp.told('c20') = 'one:a:left three:d2:left'$$);
SELECT ckp.arrive('local-kay-s104-one_z', 'bot', 'local-kay', 's104-one', 'x/s104-one') \g /dev/null
SELECT pg_temp.act('c21', 'kay-s104-one_z', 'authority.mine', '{"threadName":"Alpha 2","tool":"claude-code","was":"a"}');
SELECT pg_temp.act('c22', 'kay-s104-two_c', 'wave.status');
SELECT pg_temp.want('C22 a window that starts over takes its name along, the seat stays', 'c22', $$(SELECT s->>'state' = 'taken' AND NOT s ? 'name' FROM jsonb_array_elements(r->'seats') s WHERE s->>'chat' = 'a')
  AND (SELECT name = 'Alpha 2' FROM ckp.chats WHERE session = 'z' AND workspace = 's104-one')$$);

SELECT pg_temp.act('c23', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-two","chat":"c2","quote":"q"}');
SELECT pg_temp.act('c24', 'kay', 'wave.leave', '{"wave":"s104 Wave","chat":"c2","workspace":"s104-two","reason":"I changed my mind"}', 's104-one');
SELECT pg_temp.want('C24 the person ends any seat of theirs', 'c24', $$r->'seat' @> '{"state":"left","endedBy":{"person":true}}' AND pg_temp.told('c24') = 'one:a:left two:c2:left'$$);
SELECT pg_temp.act('c25', 'lou', 'wave.leave', '{"wave":"s104 Wave","chat":"d","workspace":"s104-three","reason":"x"}', 's104-lee');
SELECT pg_temp.want('C25 and nobody else''s', 'c25', $$r->>'ok' = 'false' AND r->>'error' IN ('unknown_workspace', 'no_seat')$$);

-- ── D. one wave for each chat ─────────────────────────────────────────────────
SELECT pg_temp.act('d1', 'kay-s104-two_c', 'wave.open', '{"name":"s104 other"}');
SELECT pg_temp.act('d2', 'kay-s104-one_a', 'wave.join', '{"wave":"s104 other","quote":"zebra other"}');
SELECT pg_temp.want('D2 joining another leaves the first, and says so', 'd2', $$r->'wave'->>'name' = 's104 other' AND r->'left'->'wave'->>'name' = 's104 Wave'
  AND r->'left'->'seat' @> '{"state":"left","reason":"joined s104 other"}' AND r->'left'->'seat'->>'id' = pg_temp.seat('b2') AND r->'left'->'settled' = '[]'$$);
SELECT pg_temp.act('d3', 'kay-s104-one_a', 'wave.status', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('D3 a chat still finds the seat it had', 'd3', $$pg_temp.seats(r) = 'one:a:left one:b:taken three:d:taken two:c:taken'$$);
SELECT pg_temp.act('d4', 'kay-s104-one_a', 'wave.join', '{"wave":"s104 Wave","quote":"zebra back"}');
SELECT pg_temp.want('D4 coming back is a new seat', 'd4', $$r->'seat'->>'id' <> pg_temp.seat('b2') AND r->'left'->'wave'->>'name' = 's104 other'$$);
SELECT pg_temp.act('d5', 'kay-s104-two_c2', 'wave.leave', '{"reason":"x"}');
SELECT pg_temp.want('D5 who has no seat cannot leave', 'd5', $$r->>'error' = 'no_seat'$$);
SELECT pg_temp.act('d6', 'kay-s104-one_a', 'wave.leave', '{}');
SELECT pg_temp.want('D6 leaving has a reason', 'd6', $$r->>'error' = 'reason_required'$$);

-- ── E. claims of the wave ─────────────────────────────────────────────────────
SELECT pg_temp.act('e1', 'kay-s104-one_a', 'decision.record', pg_temp.d('names', 'Names are short'));
SELECT pg_temp.want('E1 a claim of the wave asks who has a seat', 'e1', $$pg_temp.now_('e1') = 'waiting three,two' AND r->'decision'->'wave'->>'name' = 's104 Wave'
  AND r->'agreement'->'waitingFor' = '["workspace:s104-two","workspace:s104-three"]'$$);
SELECT pg_temp.act('e2', 'kay-s104-one_a', 'decision.record', pg_temp.d('names', 'Names are short'));
SELECT pg_temp.want('E2 the same call twice is one claim', 'e2', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('e1')$$);
SELECT pg_temp.act('e3', 'kay-s104-one_a', 'decision.record', pg_temp.d('x', 'X', '{"wave":true,"with":["s104-two"]}'));
SELECT pg_temp.want('E3 the wave says who is asked, so nobody else does', 'e3', $$r->>'error' = 'invalid_wave'$$);
SELECT pg_temp.act('e4', 'kay-s104-one_a', 'decision.record', pg_temp.d('x', 'X', '{"wave":true,"for":"person","quote":"q"}'));
SELECT pg_temp.want('E4 a claim of the person is not one of a wave', 'e4', $$r->>'error' = 'invalid_wave'$$);
SELECT pg_temp.act('e5', 'kay-s104-two_c2', 'decision.record', pg_temp.d('x', 'X'));
SELECT pg_temp.want('E5 a chat that is in no wave has none to claim for', 'e5', $$r->>'error' = 'no_seat'$$);
SELECT pg_temp.act('e6', 'kay-s104-two_c', 'kernel.vote', pg_temp.v('e1'));
SELECT pg_temp.act('e7', 'kay-s104-one_b', 'wave.status');
SELECT pg_temp.want('E7 the wave says what is open', 'e7', $$r->'claims'->'settled' = '0' AND jsonb_array_length(r->'claims'->'waiting') = 1
  AND r->'claims'->'waiting'->0 @> '{"topic":"names","decision":"Names are short","waitingFor":["workspace:s104-three"]}'$$);
SELECT pg_temp.act('e8', 'kay-s104-three_d', 'wave.leave', '{"reason":"done"}');
SELECT pg_temp.want('E8 who leaves is not asked any more, and what waited only for them is settled', 'e8', $$pg_temp.now_('e1') = 'settled two'
  AND r->'settled' @> '[{"topic":"names","decision":"Names are short"}]' AND r->'settled'->0->>'id' = pg_temp.id('e1') AND pg_temp.proved(pg_temp.id('e1'))$$);
SELECT pg_temp.want('E9 all three hear of it', 'e8', $$(SELECT string_agg(substring(subject from 's104-([a-z]+)')||':'||(body->>'state')||':'||(body->>'left'), ' ' ORDER BY subject)
  FROM s104_event WHERE k = 'e8' AND subject LIKE '%.claim') = 'one:settled:s104-three three:settled:s104-three two:settled:s104-three'$$);
SELECT pg_temp.act('e10', 'kay-s104-three_d', 'decision.recall', '{"topic":"names"}');
SELECT pg_temp.want('E10 it does not bind who never agreed', 'e10', $$r->'decisions' = '[]'$$);
SELECT pg_temp.act('e11', 'kay-s104-three_d', 'wave.join', '{"wave":"s104 Wave","quote":"q"}');
SELECT pg_temp.act('e12', 'kay-s104-one_a', 'decision.record', pg_temp.d('order', 'Law first'));
SELECT pg_temp.act('e13', 'kay-s104-three_d', 'kernel.vote', pg_temp.v('e12', 'reject'));
SELECT pg_temp.act('e14', 'kay-s104-two_c', 'kernel.vote', pg_temp.v('e12'));
SELECT pg_temp.act('e15', 'kay-s104-three_d', 'wave.leave', '{"reason":"done"}');
SELECT pg_temp.want('E15 a no stands after its workspace has left', 'e15', $$r->'settled' = '[]' AND pg_temp.now_('e12') = 'waiting three,two' AND ckp._agreement(pg_temp.id('e12'))->>'state' = 'contested'$$);
SELECT pg_temp.act('e16', 'kay-s104-two_c2', 'wave.join', '{"wave":"s104 Wave","quote":"q"}');
SELECT pg_temp.act('e17', 'kay-s104-one_a', 'decision.record', pg_temp.d('size', 'Small steps'));
SELECT pg_temp.act('e18', 'kay-s104-two_c', 'wave.leave', '{"reason":"done"}');
SELECT pg_temp.want('E18 a workspace is asked until its last chat has left', 'e18', $$r->'settled' = '[]' AND pg_temp.now_('e17') = 'waiting two'$$);
SELECT pg_temp.act('e19', 'kay-s104-two_c', 'wave.leave', '{"chat":"c2","reason":"done"}');
SELECT pg_temp.want('E19 another chat of the workspace can end the seat, and the claim is the workspace''s own', 'e19', $$pg_temp.told('e19') = 'two:c2:left'
  AND r->'settled'->0->>'topic' = 'size' AND pg_temp.now_('e17') = 'settled -'$$);
SELECT pg_temp.want('E19b what a workspace has agreed to still binds it', 'e19', $$pg_temp.now_('e12') = 'waiting three,two'$$);
SELECT pg_temp.act('e20', 'kay-s104-one_b', 'decision.record', pg_temp.d('alone', 'We decide'));
SELECT pg_temp.want('E20 with one workspace in the wave it is an ordinary claim', 'e20', $$pg_temp.now_('e20') = 'settled -' AND r->'decision'->'wave'->>'name' = 's104 Wave'$$);
SELECT pg_temp.act('e21', 'kay-s104-two_c', 'wave.join', '{"wave":"s104 Wave","quote":"q"}');
SELECT pg_temp.act('e22', 'kay-s104-one_a', 'decision.record', pg_temp.d('last', 'Close when done'));
SELECT pg_temp.act('e23', 'kay-s104-one_a', 'decision.record', pg_temp.d('last', 'Close when released', jsonb_build_object('replaces', pg_temp.id('e22'))));
SELECT pg_temp.want('E23 a new text for an open one stays a claim of the wave', 'e23', $$pg_temp.now_('e23') = 'waiting two' AND r->'decision'->'wave'->>'name' = 's104 Wave'$$);

-- ── F. closing ────────────────────────────────────────────────────────────────
SELECT pg_temp.act('f1', 'kay-s104-two_c', 'wave.close', '{"wave":"s104 Wave","reason":"over"}');
SELECT pg_temp.want('F1 only the workspace that opened it closes it', 'f1', $$r->>'error' = 'not_your_wave' AND r->>'hint' LIKE '%s104-one%'$$);
SELECT pg_temp.act('f2', 'kay-s104-one_a', 'wave.invite', '{"wave":"s104 Wave","workspace":"s104-three","chat":"d2","quote":"q"}');
SELECT pg_temp.act('f3', 'kay-s104-one_b', 'wave.close', '{"wave":"s104 Wave","reason":"released"}');
SELECT pg_temp.want('F3 closing ends the seats and names what is still open', 'f3', $$r->'wave' @> '{"state":"closed","reason":"released"}' AND r->'wave'->>'closedAt' LIKE '20%Z'
  AND pg_temp.seats(r) = 'one:a:ended one:b:ended three:d2:ended two:c:ended' AND pg_temp.now_('e23') = 'waiting two'
  AND (SELECT string_agg(w->>'topic', ' ' ORDER BY w->>'topic') FROM jsonb_array_elements(r->'waiting') w) = 'last order'$$);
SELECT pg_temp.want('F4 every chat that had one hears it', 'f3', $$pg_temp.told('f3') = 'one:a:ended three:d2:ended two:c:ended'$$);
SELECT pg_temp.act('f5', 'kay-s104-two_c', 'authority.mine');
SELECT pg_temp.want('F5 then it is in no wave', 'f5', $$r->'wave' = 'null'$$);
SELECT pg_temp.act('f6', 'kay-s104-two_c', 'wave.status', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('F6 and can see why', 'f6', $$r->'claims'->'settled' = '3'
  AND r->'seats' @> '[{"workspace":"s104-two","chat":"c","state":"ended","reason":"released","endedBy":{"workspace":"s104-one","chat":"b","name":"Beta"}}]'$$);
-- 0.6.2: what remains of a closed wave is who did what, for everybody who saw it while it was open
SELECT pg_temp.act('f6b', 'kay-s104-one_a', 'wave.status', '{"wave":"s104 Wave"}');
SELECT pg_temp.want('F6b everybody who was in it, with the task', 'f6b', $$jsonb_path_exists(r, '$.seats[*].task')
  AND (SELECT string_agg(DISTINCT s->>'chat', ' ' ORDER BY s->>'chat') FROM jsonb_array_elements(r->'seats') s WHERE s->>'state' = 'ended') = 'a b c d2'
  AND (SELECT count(*) FROM jsonb_array_elements(r->'seats') s WHERE s->>'state' IN ('taken', 'offered')) = 0$$);
SELECT pg_temp.act('f7', 'kay-s104-two_c', 'wave.join', '{"wave":"s104 Wave","quote":"q"}');
SELECT pg_temp.want('F7 nobody joins a closed wave', 'f7', $$r->>'error' = 'wave_closed'$$);
SELECT pg_temp.act('f8', 'kay-s104-one_b', 'wave.close', '{"wave":"s104 Wave","reason":"released"}');
SELECT pg_temp.want('F8 closing it again is no fault', 'f8', $$r->>'already' = 'true' AND r->'wave'->>'reason' = 'released'$$);
SELECT pg_temp.act('f9', 'kay-s104-one_b', 'wave.open', '{"name":"s104 Wave"}');
SELECT pg_temp.want('F9 its name stays taken', 'f9', $$r->>'error' = 'wave_exists' AND r->'wave'->>'state' = 'closed'$$);
SELECT pg_temp.act('f10', 'kay-s104-two_c', 'kernel.vote', pg_temp.v('e23'));
SELECT pg_temp.want('F10 an open claim still asks the same workspaces', 'f10', $$pg_temp.now_('e23') = 'settled two'$$);
SELECT pg_temp.act('f11', 'kay-s104-one_a', 'instance.retire', jsonb_build_object('id', pg_temp.r('a2')->'wave'->>'id', 'reason', 'x'));
SELECT pg_temp.want('F11 a wave is not retired', 'f11', $$r->>'error' = 'governed_record' AND r->>'hint' LIKE '%wave.close%'$$);
SELECT pg_temp.act('f12', 'kay-s104-one_a', 'instance.update', jsonb_build_object('id', pg_temp.seat('d4'), 'patch', '{"https://conceptkernel.org/ontology/v3.11/core#seatState":"taken"}'::jsonb));
SELECT pg_temp.want('F12 nor a seat written over', 'f12', $$r->>'ok' = 'false' AND r::text LIKE '%governed_record%'$$);
SELECT pg_temp.want('F13 no two notices on one subject have the same number', 'f3',
  $$NOT EXISTS (SELECT 1 FROM s104_event WHERE subject LIKE '%.wave' OR subject LIKE '%.claim' GROUP BY subject, seq HAVING count(*) > 1)$$);
SELECT pg_temp.want('F14 every wave, seat and claim of this test is proved', 'f3', $$(SELECT bool_and(ckp.verify(id)) AND count(*) > 20 FROM ckp.instances
  WHERE body->>'type' ~ '#(Wave|Seat|Decision)$' AND body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' LIKE 'urn:ckp:s104-%')$$);
UPDATE ckp.quotes SET quote = 'something else' WHERE decision = substring(pg_temp.seat('b2') from '#(.*)$')||'#task';
SELECT pg_temp.want('F15 but not once somebody changed a task', 'b2', $$NOT pg_temp.proved(r->'seat'->>'id')$$);

-- ── G. who is asked, and who reads the words ──────────────────────────────────
-- mia has four workspaces
INSERT INTO s104 SELECT 'mia', ckp.arrive('local-mia', 'human', NULL, NULL, NULL);
INSERT INTO s104 SELECT 'in-'||w||c, ckp.arrive('local-mia-s104-'||w||'_'||c, 'bot', 'local-mia', 's104-'||w, 'x/s104-'||w)
  FROM (VALUES ('ga','a'), ('ga','a2'), ('gb','b'), ('gc','c'), ('gc','c2'), ('gd','d')) x(w, c);
SELECT pg_temp.act('g0', 'mia-s104-ga_a', 'wave.open', '{"name":"s104 Kept"}');
SELECT pg_temp.act('g0'||w, 'mia-s104-'||w, 'wave.join', '{"wave":"s104 Kept","quote":"q"}') FROM (VALUES ('ga_a'), ('gb_b'), ('gc_c')) x(w);

SELECT pg_temp.act('g1', 'mia-s104-ga_a', 'decision.record', pg_temp.d('fmt', 'Format is A', '{"with":["s104-gc"]}'));
SELECT pg_temp.act('g1v', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g1'));
SELECT pg_temp.act('g2', 'mia-s104-gc_c', 'decision.record', pg_temp.d('own', 'Three says A', '{"with":["s104-ga"]}'));
SELECT pg_temp.act('g2v', 'mia-s104-ga_a', 'kernel.vote', pg_temp.v('g2'));
SELECT pg_temp.act('g3', 'mia-s104-ga_a', 'decision.record', pg_temp.d('fmt', 'Format is B', jsonb_build_object('wave', true, 'replaces', pg_temp.id('g1'))));
SELECT pg_temp.act('g4', 'mia-s104-ga_a', 'decision.record', pg_temp.d('own', 'One says B', jsonb_build_object('wave', true, 'replaces', pg_temp.id('g2'))));
SELECT pg_temp.act('g3v', 'mia-s104-gb_b', 'kernel.vote', pg_temp.v('g3'));
SELECT pg_temp.act('g4v', 'mia-s104-gb_b', 'kernel.vote', pg_temp.v('g4'));
SELECT pg_temp.act('g6', 'mia-s104-ga_a', 'decision.record', pg_temp.d('dir', 'Direction X'));
SELECT pg_temp.act('g6v', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g6', 'reject'));
SELECT pg_temp.act('g7', 'mia-s104-gc_c', 'wave.leave', '{"reason":"done"}');
SELECT pg_temp.want('G1 leaving releases nobody from a claim they agreed to: the one that replaces it still asks them', 'g7',
  $$r->'settled' = '[]' AND pg_temp.now_('g3') = 'waiting gb,gc' AND pg_temp.now_('g1') = 'settled gc'$$);
SELECT pg_temp.want('G2 nor from their own', 'g7', $$pg_temp.now_('g4') = 'waiting gb,gc' AND pg_temp.now_('g2') = 'settled ga'$$);
SELECT pg_temp.act('g8', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g3'));
SELECT pg_temp.want('G3 their yes, from outside the wave, puts it in force', 'g8', $$pg_temp.now_('g3') = 'settled gb,gc' AND pg_temp.now_('g1') = 'replaced gc'$$);

SELECT pg_temp.act('g9', 'mia-s104-gd_d', 'wave.join', '{"wave":"s104 Kept","quote":"q"}');
SELECT pg_temp.act('g10', 'mia-s104-ga_a', 'decision.record', pg_temp.d('dir', 'Direction Y', jsonb_build_object('replaces', pg_temp.id('g6'))));
SELECT pg_temp.want('G4 a new text for a claim of the wave asks who has a seat now', 'g10', $$pg_temp.now_('g10') = 'waiting gb,gd' AND r->'decision'->'wave'->>'name' = 's104 Kept'$$);
SELECT pg_temp.act('g11', 'mia-s104-ga_a', 'decision.record', pg_temp.d('own', 'One says C', jsonb_build_object('replaces', pg_temp.id('g4'))));
SELECT pg_temp.want('G5 and whoever holds to the one it is to replace', 'g11', $$pg_temp.now_('g11') = 'waiting gb,gc,gd' AND pg_temp.now_('g2') = 'settled ga'$$);
SELECT pg_temp.act('g11v', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g11', 'reject'));
SELECT pg_temp.want('G5b whose no counts, although they are not in the wave', 'g11v', $$r->>'ok' = 'true' AND ckp._agreement(pg_temp.id('g11'))->>'state' = 'contested'$$);

SELECT pg_temp.act('g12', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g10', 'reject'));
SELECT pg_temp.want('G6 who is not asked does not stop a claim', 'g12', $$r @> '{"ok":false,"error":"not_asked"}' AND r->>'hint' LIKE '%s104-ga%'
  AND ckp._agreement(pg_temp.id('g10'))->>'state' = 'waiting'$$);
SELECT pg_temp.act('g13', 'mia-s104-ga_a', 'decision.record', pg_temp.d('plain', 'Plain', '{"with":["s104-gb"]}'));
SELECT pg_temp.act('g14', 'mia-s104-gd_d', 'kernel.vote', pg_temp.v('g13', 'reject'));
SELECT pg_temp.want('G7 in a wave or not', 'g14', $$r->>'error' = 'not_asked'$$);
SELECT pg_temp.act('g14b', 'lou', 'kernel.vote', pg_temp.v('g13', 'reject'), 's104-lee');
SELECT pg_temp.want('G8 nor does somebody else''s person', 'g14b', $$r->>'error' = 'not_asked'$$);
SELECT pg_temp.act('g15', 'mia-s104-gd_d', 'kernel.propose_change', '{"about":"urn:ckp:s104-gd/kernel/ck","op":"set_kernel_policy","detail":{"field":"agreement","value":"bot+bot"}}');
SELECT pg_temp.act('g16', 'mia-s104-gd_d', 'decision.record', pg_temp.d('pair', 'Two agree', '{}'));
SELECT pg_temp.act('g17', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g16', 'reject'));
SELECT pg_temp.want('G9 a kernel that asks any other agent hears any other agent', 'g17', $$r->>'ok' = 'true' AND ckp._agreement(pg_temp.id('g16'))->>'state' = 'contested'$$);
SELECT pg_temp.act('g60', 'mia-s104-ga_a', 'decision.record', pg_temp.d('stay', 'Stay so'));
SELECT pg_temp.act('g60v', 'mia-s104-gb_b', 'kernel.vote', pg_temp.v('g60', 'reject'));
SELECT pg_temp.act('g60l', 'mia-s104-gb_b', 'wave.leave', '{"reason":"done"}');
SELECT pg_temp.act('g61', 'mia-s104-ga_a', 'decision.record', pg_temp.d('stay', 'Stay so', jsonb_build_object('replaces', pg_temp.id('g60'))));
SELECT pg_temp.want('G9b the same words recorded again do not get rid of a no', 'g61', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('g60')
  AND pg_temp.now_('g60') = 'waiting gb,gd' AND ckp._agreement(pg_temp.id('g60'))->>'state' = 'contested'$$);
SELECT pg_temp.act('g62', 'mia-s104-gb_b', 'wave.join', '{"wave":"s104 Kept","quote":"q"}');
SELECT pg_temp.act('g63', 'mia-s104-ga_a', 'decision.record', pg_temp.d('taste', 'Short replies', '{"for":"person","ask":true}'));
SELECT pg_temp.act('g64', 'mia-s104-gc_c', 'kernel.vote', pg_temp.v('g63', 'reject'));
SELECT pg_temp.want('G9c a claim for the person waits for the person alone', 'g64', $$r->>'error' = 'not_asked' AND r->>'hint' LIKE '%person%' AND NOT r->>'hint' LIKE '%`with`%'$$);

-- one invitation has one author
SELECT pg_temp.act('g20', 'mia-s104-ga_a', 'wave.invite', '{"wave":"s104 Kept","workspace":"s104-gc","chat":"c2","quote":"zebra said in ga","task":"giraffe one"}');
SELECT pg_temp.act('g21', 'mia-s104-gb_b', 'wave.invite', '{"wave":"s104 Kept","workspace":"s104-gc","chat":"c2","quote":"zebra said in gb","task":"giraffe two"}');
SELECT pg_temp.want('G10 a second workspace invites the same chat: the first invitation stands', 'g21', $$r->>'already' = 'true' AND r->>'hint' LIKE '%s104-ga%'
  AND r->'seat' @> '{"state":"offered","task":"giraffe one","quoted":true,"invitedBy":{"workspace":"s104-ga"}}' AND NOT r->'seat' ? 'quote'$$);
SELECT pg_temp.act('g22', 'mia-s104-ga_a2', 'wave.status', '{"wave":"s104 Kept"}');
SELECT pg_temp.want('G11 so nobody reads words that were said elsewhere', 'g22', $$NOT r::text LIKE '%said in gb%'
  AND (SELECT s->>'quote' = 'zebra said in ga' FROM jsonb_array_elements(r->'seats') s WHERE s->>'chat' = 'c2')$$);
SELECT pg_temp.act('g23', 'mia', 'wave.invite', '{"wave":"s104 Kept","workspace":"s104-gc","chat":"c2","quote":"zebra by hand"}', 's104-gb');
SELECT pg_temp.want('G12 the person can stand behind it, and its words stay', 'g23', $$r->'seat' @> '{"basis":"user-confirmed","quote":"zebra said in ga","task":"giraffe one"}' AND pg_temp.proved(r->'seat'->>'id')$$);
SELECT pg_temp.act('g24', 'mia-s104-gc_c2', 'wave.join', '{"wave":"s104 Kept","quote":"zebra said in gc","task":"giraffe mine"}');
SELECT pg_temp.want('G13 words said where it joins do not go to the workspace that invited it', 'g24', $$r->'seat' @> '{"state":"taken","task":"giraffe mine","quote":"zebra said in ga"}'
  AND r->>'hint' LIKE '%s104-ga%' AND NOT EXISTS (SELECT 1 FROM ckp.quotes WHERE quote = 'zebra said in gc')$$);
SELECT pg_temp.act('g25', 'mia-s104-gc_c', 'wave.invite', '{"wave":"s104 Kept","workspace":"s104-gb","chat":"b","quote":"zebra late","task":"giraffe late"}');
SELECT pg_temp.want('G14 inviting a chat that is in it changes nothing, and says so', 'g25', $$r->>'already' = 'true' AND r->>'hint' LIKE '%SendMessage%' AND NOT r->'seat' ? 'task'$$);
SELECT pg_temp.act('g26', 'mia-s104-ga_a', 'wave.invite', '{"wave":"s104 Kept","chat":"a2","quote":"zebra a2"}');
SELECT pg_temp.act('g27', 'mia-s104-ga_a2', 'wave.join', '{"wave":"s104 Kept","quote":"zebra a2 again"}');
SELECT pg_temp.want('G15 inside one workspace the newer words are kept', 'g27', $$r->'seat' @> '{"state":"taken","quote":"zebra a2 again"}' AND NOT r ? 'hint'$$);

-- two waves, the same words
SELECT pg_temp.act('g30', 'mia-s104-ga_a', 'decision.record', pg_temp.d('same', 'Same words'));
SELECT pg_temp.act('g31', 'mia-s104-gb_b', 'wave.open', '{"name":"s104 Next"}');
SELECT pg_temp.act('g32', 'mia-s104-ga_a2', 'wave.join', '{"wave":"s104 Next","quote":"q"}');
SELECT pg_temp.act('g33', 'mia-s104-gd_d', 'wave.join', '{"wave":"s104 Next","quote":"q"}');
SELECT pg_temp.act('g34', 'mia-s104-ga_a2', 'decision.record', pg_temp.d('same', 'Same words'));
SELECT pg_temp.want('G16 the same words in another wave do not take the first claim away', 'g34', $$r->>'error' = 'topic_decided' AND r->>'hint' LIKE '%s104 Kept%'
  AND r->'current'->>'id' = pg_temp.id('g30') AND pg_temp.now_('g30') LIKE 'waiting %'$$);
SELECT pg_temp.act('g35', 'mia-s104-ga_a2', 'decision.record', pg_temp.d('same', 'Same words', jsonb_build_object('wave', true, 'replaces', pg_temp.id('g30'))));
SELECT pg_temp.want('G17 unless that is said', 'g35', $$r->'decision'->'wave'->>'name' = 's104 Next' AND pg_temp.now_('g35') = 'waiting gd' AND pg_temp.now_('g30') LIKE 'withdrawn %'$$);

-- a workspace that belongs to somebody else by now
SELECT ckp.arrive('local-mia-s104-ge_f', 'bot', 'local-mia', 's104-ge', 'x/s104-ge') \g /dev/null
SELECT pg_temp.act('g70', 'mia-s104-ge_f', 'wave.join', '{"wave":"s104 Next","quote":"q"}');
SELECT pg_temp.act('g71', 'mia', 'kernel.propose_change', '{"about":"urn:ckp:s104-ge/kernel/ck","op":"set_kernel_policy","detail":{"field":"owner","value":"urn:ckp:participant:local-lou"}}', 's104-ge');
SELECT pg_temp.want('(a workspace is handed over)', 'g71', $$r->>'state' = 'applied' AND ckp._kernel_person('s104-ge') = 'urn:ckp:participant:local-lou'$$);
SELECT pg_temp.act('g72', 'mia-s104-ga_a2', 'decision.record', pg_temp.d('handed', 'After the handover'));
SELECT pg_temp.want('G17b a workspace handed to somebody else is not asked', 'g72', $$pg_temp.now_('g72') = 'waiting gd'$$);
SELECT pg_temp.act('g73', 'mia', 'wave.leave', '{"wave":"s104 Next","workspace":"s104-ge","chat":"f","reason":"handed over"}', 's104-ga');
SELECT pg_temp.want('G17c and the person of the wave can end its seat', 'g73', $$r->'seat' @> '{"state":"left","reason":"handed over","endedBy":{"person":true}}'$$);

-- a workspace that is retired, and one too many
SELECT pg_temp.act('g42', 'mia', 'instance.retire', '{"id":"urn:ckp:s104-gd/kernel","reason":"done"}', 's104-gd');
SELECT pg_temp.want('G18 (a workspace is retired)', 'g42', $$r->>'ok' = 'true'$$);
SELECT pg_temp.act('g43', 'mia-s104-ga_a2', 'decision.record', pg_temp.d('late', 'After retiring'));
SELECT pg_temp.want('G19 a retired workspace is not asked, although its seat is there', 'g43', $$pg_temp.now_('g43') = 'settled -'$$);
SELECT pg_temp.act('g44', 'mia-s104-ga_a', 'wave.invite', '{"wave":"s104 Kept","workspace":"s104-gd","chat":"d","quote":"q"}');
SELECT pg_temp.want('G20 nor invited', 'g44', $$r->>'error' = 'unknown_workspace'$$);
SELECT ckp.arrive('local-mia-s104-h'||chr(96+n)||'_n', 'bot', 'local-mia', 's104-h'||chr(96+n), 'x/s104-h'||chr(96+n)) FROM generate_series(1, 9) n \g /dev/null
SELECT pg_temp.act('g45'||n, 'mia-s104-h'||chr(96+n)||'_n', 'wave.join', '{"wave":"s104 Next","quote":"q"}') FROM generate_series(1, 9) n;
SELECT pg_temp.act('g46', 'mia-s104-ga_a2', 'decision.record', pg_temp.d('many', 'Many'));
SELECT pg_temp.want('G21 more than eight are too many, and the reply says what to do', 'g46', $$r->>'error' = 'too_many_workspaces' AND r->>'hint' LIKE '%`with`%' AND jsonb_array_length(r->'with') = 9$$);

-- once the wave is over
SELECT pg_temp.act('g50', 'mia-s104-ga_a', 'decision.record', pg_temp.d('end', 'End X'));
SELECT pg_temp.act('g51', 'mia-s104-ga_a', 'wave.close', '{"wave":"s104 Kept","reason":"released"}');
SELECT pg_temp.act('g52', 'mia-s104-ga_a', 'decision.record', pg_temp.d('end', 'End Y', jsonb_build_object('replaces', pg_temp.id('g50'))));
SELECT pg_temp.want('G22 a new text for a claim of a closed wave asks the same ones', 'g52', $$pg_temp.now_('g50') = 'withdrawn gb,gc' AND pg_temp.now_('g52') = 'waiting gb,gc'$$);
SELECT pg_temp.want('G23 every seat and claim of this part is proved', 'g52', $$(SELECT bool_and(ckp.verify(id)) AND count(*) > 30 FROM ckp.instances
  WHERE body->>'type' ~ '#(Wave|Seat|Decision)$' AND body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' LIKE 'urn:ckp:s104-g%')$$);
