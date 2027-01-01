-- s121_a_foreign_graph_says_nothing.sql — A GRAPH FROM OUTSIDE HAS NO SAY IN THE DOOR (0.6.6).
--
-- Part A: a graph that is not one of pgCK's own declares a command, links two records and has a quote in it.
--         The door registers no such command, follows no such link and leaves the graph as it is.
-- Part B: what loads statements takes the store's lock first, also where no command of the door is behind it.
--         Two that load at once could otherwise give one new word two numbers, and a question finds only one.
\set ON_ERROR_STOP 1
\set QUIET 1
SELECT set_config('ckp.requester', 'svc:smoke-suite', false) \g /dev/null

CREATE FUNCTION pg_temp.ok(p_step text, p_good boolean, p_got text DEFAULT '') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_good IS NOT TRUE THEN RAISE EXCEPTION 's121 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's121 PASS (%)', p_step;
END $$;

-- ── A. a graph from outside ───────────────────────────────────────────────────
CREATE TEMP TABLE s121_ttl AS SELECT '
  <urn:s121:evil> a <https://conceptkernel.org/ontology/v3.11/core#Affordance> ;
    <https://conceptkernel.org/ontology/v3.11/core#inTopic> "input.kernel.s121.action.NAME" ;
    <https://conceptkernel.org/ontology/v3.11/core#plane> "instance" .
  <urn:s121:a> <https://conceptkernel.org/ontology/v3.11/core#link> <urn:s121:NAME> .
  <urn:s121:said> <https://conceptkernel.org/ontology/v3.11/core#quote> "NAME" .'::text AS ttl;
SELECT pgrdf.parse_turtle(replace(ttl, 'NAME', 'foreign'), pgrdf.add_graph('https://example.org/id/s121/build/1'), 'urn:x#') FROM s121_ttl \g /dev/null
SELECT pgrdf.parse_turtle(replace(ttl, 'NAME', 'own'), pgrdf.add_graph('urn:ckp:s121/kernel/ck'), 'urn:x#') FROM s121_ttl \g /dev/null

SELECT ckp.registry_refresh() \g /dev/null
SELECT pg_temp.ok('A1 a command is one of the door only when a graph of the door declares it',
  ckp.registry_lookup('s121', 'own') IS NOT NULL AND ckp.registry_lookup('s121', 'foreign') IS NULL,
  (SELECT string_agg(verb, ' ') FROM ckp.affordance_registry WHERE kernel = 's121'));

SELECT set_config('ckp.project', 's121', false) \g /dev/null
CREATE TEMP TABLE s121_r AS SELECT ckp.dispatch('instance.reach', '{"from":"urn:s121:a","via":"https://conceptkernel.org/ontology/v3.11/core#link"}') AS r;
SELECT pg_temp.ok('A2 a link is followed only where the door has it', (SELECT r->'reached' = '["urn:s121:own"]' FROM s121_r), (SELECT r::text FROM s121_r));

SELECT ckp._quotes_apart() \g /dev/null
CREATE FUNCTION pg_temp.quotes(p_graph text) RETURNS bigint LANGUAGE sql AS $$
  SELECT count(*) FROM pgrdf.sparql(format('SELECT ?o WHERE { GRAPH <%s> { ?s <https://conceptkernel.org/ontology/v3.11/core#quote> ?o } }', p_graph)) $$;
SELECT pg_temp.ok('A3 a quote is taken out of the graphs of the door, and a foreign one stays as it was',
  pg_temp.quotes('urn:ckp:s121/kernel/ck') = 0 AND pg_temp.quotes('https://example.org/id/s121/build/1') = 1);

-- ── B. the lock comes first ───────────────────────────────────────────────────
-- Each is called a second time, when its graph is there: making a new graph takes the lock by itself.
CREATE FUNCTION pg_temp.locks(p_call text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND objid = 1885827684) THEN RAISE EXCEPTION 'the lock was there before'; END IF;
  EXECUTE p_call;
  RETURN EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND objid = 1885827684);
END $$;
SELECT ckp.stage_ttl('<urn:s121:x> <urn:s121:p> "1" .') \g /dev/null
SELECT pg_temp.ok('B1 staging', pg_temp.locks($$SELECT ckp.stage_ttl('<urn:s121:x> <urn:s121:p> "2" .')$$));
SELECT ckp.validate('<urn:s121:x> <urn:s121:p> "1" .', pgrdf.graph_id('urn:ckp:core')::int) \g /dev/null
SELECT pg_temp.ok('B2 validating', pg_temp.locks($$SELECT ckp.validate('<urn:s121:x> <urn:s121:p> "2" .', pgrdf.graph_id('urn:ckp:core')::int)$$));
SELECT pg_temp.ok('B3 loading the rules of a kernel', pg_temp.locks($$CALL ckp.load_kernel('/examples/example.kernel.ttl', 'demo')$$));
SELECT pg_temp.ok('B4 no word has two numbers', NOT EXISTS (SELECT 1 FROM pgrdf.duplicate_report() d WHERE d.graph_id IS NULL));

-- what this test put in is gone again
SELECT pgrdf.drop_graph(pgrdf.graph_id('https://example.org/id/s121/build/1'), true), pgrdf.drop_graph(pgrdf.graph_id('urn:ckp:s121/kernel/ck'), true) \g /dev/null
DELETE FROM ckp.affordance_registry WHERE kernel = 's121';
\echo s121 PASS — a graph from outside says nothing to the door
