-- s123 — graphs of the code are kept in a database beside the door, and loaded and asked through the door.
--
-- Part A: what the door checks before it hands a call on. Part B: the other database, as its worker runs it. What goes
-- between the two needs a broker, and tests/door/check.mjs has that.
\set ON_ERROR_STOP on
\set QUIET 1
SET client_min_messages = notice;

CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.want(p_what text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v boolean; v_r jsonb; BEGIN
  SELECT r INTO v_r FROM res WHERE k = p_k; EXECUTE 'SELECT '||p_cond INTO v USING v_r;
  IF v IS TRUE THEN RAISE NOTICE 's123 PASS (%)', p_what; ELSE RAISE EXCEPTION 's123 FAIL (%): %', p_what, v_r; END IF; END $$;
-- "ann-s123-one_a" is chat a of workspace one of ann, "ann" the person
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_verb text, p_payload jsonb DEFAULT '{}', p_kernel text DEFAULT 's123-one') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', ckp._identity('local-'||p_who), true), set_config('ckp.connection', 'local-'||p_who, true), set_config('ckp.on_behalf_of', '', true), set_config('ckp.project', p_kernel, true);
  INSERT INTO res VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload)) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
END $$;
SELECT ckp.arrive('local-ann', 'human', NULL, NULL, NULL), ckp.arrive('local-eve', 'human', NULL, NULL, NULL) \g /dev/null
SELECT ckp.arrive('local-ann-s123-one_a', 'bot', 'local-ann', 's123-one', 'x/s123-one'), ckp.arrive('local-eve-s123-far_e', 'bot', 'local-eve', 's123-far', 'x/s123-far') \g /dev/null

-- ── A. the door ───────────────────────────────────────────────────────────────
SELECT pg_temp.act('a1', 'ann-s123-one_a', 'code.graphs'), pg_temp.act('a2', 'ann-s123-one_a', 'authority.mine') \g /dev/null
SELECT pg_temp.want('A1 a door without that database says so at once', 'a1', $$$1 @> '{"ok":false,"refused":true,"error":"code_closed","sqlstate":"0A000"}'$$);
SELECT pg_temp.want('A2 and a client is told of no such verb', 'a2', $$NOT $1->'accepts' ?| ARRAY['code.load', 'code.query', 'code.graphs', 'code.drop']$$);
BEGIN;
-- this database plays the other one: only its name and the lock of its worker matter here
CREATE OR REPLACE FUNCTION ckp._code_database() RETURNS text LANGUAGE sql STABLE SET search_path TO 'ckp', 'public', 'pg_temp' AS 'SELECT current_database()::text';
SELECT pg_temp.act('a3', 'ann-s123-one_a', 'code.graphs'), pg_temp.act('a4', 'ann-s123-one_a', 'authority.mine') \g /dev/null
SELECT pg_temp.want('A3 when nobody listens there, it does not keep the caller waiting', 'a3', $$$1 @> '{"ok":false,"refused":true,"error":"code_away","sqlstate":"57P03"}'$$);
SELECT pg_temp.want('A4 a client can see that the door takes it', 'a4', $$$1->'accepts' @> '{"code.load":["graph","text","done"],"code.query":["query","limit"],"code.graphs":[],"code.drop":["graph"]}'$$);
SELECT pg_advisory_lock_shared(1668244581) \g /dev/null
SELECT pg_temp.act('a5', 'ann-s123-one_a', 'code.graphs'), pg_temp.act('a6', 'ann', 'code.query', '{"query":"ASK {}"}') \g /dev/null
SELECT pg_temp.want('A5 a call of the workspace is handed on with who it is from', 'a5', $$$1 @> '{"ok":true,"handOn":{"workspace":"s123-one","by":"urn:ckp:participant:local-ann-s123-one_a"}}'$$);
SELECT pg_temp.want('A6 and one of its person', 'a6', $$$1->'handOn'->>'by' = 'urn:ckp:participant:local-ann'$$);
SELECT pg_temp.act('a7', 'eve-s123-far_e', 'code.graphs'), pg_temp.act('a8', 'eve', 'code.drop', '{"graph":"urn:x:1"}') \g /dev/null
SELECT pg_temp.want('A7 another workspace asks through its own kernel', 'a7', $$$1->>'error' = 'not_your_workspace'$$);
SELECT pg_temp.want('A8 and another person too', 'a8', $$$1->>'error' = 'not_your_workspace'$$);
-- what it cannot take it names
CREATE TEMP TABLE bad (n int, verb text, call jsonb, param text);
INSERT INTO bad VALUES
  (1, 'code.load', '{"graph":"urn:x:1"}', 'text'), (2, 'code.load', '{"text":""}', 'graph'), (3, 'code.load', '{"graph":"urn:ckp:x","text":""}', 'graph'),
  (4, 'code.load', '{"graph":"urn:pgrdf:graph:0","text":""}', 'graph'), (5, 'code.load', '{"graph":"urn:x:1> {} ","text":""}', 'graph'), (6, 'code.load', '{"graph":"urn:x:1","text":7}', 'text'),
  (7, 'code.load', '{"graph":"urn:x:1","done":"14"}', 'done'), (8, 'code.load', '{"graph":"urn:x:1","done":1.5}', 'done'), (9, 'code.load', '{"graph":"urn:x:1","done":true}', 'done'),
  (10, 'code.drop', '{}', 'graph'), (11, 'code.query', '{}', 'query'), (12, 'code.query', '{"query":" "}', 'query'), (13, 'code.query', '{"query":"ASK {}","limit":1001}', 'limit'),
  (14, 'code.query', '{"query":"ASK {}","limit":0}', 'limit'), (15, 'code.query', '{"query":"ASK {}","limit":null}', 'limit'), (16, 'code.load', '{"graph":["urn:x:1"],"text":""}', 'graph'),
  (17, 'code.load', jsonb_build_object('graph', 'urn:x:1', 'text', repeat('x', 786433)), 'text'), (18, 'code.load', '{"graph":"urn:x:1","text":"x","done":null}', 'done');
