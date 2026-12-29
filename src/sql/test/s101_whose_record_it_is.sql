-- s101_whose_record_it_is.sql — A RECORD BELONGS TO THE WORKSPACE THAT MADE IT (0.5.6).
--
-- Part A: another workspace does not change a record, by any route.
-- Part B: its own workspace does, from every chat, and so does the kernel's person.
-- Part C: it stays that way when the kernel gets a new owner.
-- Part D: a type can say that everybody may update its records.
-- Part E: the latest answer is the last one given, whatever the clock said.
--
-- Same method as s97 to s100: every act goes through the function the bridge calls, one per
-- statement.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s101 (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s101 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
END $$;
CREATE FUNCTION pg_temp.id(p_k text) RETURNS text LANGUAGE sql AS $$ SELECT r->>'id' FROM s101 WHERE k = p_k $$;
-- a stored field of the record an act made, by its short name
CREATE FUNCTION pg_temp.f(p_k text, p_name text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(i.body->>('https://conceptkernel.org/ontology/v3.11/core#'||p_name), i.body->>p_name,
                  i.body->>(regexp_replace(i.body->>'type', '[^/#]*$', '')||p_name))
    FROM ckp.instances i WHERE i.id = ckp._resolve_id(pg_temp.id(p_k)) $$;
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s101 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's101 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's101 PASS (%)', p_step;
END $$;
-- who the last event about the record of an act names
CREATE FUNCTION pg_temp.told(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT o.headers->>'by' FROM ckp.outbox o JOIN ckp.ledger l ON l.seq = o.ledger_seq
   WHERE l.instance_id = ckp._resolve_id(pg_temp.id(p_k)) ORDER BY l.seq DESC LIMIT 1 $$;
CREATE FUNCTION pg_temp.up(p_k text, p_title text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('id', pg_temp.id(p_k), 'patch', jsonb_build_object('title', p_title)) $$;

-- eva has the workspaces one and two, max has the workspace far
INSERT INTO s101 SELECT 'eva', ckp.arrive('local-eva', 'human', NULL, NULL, NULL);
INSERT INTO s101 SELECT 'max', ckp.arrive('local-max', 'human', NULL, NULL, NULL);
INSERT INTO s101 SELECT 'one', ckp.arrive('local-eva-s101-one_claude', 'bot', 'local-eva', 's101-one', 'x/s101-one');
INSERT INTO s101 SELECT 'two', ckp.arrive('local-eva-s101-two_claude', 'bot', 'local-eva', 's101-two', 'x/s101-two');
INSERT INTO s101 SELECT 'far', ckp.arrive('local-max-s101-far_claude', 'bot', 'local-max', 's101-far', 'x/s101-far');
SELECT pg_temp.act('type', 'local-eva-s101-one_claude', 's101-one', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-one/type/Note","closed":true,"properties":[{"path":"urn:ckp:s101-one/type/title","datatype":"http://www.w3.org/2001/XMLSchema#string"}]}}');
SELECT pg_temp.act('note', 'local-eva-s101-one_claude', 's101-one', 'instance.create', '{"type":"urn:ckp:s101-one/type/Note","title":"first"}');
SELECT pg_temp.want('0 there is a record to talk about', 'note', $$r->>'ok' = 'true' AND pg_temp.f('note', 'title') = 'first'$$);

-- ── A. another workspace ──────────────────────────────────────────────────────
SELECT pg_temp.act('a1', 'local-max-s101-far_claude', 's101-far', 'instance.update', pg_temp.up('note', 'taken'));
SELECT pg_temp.want('A1 another workspace may not update it, and hears whose it is', 'a1',
  $$r->>'error' = 'not_your_record' AND r->>'kernel' = 's101-one' AND r->>'sqlstate' = '42501' AND r->>'hint' LIKE '%s101-one%'$$);
SELECT pg_temp.act('a2', 'local-max-s101-far_claude', 's101-one', 'instance.update', pg_temp.up('note', 'taken'));
SELECT pg_temp.want('A2 not by speaking to that kernel either', 'a2', $$r->>'error' = 'not_your_record'$$);
SELECT pg_temp.act('a3', 'local-max-s101-far_claude', 's101-far', 'instance.retire',
  jsonb_build_object('id', pg_temp.id('note'), 'reason', 'gone'));
SELECT pg_temp.want('A3 nor retire it', 'a3', $$r->>'error' = 'not_your_record'$$);
SELECT pg_temp.act('a4', 'local-max-s101-far_claude', 's101-far', 'instance.transition',
  jsonb_build_object('id', (SELECT id FROM ckp.instances WHERE id = ckp._resolve_id(pg_temp.id('note'))), 'to_state', 'done'));
SELECT pg_temp.want('A4 nor move its state', 'a4', $$r->>'error' = 'not_your_record'$$);
SELECT pg_temp.act('a5', 'local-eva-s101-two_claude', 's101-two', 'instance.update', pg_temp.up('note', 'taken'));
SELECT pg_temp.want('A5 another workspace of the same person is another workspace', 'a5', $$r->>'error' = 'not_your_record'$$);
SELECT pg_temp.act('a6', 'local-max', 's101-one', 'instance.update', pg_temp.up('note', 'taken'));
SELECT pg_temp.want('A6 another person is not the kernel''s person', 'a6', $$r->>'error' = 'not_your_record'$$);
DO $$
BEGIN
  PERFORM set_config('ckp.requester', 'local-max-s101-far_claude', true), set_config('ckp.project', 's101-far', true);
  PERFORM ckp.seal(id, body || '{"urn:ckp:s101-one/type/title":"taken"}') FROM ckp.instances WHERE id = ckp._resolve_id(pg_temp.id('note'));
  RAISE EXCEPTION 's101 FAIL (A7): the seal itself let another workspace write over the record';
EXCEPTION WHEN insufficient_privilege THEN
  IF SQLERRM NOT LIKE '%not_your_record%' THEN RAISE; END IF;
  RAISE NOTICE 's101 PASS (A7 the seal refuses it whatever the route)';
END $$;
SELECT pg_temp.want('A8 after all that the record is as it was', 'note',
  $$pg_temp.f('note', 'title') = 'first' AND pg_temp.f('note', 'retiredAtEpoch') IS NULL AND pg_temp.f('note', 'changedBy') IS NULL
    AND pg_temp.f('note', 'createdBy') = 'urn:ckp:participant:local-eva-s101-one'$$);

-- ── B. its own workspace, and the person ──────────────────────────────────────
SELECT pg_temp.act('b1', 'local-eva-s101-one_codex', 's101-one', 'instance.update', pg_temp.up('note', 'second'));
SELECT pg_temp.want('B1 another chat of the workspace may, and the record names the chat that made it', 'b1',
  $$r->>'ok' = 'true' AND pg_temp.f('note', 'title') = 'second' AND pg_temp.f('note', 'changedBy') IS NULL AND pg_temp.f('note', 'session') = 'claude'$$);
SELECT pg_temp.want('B1b the event names the chat that wrote, so the other chat hears of it', 'b1',
  $$pg_temp.told('note') = 'urn:ckp:participant:local-eva-s101-one_codex'$$);
SELECT pg_temp.act('b2', 'local-eva', 's101-one', 'instance.update', pg_temp.up('note', 'third'));
SELECT pg_temp.want('B2 so may the kernel''s person, who does not become its creator', 'b2',
  $$r->>'ok' = 'true' AND pg_temp.f('note', 'title') = 'third' AND pg_temp.f('note', 'changedBy') = 'urn:ckp:participant:local-eva'
    AND pg_temp.f('note', 'createdBy') = 'urn:ckp:participant:local-eva-s101-one'
    AND ckp.verify(ckp._resolve_id(pg_temp.id('note')))$$);
SELECT pg_temp.want('B2b and the event names the person', 'b2', $$pg_temp.told('note') = 'urn:ckp:participant:local-eva'$$);
SELECT pg_temp.act('b3', 'local-eva-s101-one_claude', 's101-one', 'instance.create', jsonb_build_object(
  'type', 'urn:ckp:s101-one/type/Note', 'title', 'forged', 'https://conceptkernel.org/ontology/v3.11/core#changedBy', 'urn:ckp:participant:local-max'));
SELECT pg_temp.want('B3 nobody can say themselves who changed a record', 'b3', $$r->>'ok' = 'true' AND pg_temp.f('b3', 'changedBy') IS NULL$$);
SELECT pg_temp.act('b6', 'local-eva', 's101-one', 'instance.retire', jsonb_build_object('id', pg_temp.id('note'), 'reason', 'done'));
SELECT pg_temp.want('B4 a retired record keeps its creator and says who retired it', 'b6',
  $$r->>'ok' = 'true' AND pg_temp.f('note', 'retiredAtEpoch') IS NOT NULL AND pg_temp.f('note', 'changedBy') = 'urn:ckp:participant:local-eva'
    AND pg_temp.f('note', 'createdBy') = 'urn:ckp:participant:local-eva-s101-one'$$);

-- ── C. a kernel handed to a new owner ─────────────────────────────────────────
-- as on a realm door: the bot has its own login, and the token names no person
INSERT INTO s101 SELECT 'realm', ckp.arrive('s101-bot', 'bot', NULL, 's101-old', 'x/s101-old');
SELECT pg_temp.act('ctype', 's101-bot', 's101-old', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-old/type/Note","properties":[{"path":"urn:ckp:s101-old/type/title"}]}}');
SELECT pg_temp.act('cnote', 's101-bot', 's101-old', 'instance.create', '{"type":"urn:ckp:s101-old/type/Note","title":"by the bot"}');
SELECT pg_temp.act('chand', 's101-bot', 's101-old', 'kernel.propose_change',
  '{"op":"set_kernel_policy","detail":{"field":"owner","value":"urn:ckp:participant:local-eva"}}');
SELECT pg_temp.want('C1 the kernel is handed on', 'chand', $$r->>'ok' = 'true' AND ckp._kernel_owner('s101-old') = 'urn:ckp:participant:local-eva'$$);
INSERT INTO s101 SELECT 'old2', ckp.arrive('local-eva-s101-old_claude', 'bot', 'local-eva', 's101-old', 'x/s101-old');
SELECT pg_temp.act('c2', 'local-eva-s101-old_claude', 's101-old', 'instance.update', pg_temp.up('cnote', 'by the new login'));
SELECT pg_temp.want('C2 the workspace signs differently now and still changes its older records', 'c2',
  $$r->>'ok' = 'true' AND pg_temp.f('cnote', 'title') = 'by the new login' AND pg_temp.f('cnote', 'createdBy') = 'urn:ckp:participant:s101-bot'
    AND pg_temp.f('cnote', 'changedBy') = 'urn:ckp:participant:local-eva-s101-old'$$);
SELECT pg_temp.act('c3', 's101-bot', 's101-old', 'instance.update', pg_temp.up('cnote', 'by the old login'));
SELECT pg_temp.want('C3 its older login still speaks for the workspace', 'c3', $$r->>'ok' = 'true' AND pg_temp.f('cnote', 'changedBy') IS NULL$$);
SELECT pg_temp.act('c4', 'local-max-s101-far_claude', 's101-old', 'instance.update', pg_temp.up('cnote', 'taken'));
SELECT pg_temp.want('C4 a stranger does not', 'c4', $$r->>'error' = 'not_your_record' AND r->>'kernel' = 's101-old'$$);

-- ── D. a type everybody may update ────────────────────────────────────────────
SELECT pg_temp.act('dtype', 'local-eva-s101-one_claude', 's101-one', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-one/type/Board","closed":true,"shared":true,"properties":[{"path":"urn:ckp:s101-one/type/title","datatype":"http://www.w3.org/2001/XMLSchema#string"}]}}');
SELECT pg_temp.act('board', 'local-eva-s101-one_claude', 's101-one', 'instance.create', '{"type":"urn:ckp:s101-one/type/Board","title":"plan"}');
SELECT pg_temp.want('D0a a type is declared as shared', 'dtype', $$r->>'ok' = 'true' AND r->>'state' = 'applied'$$);
SELECT pg_temp.want('D0b and takes records', 'board', $$r->>'ok' = 'true'$$);
SELECT pg_temp.act('d1', 'local-max-s101-far_claude', 's101-far', 'instance.update', pg_temp.up('board', 'plan b'));
SELECT pg_temp.want('D1 every workspace updates a shared one', 'd1',
  $$r->>'ok' = 'true' AND pg_temp.f('board', 'title') = 'plan b' AND pg_temp.f('board', 'changedBy') = 'urn:ckp:participant:local-max-s101-far'$$);
SELECT pg_temp.want('D2 it keeps its creator and its kernel', 'd1',
  $$pg_temp.f('board', 'createdBy') = 'urn:ckp:participant:local-eva-s101-one' AND pg_temp.f('board', 'producedBy') = 'urn:ckp:s101-one/kernel/ck'
    AND ckp.verify(ckp._resolve_id(pg_temp.id('board')))$$);
SELECT pg_temp.want('D2b the event names who changed it', 'd1', $$pg_temp.told('board') = 'urn:ckp:participant:local-max-s101-far_claude'$$);
SELECT pg_temp.act('d3', 'local-max-s101-far_claude', 's101-far', 'instance.update',
  jsonb_build_object('id', pg_temp.id('board'), 'patch', '{"colour":"red"}'::jsonb));
SELECT pg_temp.want('D3 the shapes of its own kernel judge the update', 'd3', $$r->>'error' = 'undeclared_patch_key'$$);
SELECT pg_temp.act('d4', 'local-eva-s101-one_claude', 's101-one', 'instance.update', pg_temp.up('board', 'plan c'));
SELECT pg_temp.want('D4 the creator writes again, and is the last to have written', 'd4', $$r->>'ok' = 'true' AND pg_temp.f('board', 'changedBy') IS NULL$$);
SELECT pg_temp.act('d5', 'local-eva-s101-one_claude', 's101-one', 'instance.create', '{"type":"urn:ckp:s101-one/type/Note","title":"mine"}');
SELECT pg_temp.act('d6', 'local-eva-s101-one_claude', 's101-one', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-one/type/Note","shared":true}}');
SELECT pg_temp.act('d7', 'local-max-s101-far_claude', 's101-far', 'instance.update', pg_temp.up('d5', 'ours'));
SELECT pg_temp.want('D5 a type that exists can be opened later', 'd7', $$r->>'ok' = 'true' AND pg_temp.f('d5', 'title') = 'ours'$$);
SELECT pg_temp.act('d8', 'local-max-s101-far_claude', 's101-far', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-one/type/Pen","shared":true}}');
SELECT pg_temp.want('D6 not by somebody else', 'd8', $$r->>'error' = 'type_declared_elsewhere'$$);
SELECT pg_temp.act('d9', 'local-eva-s101-one_claude', 's101-one', 'kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s101-one/type/Pen","shared":"no"}}');
SELECT pg_temp.want('D7 only true is understood', 'd9', $$r->>'ok' = 'false' AND r::text LIKE '%shared can only be true%'$$);

-- ── E. what came first ────────────────────────────────────────────────────────
SELECT pg_temp.act('e1', 'local-eva-s101-one_claude', 's101-one', 'decision.record',
  '{"topic":"wood","decision":"Use oak","reason":"r","with":["s101-far"]}');
CREATE FUNCTION pg_temp.v(p_value text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', pg_temp.id('e1'), 'value', p_value, 'reason', 'said '||p_value) $$;
SELECT pg_temp.act('e2', 'local-max-s101-far_claude', 's101-far', 'kernel.vote', pg_temp.v('reject'));
SELECT pg_temp.want('E1 a no holds it', 'e2', $$ckp._agreement(pg_temp.id('e1'))->>'state' = 'contested'$$);
-- the clock was ahead when the no was written
UPDATE ckp.instances SET ts_created = ts_created + interval '1 hour'
 WHERE body->>'type' LIKE '%#Vote' AND body->>'https://conceptkernel.org/ontology/v3.11/core#about' = pg_temp.id('e1');
SELECT pg_temp.act('e3', 'local-max-s101-far_claude', 's101-far', 'kernel.vote', pg_temp.v('approve'));
SELECT pg_temp.want('E2 the later yes counts, although its time is earlier', 'e3', $$ckp._agreement(pg_temp.id('e1'))->>'state' = 'settled'$$);
SELECT pg_temp.act('e4', 'local-eva-s101-one_claude', 's101-one', 'decision.record', '{"topic":"glue","decision":"No glue","reason":"r"}');
UPDATE ckp.instances SET ts_created = ts_created - interval '1 hour' WHERE body->>'@id' = pg_temp.id('e4');
SELECT pg_temp.act('e5', 'local-eva-s101-one_claude', 's101-one', 'decision.recall', '{}');
SELECT pg_temp.want('E3 the newest decision comes first, although its time is earlier', 'e5', $$r->'decisions'->0->>'topic' = 'glue'$$);
SELECT pg_temp.act('e6', 'local-eva-s101-one_claude', 's101-one', 'authority.mine', '{}');
SELECT pg_temp.want('E4 also in what a new chat reads', 'e6', $$r->'memory'->'latest'->0->>'topic' = 'glue'$$);
\echo s101_whose_record_it_is: PASS
