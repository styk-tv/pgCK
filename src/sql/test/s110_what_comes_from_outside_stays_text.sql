-- s110_what_comes_from_outside_stays_text.sql — A QUERY ASKS, A TITLE IS A TITLE (0.6.0).
--
-- A registered query could be an update, and then it wrote into any graph with the rights of the
-- substrate. The title of a goal could add statements to its kernel's board, which says what types
-- are admitted. And any kernel could say how another one's records change. Found by reading (pgck-6f).
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s110_a', 'bot', 'local-kay', 's110', 'x/s110'), ckp.arrive('local-kay-s110b_a', 'bot', 'local-kay', 's110b', 'x/s110b') \g /dev/null
CREATE FUNCTION pg_temp.act(p_verb text, p_payload jsonb, p_who text DEFAULT 's110') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-'||p_who||'_a', true), set_config('ckp.project', p_who, true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's110 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's110 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.said(p_graph text, p_s text) RETURNS bigint LANGUAGE sql AS
  $$ SELECT count(*) FROM pgrdf.sparql(format('SELECT ?o WHERE { GRAPH <%s> { <%s> ?p ?o } }', p_graph, p_s)) $$;
CREATE FUNCTION pg_temp.verb(p_verb text, p_query text, p_params jsonb DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS
  $$ SELECT pg_temp.act('kernel.propose_change', jsonb_build_object('op', 'add_affordance', 'detail',
       jsonb_strip_nulls(jsonb_build_object('verb', p_verb, 'query', p_query, 'params', p_params)))) $$;

-- 1. What is not a question is not registered, whatever it looks like.
SELECT pg_temp.ok('not registered: '||w, r->>'ok' = 'false' AND r->>'error' = 'not_a_question' AND r->>'hint' ~ h
                  AND NOT EXISTS (SELECT 1 FROM ckp.affordance_registry WHERE verb = 's110.bad'), r::text)
  FROM (SELECT w, h, pg_temp.verb('s110.bad', q, p) r FROM (VALUES
    ('an update',                        'UPDATE',    'INSERT DATA { GRAPH <urn:ckp:core> { <urn:s110:x> <urn:s110:y> <urn:s110:z> } }', NULL::jsonb),
    ('an update that begins like a question', 'UPDATE', E'# SELECT ?s WHERE\nPREFIX select: <urn:ask>\nDELETE WHERE { GRAPH <urn:ckp:core> { ?s ?p ?o } }', NULL),
    ('an update with a value in a text', 'UPDATE',    'INSERT DATA { GRAPH <urn:ckp:core> { <urn:s110:x> <urn:s110:y> "$v$" } }', '["v"]'),
    ('an update with a value in a name', 'UPDATE',    'INSERT DATA { GRAPH <$g$> { <urn:s110:x> <urn:s110:y> <urn:s110:z> } }', '["g"]'),
    ('emptying a graph',                 'UPDATE',    'CLEAR GRAPH <urn:ckp:core>', NULL),
    ('CONSTRUCT, which never answered',  'CONSTRUCT', 'CONSTRUCT { ?s ?p ?o } WHERE { ?s ?p ?o }', NULL),
    ('no SPARQL at all',                 'read',      'SELEKT ?s', NULL)) v(w, h, q, p)) x;

-- 2. A question is, and its values go where they went.
SELECT pg_temp.ok('registered: '||w, r->>'state' = 'applied' AND a->>'ok' = 'true' AND (a->>'count')::int = n, r::text||a::text)
  FROM (SELECT w, n, r, pg_temp.act(v, args) a FROM (SELECT *, pg_temp.verb(v, q, p) r FROM (VALUES
    ('a SELECT',                 's110.select', 1, 'SELECT ?t WHERE { GRAPH <urn:ckp:core> { <https://conceptkernel.org/ontology/v3.11/core#Decision> a ?t } } LIMIT 1', NULL::jsonb, '{}'::jsonb),
    ('an ASK',                   's110.ask',    1, E'# DELETE\nASK { GRAPH <urn:ckp:core> { ?s ?p ?o } }', NULL, '{}'),
    ('a value that is a number', 's110.number', 2, 'SELECT ?s WHERE { GRAPH <urn:ckp:core> { ?s ?p ?o } } LIMIT $n$', '["n"]', '{"n":"2"}'),
    ('a value that is a name',   's110.name',   1, 'SELECT ?t WHERE { GRAPH <urn:ckp:core> { <$c$> a ?t } } LIMIT 1', '["c"]', '{"c":"https://conceptkernel.org/ontology/v3.11/core#Decision"}')
  ) y(w, v, n, q, p, args)) z) x;

-- 3. An update that an older version has stored does not run.
UPDATE ckp.plans SET plan = jsonb_build_object('kind', 'sparql', 'statement', 'INSERT DATA { GRAPH <urn:ckp:core> { <urn:s110:x> <urn:s110:y> <urn:s110:z> } }', 'params', '[]'::jsonb)
 WHERE kernel = 's110' AND verb = 's110.ask';
SELECT pg_temp.ok('a stored update does not run', r->>'ok' = 'false' AND r->>'error' = 'not_a_question' AND r->>'verb' = 's110.ask', r::text)
  FROM (SELECT pg_temp.act('s110.ask', '{}') r) x;
SELECT pg_temp.ok('nor one that a value completes', p->>'state' = 'applied' AND r->>'ok' = 'false' AND r->>'error' = 'not_a_question' AND r->>'form' = 'UPDATE', p::text||r::text)
  FROM (SELECT p, pg_temp.act('s110.word', '{"word":"INSERT"}') r FROM (SELECT pg_temp.verb('s110.word', '$word$ DATA { GRAPH <urn:ckp:core> { <urn:s110:x> <urn:s110:y> <urn:s110:z> } }', '["word"]') p) y) x;
SELECT pg_temp.ok('and the law is as it was', pg_temp.said('urn:ckp:core', 'urn:s110:x') = 0);

-- A verb that every kernel has is not replaced. The kernel whose rows those verbs are is `pgck`,
-- and a workspace can have that name.
SELECT pg_temp.ok('not registered by '||k||': '||v||CASE WHEN d THEN ', by a tool' ELSE '' END, r->>'ok' = 'false' AND r->>'error' = 'verb_is_built_in' AND r->>'sqlstate' = '42501', r::text)
  FROM (SELECT k, v, d, pg_temp.act('kernel.propose_change', jsonb_build_object('op', 'add_affordance', 'about', 'urn:ckp:'||k||'/kernel/ck', 'detail',
                 CASE WHEN d THEN jsonb_build_object('verb', v, 'delegate', true) ELSE jsonb_build_object('verb', v, 'query', 'SELECT ?s WHERE { ?s ?p ?o }') END), k) r
          FROM (VALUES ('pgck', 'decision.record', false), ('pgck', 'instance.create', true), ('s110', 'kernel.vote', false), ('s110', 'kernel.germinate', true)) y(k, v, d)) x;
SELECT pg_temp.ok('a name of one''s own is free', ckp._verb_refusal('pgck', 'pgck.mine') IS NULL AND ckp._verb_refusal('s110', 'concept.match') IS NULL);
INSERT INTO ckp.affordance_registry (kernel, verb, in_topic, plane) VALUES ('s110', 'kernel.germinate', 'x', 'query');
SELECT pg_temp.ok('a row of one kernel does not serve another', ckp.registry_lookup('s110b', 'kernel.germinate')->>'kernel' = 'pgck');
DELETE FROM ckp.affordance_registry WHERE kernel = 's110' AND verb = 'kernel.germinate';
-- an older version kept the record of a replaced verb, and the rows can be made again from the records
SELECT pgrdf.parse_turtle(format('<ckp://Affordance#%s.%s> a <https://conceptkernel.org/ontology/v3.11/core#Affordance> ; <https://conceptkernel.org/ontology/v3.11/core#inTopic> "input.kernel.%s.action.%s" ; <https://conceptkernel.org/ontology/v3.11/core#plane> "query" .', k, v, k, v),
         pgrdf.add_graph('urn:ckp:s110:records')) FROM (VALUES ('pgck', 'decision.record'), ('pgck', 'pgck.s110'), ('s110', 'kernel.vote')) x(k, v) \g /dev/null
SELECT ckp.registry_refresh() \g /dev/null
SELECT pg_temp.ok('rows made again leave the built-in verbs alone', ckp.registry_lookup('s110b', 'decision.record')->>'plane' = 'instance' AND ckp.registry_lookup('s110', 'kernel.vote')->>'kernel' = 'pgck'
                  AND ckp.registry_lookup('pgck', 'pgck.s110')->>'plane' = 'query', ckp.registry_lookup('s110b', 'decision.record')::text);
DELETE FROM ckp.affordance_registry WHERE verb = 'pgck.s110';
SELECT pgrdf.clear_graph(pgrdf.graph_id('urn:ckp:s110:records')) \g /dev/null

-- 4. The title of a goal is a title. The board says which types are admitted.
SELECT pg_temp.ok('a goal of its own', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s110/type/Goal","properties":[{"path":"urn:ckp:board/title","minCount":0}]}}') r) x;
CREATE TEMP TABLE goals AS SELECT w, title, pg_temp.act('instance.create', jsonb_build_object('type', 'urn:ckp:s110/type/Goal', 'urn:ckp:board/title', title)) r FROM (VALUES
    ('one that would add a type', 'x\" . <urn:ckp:s110/type/Free> a <http://www.w3.org/2002/07/owl#Class> . #'),
    ('a path',                    'C:\dir\new'),
    ('two lines',                 E'first\nsecond "line"')) v(w, title);
SELECT pg_temp.ok('kept with its title: '||w, r->>'ok' = 'true' AND i.body->>'urn:ckp:board/title' = title, r::text) FROM goals LEFT JOIN ckp.instances i ON i.id = r->>'id';
SELECT pg_temp.ok('no type came with it', r->>'admitted' = 'false', r::text) FROM (SELECT pg_temp.act('surface.typecheck', '{"type":"urn:ckp:s110/type/Free"}') r) x;
SELECT pg_temp.ok('a title of two lines is found', r->>'ok' = 'true' AND r::text LIKE '%second%', r::text) FROM (SELECT pg_temp.act('concept.match', '{"term":"second"}') r) x;

-- 5. How a record changes is said by its own kernel.
SELECT pg_temp.ok('a type that has no steps yet', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s110/type/Ship","properties":[{"path":"urn:s110:name","minCount":1}]}}') r) x;
SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s110/type/Ship","urn:s110:name":"n"}')->>'id' AS ship \gset
SELECT pg_temp.ok('another kernel may not name a step for it', r->>'ok' = 'false' AND r->>'error' = 'type_declared_elsewhere', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"set_transition_map","detail":{"targetClass":"urn:ckp:s110/type/Ship","map":{"planned":["sunk"]}}}', 's110b') r) x;
SELECT pgrdf.parse_turtle('@prefix c: <https://conceptkernel.org/ontology/v3.11/core#> . <urn:ckp:s110/type/Ship> c:allowsTransition <urn:s110:t> . <urn:s110:t> c:fromState "planned" ; c:toState "sunk" .',
  pgrdf.graph_id('urn:ckp:s110b/kernel/ck'), 'urn:x#') \g /dev/null
SELECT pg_temp.ok('and one that stands in its graph does not count here', r->>'ok' = 'false' AND r->>'error' = 'invalid_transition' AND r->>'source' = 'config', r::text)
  FROM (SELECT pg_temp.act('instance.transition', jsonb_build_object('id', :'ship', 'to_state', 'sunk')) r) x;
SELECT pg_temp.ok('its own does', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"set_transition_map","detail":{"targetClass":"urn:ckp:s110/type/Ship","map":{"planned":["crewed"]}}}') r) x;
SELECT pg_temp.ok('step taken', r->>'ok' = 'true' AND r->>'source' = 'kernel', r::text)
  FROM (SELECT pg_temp.act('instance.transition', jsonb_build_object('id', :'ship', 'to_state', 'crewed')) r) x;

-- 6. A type is one name, wherever it is sent.
SELECT pg_temp.ok('refused by name: '||v, r->>'ok' = 'false' AND r->>'error' = 'not_an_iri' AND r->>'hint' ~ 'IRI', r::text)
  FROM (SELECT v, pg_temp.act(v, '{"source":"urn:a","predicate":"urn:p","target":"urn:b","from":"urn:a","to":"urn:b","body":{"x":"y"}}'::jsonb - CASE WHEN v ~ '^instance.(create|validate)' THEN 'body' ELSE '' END
                                  || jsonb_build_object('type', 'urn:none> a ?x } UNION { ?s ?p ?o . <urn:none')) r
          FROM unnest(ARRAY['surface.typecheck', 'surface.declared', 'surface.explain', 'instance.create', 'instance.validate', 'instance.query', 'instance.link', 'notify']) v) x;
SELECT pg_temp.ok('nor is a graph asked about by another name', r->>'ok' = 'false' AND r->>'error' = 'not_an_iri', r::text)
  FROM (SELECT pg_temp.act('surface.grounding', jsonb_build_object('iri', 'urn:ckp:core> { ?s ?p ?o } } #')) r) x;
SELECT pg_temp.ok('a graph that is there is said to be', r::text ~ '"exists": true' AND r::text !~ '"exists": false', r::text) FROM (SELECT pg_temp.act('surface.grounding', '{"iri":"urn:ckp:core"}') r) x;
SELECT pg_temp.ok('and asking about a graph does not make it', r->>'ok' = 'true' AND r::text ~ '"exists": false' AND pgrdf.graph_id('urn:s110:none') IS NULL, r::text)
  FROM (SELECT pg_temp.act('surface.grounding', '{"iri":"urn:s110:none"}') r) x;
SELECT pg_temp.ok('a plain word is no type: '||v, r->>'ok' = 'false' AND r::text ~ 'IRI' AND r::text !~ 'parse error', r::text)
  FROM (SELECT 'instance.query' v, pg_temp.act('instance.query', '{"type":"Thing2"}') r
        UNION ALL SELECT o, pg_temp.act('kernel.propose_change', jsonb_build_object('op', o, 'detail', d)) FROM (VALUES
          ('add_class',          '{"class":"Thing2"}'::jsonb),
          ('add_property',       '{"targetClass":"Thing2","path":"urn:p","minCount":0}'),
          ('set_transition_map', '{"targetClass":"Thing2","map":{"a":["b"]}}')) y(o, d)) x;
SELECT pg_temp.ok('and no such type is admitted', NOT ckp._type_admitted('urn:none> a ?x } UNION { ?s ?p ?o . <urn:none', 's110', ckp._composed_shapes('s110')));

-- 7. What was a text for the check before 0.6.0 is one now.
SELECT pg_temp.ok('text: '||v, ckp._body_to_ttl(jsonb_build_object('type', 'urn:t', 'urn:p', v), 'urn:s', NULL) LIKE '%"'||v||'"%') FROM unnest(ARRAY['fooBar:x', 'Note:later', 'https://a b']) v;

-- 8. The first question of a chat is answered in few words.
SELECT pg_temp.ok('the names of all other workspaces can be left out', length(few::text) < 300 AND (few->'counts'->>'union')::int = jsonb_array_length(names->'union') AND NOT few ? 'union'
                  AND names->'union' ? 's110b', few::text)
  FROM (SELECT pg_temp.act('surface.check', '{"roster":false}')->'roster' few, pg_temp.act('surface.check', '{}')->'roster' names) x;
SELECT pg_temp.ok('an @id that is sent is not used, and the reply says so', r->>'ok' = 'true' AND r->>'id' <> 'mine' AND r->'warnings' @> '[{"code":"id_not_used","key":"@id"}]', r::text)
  FROM (SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s110/type/Ship","urn:s110:name":"n","@id":"urn:mine"}') r) x;