SELECT pg_temp.act('b'||n, 'ann-s123-one_a', verb, call) FROM bad \g /dev/null
SELECT pg_temp.want('A9 without '||param||' as it should be, '||verb||' is refused', 'b'||n, format($$$1 @> '{"ok":false,"error":"invalid_param","param":"%s"}'$$, param)) FROM bad ORDER BY n;
SELECT pg_temp.act('c1', 'ann-s123-one_a', 'code.load', jsonb_build_object('graph', 'urn:x:1', 'text', repeat('x', 786432), 'done', 14576)) \g /dev/null
SELECT pg_temp.want('A10 the largest part goes through', 'c1', $$$1 ? 'handOn'$$);
-- asking is a read: no write of anybody else holds it up
SAVEPOINT looks;
SET LOCAL transaction_read_only = on;
DO $$ BEGIN
  PERFORM set_config('ckp.requester', 'local-ann-s123-one', true), set_config('ckp.connection', 'local-ann-s123-one_a', true), set_config('ckp.project', 's123-one', true);
  IF NOT (ckp._dispatch_safe('code.query', '{"query":"ASK {}"}') ? 'handOn' AND ckp._dispatch_safe('code.graphs', '{}') ? 'handOn' AND ckp._only_looks('code.query') AND ckp._only_looks('code.graphs')
          AND NOT ckp._only_looks('code.load') AND NOT ckp._only_looks('code.drop')) THEN RAISE EXCEPTION 's123 FAIL (A11)'; END IF;
  RAISE NOTICE 's123 PASS (A11 asking writes nothing here)';
END $$;
ROLLBACK TO looks;
SELECT pg_advisory_unlock_shared(1668244581) \g /dev/null
ROLLBACK;

