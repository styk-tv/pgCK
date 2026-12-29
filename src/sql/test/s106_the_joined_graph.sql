-- s106_the_joined_graph.sql — THE RULES OF A KERNEL ARE JOINED AGAIN ONLY WHEN THEY CHANGED (0.6.0).
--
-- A record is judged by one graph: the law, the kernel's own graph and the modules it adopted.
-- Joining them took 20 ms and more, for every record and for many a question. Now the result is
-- kept, together with a mark of what it was made of.
--
-- Part A: unchanged, nothing is written, so a question can be answered in a read-only transaction.
-- Part B: every way in which a part can change is noticed, also those that pass by the door.
-- Part C: what is kept is what a new join would give.
-- Part D: a part that grows while it is being joined is noticed (found by reading, pgck-6f).
-- Part E: another session is waited for before any graph is read.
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

-- D. The first join of a module writes a note of it. In that moment, after the law was copied,
-- somebody loads a statement into the law.
SELECT ckp.arrive('local-kay-s106-two_a', 'bot', 'local-kay', 's106-two', 'x/s106-two') \g /dev/null
CREATE FUNCTION pg_temp.act2(p_verb text, p_payload jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s106-two_a', true), set_config('ckp.on_behalf_of', '', true), set_config('ckp.project', 's106-two', true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
SELECT pgrdf.add_graph('urn:s106:second') \g /dev/null
SELECT pgrdf.parse_turtle('<urn:s106:second:Thing> a <http://www.w3.org/2002/07/owl#Class> .', pg_temp.g('urn:s106:second')) \g /dev/null
CREATE FUNCTION public.s106_meanwhile() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pgrdf.parse_turtle('<urn:s106:Late> a <http://www.w3.org/2002/07/owl#Class> .', (SELECT graph_id FROM pgrdf._pgrdf_graphs WHERE iri = 'urn:ckp:core'));
  RETURN NEW;
END $$;
CREATE TRIGGER s106_meanwhile BEFORE INSERT ON ckp.adoption_pins FOR EACH ROW EXECUTE FUNCTION public.s106_meanwhile();
SELECT pg_temp.ok('a second module is adopted', (r->>'ok')::boolean, r::text) FROM (SELECT pg_temp.act2('instance.create', jsonb_build_object(
  'type', 'https://conceptkernel.org/ontology/v3.11/core#Adoption',
  'https://conceptkernel.org/ontology/v3.11/core#adopts', 'urn:s106:second',
  'https://conceptkernel.org/ontology/v3.11/core#intoProject', 'urn:ckp:project:s106-two',
  'https://conceptkernel.org/ontology/v3.11/core#sourceDigest', repeat('a',64),
  'https://conceptkernel.org/ontology/v3.11/core#intoEpoch', 0)) r) x;
DROP TRIGGER s106_meanwhile ON ckp.adoption_pins;
DROP FUNCTION public.s106_meanwhile();
SELECT ckp._composed_shapes('s106-two') \g /dev/null
SELECT pg_temp.ok('what came into the law meanwhile is in the joined graph', count(*) > 0, count(*)::text)
  FROM pgrdf.sparql('SELECT ?t WHERE { GRAPH <urn:ckp:s106-two/shapes/composed> { <urn:s106:Late> a ?t } }');
SELECT pg_temp.ok('the marks name both extensions and both libraries',
  split_part(made_of, E'\n', 1) = concat_ws(' ', ckp.version(), pgrdf.version(), (SELECT string_agg(extversion, ' ' ORDER BY extname) FROM pg_extension WHERE extname IN ('pgck','pgrdf'))), split_part(made_of, E'\n', 1))
  FROM ckp.composed WHERE project = 's106-two';

-- E. Whoever creates or copies a graph has pgRDF's lock for the whole store. A call that read graphs
-- first and wanted that lock afterwards could wait for somebody who waits for it. The other session
-- only copies here: creating one locks more, and a call would wait there, whatever it did before.
SELECT pgrdf.add_graph('urn:s106:from'), pgrdf.add_graph('urn:s106:to') \g /dev/null
CREATE EXTENSION IF NOT EXISTS dblink;
SELECT public.dblink_connect('other', 'dbname='||current_database()||' user='||current_user),
       public.dblink_connect('door',  'dbname='||current_database()||' user='||current_user) \g /dev/null
SELECT public.dblink_exec('other', 'BEGIN') \g /dev/null
SELECT * FROM public.dblink('other', $$SELECT pgrdf.add_graph('urn:s106:held')$$) t(g bigint) \g /dev/null
SELECT pg_temp.ok('creating a graph takes the lock that a call through the door takes', count(*) = 1, count(*)::text)
  FROM pg_locks WHERE locktype = 'advisory' AND granted AND classid = 0 AND objid = 1885827684
   AND pid = (SELECT pid FROM public.dblink('other', 'SELECT pg_backend_pid()') t(pid int));
SELECT public.dblink_exec('other', 'ROLLBACK') \g /dev/null
CREATE TEMP TABLE door AS SELECT pid FROM public.dblink('door', 'SELECT pg_backend_pid()') t(pid int);
DO $$
DECLARE v_verb text; v_n int; v_at_lock boolean;
BEGIN
  FOREACH v_verb IN ARRAY ARRAY['affordances', 'surface.explain', 'surface.typecheck', 'surface.unshaped', 'surface.check', 'instance.validate',
                                'decision.record', 'instance.create', 'instance.update', 'kernel.propose_change', 'wave.open', 'kernel.germinate', 'CALL ckp.boot()'] LOOP
    PERFORM public.dblink_exec('other', 'BEGIN');
    PERFORM * FROM public.dblink('other', $q$SELECT pgrdf.copy_graph(pgrdf.graph_id('urn:s106:from'), pgrdf.graph_id('urn:s106:to'))$q$) t(n bigint);
    PERFORM public.dblink_exec('door', 'BEGIN');
    PERFORM * FROM public.dblink('door', $q$SELECT set_config('ckp.requester', 'local-kay-s106-two_a', true)||set_config('ckp.project', 's106-two', true)$q$) t(x text);
    PERFORM public.dblink_send_query('door', CASE WHEN v_verb LIKE 'CALL %' THEN v_verb ELSE format('SELECT ckp._dispatch_safe(%L, %L)', v_verb, CASE v_verb
      WHEN 'decision.record' THEN '{"topic":"waits","decision":"d","reason":"r"}'
      WHEN 'kernel.propose_change' THEN '{"op":"add_class","detail":{"class":"urn:ckp:s106-two/type/Waits"}}'
      WHEN 'wave.open' THEN '{"name":"s106-wave","goal":"g"}'
      WHEN 'instance.update' THEN '{"id":"no-such-record","patch":{"urn:x":"y"}}'
      ELSE '{"type":"https://conceptkernel.org/ontology/v3.11/core#Task"}' END) END);
    FOR i IN 1..150 LOOP
      v_at_lock := EXISTS (SELECT 1 FROM pg_locks l JOIN door d USING (pid) WHERE l.locktype = 'advisory' AND l.objid = 1885827684 AND NOT l.granted);
      EXIT WHEN v_at_lock OR public.dblink_is_busy('door') = 0;
      PERFORM pg_sleep(0.02);
    END LOOP;
    -- what it holds already: for boot that would be the law it has emptied
    SELECT count(DISTINCT c.oid) INTO v_n FROM pg_locks l JOIN door d USING (pid) JOIN pg_class c ON c.oid = l.relation
     WHERE c.relkind = 'r' AND c.relname ~ '^_pgrdf_quads_g[0-9]+$' AND l.granted;
    PERFORM public.dblink_exec('other', 'COMMIT');
    IF NOT v_at_lock THEN RAISE EXCEPTION 's106 FAIL: % goes on without the store''s lock and has % graphs', v_verb, v_n; END IF;
    IF v_n > 0 THEN RAISE EXCEPTION 's106 FAIL: % waits for the store while it holds % graphs', v_verb, v_n; END IF;
    RAISE NOTICE 's106 PASS (% waits before it has read a graph)', v_verb;
    PERFORM * FROM public.dblink_get_result('door') t(x text); PERFORM * FROM public.dblink_get_result('door') t(x text);
    PERFORM public.dblink_exec('door', 'ROLLBACK');
  END LOOP;
  PERFORM public.dblink_disconnect('door'); PERFORM public.dblink_disconnect('other');
END $$;
DROP EXTENSION dblink;
