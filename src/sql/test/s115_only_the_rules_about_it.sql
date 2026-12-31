-- s115 — a record is checked against the rules that can be about it, and gets the same answer as from all of them.
\set ON_ERROR_STOP 1
\set QUIET 1
\pset pager off
SET client_min_messages = notice;
SET pgrdf.auto_analyze = off;

CREATE FUNCTION pg_temp.ok(p_step text, p_yes boolean, p_got text DEFAULT '') RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_yes IS NOT TRUE THEN RAISE EXCEPTION 's115 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's115 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.g(p text) RETURNS int LANGUAGE sql AS $$ SELECT pgrdf.add_graph('urn:s115:'||p)::int $$;
CREATE FUNCTION pg_temp.put(p text, p_ttl text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pgrdf.clear_graph(pg_temp.g(p));
  PERFORM pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix xsd: <http://www.w3.org/2001/XMLSchema#> . @prefix : <urn:s115/> . '||p_ttl, pg_temp.g(p));
END $$;
CREATE FUNCTION pg_temp.says(r jsonb) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('conforms', r->'conforms', 'results', (SELECT jsonb_agg(x ORDER BY x::text) FROM jsonb_array_elements(r->'results') x)) $$;
-- what the engine says with all rules, and what the door says with its own; the text is the difference
CREATE FUNCTION pg_temp.differs(p_rules text, p_data text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE a jsonb; b jsonb; s int := CASE WHEN p_rules LIKE 'urn:%' THEN pgrdf.graph_id(p_rules)::int ELSE pg_temp.g(p_rules) END;
BEGIN
  PERFORM pg_temp.put('data', p_data);
  a := pg_temp.says(pgrdf.validate(pg_temp.g('data'), s));
  PERFORM ckp._validate(pg_temp.g('data'), s);          -- the first one may read all of them
  b := pg_temp.says(ckp._validate(pg_temp.g('data'), s));
  RETURN CASE WHEN a IS DISTINCT FROM b THEN concat_ws(' / ', p_data, a, b) END;
END $$;
CREATE FUNCTION pg_temp.found(p_rules text, p_data text) RETURNS int LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.put('data', p_data); RETURN jsonb_array_length(ckp._validate(pg_temp.g('data'), pg_temp.g(p_rules))->'results'); END $$;

SELECT set_config('ckp.project', 'pgck', false) \g /dev/null

-- 1. every way a rule can say what it is about, and everything it can lead to
SELECT pg_temp.put('rules', $$
  :HatShape a sh:NodeShape ; sh:targetClass :Hat ; sh:property [ sh:path :size ; sh:minCount 1 ; sh:datatype xsd:integer ] ; sh:property :brim .
  :brim a sh:PropertyShape ; sh:path :brim ; sh:maxCount 1 ; sh:in ( "wide" "narrow" ) .
  :Coat a rdfs:Class, sh:NodeShape ; sh:property [ sh:path :pockets ; sh:minCount 1 ] .
  :Cape a owl:Class, sh:NodeShape ; sh:property [ sh:path :pockets ; sh:minCount 1 ] .
  :worn a sh:NodeShape ; sh:targetSubjectsOf :wornBy ; sh:property [ sh:path :since ; sh:minCount 1 ] .
  :wearer a sh:NodeShape ; sh:targetObjectsOf :wornBy ; sh:property [ sh:path :name ; sh:minCount 1 ] .
  :one a sh:NodeShape ; sh:targetNode :theCrown ; sh:property [ sh:path :kept ; sh:hasValue :Tower ] .
  :GloveShape a sh:NodeShape ; sh:targetClass :Glove ; sh:node :Pair ; sh:and ( :Warm [ sh:property [ sh:path :lining ; sh:minCount 1 ] ] ) ; sh:not [ sh:property [ sh:path :holes ; sh:minCount 1 ] ] .
  :Pair a sh:NodeShape ; sh:property [ sh:path :fingers ; sh:minCount 5 ] ; sh:node :Made .
  :Made a sh:NodeShape ; sh:property [ sh:path :madeBy ; sh:nodeKind sh:IRI ; sh:minCount 1 ] .
  :Warm a sh:NodeShape ; sh:or ( [ sh:property [ sh:path :wool ; sh:minCount 1 ] ] [ sh:property [ sh:path :fleece ; sh:minCount 1 ] ] ) .
  :BoxShape a sh:NodeShape ; sh:targetClass :Box ; sh:closed true ; sh:ignoredProperties ( <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> :note ) ; sh:property [ sh:path :holds ; sh:qualifiedValueShape :HatShape ; sh:qualifiedMinCount 1 ] ;
    sh:property [ sh:path [ sh:inversePath :inside ] ; sh:maxCount 1 ] ; sh:property [ sh:path ( :holds :size ) ; sh:minCount 1 ; sh:severity sh:Warning ; sh:message "say how large" ] .
  :xone a sh:NodeShape ; sh:targetClass :Sock ; sh:xone ( [ sh:property [ sh:path :left ; sh:minCount 1 ] ] [ sh:property [ sh:path :right ; sh:minCount 1 ] ] ) .
  :off a sh:NodeShape ; sh:targetClass :Hat ; sh:deactivated true ; sh:property [ sh:path :never ; sh:minCount 1 ] .
  :asked a sh:NodeShape ; sh:targetClass :Shoe ; sh:sparql [ a sh:SPARQLConstraint ; sh:message "two \"left\" ones\\" ; sh:select "SELECT $this WHERE { $this <urn:s115/is> 'left' . $this <urn:s115/with> ?o . ?o <urn:s115/is> 'left' }" ] .
$$) \g /dev/null
SELECT pg_temp.ok('the same answer: '||what, pg_temp.differs('rules', data) IS NULL, pg_temp.differs('rules', data)) FROM (VALUES
  ('a type, nothing said', ':a a :Hat .'), ('a type, a wrong value', ':a a :Hat ; :size "x" ; :brim "round", "wide" .'), ('a type, all in order', ':a a :Hat ; :size 3 ; :brim "wide" .'),
  ('a type that is a rule', ':a a :Coat .'), ('the kind the engine leaves out', ':a a :Cape .'), ('a type below it, said in the record', ':a a :TopHat . :TopHat rdfs:subClassOf :Tall . :Tall rdfs:subClassOf :Hat .'),
  ('who has a property', ':a :wornBy :b .'), ('who is named with one', ':a :wornBy :b ; :since 1 .'), ('one single thing', ':theCrown :kept :Attic .'), ('another thing', ':theHat :kept :Attic .'),
  ('a rule that leads to others by name', ':a a :Glove .'), ('and to those in a list', ':a a :Glove ; :fingers 1,2,3,4,5 ; :madeBy :x ; :wool 1 .'), ('all of them met', ':a a :Glove ; :fingers 1,2,3,4,5 ; :madeBy :x ; :wool 1 ; :lining 1 .'), ('and what must not be', ':a a :Glove ; :fingers 1,2,3,4,5 ; :madeBy "x" ; :fleece 1 ; :lining 1 ; :holes 1 .'),
  ('a closed type', ':a a :Box ; :note 1 ; :more 1 ; :holds :h . :h a :Hat .'), ('one of several values', ':a a :Box ; :holds :h . :h a :Hat ; :size 4 . :x :inside :a . :y :inside :a .'), ('either or, both', ':a a :Sock ; :left 1 ; :right 1 .'), ('either or, one', ':a a :Sock ; :left 1 .'),
  ('a question', ':a a :Shoe ; :is "left" ; :with :b . :b :is "left" .'), ('two types at once', ':a a :Hat, :Coat .'), ('nothing that a rule is about', ':a a :Stone ; :weighs 3 .')) v(what, data);
SELECT pg_temp.ok('and they do find something', pg_temp.found('rules', ':a a :Hat, :Coat, :Sock, :Glove ; :wornBy :b .') >= 8, pg_temp.found('rules', ':a a :Hat, :Coat, :Sock, :Glove ; :wornBy :b .')::text);

-- 2. the law, with every type it has a rule for
CREATE TEMP TABLE kinds AS SELECT DISTINCT o.lexical_value AS name FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
 WHERE q.graph_id = pgrdf.graph_id('urn:ckp:core') AND p.lexical_value = 'http://www.w3.org/ns/shacl#targetClass';
SELECT pg_temp.ok('the law says the same about every type of it', count(*) > 25 AND count(d) = 0, concat_ws(' ', count(*), min(d))) FROM (
  SELECT pg_temp.differs('urn:ckp:core', format('<urn:x> a <%s> ; <https://conceptkernel.org/ontology/v3.11/core#about> "x" ; <http://www.w3.org/2000/01/rdf-schema#label> 3 .', name)) AS d FROM kinds) x;

-- 3. and reads a small part of it
SELECT pg_temp.put('data', '<urn:x> a <https://conceptkernel.org/ontology/v3.11/core#Vote> .') \g /dev/null
SELECT pg_temp.ok('for a vote not a fifth of the law is read', (r->>'shapes_triples')::int * 5 < (SELECT count(*) FROM pgrdf._pgrdf_quads WHERE graph_id = pgrdf.graph_id('urn:ckp:core')) AND r->>'conforms' = 'false', (r - 'results')::text)
  FROM (SELECT ckp._validate(pg_temp.g('data'), pgrdf.graph_id('urn:ckp:core')::int) AS r) x;
SELECT pg_temp.ok('the report names the rules it was asked about', ckp._validate(pg_temp.g('data'), pgrdf.graph_id('urn:ckp:core')::int)->>'shapes_graph_id' = pgrdf.graph_id('urn:ckp:core')::text);

-- 4. what the rules say now is what counts
SELECT pg_temp.ok('nothing is asked of a stone, only of the one thing the rules name', pg_temp.found('rules', ':a a :Stone .') = 1);
SELECT pgrdf.parse_turtle('<urn:s115/StoneShape> a <http://www.w3.org/ns/shacl#NodeShape> ; <http://www.w3.org/ns/shacl#targetClass> <urn:s115/Stone> ; <http://www.w3.org/ns/shacl#property> [ <http://www.w3.org/ns/shacl#path> <urn:s115/weighs> ; <http://www.w3.org/ns/shacl#minCount> 1 ] .', pg_temp.g('rules')) \g /dev/null
SELECT pg_temp.ok('until a rule says so, and then with the next check', pg_temp.found('rules', ':a a :Stone .') = 2);
SELECT pg_temp.ok('and with the one after it', pg_temp.found('rules', ':a a :Stone .') = 2);

-- 5. a rule that can't be read stops every check, whatever it is about
CREATE FUNCTION pg_temp.stops(p_data text) RETURNS text LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_temp.put('data', p_data); PERFORM ckp._validate(pg_temp.g('data'), pg_temp.g('rules')); RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLERRM; END $$;
SELECT pg_temp.ok('all is well', pg_temp.stops(':a a :Hat .') IS NULL, pg_temp.stops(':a a :Hat .'));
SELECT pgrdf.parse_turtle('<urn:s115/Odd> a <http://www.w3.org/ns/shacl#NodeShape> ; <http://www.w3.org/ns/shacl#targetClass> <urn:s115/Other> ; <http://www.w3.org/ns/shacl#property> [ <http://www.w3.org/ns/shacl#path> <urn:s115/x> ; <http://www.w3.org/ns/shacl#minCount> "many" ] .', pg_temp.g('rules')) \g /dev/null
SELECT pg_temp.ok('a rule about another type is broken: '||n, pg_temp.stops(':a a :Hat .') = whole AND whole IS NOT NULL, concat_ws(' / ', pg_temp.stops(':a a :Hat .'), whole)) FROM generate_series(1, 3) n CROSS JOIN LATERAL (
  SELECT pg_temp.stops(':a a :Other .') AS whole OFFSET 0) w;

-- 6. where one rule depends on others beside it, all of them are read
SELECT pg_temp.put('beside', ':Hand a sh:NodeShape ; sh:targetClass :Hand ; sh:property [ sh:path :digit ; sh:qualifiedValueShape [ sh:property [ sh:path :is ; sh:hasValue "thumb" ] ] ; sh:qualifiedValueShapesDisjoint true ; sh:qualifiedMinCount 1 ] .') \g /dev/null
SELECT pg_temp.ok('the same answer there', pg_temp.differs('beside', d) IS NULL, pg_temp.differs('beside', d)) FROM unnest(ARRAY[':a a :Hand .', ':a a :Hand ; :digit :t . :t :is "thumb" .', ':a a :Foot .']) d;
SELECT pg_temp.ok('they are not taken apart', array_agg(about) = '{whole}', array_agg(about)::text) FROM ckp.rule_parts WHERE graph_id = pg_temp.g('beside');

-- 7. what a connection had loaded goes with it
SELECT pgrdf.parse_turtle('<urn:x> a <urn:y> .', pgrdf.add_graph('urn:ckp:validate-scratch:999811:rules')), pgrdf.parse_turtle('<urn:x> a <urn:y> .', pgrdf.add_graph('urn:ckp:validate-scratch:999812:rules')) \g /dev/null
INSERT INTO ckp.rules_loaded VALUES (pgrdf.graph_id('urn:ckp:validate-scratch:999811:rules'), 'x');
SELECT ckp.validate('<urn:x> a <urn:y> .', pgrdf.graph_id('urn:ckp:core')::int) \g /dev/null
SELECT pg_temp.ok('the copy is gone, and what nobody noted stays', pgrdf.graph_id('urn:ckp:validate-scratch:999811:rules') IS NULL AND pgrdf.graph_id('urn:ckp:validate-scratch:999812:rules') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM ckp.rules_loaded WHERE what = 'x'));
SELECT pg_temp.ok('nobody else can read or change what is loaded', NOT has_table_privilege('public', 'ckp.rules_loaded', 'SELECT, INSERT, UPDATE, DELETE') AND NOT has_table_privilege('public', 'ckp.rule_parts', 'SELECT, INSERT, UPDATE, DELETE'));

SELECT pgrdf.drop_graph(graph_id, true) FROM pgrdf._pgrdf_graphs WHERE iri LIKE 'urn:s115:%' OR iri LIKE 'urn:ckp:validate-scratch:99981%' \g /dev/null
\echo s115_only_the_rules_about_it: PASS

-- 7. a rule can be named by an expression, and what a question's short names mean can stand in another part
SELECT pg_temp.put('named', ':TeamShape a sh:NodeShape ; sh:targetClass :Team ; sh:expression [ <http://www.w3.org/ns/shacl-node-expr#matchAll> :Grown ] . :Grown a sh:NodeShape ; sh:property [ sh:path :age ; sh:minCount 1 ] .') \g /dev/null
SELECT pg_temp.ok('the same answer where an expression names a rule', pg_temp.differs('named', d) IS NULL, pg_temp.differs('named', d)) FROM unnest(ARRAY[':a a :Team .', ':a a :Team ; :age 3 .', ':a a :Foot .']) d;
SELECT pg_temp.put('short', ':ShoeShape a sh:NodeShape ; sh:targetClass :Shoe ; sh:sparql [ sh:prefixes :mine ; sh:select "SELECT $this WHERE { $this x:is ''left'' }" ] . :mine owl:imports :theirs . :theirs sh:declare [ sh:prefix "x" ; sh:namespace "urn:s115/" ] .') \g /dev/null
SELECT pg_temp.ok('and where a short name is explained further on', pg_temp.differs('short', d) IS NULL, pg_temp.differs('short', d)) FROM unnest(ARRAY[':s a :Shoe .', ':s a :Shoe ; :is "left" .']) d;
SELECT pg_temp.ok('that one is found', pg_temp.found('short', ':s a :Shoe ; :is "left" .') = 1);

-- 8. nothing sorted for what the rules say now is no reason to let everything pass
SELECT pg_temp.put('data', ':a a :Hat .') \g /dev/null
SELECT pg_temp.ok('a state nobody sorted: all rules', ckp._rules_for(pg_temp.g('data'), pg_temp.g('beside'), 'another state') = pg_temp.g('beside'));