-- ── B. the other database ─────────────────────────────────────────────────────
SELECT current_database() AS door \gset
DROP DATABASE IF EXISTS s123_code;
CREATE DATABASE s123_code;
\c s123_code
SET client_min_messages = warning;
\i /sql/code.sql
-- its worker runs it at every start
\i /sql/code.sql
SET client_min_messages = notice;
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE FUNCTION pg_temp.want(p_what text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v boolean; v_r jsonb; BEGIN
  SELECT r INTO v_r FROM res WHERE k = p_k; EXECUTE 'SELECT '||p_cond INTO v USING v_r;
  -- as in every refusal of the door
  IF v_r->>'ok' = 'false' AND v_r->>'code' IS DISTINCT FROM v_r->>'error' THEN RAISE EXCEPTION 's123 FAIL (%, no code): %', p_what, v_r; END IF;
  IF v IS TRUE THEN RAISE NOTICE 's123 PASS (%)', p_what; ELSE RAISE EXCEPTION 's123 FAIL (%): %', p_what, v_r; END IF; END $$;
-- each in a transaction of its own, as the worker does it
CREATE PROCEDURE pg_temp.act(p_k text, p_ws text, p_verb text, p_call jsonb DEFAULT '{}', p_kind text DEFAULT NULL) LANGUAGE plpgsql AS $$
DECLARE v jsonb; BEGIN v := code.answer(p_verb, p_call, p_ws, 'by-'||p_ws, p_kind); COMMIT; INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r; COMMIT; END $$;
CREATE FUNCTION pg_temp.lines(p_from int, p_to int) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(format(E'<urn:f:%s> <urn:calls> <urn:f:%s> .\n<urn:f:%s> <urn:name> "f \\"%s\\" \\u00e9"@en .\n<urn:f:%s> <urn:line> "%s"^^<http://www.w3.org/2001/XMLSchema#integer> .\n', n, n + 1, n, n, n, n), '') FROM generate_series(p_from, p_to) n $$;
CREATE FUNCTION pg_temp.part(p_graph text, p_from int, p_to int, p_done int DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('graph', 'https://x.org/'||p_graph, 'text', pg_temp.lines(p_from, p_to), 'done', p_done)) $$;

CALL pg_temp.act('l1', 'one', 'code.load', pg_temp.part('one', 1, 100));
SELECT pg_temp.want('B1 a first part makes the graph', 'l1', $$$1 @> '{"ok":true,"added":300,"graph":{"address":"https://x.org/one","workspace":"one","statements":300,"done":false,"by":"by-one"}}'$$);
CALL pg_temp.act('l2', 'one', 'code.load', pg_temp.part('one', 1, 100));
SELECT pg_temp.want('B2 the same part again changes nothing', 'l2', $$$1 @> '{"ok":true,"added":0,"graph":{"statements":300}}'$$);
CALL pg_temp.act('l3', 'one', 'code.load', pg_temp.part('one', 150, 200, 600));
SELECT pg_temp.want('B3 with a part missing it stays open, and the reply has both numbers', 'l3', $$$1 @> '{"ok":false,"error":"not_complete","expected":600,"graph":{"statements":453,"done":false}}'$$);
CALL pg_temp.act('l4', 'one', 'code.load', pg_temp.part('one', 101, 149, 600));
SELECT pg_temp.want('B4 the missing part completes it', 'l4', $$$1 @> '{"ok":true,"added":147,"graph":{"statements":600,"done":true}}'$$);
CALL pg_temp.act('l5', 'one', 'code.load', pg_temp.part('one', 101, 149, 600));
SELECT pg_temp.want('B5 and the last part again is no harm', 'l5', $$$1 @> '{"ok":true,"added":0,"graph":{"done":true}}'$$);
CALL pg_temp.act('l6', 'one', 'code.load', pg_temp.part('one', 201, 201));
SELECT pg_temp.want('B6 a complete graph takes nothing more', 'l6', $$$1 @> '{"ok":false,"error":"graph_closed","graph":{"statements":600,"done":true}}'$$);
CALL pg_temp.act('l7', 'one', 'code.load', '{"graph":"https://x.org/one","done":7}');
SELECT pg_temp.want('B7 nor another number', 'l7', $$$1 @> '{"ok":false,"error":"not_complete","expected":7,"graph":{"statements":600,"done":true}}'$$);
CALL pg_temp.act('l8', 'two', 'code.load', pg_temp.part('one', 1, 1));
CALL pg_temp.act('l9', 'two', 'code.drop', '{"graph":"https://x.org/one"}');
SELECT pg_temp.want('B8 another workspace neither adds to it nor drops it', k, $$$1 @> '{"ok":false,"error":"not_your_graph","graph":{"workspace":"one"}}'$$) FROM res WHERE k IN ('l8', 'l9');
-- f:201 was first met in l6, which was undone
CALL pg_temp.act('l10', 'two', 'code.load', pg_temp.part('two', 199, 203, 15));
CALL pg_temp.act('q1', 'two', 'code.query', '{"query":"SELECT ?n ?c WHERE { GRAPH <https://x.org/two> { <urn:f:201> <urn:name> ?n ; <urn:calls> ?c } }"}');
SELECT pg_temp.want('B9 a word first met in a load that was undone is found later', 'q1', $$$1 @> '{"ok":true,"more":false,"rows":[{"n":"f \"201\" é","c":"urn:f:202"}]}'$$);

CREATE TEMP TABLE bad (n int, line text);
INSERT INTO bad VALUES (1, '_:n <urn:b> <urn:c> .'), (2, '<urn:a> <urn:b> _:n .'), (3, '@prefix x: <urn:x> .'), (4, '<urn:a> <urn:b> "cut'), (5, '<urn:a> <urn:b> "x" . <urn:a> <urn:b> "y" .'),
  (6, '<urn:a> a <urn:c> .'), (7, '<urn:a> <urn:b> <urn:c> <urn:g> .'), (8, '<urn:a> <urn:b> "x"@ .'), (9, '<a> <urn:b> "x"^^xsd:string .');
CREATE FUNCTION pg_temp.with_bad(p_n int) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('graph', 'https://x.org/bad', 'text', concat_ws(E'\n', '<urn:a> <urn:b> "ok" .', line, '<urn:a> <urn:b> "ok too" .')) FROM bad WHERE n = p_n $$;
CALL pg_temp.act('x1', 'one', 'code.load', pg_temp.with_bad(1));
CALL pg_temp.act('x2', 'one', 'code.load', pg_temp.with_bad(2));
CALL pg_temp.act('x3', 'one', 'code.load', pg_temp.with_bad(3));
CALL pg_temp.act('x4', 'one', 'code.load', pg_temp.with_bad(4));
CALL pg_temp.act('x5', 'one', 'code.load', pg_temp.with_bad(5));
CALL pg_temp.act('x6', 'one', 'code.load', pg_temp.with_bad(6));
CALL pg_temp.act('x7', 'one', 'code.load', pg_temp.with_bad(7));
CALL pg_temp.act('x8', 'one', 'code.load', pg_temp.with_bad(8));
CALL pg_temp.act('x9', 'one', 'code.load', pg_temp.with_bad(9));
SELECT pg_temp.want('B10 a line that is not N-Triples is named, and nothing of the part is loaded: '||line, 'x'||n, $$$1 @> '{"ok":false,"error":"invalid_line","line":2}' AND NOT EXISTS (SELECT 1 FROM code.graphs WHERE address = 'https://x.org/bad')
  AND NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_graphs WHERE iri = 'https://x.org/bad')$$) FROM bad ORDER BY n;

