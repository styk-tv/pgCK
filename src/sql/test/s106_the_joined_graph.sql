-- s106_the_joined_graph.sql — THE RULES OF A KERNEL ARE JOINED AGAIN ONLY WHEN THEY CHANGED (0.6.0).
--
-- A record is judged by one graph: the law, the kernel's own graph and the modules it adopted.
-- Joining them took 20 ms and more, for every record and for many a question. Now the result is
-- kept, together with a mark of what it was made of.
--
-- Part A: unchanged, nothing is written, so a question can be answered in a read-only transaction.
-- Part B: every way in which a part can change is noticed, also those that pass by the door.
-- Part C: what is kept is what a new join would give.
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s106-one_a', 'bot', 'local-kay', 's106-one', 'x/s106-one') \g /dev/null
CREATE FUNCTION pg_temp.act(p_verb text, p_payload jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s106-one_a', true), set_config('ckp.on_behalf_of', '', true),
          set_config('ckp.project', 's106-one', true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's106 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's106 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.g(p_iri text) RETURNS bigint LANGUAGE sql AS $$ SELECT graph_id FROM pgrdf._pgrdf_graphs WHERE iri = p_iri $$;
-- what the joined graph says, without its ids
CREATE FUNCTION pg_temp.said() RETURNS text LANGUAGE sql AS $$
  SELECT count(*)||' '||md5(string_agg(q.subject_id||' '||q.predicate_id||' '||q.object_id||' '||q.is_inferred, ',' ORDER BY q.subject_id, q.predicate_id, q.object_id, q.is_inferred))
    FROM pgrdf._pgrdf_quads q WHERE q.graph_id = pg_temp.g('urn:ckp:s106-one/shapes/composed') $$;
-- a shape that wants one more property of a Pen, as Turtle
CREATE FUNCTION pg_temp.wants(p_name text) RETURNS text LANGUAGE sql AS $$
  SELECT format('@prefix sh: <http://www.w3.org/ns/shacl#> .
    <urn:s106:shape:%1$s> a sh:NodeShape ; sh:targetClass <urn:ckp:s106-one/type/Pen> ; sh:property <urn:s106:shape:%1$s:p> .
    <urn:s106:shape:%1$s:p> sh:path <urn:s106:%1$s> ; sh:minCount 1 .', p_name) $$;
CREATE FUNCTION pg_temp.pen(VARIADIC p_has text[] DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.validate', jsonb_build_object('type', 'urn:ckp:s106-one/type/Pen', 'urn:s106:name', 'x')
    || COALESCE((SELECT jsonb_object_agg('urn:s106:'||h, 'x') FROM unnest(p_has) h), '{}')) $$;

SELECT pg_temp.ok('a type of its own', (r->>'ok')::boolean, r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s106-one/type/Pen","properties":[{"path":"urn:s106:name","minCount":1}]}}') r) x;
SELECT pg_temp.ok('a pen conforms', (r->>'conforms')::boolean, r::text) FROM (SELECT pg_temp.pen() r) x;

-- A
BEGIN READ ONLY;
SELECT pg_temp.ok(verb||' writes nothing', (r->>'ok')::boolean, r::text)
  FROM (SELECT verb, pg_temp.act(verb, payload) r FROM (VALUES
    ('affordances', '{}'::jsonb), ('surface.unshaped', '{}'),
    ('surface.typecheck', '{"type":"urn:ckp:s106-one/type/Pen"}'),
    ('surface.explain', '{"type":"urn:ckp:s106-one/type/Pen"}')) v(verb, payload)) x;
COMMIT;

-- B
SELECT pgrdf.parse_turtle(pg_temp.wants('ink'), pg_temp.g('urn:ckp:s106-one/kernel/ck')) \g /dev/null
SELECT pg_temp.ok('the kernel''s own graph grew', NOT (pg_temp.pen()->>'conforms')::boolean AND (pg_temp.pen('ink')->>'conforms')::boolean, pg_temp.pen()::text);

SELECT pgrdf.parse_turtle(pg_temp.wants('law'), pg_temp.g('urn:ckp:core')) \g /dev/null
SELECT pg_temp.ok('the law grew', NOT (pg_temp.pen('ink')->>'conforms')::boolean AND (pg_temp.pen('ink','law')->>'conforms')::boolean, pg_temp.pen('ink')::text);

-- one statement gives way to another, so the number of statements stays

SELECT pgrdf.sparql('DELETE DATA { GRAPH <urn:ckp:core> { <urn:s106:shape:law:p> <http://www.w3.org/ns/shacl#path> <urn:s106:law> } }') \g /dev/null
SELECT pgrdf.sparql('INSERT DATA { GRAPH <urn:ckp:core> { <urn:s106:shape:law:p> <http://www.w3.org/ns/shacl#path> <urn:s106:other> } }') \g /dev/null
SELECT pg_temp.ok('one statement of the law changed', NOT (pg_temp.pen('ink','law')->>'conforms')::boolean AND (pg_temp.pen('ink','other')->>'conforms')::boolean, pg_temp.pen('ink','law')::text);

SELECT pgrdf.add_graph('urn:s106:module') \g /dev/null
SELECT pgrdf.parse_turtle(pg_temp.wants('nib'), pg_temp.g('urn:s106:module')) \g /dev/null
SELECT pg_temp.ok('a module nobody adopted counts for nothing', (pg_temp.pen('ink','other')->>'conforms')::boolean);
SELECT pg_temp.ok('a module is adopted', (r->>'ok')::boolean, r::text) FROM (SELECT pg_temp.act('instance.create', jsonb_build_object(
  'type', 'https://conceptkernel.org/ontology/v3.11/core#Adoption',
  'https://conceptkernel.org/ontology/v3.11/core#adopts', 'urn:s106:module',
  'https://conceptkernel.org/ontology/v3.11/core#intoProject', 'urn:ckp:project:s106-one',
  'https://conceptkernel.org/ontology/v3.11/core#sourceDigest', repeat('a',64),
  'https://conceptkernel.org/ontology/v3.11/core#intoEpoch', 0)) r) x;
SELECT pg_temp.ok('and judges from then on', NOT (pg_temp.pen('ink','other')->>'conforms')::boolean AND (pg_temp.pen('ink','other','nib')->>'conforms')::boolean, pg_temp.pen('ink','other')::text);
SELECT pgrdf.parse_turtle(pg_temp.wants('cap'), pg_temp.g('urn:s106:module')) \g /dev/null
SELECT pg_temp.ok('the module grew', NOT (pg_temp.pen('ink','other','nib')->>'conforms')::boolean AND (pg_temp.pen('ink','other','nib','cap')->>'conforms')::boolean);

-- the result itself is no weak spot
SELECT pgrdf.clear_graph(pg_temp.g('urn:ckp:s106-one/shapes/composed')) \g /dev/null
SELECT pg_temp.ok('the joined graph was emptied', NOT (pg_temp.pen()->>'conforms')::boolean AND (pg_temp.pen('ink','other','nib','cap')->>'conforms')::boolean, pg_temp.pen()::text);
SELECT pgrdf.sparql('DELETE DATA { GRAPH <urn:ckp:s106-one/shapes/composed> { <urn:s106:shape:cap:p> <http://www.w3.org/ns/shacl#path> <urn:s106:cap> } }') \g /dev/null
SELECT pg_temp.ok('one statement was taken out of it', NOT (pg_temp.pen('ink','other','nib')->>'conforms')::boolean, pg_temp.pen('ink','other','nib')::text);

-- a change that is taken back leaves nothing behind
BEGIN;
SELECT pgrdf.parse_turtle(pg_temp.wants('lid'), pg_temp.g('urn:ckp:s106-one/kernel/ck')) \g /dev/null
SELECT pg_temp.ok('a change counts before it is committed', NOT (pg_temp.pen('ink','other','nib','cap')->>'conforms')::boolean);
ROLLBACK;
SELECT pg_temp.ok('and not after it was taken back', (pg_temp.pen('ink','other','nib','cap')->>'conforms')::boolean, pg_temp.pen('ink','other','nib','cap')::text);

-- C
CREATE TEMP TABLE s106_said AS SELECT pg_temp.said() AS kept;
DELETE FROM ckp.composed WHERE project = 's106-one';
SELECT ckp._composed_shapes('s106-one') \g /dev/null
SELECT pg_temp.ok('what is kept is what a new join gives', kept = pg_temp.said(), kept||' / '||pg_temp.said()) FROM s106_said;

-- an adopted module that is gone still stops everything, as before
SELECT pgrdf.clear_graph(pg_temp.g('urn:s106:module')) \g /dev/null
SELECT pg_temp.ok('an adopted module that is empty is refused', r->>'error' ~ 'absent or empty', r::text) FROM (SELECT pg_temp.pen('ink','other') r) x;
SELECT pg_temp.ok('and no record passes meanwhile', NOT COALESCE((r->>'ok')::boolean, false), r::text)
  FROM (SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s106-one/type/Pen","urn:s106:name":"x","urn:s106:ink":"x","urn:s106:other":"x"}') r) x;
