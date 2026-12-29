-- s99_shared_decisions.sql — WORKSPACES SETTLE THINGS TOGETHER (0.5.4).
--
-- Part A: what a person said is given only to the workspace it was said in.
-- Part B: one workspace reads what another has decided.
-- Part C: a decision made with others waits for each of them, and then covers all of them.
-- Part D: a chat starts with what waits for its workspace, and with where two of them differ.
-- Part E: a refusal says how to correct it.
--
-- Same method as s97 and s98: every act goes through the function the bridge calls, one per
-- statement. The events of an act are read in its own transaction, before the worker sends them.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s99 (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE s99_event (k text, subject text, body jsonb, headers jsonb);

CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0);
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s99 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
  INSERT INTO s99_event SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers FROM ckp.outbox
   WHERE seq > v_seq AND subject LIKE '%.claim';
END $$;

CREATE FUNCTION pg_temp.d(p_topic text, p_text text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('topic', p_topic, 'decision', p_text, 'reason', 'because of '||p_topic) || p_more $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s99 WHERE k = p_k $$;
CREATE FUNCTION pg_temp.v(p_k text, p_value text, p_reason text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('about', pg_temp.id(p_k), 'value', p_value, 'reason', p_reason)) $$;
CREATE FUNCTION pg_temp.now_(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT d->>'state'||'/'||(d->>'basis') FROM (SELECT ckp._decision(pg_temp.id(p_k)) AS d) x $$;
-- who was told by an act, and of what state
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(split_part(subject, '.', 3)||' '||(body->>'state'), ', ' ORDER BY subject, body->>'state'), '')
    FROM s99_event WHERE k = p_k $$;

CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s99 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN
    RAISE EXCEPTION 's99 FAIL (%): wanted % — got % — told: %', p_step, p_cond, v_r, pg_temp.told(p_k); END IF;
  RAISE NOTICE 's99 PASS (%)', p_step;
END $$;

-- one person with three workspaces, another person with one of their own, who also works in s99-two's repo
INSERT INTO s99 SELECT 'cat',   ckp.arrive('local-cat', 'human', NULL, NULL, NULL);
INSERT INTO s99 SELECT 'dan',   ckp.arrive('local-dan', 'human', NULL, NULL, NULL);
INSERT INTO s99 SELECT 'one',   ckp.arrive('local-cat-s99-one_claude', 'bot', 'local-cat', 's99-one', 'x/s99-one');
INSERT INTO s99 SELECT 'one2',  ckp.arrive('local-cat-s99-one_codex', 'bot', 'local-cat', 's99-one', 'x/s99-one');
INSERT INTO s99 SELECT 'two',   ckp.arrive('local-cat-s99-two_claude', 'bot', 'local-cat', 's99-two', 'x/s99-two');
INSERT INTO s99 SELECT 'three', ckp.arrive('local-cat-s99-three_claude', 'bot', 'local-cat', 's99-three', 'x/s99-three');
INSERT INTO s99 SELECT 'four',  ckp.arrive('local-dan-s99-four_claude', 'bot', 'local-dan', 's99-four', 'y/s99-four');
INSERT INTO s99 SELECT 'far',   ckp.arrive('local-dan-s99-two_claude', 'bot', 'local-dan', 's99-two', 'x/s99-two');

-- ── A. a person's words ───────────────────────────────────────────────────────
SELECT pg_temp.act('q', 'local-cat-s99-one_claude', 's99-one', 'decision.record',
  pg_temp.d('paint', 'Paint it green', '{"quote":"zebracrossing please"}'));
SELECT pg_temp.want('A1 the workspace they were said in gets them', 'q',
  $$r->'decision' @> '{"quote":"zebracrossing please","basis":"user-reported"}' AND NOT r->'decision' ? 'quoted'$$);
SELECT pg_temp.act('a2', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{"workspace":"s99-one"}');
SELECT pg_temp.want('A2 another learns that there are some, and not which', 'a2',
  $$r->'decisions'->0 @> '{"topic":"paint","quoted":true}' AND r::text NOT LIKE '%zebra%'$$);
SELECT pg_temp.act('a2b', 'local-dan-s99-two_claude', 's99-one', 'decision.recall', '{}');
SELECT pg_temp.want('A2a so does one that speaks to that kernel directly', 'a2b', $$r->'decisions'->0 @> '{"quoted":true}' AND r::text NOT LIKE '%zebra%'$$);
SELECT pg_temp.act('a3', 'local-cat', 's99-two', 'decision.recall', jsonb_build_object('id', pg_temp.id('q')));
SELECT pg_temp.want('A3 the person reads them from anywhere', 'a3', $$r->'decisions'->0 @> '{"quote":"zebracrossing please","from":"s99-one"}'$$);
SELECT pg_temp.act('a3b', 'local-dan', 's99-one', 'decision.recall', '{}');
SELECT pg_temp.want('A3a another person does not', 'a3b', $$r->'decisions'->0 @> '{"quoted":true}' AND r::text NOT LIKE '%zebra%'$$);
SELECT pg_temp.act('a4', 'local-cat-s99-one_codex', 's99-one', 'decision.recall', '{"find":"zebracrossing green"}');
SELECT pg_temp.act('a4b', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{"workspace":"s99-one","find":"zebracrossing"}');
SELECT pg_temp.want('A4 a word of them finds the decision for those who may read them', 'a4', $$jsonb_array_length(r->'decisions') = 1$$);
SELECT pg_temp.want('A4a and nothing for the others', 'a4b', $$r->>'ok' = 'true' AND r->'decisions' = '[]' AND r->'counts'->>'settled' = '1'$$);
SELECT pg_temp.act('a5', 'local-cat-s99-two_claude', 's99-one', 'instance.get', jsonb_build_object('id', pg_temp.id('q')));
SELECT pg_temp.want('A5 no record, graph or event has them', 'a5',
  $$r::text LIKE '%Paint it green%' AND r::text NOT LIKE '%zebra%'
    AND NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body::text LIKE '%zebra%')
    AND NOT EXISTS (SELECT 1 FROM ckp.outbox WHERE convert_from(payload, 'UTF8') LIKE '%zebra%')
    AND NOT EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?s ?p WHERE { GRAPH ?g { ?s ?p "zebracrossing please" } }'))$$);

CREATE FUNCTION pg_temp.proved(p_k text) RETURNS boolean LANGUAGE sql AS $$ SELECT ckp.verify(substring(pg_temp.id(p_k) from '#(.*)$')) $$;
SELECT pg_temp.want('A6 they are proved like the record', 'q', $$pg_temp.proved('q')$$);
UPDATE ckp.quotes SET quote = 'zebracrossing, no' WHERE quote = 'zebracrossing please';
SELECT pg_temp.want('A6a changed words are noticed', 'q', $$NOT pg_temp.proved('q')$$);
CREATE TEMP TABLE s99_kept AS SELECT * FROM ckp.quotes WHERE quote = 'zebracrossing, no';
DELETE FROM ckp.quotes WHERE quote = 'zebracrossing, no';
SELECT pg_temp.want('A6b removed ones too', 'q', $$NOT pg_temp.proved('q')$$);
INSERT INTO ckp.quotes SELECT decision, 'zebracrossing please', sig FROM s99_kept;
SELECT pg_temp.want('A6c and put back they prove again', 'q', $$pg_temp.proved('q')$$);

-- what 0.5.3 wrote: the words in the record, in the graph, and in an event not sent yet
SELECT pg_temp.act('old', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('floor', 'Oak floor'));
DO $$
DECLARE C text := 'https://conceptkernel.org/ontology/v3.11/core#'; v_id text := substring(pg_temp.id('old') from '#(.*)$');
BEGIN
  UPDATE ckp.instances SET body = body || jsonb_build_object(C||'quote', 'walrus says oak', C||'basis', 'user-reported') WHERE id = v_id;
  PERFORM pgrdf.parse_turtle(format('<%s> <%squote> "walrus says oak" .', pg_temp.id('old'), C), pgrdf.graph_id('urn:ckp:s99-one/instances'));
  INSERT INTO ckp.outbox (ledger_seq, subject, payload)
    SELECT max(l.seq), 'event.kernel.s99-one.Decision.sealed', convert_to((SELECT body::text FROM ckp.instances WHERE id = v_id), 'UTF8') FROM ckp.ledger l;
END $$;
INSERT INTO s99 SELECT 'moved', jsonb_build_object('n', ckp._quotes_apart());
SELECT pg_temp.want('A7 words kept in the record by 0.5.3 move out of it', 'moved',
  $$r->>'n' = '1' AND pg_temp.proved('old') AND EXISTS (SELECT 1 FROM ckp.quotes WHERE quote = 'walrus says oak')
    AND NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body::text LIKE '%walrus%')
    AND NOT EXISTS (SELECT 1 FROM ckp.outbox WHERE convert_from(payload, 'UTF8') LIKE '%walrus%')
    AND NOT EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?s WHERE { GRAPH ?g { ?s <https://conceptkernel.org/ontology/v3.11/core#quote> ?o } }'))
    AND EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?s WHERE { GRAPH ?g { ?s <https://conceptkernel.org/ontology/v3.11/core#topic> "floor" } }'))$$);
SELECT pg_temp.act('a8', 'local-cat-s99-one_claude', 's99-one', 'decision.recall', '{"topic":"floor"}');
SELECT pg_temp.want('A7a and nothing else changes', 'a8',
  $$r->'decisions'->0 @> '{"quote":"walrus says oak","basis":"user-reported","by":"kernel:s99-one","state":"settled"}'$$);
INSERT INTO s99 SELECT 'moved2', jsonb_build_object('n', ckp._quotes_apart());
SELECT pg_temp.want('A7b a second run finds nothing', 'moved2', $$r->>'n' = '0'$$);

-- ── B. reading another workspace's ────────────────────────────────────────────
SELECT pg_temp.act('b1', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{"workspace":"s99-one","topic":"paint"}');
SELECT pg_temp.want('B1 by name', 'b1', $$r->>'kernel' = 's99-one' AND jsonb_array_length(r->'decisions') = 1 AND NOT r->'decisions'->0 ? 'from'$$);
SELECT pg_temp.act('b2', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{}');
SELECT pg_temp.want('B2 left out, it is still its own', 'b2', $$r->>'kernel' = 's99-two' AND r->'decisions' = '[]'$$);
SELECT pg_temp.act('b3', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{"workspace":"s99-nobody"}');
SELECT pg_temp.want('B3 an unknown name is refused, not empty', 'b3',
  $$r->>'error' = 'unknown_workspace' AND r->>'refused' = 'true' AND r->>'hint' LIKE '%workspace: s99-nobody%'$$);
SELECT pg_temp.act('b4', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', jsonb_build_object('id', pg_temp.id('old')));
SELECT pg_temp.want('B4 one decision of any kernel, by its id', 'b4',
  $$jsonb_array_length(r->'decisions') = 1 AND r->'decisions'->0 @> '{"topic":"floor","from":"s99-one","quoted":true}' AND r->'agreement'->>'state' = 'settled'$$);
SELECT pg_temp.act('b5', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{"id":"ckp://Decision#none"}');
SELECT pg_temp.want('B5 an unknown id is refused', 'b5', $$r->>'error' = 'unknown_decision' AND r->>'hint' LIKE '%ckp://Decision#none%'$$);

-- ── C. made together ──────────────────────────────────────────────────────────
SELECT pg_temp.act('c', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('wire', 'JSON on the wire', '{"with":["s99-two"]}'));
SELECT pg_temp.want('C1 it waits for the workspace it names, though the rule is bot', 'c',
  $$r->'decision' @> '{"state":"waiting","basis":"self-agreed","with":["s99-two"]}'
    AND r->'agreement' @> '{"rule":"bot","state":"waiting","waitingFor":["workspace:s99-two"]}' AND NOT r ? 'differs'$$);
SELECT pg_temp.want('C1a which hears of it, with who is asking and never a quote', 'c',
  $$pg_temp.told('c') = 's99-two waiting' AND EXISTS (SELECT 1 FROM s99_event WHERE k = 'c'
      AND body = jsonb_build_object('id', r->>'id', 'from', 's99-one', 'topic', 'wire', 'state', 'waiting', 'decision', 'JSON on the wire', 'for', 'workspace')
      AND headers->>'by' = 'urn:ckp:participant:local-cat-s99-one_claude' AND headers->>'Nats-Msg-Id' LIKE 'claim-%')$$);
SELECT pg_temp.act('c2', 'local-cat-s99-one_codex', 's99-one', 'kernel.vote', pg_temp.v('c', 'approve'));
SELECT pg_temp.want('C2 its own agents cannot answer for the other', 'c2', $$r->'decision'->>'state' = 'waiting'$$);
SELECT pg_temp.act('c3', 'local-dan-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('c', 'approve'));
SELECT pg_temp.want('C3 nor can a stranger working in the same repo', 'c3', $$r->'decision'->>'state' = 'waiting' AND r->'agreement'->'waitingFor' = '["workspace:s99-two"]'$$);
SELECT pg_temp.act('c4', 'local-cat-s99-two_claude', 's99-two', 'authority.mine', '{}');
SELECT pg_temp.want('C4 a new chat there starts with it', 'c4',
  $$r->'memory'->'concerns' = jsonb_build_array(jsonb_build_object('kind', 'waits-for-you', 'from', 's99-one', 'id', pg_temp.id('c'),
      'topic', 'wire', 'decision', 'JSON on the wire', 'reason', 'because of wire'))
    AND r->'memory' @> '{"waiting":1,"settled":0,"needsYou":[],"topics":[],"moreConcerns":0}'$$);
SELECT pg_temp.act('c5', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('c', 'reject'));
SELECT pg_temp.want('C5 a no needs its reason', 'c5', $$r->>'error' = 'reason_required' AND r->>'hint' LIKE '%`reason`%'$$);
SELECT pg_temp.act('c6', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('c', 'reject', 'we send binary'));
SELECT pg_temp.want('C6 and stops it, for that workspace or the person to change', 'c6',
  $$r->'decision'->>'state' = 'waiting' AND r->'agreement' @> '{"state":"contested","waitingFor":["workspace:s99-two","person"]}'
    AND r->'agreement'->'rejectedBy'->0 @> '{"voice":"kernel:s99-two","reason":"we send binary"}'
    AND pg_temp.told('c6') = 's99-one waiting, s99-two waiting'
    AND (SELECT bool_and(body->'vote' = '{"by":"s99-two","value":"reject","reason":"we send binary"}') FROM s99_event WHERE k = 'c6')$$);
SELECT pg_temp.act('c7', 'local-cat-s99-one_codex', 's99-one', 'authority.mine', '{}');
SELECT pg_temp.want('C7 the proposer reads who and why, and the person is not asked', 'c7',
  $$r->'memory'->'concerns' = jsonb_build_array(jsonb_build_object('kind', 'contested', 'id', pg_temp.id('c'), 'topic', 'wire',
      'decision', 'JSON on the wire', 'by', '["s99-two"]'::jsonb, 'reason', 'we send binary')) AND r->'memory'->'needsYou' = '[]'$$);
SELECT pg_temp.act('c8', 'local-cat-s99-two_claude', 's99-two', 'authority.mine', '{}');
SELECT pg_temp.want('C8 it no longer waits for the one that answered', 'c8', $$r->'memory'->'concerns' = '[]'$$);
SELECT pg_temp.act('c9', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('c', 'approve', 'JSON it is, we measured'));
SELECT pg_temp.want('C9 changing its mind settles it, as agents agreeing', 'c9',
  $$r->'decision' @> '{"state":"settled","basis":"self-agreed","from":"s99-one"}' AND pg_temp.told('c9') = 's99-one settled, s99-two settled'$$);
SELECT pg_temp.act('c9a', 'local-cat-s99-one_claude', 's99-one', 'decision.recall', jsonb_build_object('id', pg_temp.id('c')));
SELECT pg_temp.want('C9a a yes keeps its reason, and one without has none', 'c9a',
  $$r->'agreement'->'approvedBy' @> '[{"voice":"kernel:s99-two","reason":"JSON it is, we measured"}]'
    AND NOT jsonb_path_exists(r, '$.agreement.approvedBy[*] ? (@.voice == "kernel:s99-one").reason')$$);
SELECT pg_temp.act('c10', 'local-cat-s99-two_claude', 's99-two', 'decision.recall', '{}');
SELECT pg_temp.want('C10 and it is among the decisions of both', 'c10',
  $$r->'counts' = '{"settled":1,"waiting":0}' AND r->'decisions'->0 @> '{"topic":"wire","from":"s99-one","with":["s99-two"]}'$$);
SELECT pg_temp.act('c10b', 'local-cat-s99-two_claude', 's99-two', 'authority.mine', '{}');
SELECT pg_temp.want('C10a the start of a chat says the same', 'c10b',
  $$r->'memory' @> '{"settled":1,"waiting":0,"topics":["wire"],"moreTopics":0}' AND r->'memory'->'latest'->0 @> '{"from":"s99-one"}'$$);
SELECT pg_temp.act('c11', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('wire', 'CBOR on the wire'));
SELECT pg_temp.want('C11 it covers the topic there', 'c11', $$r->>'error' = 'topic_decided' AND r->'current'->>'id' = pg_temp.id('c')$$);
SELECT pg_temp.act('c12', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('wire', 'JSON on the wire'));
SELECT pg_temp.want('C12 the same words there are no conflict', 'c12', $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('c')$$);
SELECT pg_temp.act('c13', 'local-cat-s99-two_claude', 's99-two', 'instance.retire', jsonb_build_object('id', pg_temp.id('c'), 'reason', 'no more'));
SELECT pg_temp.want('C13 a named workspace cannot withdraw it alone', 'c13', $$r->>'error' = 'governed_record' AND pg_temp.now_('c') = 'settled/self-agreed'$$);

SELECT pg_temp.act('rep', 'local-cat-s99-two_claude', 's99-two', 'decision.record',
  pg_temp.d('wire', 'CBOR on the wire') || jsonb_build_object('replaces', pg_temp.id('c')));
SELECT pg_temp.want('C14 it proposes another one, which waits for the rest of the circle', 'rep',
  $$r->'decision' @> '{"state":"waiting","with":["s99-one"]}' AND r->'agreement'->'waitingFor' = '["workspace:s99-one"]'
    AND pg_temp.now_('c') = 'settled/self-agreed' AND pg_temp.told('rep') = 's99-one waiting' AND NOT r ? 'differs'$$);
SELECT pg_temp.act('c15', 'local-cat-s99-one_codex', 's99-one', 'kernel.vote', pg_temp.v('rep', 'approve'));
SELECT pg_temp.want('C15 their yes replaces the old one', 'c15',
  $$r->'decision'->>'state' = 'settled' AND pg_temp.now_('c') = 'replaced/self-agreed'
    AND pg_temp.told('c15') = 's99-one settled, s99-two settled'
    AND (SELECT bool_and(body->>'replaces' = pg_temp.id('c')) FROM s99_event WHERE k = 'c15')$$);

SELECT pg_temp.act('c16', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('names', 'x', '{"with":["s99-two","s99-nobody"]}'));
SELECT pg_temp.want('C16 an unknown name is refused', 'c16', $$r->>'error' = 'unknown_workspace' AND r->>'workspace' = 's99-nobody'$$);
SELECT pg_temp.act('c17', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('names', 'x', '{"with":["s99-one"]}'));
SELECT pg_temp.want('C17 and its own', 'c17', $$r->>'error' = 'unknown_workspace'$$);
SELECT pg_temp.act('c17b', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('names', 'x', '{"with":{"name":"s99-two"}}'));
SELECT pg_temp.want('C17a and anything that is not a name, instead of settling it alone', 'c17b', $$r->>'error' = 'unknown_workspace'$$);
SELECT pg_temp.act('c17c', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('alone', 'x', '{"with":[]}'));
SELECT pg_temp.want('C17b nobody named is an own decision', 'c17c', $$r->'decision'->>'state' = 'settled' AND NOT r->'decision' ? 'with'$$);
SELECT pg_temp.act('c18', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('names', 'Lower case', '{"with":["S99.Two","s99-two"]}'));
SELECT pg_temp.want('C18 a repo name written its own way is the workspace, once', 'c18', $$r->'decision'->'with' = '["s99-two"]'$$);
SELECT pg_temp.act('c19', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('names', 'Lower case'));
SELECT pg_temp.want('C19 the same words are a yes', 'c19',
  $$r->>'ok' = 'true' AND r->>'id' = pg_temp.id('c18') AND r->'decision'->>'state' = 'settled'$$);

SELECT pg_temp.act('c20', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('hosting', 'At home', '{"with":["s99-two"]}'));
SELECT pg_temp.act('c21', 'local-cat', 's99-one', 'kernel.vote', pg_temp.v('c20', 'approve'));
SELECT pg_temp.want('C20 the person speaks for each workspace that is theirs', 'c21', $$r->'decision' @> '{"state":"settled","basis":"user-confirmed"}'$$);
SELECT pg_temp.act('c22', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('budget', 'Ten', '{"with":["s99-two"]}'));
SELECT pg_temp.act('c23', 'local-cat', 's99-two', 'kernel.vote', pg_temp.v('c22', 'reject'));
SELECT pg_temp.want('C21 and their no ends it, without a reason too', 'c23', $$r->'decision'->>'state' = 'rejected' AND pg_temp.told('c23') = 's99-one rejected, s99-two rejected'$$);
SELECT pg_temp.act('c24', 'local-cat', 's99-one', 'decision.record', pg_temp.d('colour', 'Blue', '{"with":["s99-two","s99-four"]}'));
SELECT pg_temp.want('C22 but not for one that is somebody else''s', 'c24',
  $$r->'decision' @> '{"state":"waiting","basis":"user-confirmed"}' AND r->'agreement'->'waitingFor' = '["workspace:s99-four"]'$$);
SELECT pg_temp.act('c25', 'local-dan', 's99-four', 'kernel.vote', pg_temp.v('c24', 'approve'));
SELECT pg_temp.want('C23 whose person or agent answers', 'c25', $$r->'decision'->>'state' = 'settled'$$);

-- what a workspace held before gives way when it agrees
SELECT pg_temp.act('own', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('license', 'MIT'));
SELECT pg_temp.act('lic', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('license', 'Apache', '{"with":["s99-two","s99-three"]}'));
SELECT pg_temp.want('C24 asking shows who says something else', 'lic',
  $$r->'differs' = jsonb_build_array(jsonb_build_object('from', 's99-two', 'id', pg_temp.id('own'), 'topic', 'license', 'decision', 'MIT', 'state', 'settled'))$$);
SELECT pg_temp.act('c26', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('lic', 'approve'));
SELECT pg_temp.want('C25 agreed, and still open for the third', 'c26', $$r->'agreement'->'waitingFor' = '["workspace:s99-three"]' AND pg_temp.now_('own') = 'settled/self-agreed'$$);
SELECT pg_temp.act('c27', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('license', 'GPL') || jsonb_build_object('replaces', pg_temp.id('own')));
SELECT pg_temp.want('C26 one that said yes cannot settle something else meanwhile', 'c27', $$r->>'error' = 'topic_decided' AND r->'current'->>'id' = pg_temp.id('lic')$$);
SELECT pg_temp.act('c28', 'local-cat-s99-three_claude', 's99-three', 'kernel.vote', pg_temp.v('lic', 'approve'));
SELECT pg_temp.want('C27 the last yes settles it, and what the second held is replaced', 'c28',
  $$r->'decision'->>'state' = 'settled' AND pg_temp.now_('own') = 'replaced/self-agreed'$$);

SELECT pg_temp.act('said', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('region', 'Europe', '{"quote":"only europe"}'));
SELECT pg_temp.act('reg', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('region', 'Anywhere', '{"with":["s99-two"]}'));
SELECT pg_temp.act('c29', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('reg', 'approve'));
SELECT pg_temp.want('C28 agents do not replace what a user said', 'c29',
  $$r->>'error' = 'your_user_decides' AND r->'current'->>'id' = pg_temp.id('said') AND pg_temp.now_('reg') = 'waiting/self-agreed'$$);
SELECT pg_temp.act('c30', 'local-cat', 's99-two', 'kernel.vote', pg_temp.v('reg', 'approve'));
SELECT pg_temp.want('C29 the user does', 'c30', $$r->'decision'->>'state' = 'settled' AND pg_temp.now_('said') = 'replaced/user-reported'$$);

SELECT pg_temp.act('mine', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('pace', 'Small steps', '{"quote":"small steps"}'));
SELECT pg_temp.act('wide', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('pace', 'Small steps', '{"with":["s99-two"]}'));
SELECT pg_temp.want('C30 the same words with others now: who stood behind them still does', 'wide',
  $$r->'decision' @> '{"state":"waiting","basis":"user-reported","quote":"small steps","with":["s99-two"]}'
    AND r->'agreement'->'waitingFor' = '["workspace:s99-two"]' AND pg_temp.now_('mine') = 'settled/user-reported'$$);
SELECT pg_temp.act('c31', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('wide', 'approve'));
SELECT pg_temp.want('C31 and the narrow one ends when it settles', 'c31',
  $$r->'decision' @> '{"state":"settled","quoted":true}' AND pg_temp.now_('mine') = 'replaced/user-reported'$$);
SELECT pg_temp.act('c32', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('names', 'Lower case', '{"quote":"lower case, yes"}'));
SELECT pg_temp.want('C32 the user agreeing later makes it firmer, without asking the others again', 'c32',
  $$r->>'already' = 'true' AND r->>'id' = pg_temp.id('c18') AND r->'decision' @> '{"state":"settled","basis":"user-reported","quote":"lower case, yes"}'
    AND pg_temp.proved('c18')$$);

SELECT pg_temp.act('x1', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('ports', 'One port', '{"with":["s99-two"]}'));
SELECT pg_temp.act('x2', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('ports', 'Two ports', '{"with":["s99-one"]}'));
SELECT pg_temp.want('C33 an open one does not block the topic, it is shown', 'x2',
  $$r->'decision'->>'state' = 'waiting' AND r->'differs' = jsonb_build_array(jsonb_build_object('from', 's99-one', 'id', pg_temp.id('x1'),
      'topic', 'ports', 'decision', 'One port', 'state', 'waiting'))$$);
SELECT pg_temp.act('x3', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('x1', 'approve'));
SELECT pg_temp.want('C34 agreeing to one of two ends the other', 'x3', $$r->'decision'->>'state' = 'settled' AND pg_temp.now_('x2') = 'replaced/self-agreed'$$);

-- s99-two already shares this topic with s99-three, so it cannot promise it to a fourth alone
SELECT pg_temp.act('y1', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('clock', 'UTC', '{"with":["s99-three"]}'));
SELECT pg_temp.act('y2', 'local-cat-s99-three_claude', 's99-three', 'kernel.vote', pg_temp.v('y1', 'approve'));
SELECT pg_temp.act('y3', 'local-dan-s99-four_claude', 's99-four', 'decision.record', pg_temp.d('clock', 'Local time', '{"with":["s99-two"]}'));
SELECT pg_temp.act('y4', 'local-cat-s99-two_claude', 's99-two', 'kernel.vote', pg_temp.v('y3', 'approve'));
SELECT pg_temp.want('C35 what others hold to changes only with them', 'y4',
  $$r->>'error' = 'topic_decided' AND r->>'workspace' = 's99-two' AND r->'current'->>'id' = pg_temp.id('y1')$$);

SELECT pg_temp.act('z0', 'local-cat', 's99-three', 'kernel.propose_change',
  '{"about":"urn:ckp:s99-three/kernel/ck","op":"set_kernel_policy","detail":{"field":"agreement","value":"bot+human"}}');
SELECT pg_temp.act('z0b', 'local-cat-s99-three_claude', 's99-three', 'kernel.vote',
  (SELECT jsonb_build_object('about', r->>'proposal_iri', 'value', 'approve') FROM s99 WHERE k = 'z0'));
SELECT pg_temp.act('z1', 'local-cat-s99-three_claude', 's99-three', 'decision.record', pg_temp.d('spend', 'Nothing', '{"with":["s99-four"]}'));
SELECT pg_temp.want('C36 the kernel''s own rule is asked as well', 'z1', $$r->'agreement' @> '{"rule":"bot+human","waitingFor":["person","workspace:s99-four"]}'$$);
SELECT pg_temp.act('z2', 'local-dan-s99-four_claude', 's99-four', 'kernel.vote', pg_temp.v('z1', 'approve'));
SELECT pg_temp.want('C37 the other agreeing is not enough then', 'z2', $$r->'decision'->>'state' = 'waiting' AND r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('z3', 'local-cat', 's99-three', 'kernel.vote', pg_temp.v('z1', 'approve'));
SELECT pg_temp.want('C38 the person''s yes settles it', 'z3', $$r->'decision'->>'state' = 'settled'$$);

SELECT pg_temp.act('w1', 'local-cat-s99-one_claude', 's99-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('x1'), 'reason', 'no ports at all'));
SELECT pg_temp.want('C39 the one that made it withdraws it, and the other is told', 'w1',
  $$r->>'ok' = 'true' AND pg_temp.now_('x1') = 'withdrawn/self-agreed' AND pg_temp.told('w1') = 's99-two withdrawn'$$);
SELECT pg_temp.act('w2', 'local-cat-s99-one_claude', 's99-one', 'instance.create',
  '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision","label":"x","reason":"y","topic":"sneaky","basis":"self-agreed","decisionState":"settled","sharedWith":"urn:ckp:s99-four/kernel"}');
SELECT pg_temp.want('C40 nothing goes round it', 'w2', $$r->>'ok' = 'false' AND r->>'error' LIKE '%governed_record%' AND r ? 'hint'$$);

DO $$ BEGIN
  FOR n IN 1..9 LOOP
    PERFORM ckp.arrive('local-cat-s99-n'||n||'_claude', 'bot', 'local-cat', 's99-n'||n, 'x/s99-n'||n);
  END LOOP; END $$;
SELECT pg_temp.act('n9', 'local-cat-s99-one_claude', 's99-one', 'decision.record',
  pg_temp.d('crowd', 'x', '{"with":["s99-n1","s99-n2","s99-n3","s99-n4","s99-n5","s99-n6","s99-n7","s99-n8","s99-n9"]}'));
SELECT pg_temp.want('C41 at most eight', 'n9', $$r->>'error' = 'too_many_workspaces'$$);
SELECT pg_temp.act('n8', 'local-cat-s99-one_claude', 's99-one', 'decision.record',
  pg_temp.d('crowd', 'All of us', '{"with":["s99-n1","s99-n2","s99-n3","s99-n4","s99-n5","s99-n6","s99-n7","s99-n8"]}'));
SELECT pg_temp.want('C42 eight are fine', 'n8', $$jsonb_array_length(r->'agreement'->'waitingFor') = 8 AND (SELECT count(*) = 8 FROM s99_event WHERE k = 'n8')$$);

-- ── D. where two differ, and the start of a chat ──────────────────────────────
SELECT pg_temp.act('d1', 'local-cat-s99-one_claude', 's99-one', 'decision.record', pg_temp.d('tabs', 'Spaces'));
SELECT pg_temp.act('d2', 'local-cat-s99-two_claude', 's99-two', 'decision.record', pg_temp.d('tabs', 'Tabs'));
SELECT pg_temp.want('D1 recording says that a linked workspace holds something else', 'd2',
  $$r->'decision'->>'state' = 'settled' AND r->'differs'->0 @> '{"from":"s99-one","decision":"Spaces","state":"settled"}'$$);
SELECT pg_temp.act('d3', 'local-cat-s99-one_claude', 's99-one', 'authority.mine', '{}');
SELECT pg_temp.want('D2 both are told at the start', 'd3',
  $$r->'memory'->'concerns' @> jsonb_build_array(jsonb_build_object('kind', 'differs', 'topic', 'tabs',
      'here', jsonb_build_object('id', pg_temp.id('d1'), 'decision', 'Spaces', 'state', 'settled'),
      'there', jsonb_build_object('from', 's99-two', 'id', pg_temp.id('d2'), 'decision', 'Tabs', 'state', 'settled')))$$);
SELECT pg_temp.act('d4', 'local-cat-s99-two_claude', 's99-two', 'authority.mine', '{}');
SELECT pg_temp.want('D3 the other one too', 'd4',
  $$jsonb_path_exists(r->'memory'->'concerns', '$[*] ? (@.kind == "differs" && @.topic == "tabs" && @.here.decision == "Tabs" && @.there.from == "s99-one")')$$);
SELECT pg_temp.act('d5', 'local-cat-s99-n9_claude', 's99-n9', 'decision.record', pg_temp.d('tabs', 'Neither'));
SELECT pg_temp.want('D4 two that share nothing are not compared', 'd5', $$r->'decision'->>'state' = 'settled' AND NOT r ? 'differs'$$);
SELECT pg_temp.act('d6', 'local-cat-s99-n9_claude', 's99-n9', 'authority.mine', '{}');
SELECT pg_temp.want('D5 nor told', 'd6', $$r->'memory'->'concerns' = '[]' AND r->'memory'->'topics' = '["tabs"]'$$);
SELECT pg_temp.act('d7', 'local-cat-s99-one_claude', 's99-one', 'decision.record',
  pg_temp.d('tabs', 'Spaces, four', '{"with":["s99-two"]}') || jsonb_build_object('replaces', pg_temp.id('d1')));
SELECT pg_temp.act('d8', 'local-cat-s99-one_claude', 's99-one', 'authority.mine', '{}');
SELECT pg_temp.want('D6 what is being settled is no difference any more', 'd8',
  $$NOT jsonb_path_exists(r->'memory'->'concerns', '$[*] ? (@.kind == "differs" && @.here.decision == "Spaces, four")')$$);

SELECT pg_temp.act('e1', 'local-cat-s99-n1_claude', 's99-n1', 'decision.record', pg_temp.d('ask-a', 'a', '{"with":["s99-n9"]}'));
SELECT pg_temp.act('e2', 'local-cat-s99-n1_claude', 's99-n1', 'decision.record', pg_temp.d('ask-b', 'b', '{"with":["s99-n9"]}'));
SELECT pg_temp.act('e3', 'local-cat-s99-n1_claude', 's99-n1', 'decision.record', pg_temp.d('ask-c', 'c', '{"with":["s99-n9"]}'));
SELECT pg_temp.act('e4', 'local-cat-s99-n1_claude', 's99-n1', 'decision.record', pg_temp.d('ask-d', 'd', '{"with":["s99-n9"]}'));
SELECT pg_temp.act('e5', 'local-cat-s99-n9_claude', 's99-n9', 'authority.mine', '{}');
SELECT pg_temp.want('D7 three at a time, newest first, and how many more', 'e5',
  $$jsonb_array_length(r->'memory'->'concerns') = 3 AND r->'memory'->>'moreConcerns' = '1' AND r->'memory'->'concerns'->0->>'topic' = 'ask-d'$$);

DO $$ BEGIN
  PERFORM set_config('ckp.requester', 'local-cat-s99-n2_claude', true), set_config('ckp.project', 's99-n2', true);
  FOR n IN 1..62 LOOP
    PERFORM ckp._dispatch_safe('decision.record', pg_temp.d('t-'||n, 'Point '||n));
  END LOOP; END $$;
-- one transaction made them all, so say when each was made: the clock of a virtual machine may step
UPDATE ckp.instances SET ts_created = ts_created + substring(body->>'https://conceptkernel.org/ontology/v3.11/core#topic' from '^t-([0-9]+)$')::int * interval '1 ms'
 WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#producedBy' = 'urn:ckp:s99-n2/kernel/ck'
   AND body->>'https://conceptkernel.org/ontology/v3.11/core#topic' ~ '^t-[0-9]+$';
SELECT pg_temp.act('f1', 'local-cat-s99-n2_claude', 's99-n2', 'authority.mine', '{}');
SELECT pg_temp.want('D8 a chat knows the topic of what is in force, sixty at most', 'f1',
  $$jsonb_array_length(r->'memory'->'topics') = 60 AND r->'memory'->'topics'->>0 = 't-62' AND r->'memory'->>'moreTopics' = '2'$$);

-- ── E. refusals ───────────────────────────────────────────────────────────────
DO $$
DECLARE v text;
BEGIN
  SELECT string_agg(code, ', ') INTO v FROM ckp.refusal_registry g
   WHERE NULLIF(ckp._refusal_envelope(jsonb_build_object('ok', false, 'error', g.code))->>'hint', '') IS NULL;
  IF v IS NOT NULL THEN RAISE EXCEPTION 's99 FAIL (E1): no hint for %', v; END IF;
  RAISE NOTICE 's99 PASS (E1 every refusal in the registry has a hint)';
END $$;
SELECT pg_temp.act('g1', 'local-cat-s99-one_claude', 's99-one', 'instance.create',
  '{"type":"https://conceptkernel.org/ontology/v3.11/core#Goal","label":"x"}');
SELECT pg_temp.act('g2', 'local-cat-s99-one_claude', 's99-one', 'decision.recall', '{"state":"open"}');
SELECT pg_temp.want('E2 what was sent is in it, beside what is allowed', 'g2',
  $$r->>'error' = 'invalid_state' AND r->>'hint' LIKE '%settled%' AND r->>'hint' LIKE '%state: open%'$$);
SELECT pg_temp.act('g3', 'local-cat-s99-one_claude', 's99-one', 'instance.create',
  '{"type":"https://conceptkernel.org/ontology/v3.11/core#Adoption","adopts":"urn:ckp:module:none"}');
SELECT pg_temp.want('E3 the law refusing says which field and why', 'g3',
  $$r->>'ok' = 'false' AND r->>'hint' LIKE '%MinCount%' AND r->>'hint' LIKE '%intoProject%'$$);
SELECT pg_temp.act('g4', 'local-cat-s99-one_claude', 's99-one', 'instance.create', '{"type":"https://example.org/s99#Nothing","label":"x"}');
SELECT pg_temp.want('E4 an unknown type says how to get it', 'g4', $$r->>'ok' = 'false' AND r->>'hint' LIKE '%add_class%'$$);
SELECT ckp._refusal_envelope('{"ok":false,"error":"undeclared_patch_key","key":"colour","declared":["https://e.org#size","https://e.org#name"]}'::jsonb) AS e \gset
SELECT :'e'::jsonb->>'hint' LIKE '%key: colour; declared: https://e.org#size, https://e.org#name' AND :'e'::jsonb ? 'declared' AS ok \gset
\if :ok
\echo 's99 PASS (E5 the names that exist are in it, and still in their field)'
\else
\echo :e
SELECT 1/0;
\endif

-- 0.5.7: the client drops a second message with the same Ck-Seq on one subject as a repeat, so each
-- event has its own. Two claims that change in one act had the same, and one of them was never heard.
DO $$ BEGIN
  IF (SELECT count(*) FROM s99_event) < 20 OR EXISTS (
       SELECT 1 FROM s99_event GROUP BY subject, headers->>'Ck-Seq' HAVING count(*) > 1) THEN
    RAISE EXCEPTION 's99 FAIL (E6): % events, one number twice: %', (SELECT count(*) FROM s99_event),
      (SELECT string_agg(concat_ws(' ', e.k, e.subject, e.body->>'state', e.headers->>'Ck-Seq'), ', ')
         FROM s99_event e WHERE EXISTS (SELECT 1 FROM s99_event x WHERE x.subject = e.subject
           AND x.headers->>'Ck-Seq' = e.headers->>'Ck-Seq' AND x.ctid <> e.ctid));
  END IF;
  RAISE NOTICE 's99 PASS (E6 no two events for one workspace have the same number)';
END $$;

SELECT 's99 PASS: shared decisions';