CALL pg_temp.act('q2', 'one', 'code.query', '{"query":"SELECT ?s WHERE { GRAPH <https://x.org/one> { ?s <urn:line> ?l } } ORDER BY ?l","limit":3}');
SELECT pg_temp.want('B11 rows that were cut off are not hidden', 'q2', $$$1->'more' = 'true' AND jsonb_array_length($1->'rows') = 3$$);
CALL pg_temp.act('q3', 'one', 'code.query', '{"query":"SELECT ?s WHERE { GRAPH <https://x.org/one> { ?s <urn:line> ?l } }","limit":200}');
SELECT pg_temp.want('B12 and when all are there it says so', 'q3', $$$1->'more' = 'false' AND jsonb_array_length($1->'rows') = 200$$);
CALL pg_temp.act('q4', 'one', 'code.query', '{"query":"ASK { GRAPH <https://x.org/one> { <urn:f:1> <urn:calls> ?o } }"}', 'ASK');
CALL pg_temp.act('q5', 'one', 'code.query', '{"query":"ASK { GRAPH <https://x.org/one> { <urn:f:1> <urn:hates> ?o } }"}', 'ASK');
SELECT pg_temp.want('B13 yes is true and no is false', 'q4', $$$1 @> '{"ok":true,"answer":true}' AND (SELECT r FROM res WHERE k = 'q5') @> '{"ok":true,"answer":false}'$$);
CREATE FUNCTION pg_temp.wide(p_from int, p_to int) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('graph', 'https://x.org/wide', 'text', string_agg(format('<urn:w:%s> <urn:says> "%s" .', n, repeat('x', 200000)), E'\n')) FROM generate_series(p_from, p_to) n $$;
CALL pg_temp.act('l11', 'one', 'code.load', pg_temp.wide(1, 3));
CALL pg_temp.act('l12', 'one', 'code.load', pg_temp.wide(4, 6));
CALL pg_temp.act('q6', 'one', 'code.query', '{"query":"SELECT ?s ?t WHERE { GRAPH <https://x.org/wide> { ?s <urn:says> ?t } }"}');
SELECT pg_temp.want('B14 what one message may hold ends the rows too', 'q6', $$$1->'more' = 'true' AND jsonb_array_length($1->'rows') = 4$$);
CALL pg_temp.act('q7', 'one', 'code.query', '{"query":"INSERT DATA { GRAPH <https://x.org/one> { <urn:a> <urn:b> <urn:c> } }"}');
CALL pg_temp.act('q8', 'one', 'code.query', '{"query":"SELECT ?s WHERE {"}');
SELECT pg_temp.want('B15 a question changes nothing, whatever it is', 'q7', $$$1->>'ok' = 'false' AND (SELECT r->>'ok' FROM res WHERE k = 'q8') = 'false'
  AND (SELECT g.statements = pgrdf.count_quads(g.graph_id) FROM code.graphs g WHERE g.address = 'https://x.org/one')$$);
