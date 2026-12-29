-- s109_what_is_judged_is_what_is_kept.sql — A VALUE CANNOT ADD ANYTHING TO THE CHECK (0.6.0).
--
-- For the check a record is written out as statements. A text that begins like an IRI was written
-- as one without looking at the rest. So a value could end the statement and begin another: the
-- check then saw a property that the record does not have. Found by reading (pgck-6f).
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s109_a', 'bot', 'local-kay', 's109', 'x/s109') \g /dev/null
CREATE FUNCTION pg_temp.act(p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s109_a', true), set_config('ckp.project', 's109', true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's109 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's109 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.pen(p jsonb) RETURNS jsonb LANGUAGE sql AS
  $$ SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s109/type/Pen"}'::jsonb || p) $$;
CREATE FUNCTION pg_temp.dry(p jsonb) RETURNS jsonb LANGUAGE sql AS
  $$ SELECT pg_temp.act('instance.validate', '{"type":"urn:ckp:s109/type/Pen"}'::jsonb || p) $$;
CREATE FUNCTION pg_temp.pens() RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM ckp.instances WHERE body->>'type' = 'urn:ckp:s109/type/Pen' $$;

-- `name` is required, `note` takes anything
SELECT pg_temp.ok('a type of its own', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s109/type/Pen","properties":[{"path":"urn:s109:name","minCount":1},{"path":"urn:s109:note","minCount":0},{"path":"urn:s109:maker","minCount":0}]}}') r) x;
SELECT pg_temp.ok('without its name it is refused', r->>'ok' = 'false', r::text) FROM (SELECT pg_temp.pen('{"urn:s109:note":"x"}') r) x;

-- 1. A value that carries more statements is a text, for the check as well.
SELECT pg_temp.ok('a value cannot bring the missing name: '||w, r->>'ok' = 'false' AND r->>'error' ~ 'MinCount' AND NOT COALESCE((d->>'conforms')::boolean, false), r::text||d::text)
  FROM (SELECT w, pg_temp.pen(p) r, pg_temp.dry(p) d FROM (VALUES
    ('a value',             jsonb_build_object('urn:s109:note', 'urn:a> ; <urn:s109:name> "x" ; <urn:k> <urn:b')),
    ('one in a list',       jsonb_build_object('urn:s109:note', jsonb_build_array('urn:a', 'urn:a> ; <urn:s109:name> "x" ; <urn:k> <urn:b'))),
    ('one over two lines',  jsonb_build_object('urn:s109:note', E'urn:a>\n ; <urn:s109:name> "x" ;\r\n <urn:k> <urn:b'))) v(w, p)) x;

-- 2. The name of a property, of a type and of a record is an IRI or it is refused.
SELECT pg_temp.ok('refused by name: '||w, r->>'ok' = 'false' AND r->>'error' ~ 'not_an_iri' AND r->>'hint' ~ 'IRI', r::text)
  FROM (SELECT w, pg_temp.act(verb, p) r FROM (VALUES
    ('a property',           'instance.create',   jsonb_build_object('type', 'urn:ckp:s109/type/Pen', 'urn:k> <urn:v> ; <urn:s109:name> "x" ; <urn:k2', 'y')),
    ('a property, tried out','instance.validate', jsonb_build_object('type', 'urn:ckp:s109/type/Pen', 'urn:k> <urn:v> ; <urn:s109:name> "x" ; <urn:k2', 'y')),
    ('another record''s',    'instance.create',   jsonb_build_object('type', 'urn:ckp:s109/type/Pen', 'urn:s109:name', 'n', 'urn:k> <urn:v> . <urn:other:record> <urn:s109:name> "not said" . <urn:z> <urn:k3', 'y'))
  ) v(w, verb, p)) x;
DO $$
DECLARE v record;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s109_a', true), set_config('ckp.project', 's109', true);
  FOR v IN SELECT * FROM (VALUES
     ('a record''s id',  's109-x> <urn:p> <urn:o', '{"type":"urn:ckp:s109/type/Pen","urn:s109:name":"n"}'::jsonb),
     ('a record''s @id', 's109-y', '{"type":"urn:ckp:s109/type/Pen","urn:s109:name":"n","@id":"urn:y> <urn:p> <urn:o"}'),
     ('an id with a space', 's109 z', '{"type":"urn:ckp:s109/type/Pen","urn:s109:name":"n"}')) t(w, id, body) LOOP
    BEGIN
      PERFORM ckp.seal(v.id, v.body);
      RAISE EXCEPTION 'it was kept';
    EXCEPTION WHEN OTHERS THEN PERFORM pg_temp.ok('refused by name: '||v.w, SQLERRM ~ 'not_an_iri', SQLERRM); END;
  END LOOP;
END $$;
SELECT pgrdf.shmem_reset() \g /dev/null
SELECT pg_temp.ok('nothing of all that is kept', pg_temp.pens() = 0, pg_temp.pens()::text);
SELECT pg_temp.ok('and nothing about another record in what questions read', count(*) = 0, count(*)::text)
  FROM pgrdf.sparql('SELECT ?s ?o WHERE { GRAPH <urn:ckp:s109/instances> { ?s <urn:s109:name> ?o } }');

-- 3. What is an IRI stays one, and an odd text is kept as it was sent.
SELECT pg_temp.ok('a sound pen is kept', r->>'ok' = 'true', r::text) FROM (SELECT pg_temp.pen(jsonb_build_object('urn:s109:name', 'n',
  'urn:s109:maker', jsonb_build_array('https://example.org/a?b=c#d', 'mailto:kay@example.org', 'kernel:s109'), 'urn:s109:note', E'see:this "and" <that>\\\r\n> .')) r) x;
SELECT pg_temp.ok('its text is unchanged', body->>'urn:s109:note' = E'see:this "and" <that>\\\r\n> .', body::text) FROM ckp.instances WHERE body->>'type' = 'urn:ckp:s109/type/Pen';
SELECT pg_temp.ok('its makers are IRIs for the check, the note is a text', t LIKE '%<https://example.org/a?b=c#d> .%' AND t LIKE '%<mailto:kay@example.org> .%' AND t LIKE '%<kernel:s109> .%' AND t LIKE '%"see:this%', t)
  FROM (SELECT ckp._body_to_ttl(body, 'urn:s', NULL) t FROM ckp.instances WHERE body->>'type' = 'urn:ckp:s109/type/Pen') x;

-- 4. An old record that has such a name stays readable and writes nothing false.
SELECT ckp._project_instance_spine('s109-old', '{"type":"urn:ckp:s109/type/Pen","@id":"urn:s109:old","urn:s109:note":"kept","urn:k> <urn:v> . <urn:other:record> <urn:s109:name> \"not said\" . <urn:z> <urn:k3":"y"}', 's109') \g /dev/null
SELECT pg_temp.ok('an old record cannot speak for another one either', count(*) FILTER (WHERE j->>'s' = 'urn:other:record') = 0 AND count(*) FILTER (WHERE j->>'o' = 'kept') = 1, count(*)::text)
  FROM pgrdf.sparql('SELECT ?s ?p ?o WHERE { GRAPH <urn:ckp:s109/instances> { ?s ?p ?o } }') j;
