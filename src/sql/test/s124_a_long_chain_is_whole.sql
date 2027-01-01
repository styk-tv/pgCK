-- s124_a_long_chain_is_whole.sql — A CHAIN IS FOLLOWED TO ITS END, OR THE REPLY SAYS THAT IT WAS NOT (0.6.6).
--
-- pgRDF follows a path with + or * over 64 steps and then only warns. Nobody who asks through the door saw the
-- warning, so 64 of 300 looked like all of them.
\set ON_ERROR_STOP 1
\set QUIET 1
SELECT set_config('ckp.requester', 'svc:smoke-suite', false) \g /dev/null

CREATE FUNCTION pg_temp.ok(p_step text, p_good boolean, p_got text DEFAULT '') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_good IS NOT TRUE THEN RAISE EXCEPTION 's124 FAIL (%): %', p_step, left(p_got, 600); END IF;
  RAISE NOTICE 's124 PASS (%)', p_step;
END $$;

-- two chains in the graph of a kernel: one of 300 steps, one longer than the engine follows. The second is not in the way
-- of who asks about the first: with GRAPH ?g on the path, pgRDF walked from every node of every graph
SELECT pgrdf.parse_turtle((SELECT string_agg(format('<urn:s124:%s:%s> <https://conceptkernel.org/ontology/v3.11/core#link> <urn:s124:%s:%s> .', c, n, c, n + 1), E'\n')
  FROM (VALUES ('a', 300), ('b', 1100)) v(c, len) CROSS JOIN LATERAL generate_series(1, v.len) n), pgrdf.add_graph('urn:ckp:s124/kernel/ck')) \g /dev/null
INSERT INTO ckp.plans (kernel, verb, epoch, plan) VALUES ('s124', 's124.behind', 1,
  '{"kind": "sparql", "params": ["from"], "statement": "SELECT ?x WHERE { GRAPH <urn:ckp:s124/kernel/ck> { <urn:s124:$from$:1> <https://conceptkernel.org/ontology/v3.11/core#link>+ ?x } }"}');
INSERT INTO ckp.plans (kernel, verb, epoch, plan) VALUES ('s124', 's124.either', 1,
  '{"kind": "sparql", "params": [], "statement": "SELECT ?x WHERE { GRAPH <urn:ckp:s124/kernel/ck> { ?x <urn:s124:p> ?o . { ?x <urn:s124:q> ?n } UNION { ?x <urn:s124:r> ?n } } }"}');
SELECT set_config('ckp.project', 's124', false) \g /dev/null
CREATE TEMP TABLE r AS SELECT c, ckp.dispatch('instance.reach', jsonb_build_object('from', 'urn:s124:'||c||':1', 'via', 'https://conceptkernel.org/ontology/v3.11/core#link')) AS reach,
  ckp._refusal_envelope(ckp.run_query_affordance('s124.behind', jsonb_build_object('from', c))) AS asked FROM unnest(ARRAY['a', 'b']) c;

SELECT pg_temp.ok('1 instance.reach follows all 300', (reach->>'ok')::boolean AND jsonb_array_length(reach->'reached') = 300 AND reach->>'max_depth' = '1024', reach::text) FROM r WHERE c = 'a';
SELECT pg_temp.ok('2 so does a question a kernel registered', (asked->>'ok')::boolean AND asked->>'count' = '300', asked::text) FROM r WHERE c = 'a';
SELECT pg_temp.ok('3 and a longer one is refused, not cut: '||k, v @> '{"ok":false,"refused":true,"error":"question_too_large","code":"question_too_large","sqlstate":"54000"}' AND length(v->>'hint') > 40 AND NOT v ?| ARRAY['reached', 'rows'], v::text)
  FROM r CROSS JOIN LATERAL (VALUES ('reach', reach), ('a question', asked)) x(k, v) WHERE c = 'b';
SELECT pg_temp.ok('4 for others in this session nothing is set', current_setting('pgrdf.path_max_depth') = '64' AND current_setting('pgrdf.on_path_truncation') = 'warn');
SELECT pg_temp.ok('5 what the engine cannot answer is refused, and not as a missing command', v @> '{"ok":false,"refused":true,"error":"unsupported_question","sqlstate":"22023"}' AND length(v->>'engine') > 10, v::text)
  FROM (SELECT ckp._refusal_envelope(ckp.run_query_affordance('s124.either', '{}')) AS v) x;

-- what this test put in is gone again
SELECT pgrdf.drop_graph(pgrdf.graph_id('urn:ckp:s124/kernel/ck'), true) \g /dev/null
DELETE FROM ckp.plans WHERE kernel = 's124';
\echo s124 PASS — a long chain is whole