SELECT pg_temp.want('B16 it runs as somebody who may only read', 'q7', $$(SELECT pg_get_userbyid(p.proowner) = 'ck_code_reader' AND p.prosecdef FROM pg_proc p WHERE p.oid = 'code.ask(text,int)'::regprocedure)
  AND NOT (SELECT rolsuper OR rolcanlogin OR rolcreaterole FROM pg_roles WHERE rolname = 'ck_code_reader') AND NOT has_table_privilege('ck_code_reader', 'pgrdf._pgrdf_quads', 'INSERT, UPDATE, DELETE, TRUNCATE')
  AND NOT has_schema_privilege('ck_code_reader', 'pgrdf', 'CREATE')$$);
-- pgRDF follows 64 steps and then only warns, which nobody sees here
CALL pg_temp.act('q10', 'one', 'code.query', '{"query":"SELECT ?x WHERE { GRAPH <https://x.org/one> { <urn:f:1> <urn:calls>+ ?x } }"}');
SELECT pg_temp.want('B16a a long chain is followed to its end', 'q10', $$$1->'more' = 'false' AND jsonb_array_length($1->'rows') = 200$$);
CALL pg_temp.act('l15', 'one', 'code.load', pg_temp.part('long', 1, 1100));
CALL pg_temp.act('q11', 'one', 'code.query', '{"query":"SELECT ?x WHERE { GRAPH <https://x.org/long> { <urn:f:1> <urn:calls>+ ?x } }"}');
SELECT pg_temp.want('B16b or refused where the engine does not reach it', 'q11', $$$1 @> '{"ok":false,"refused":true,"error":"question_too_large","sqlstate":"54000"}' AND NOT $1 ? 'rows'$$);
CALL pg_temp.act('d3', 'one', 'code.drop', '{"graph":"https://x.org/long"}');
CALL pg_temp.act('q12', 'one', 'code.query', '{"query":"SELECT ?s ?n WHERE { GRAPH <https://x.org/one> { ?s <urn:calls> ?o . { ?s <urn:name> ?n } UNION { ?s <urn:line> ?n } } }"}');
SELECT pg_temp.want('B16c what the engine cannot answer is refused, and not as a missing command', 'q12', $$$1 @> '{"ok":false,"refused":true,"error":"unsupported_question","sqlstate":"22023"}' AND $1->>'hint' LIKE '%The engine says: _%'$$);
-- what two builds differ in, which is what the graphs of a wave are for. `two` has f:199 to f:203, `one` f:1 to f:200
CALL pg_temp.act('q13', 'one', 'code.query', '{"query":"SELECT ?s ?p ?o WHERE { GRAPH <https://x.org/two> { ?s ?p ?o } MINUS { GRAPH <https://x.org/one> { ?s ?p ?o } } }"}');
SELECT pg_temp.want('B16d what one graph has and another has not is one question', 'q13', $$jsonb_array_length($1->'rows') = 9 AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements($1->'rows') x WHERE x->>'s' NOT IN ('urn:f:201', 'urn:f:202', 'urn:f:203'))$$);
CALL pg_temp.act('q14', 'one', 'code.query', '{"query":"SELECT ?s WHERE { GRAPH <https://x.org/two> { ?s ?p ?o } FILTER NOT EXISTS { GRAPH <https://x.org/one> { ?s ?p ?o } } }"}');
SELECT pg_temp.want('B16e and the form the engine does not know says how', 'q14', $$$1->>'error' = 'unsupported_question' AND $1->>'hint' LIKE '%MINUS { GRAPH%'$$);
-- what the time limit does. The worker sets it; here the session does.
SET statement_timeout = 300;
CALL pg_temp.act('t1', 'one', 'code.query', '{"query":"SELECT (count(*) AS ?n) WHERE { GRAPH <https://x.org/one> { ?a ?b ?c . ?d ?e ?f . ?g ?h ?i . ?j ?k ?l } }"}');
RESET statement_timeout;
SELECT pg_temp.want('B17 a question that takes too long ends, and says so', 't1', $$$1 @> '{"ok":false,"refused":true,"error":"took_too_long","sqlstate":"57014"}'$$);
CALL pg_temp.act('g1', 'two', 'code.graphs');
SELECT pg_temp.want('B18 everybody sees what is there, and what is not complete', 'g1', $$jsonb_path_query_array($1, '$.graphs[*].address') = '["https://x.org/wide","https://x.org/two","https://x.org/one"]' AND jsonb_path_query_array($1, '$.graphs[*].done') = '[false,true,true]'
  AND $1->'graphs'->0 ?& ARRAY['workspace','statements','by','firstAt','lastAt']$$);
CALL pg_temp.act('d1', 'one', 'code.drop', '{"graph":"https://x.org/one"}');
CALL pg_temp.act('d2', 'one', 'code.drop', '{"graph":"https://x.org/one"}');
CALL pg_temp.act('q9', 'one', 'code.query', '{"query":"ASK { GRAPH <https://x.org/one> { ?s ?p ?o } }"}', 'ASK');
SELECT pg_temp.want('B19 who loaded it drops it', 'd1', $$$1 @> '{"ok":true,"dropped":{"address":"https://x.org/one","statements":600}}' AND (SELECT r->>'error' FROM res WHERE k = 'd2') = 'no_such_graph' AND (SELECT r->'answer' FROM res WHERE k = 'q9') = 'false'$$);
CALL pg_temp.act('l13', 'one', 'code.load', pg_temp.part('one', 1, 10, 30));
SELECT pg_temp.want('B20 and may load it anew', 'l13', $$$1 @> '{"ok":true,"added":30,"graph":{"done":true}}'$$);
-- a word with two numbers: made by hand here, by a load beside the door in reality
INSERT INTO pgrdf._pgrdf_dictionary (term_type, lexical_value) SELECT d.term_type, d.lexical_value FROM pgrdf._pgrdf_dictionary d WHERE d.lexical_value = 'urn:f:5';
CALL pg_temp.act('l14', 'one', 'code.load', pg_temp.part('three', 1, 1));
SELECT pg_temp.want('B21 where a word has two numbers, nothing is loaded', 'l14', $$$1 @> '{"ok":false,"error":"word_has_two_numbers"}' AND NOT EXISTS (SELECT 1 FROM code.graphs WHERE address = 'https://x.org/three')$$);
SELECT string_agg(DISTINCT m[1], ' ') AS codes FROM pg_proc p CROSS JOIN LATERAL regexp_matches(p.prosrc, 'code\.refused\(''([a-z_]+)''', 'g') m WHERE p.pronamespace = 'code'::regnamespace AND p.proname <> 'answer' \gset
\c :door
DROP DATABASE s123_code;
SELECT count(*) = 6 AND bool_and(EXISTS (SELECT 1 FROM ckp.refusal_registry r WHERE r.code = c)) AS known FROM unnest(string_to_array(:'codes', ' ')) c \gset
\if :known
  \echo 's123 PASS (B22 the door knows each of its refusals)'
\else
  \echo 's123 FAIL (B22): one of these is not in the registry:' :codes
  DO $$ BEGIN RAISE EXCEPTION 's123 FAIL (B22)'; END $$;
\endif
\echo s123 done
