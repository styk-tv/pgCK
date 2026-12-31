-- s111_what_a_client_can_build_on.sql — A REFUSAL SAYS WHAT WAS WRONG, A QUESTION MAKES NOTHING (0.6.1).
--
-- A refused record carries the same list as instance.validate. A question about a kernel that is not
-- there made two empty graphs for it, and it was listed from then on. And any workspace could put a
-- module into the rules of another one's kernel, or take one out.
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s111_a', 'bot', 'local-kay', 's111', 'x/s111'), ckp.arrive('local-zoe-s111z_a', 'bot', 'local-zoe', 's111z', 'x/s111z') \g /dev/null
CREATE FUNCTION pg_temp.act(p_verb text, p_payload jsonb, p_kernel text DEFAULT 's111', p_who text DEFAULT 'local-kay-s111_a') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's111 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's111 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE FUNCTION pg_temp.said(p_graph text, p_s text) RETURNS bigint LANGUAGE sql AS
  $$ SELECT count(*) FROM pgrdf.sparql(format('SELECT ?o WHERE { GRAPH <%s> { <%s> ?p ?o } }', p_graph, p_s)) $$;
-- a record as it is after p_after was answered
CREATE FUNCTION pg_temp.rec(p_id text, p_after jsonb) RETURNS SETOF ckp.instances LANGUAGE plpgsql VOLATILE AS
  $$ BEGIN RETURN QUERY SELECT * FROM ckp.instances WHERE id = p_id; END $$;
-- the list without the name of the record, which a dry run does not have
CREATE FUNCTION pg_temp.wrong(r jsonb) RETURNS jsonb LANGUAGE sql AS
  $$ SELECT jsonb_agg(v - 'focusNode' ORDER BY v->>'resultPath', v->>'sourceConstraintComponent') FROM jsonb_array_elements(r->'violations') v $$;

-- volatile, so it sees what the statement around it has made
CREATE FUNCTION pg_temp.made() RETURNS text LANGUAGE plpgsql VOLATILE AS
  $$ BEGIN RETURN (SELECT string_agg(iri, ' ') FROM (SELECT iri FROM pgrdf._pgrdf_graphs EXCEPT SELECT iri FROM before) x); END $$;

-- 1. A question makes nothing, and a kernel that is not there is judged by the law alone.
CREATE TEMP TABLE before AS SELECT iri FROM pgrdf._pgrdf_graphs;
SELECT pg_temp.ok('a question about no kernel: '||verb, r->>'ok' = 'true'
                  AND pg_temp.made() IS NULL, pg_temp.made()||r::text)
  FROM (SELECT verb, pg_temp.act(verb, payload, 's111-nobody') r FROM (VALUES
    ('surface.check', '{}'::jsonb), ('surface.declared', jsonb_build_object('type', pg_temp.c('Decision'))),
    ('surface.explain', jsonb_build_object('type', pg_temp.c('Decision'))), ('surface.typecheck', jsonb_build_object('type', pg_temp.c('Decision'))),
    ('surface.unshaped', '{}'), ('surface.grounding', '{}'), ('adoption.check', '{}'), ('instances.count', '{}'),
    ('instance.query', jsonb_build_object('type', pg_temp.c('Decision')))) v(verb, payload)) x;
SELECT pg_temp.ok('and the law answers', t->>'admitted' = 'true' AND t->>'shaped' = 'true' AND t->>'surface' = 'urn:ckp:core' AND t->>'surfaceDigest' = ckp._surface_digest(pgrdf.graph_id('urn:ckp:core'))
                  AND d->'declared' ? 'topic' AND e->'properties' @> '[{"name":"topic"}]' AND (s->>'composed_nodeshapes')::int > 20, concat_ws(' ', t, d, s))
  FROM (SELECT pg_temp.act('surface.typecheck', jsonb_build_object('type', pg_temp.c('Decision')), 's111-nobody') t,
               pg_temp.act('surface.declared',  jsonb_build_object('type', pg_temp.c('Decision')), 's111-nobody') d,
               pg_temp.act('surface.explain',   jsonb_build_object('type', pg_temp.c('Decision')), 's111-nobody') e,
               pg_temp.act('surface.check', '{}', 's111-nobody') s) x;
SELECT pg_temp.ok('no graph more than before', pg_temp.made() IS NULL, pg_temp.made());

-- 2. Which rules answered.
SELECT pg_temp.ok(verb||' names its rules', r->>'surface' = 'urn:ckp:s111/shapes/composed' AND r->>'surfaceDigest' ~ '^[0-9a-f]{64}$'
                  AND r->>'surfaceDigest' = pg_temp.act('surface.typecheck', jsonb_build_object('type', pg_temp.c('Decision')))->>'surfaceDigest', r::text)
  FROM (SELECT verb, pg_temp.act(verb, jsonb_build_object('type', pg_temp.c('Decision'))) r FROM (VALUES ('surface.declared'), ('surface.explain')) v(verb)) x;

-- 3. A word is no short form.
SELECT pg_temp.ok(verb||': '||said, r->>'ok' = 'false' AND r->>'error' = want, r::text)
  FROM (SELECT *, pg_temp.act(verb, jsonb_build_object('type', said)) r
          FROM (VALUES ('surface.typecheck'), ('surface.declared'), ('surface.explain')) v(verb),
               (VALUES ('Thing', 'type_must_be_iri'), ('ckp:Project', 'type_is_a_curie')) w(said, want)) x;

-- 4. What the shapes refuse, they refuse with the list.
SELECT pg_temp.ok('a type', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:ckp:s111/type/Pen","properties":[{"path":"urn:ckp:s111/type/name","minCount":1,"maxCount":1},{"path":"urn:ckp:s111/type/size","minCount":1,"datatype":"http://www.w3.org/2001/XMLSchema#integer"}]}}') r) x;
CREATE TEMP TABLE pen AS SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Pen","name":"A","size":1}') r;
SELECT pg_temp.ok('a good record has no list', r->>'ok' = 'true' AND NOT r ? 'violations', r::text) FROM pen;
SELECT pg_temp.ok('a refused '||w||' lists what is wrong', r->>'ok' = 'false' AND r->>'refused' = 'true' AND r->>'sqlstate' = 'P0001'
                  AND r->>'error' LIKE 'ckp.seal: payload fails the composed shape gate: %' AND r->>'hint' LIKE '%MinCount%'
                  AND jsonb_array_length(r->'violations') = 1 AND pg_temp.wrong(r) = pg_temp.wrong(v)
                  AND r->'violations'->0->>'resultPath' = 'urn:ckp:s111/type/size', concat_ws(' ', r, v))
  FROM (SELECT 'record' w, pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Pen","name":"B"}') r,
               pg_temp.act('instance.validate', '{"type":"urn:ckp:s111/type/Pen","name":"B"}') v
        UNION ALL
        SELECT 'change', pg_temp.act('instance.update', jsonb_build_object('id', (SELECT r->>'id' FROM pen), 'patch', '{"size":null}'::jsonb)),
               pg_temp.act('instance.validate', '{"type":"urn:ckp:s111/type/Pen","name":"A","size":null}')) x;
SELECT pg_temp.ok('all of it', jsonb_array_length(r->'violations') = 2 AND pg_temp.wrong(r) = pg_temp.wrong(v), concat_ws(' ', r, v))
  FROM (SELECT pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Pen"}') r, pg_temp.act('instance.validate', '{"type":"urn:ckp:s111/type/Pen"}') v) x;
SELECT pg_temp.ok('the message of a link as well', r->>'ok' = 'false' AND jsonb_array_length(r->'violations') = 2, r::text)
  FROM (SELECT pg_temp.act('notify', '{"type":"urn:ckp:s111/type/Pen","from":"urn:s111:a","to":"urn:s111:b","predicate":"p","body":"b"}') r) x;
SELECT pg_temp.ok('no list when no shape judged: '||w, r->>'ok' = 'false' AND NOT r ? 'violations', r::text) FROM (VALUES
  ('an unknown type',   pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Ink","name":"A"}')),
  ('a word for a type', pg_temp.act('instance.create', '{"type":"Pen"}')),
  ('an unknown record', pg_temp.act('instance.update', '{"id":"nothing","patch":{"name":"A"}}')),
  ('an unknown field',  pg_temp.act('instance.update', jsonb_build_object('id', (SELECT r->>'id' FROM pen), 'patch', '{"colour":"A"}'::jsonb))),
  ('somebody else''s',  pg_temp.act('instance.update', jsonb_build_object('id', (SELECT r->>'id' FROM pen), 'patch', '{"name":"A"}'::jsonb), 's111z', 'local-zoe-s111z_a')),
  ('an unknown verb',   pg_temp.act('s111.nothing', '{}'))) v(w, r);

-- 5. A kernel's rules are its own: who may adopt for it, and take back.
SELECT pgrdf.parse_turtle(format('@prefix sh: <http://www.w3.org/ns/shacl#> . <urn:s111:%s:S> a sh:NodeShape ; sh:targetClass <urn:s111:%s:T> .', m, m), pgrdf.add_graph('urn:ckp:module:s111-'||m))
  FROM (VALUES ('a'), ('b'), ('c')) v(m) \g /dev/null
CREATE FUNCTION pg_temp.adopt(p_module text, p_who text, p_into text DEFAULT 'urn:ckp:project:s111') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s111-'||p_module,
    'intoProject', p_into, 'sourceDigest', repeat('a', 64), 'intoEpoch', 0), p_who, CASE p_who WHEN 's111' THEN 'local-kay-s111_a' ELSE 'local-zoe-s111z_a' END) $$;
CREATE FUNCTION pg_temp.drop_it(p_ref text, p_who text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', p_ref), p_who, CASE p_who WHEN 's111' THEN 'local-kay-s111_a' ELSE 'local-zoe-s111z_a' END) $$;
CREATE FUNCTION pg_temp.has() RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(string_agg(right(m, 1), '' ORDER BY m), '') FROM unnest(ckp._adopted_graphs('s111')) m $$;
CREATE TEMP TABLE took AS SELECT m, pg_temp.adopt(m, 's111') r FROM (VALUES ('a'), ('b')) v(m);
SELECT pg_temp.ok('a workspace adopts for itself', bool_and(r->>'ok' = 'true') AND pg_temp.has() = 'ab', string_agg(r::text, ' ')) FROM took;
SELECT pg_temp.ok('nobody adopts for another, written '||f, r->>'ok' = 'false' AND r->>'refused' = 'true' AND r->>'sqlstate' = '42501'
                  AND r->>'error' LIKE 'ckp.seal: not_your_workspace — %' AND r->>'hint' IS NOT NULL AND pg_temp.has() = 'ab', r::text)
  FROM (SELECT f, pg_temp.adopt('c', 's111z', f) r FROM (VALUES ('urn:ckp:project:s111'), ('urn:ckp:project/s111'), ('urn:ckp:s111'), ('urn:ckp:s111/kernel/ck')) v(f)) x;
SELECT pg_temp.ok('nor moves an adoption there', r->>'ok' = 'false' AND r->>'code' = 'governed_record' AND pg_temp.has() = 'ab', r::text)
  FROM (SELECT pg_temp.act('instance.update', jsonb_build_object('id', pg_temp.adopt('c', 's111z', 'urn:ckp:project:s111z')->>'id',
                 'patch', '{"intoProject":"urn:ckp:project:s111"}'::jsonb), 's111z', 'local-zoe-s111z_a') r) x;
SELECT pg_temp.ok('nor takes one out', r->>'ok' = 'false' AND r->>'error' LIKE 'ckp.seal: not_your_workspace — %' AND pg_temp.has() = 'ab', r::text)
  FROM (SELECT pg_temp.drop_it('ckp://Adoption#'||(r->>'id'), 's111z') r FROM took WHERE m = 'a') x;
SELECT pg_temp.ok('nor declares any other record replaced', r->>'ok' = 'false' AND r->>'error' LIKE 'ckp.seal: not_your_record — %', r::text)
  FROM (SELECT pg_temp.drop_it('ckp://Pen#'||(r->>'id'), 's111z') r FROM pen) x;
-- Not before that kernel is there either: it would be judged by it from its first day.
SELECT pg_temp.ok('nor for a kernel that is not there: '||f, r->>'ok' = 'false' AND r->>'error' LIKE 'ckp.seal: unknown_kernel — %' AND r->>'code' = 'unknown_kernel'
                  AND r->>'sqlstate' = '42704' AND r->>'hint' LIKE '%urn:ckp:project:%', r::text)
  FROM (SELECT f, pg_temp.adopt('a', 's111z', f) r FROM (VALUES ('urn:ckp:project:s111-nobody'), ('urn:ckp:s111/kernel'), ('urn:ckp:project:s111:x'), ('s111')) v(f)) x;
SELECT ckp.arrive('local-kay-s111-nobody_a', 'bot', 'local-kay', 's111-nobody', 'x/nobody') \g /dev/null
SELECT pg_temp.ok('so its first day is as empty as any', ckp._kernel_owner('s111-nobody') IS NOT NULL AND ckp._adopted_graphs('s111-nobody') = '{}');
-- A script in the database may still prepare a kernel. It has no login, and is told.
SELECT pg_temp.ok('a script is told, as before', r->>'ok' = 'true' AND r->'reference'->>'targetHasGraphs' = 'false', r::text)
  FROM (SELECT pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s111-a', 'intoProject', f,
          'sourceDigest', repeat('a', 64), 'intoEpoch', 0), 's111', 'svc:s111') r FROM (VALUES ('urn:ckp:project:s111-later'), ('urn:ckp:s111/kernel')) v(f)) x;
-- A workspace may have any name, also the word the IRIs are made of.
SELECT ckp.arrive('local-kay-project_a', 'bot', 'local-kay', 'project', 'x/project') \g /dev/null
SELECT pg_temp.ok('a workspace called project, written '||f, r->>'ok' = 'false' AND r->>'code' = 'not_your_workspace' AND r->>'kernel' = 'project' AND ckp._adopted_graphs('project') = '{}', r::text)
  FROM (SELECT f, pg_temp.adopt('c', 's111z', f) r FROM (VALUES ('urn:ckp:project:project'), ('urn:ckp:project/project'), ('urn:ckp:project'), ('urn:ckp:project/kernel/ck')) v(f)) x;
-- What replaces a record names one that is there.
SELECT pg_temp.ok('nothing is replaced before it is made', r->>'ok' = 'false' AND r->>'code' = 'unknown_instance' AND r->>'sqlstate' = '42704' AND r->>'id' = 'urn:ckp:instance:s111-later', r::text)
  FROM (SELECT pg_temp.drop_it('urn:ckp:instance:s111-later', 's111z') r) x;

-- A kernel that was loaded and never made belongs to its workspace as well.
SELECT pgrdf.parse_turtle('<urn:s111:l> <urn:s111:is> <urn:s111:loaded> .', pgrdf.add_graph('urn:ckp:s111-loaded/kernel/ck')) \g /dev/null
SELECT ckp.arrive('local-kay-s111-loaded_a', 'bot', 'local-kay', 's111-loaded', 'x/loaded') \g /dev/null
SELECT pg_temp.ok('a loaded kernel is not open to others', z->>'code' = 'not_your_workspace' AND k->>'ok' = 'true', concat_ws(' ', z, k))
  FROM (SELECT pg_temp.adopt('a', 's111z', 'urn:ckp:project:s111-loaded') z, pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Adoption'),
          'adopts', 'urn:ckp:module:s111-a', 'intoProject', 'urn:ckp:project:s111-loaded', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0), 's111-loaded', 'local-kay-s111-loaded_a') k) x;

-- What an adoption or a supersession says is fixed. Zoe made one of each for this kernel when everybody
-- could, and whoever makes a record may change it: that moved a module out, or one back in.
INSERT INTO ckp.instances (id, body) SELECT 's111-old-'||n, more || jsonb_build_object('type', pg_temp.c(t), '@id', 'ckp://'||t||'#s111-old-'||n,
    pg_temp.c('createdBy'), 'urn:ckp:participant:local-zoe-s111z', pg_temp.c('producedBy'), 'urn:ckp:s111z/kernel/ck')
  FROM (VALUES ('in', 'Adoption', jsonb_build_object(pg_temp.c('adopts'), 'urn:ckp:module:s111-c', pg_temp.c('intoProject'), 'urn:ckp:project:s111', pg_temp.c('sourceDigest'), repeat('a', 64), pg_temp.c('intoEpoch'), 0)),
               ('gone', 'Adoption', jsonb_build_object(pg_temp.c('adopts'), 'urn:ckp:module:s111-d', pg_temp.c('intoProject'), 'urn:ckp:project:s111', pg_temp.c('sourceDigest'), repeat('a', 64), pg_temp.c('intoEpoch'), 0)),
               ('out', 'Supersession', jsonb_build_object(pg_temp.c('supersedes'), 'ckp://Adoption#s111-old-gone'))) v(n, t, more);
SELECT pg_temp.ok('as they were made before', pg_temp.has() = 'abc', pg_temp.has());
CREATE FUNCTION pg_temp.patch(p_id text, p_patch jsonb, p_who text DEFAULT 's111z') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.update', jsonb_build_object('id', p_id, 'patch', p_patch), p_who, CASE p_who WHEN 's111' THEN 'local-kay-s111_a' ELSE 'local-zoe-s111z_a' END) $$;
SELECT pg_temp.ok('who made it does not change it: '||w, r->>'ok' = 'false' AND r->>'code' = want AND pg_temp.has() = 'abc', r::text) FROM (VALUES
  ('where it belongs',   'governed_record',    pg_temp.patch('s111-old-in',  '{"intoProject":"urn:ckp:project:s111z"}')),
  ('which module it is', 'governed_record',    pg_temp.patch('s111-old-in',  '{"adopts":"urn:ckp:module:s111-d"}')),
  ('what it replaces',   'governed_record',    pg_temp.patch('s111-old-out', '{"supersedes":"ckp://Adoption#s111-old-in"}')),
  ('its digest',         'not_your_workspace', pg_temp.patch('s111-old-in',  jsonb_build_object('sourceDigest', repeat('b', 64))))) v(w, want, r);
SELECT pg_temp.ok('nor does the kernel itself', r->>'code' = 'governed_record' AND r->>'hint' LIKE '%Supersession%' AND pg_temp.has() = 'abc', r::text)
  FROM (SELECT pg_temp.patch((SELECT r->>'id' FROM took WHERE m = 'a'), '{"adopts":"urn:ckp:module:s111-c"}', 's111') r) x;
SELECT pg_temp.ok('its digest it may', r->>'ok' = 'true', r::text) FROM (SELECT pg_temp.patch((SELECT r->>'id' FROM took WHERE m = 'a'), jsonb_build_object('sourceDigest', repeat('a', 64)), 's111') r) x;
SELECT pg_temp.ok('and it takes out what another one made', r->>'ok' = 'true' AND pg_temp.has() = 'ab', r::text) FROM (SELECT pg_temp.drop_it('ckp://Adoption#s111-old-in', 's111') r) x;
DO $$
DECLARE C text := pg_temp.c(''); b jsonb := jsonb_build_object('type', C||'Adoption', '@id', 'ckp://Adoption#s111-script', C||'adopts', 'urn:ckp:module:s111-a', C||'intoProject', 'urn:ckp:project:s111-script', C||'sourceDigest', repeat('a', 64), C||'intoEpoch', 0);
        v text;
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s111', true), set_config('ckp.project', 's111', true);
  PERFORM ckp.seal('s111-script', b);
  PERFORM ckp.seal('s111-script', b || jsonb_build_object(C||'sourceDigest', repeat('b', 64)));
  BEGIN PERFORM ckp.seal('s111-script', b || jsonb_build_object('type', C||'Signal')); EXCEPTION WHEN insufficient_privilege THEN v := SQLERRM; END;
  PERFORM pg_temp.ok('a script with a fixed name may run again', (SELECT body->>(C||'sourceDigest') FROM ckp.instances WHERE id = 's111-script') = repeat('b', 64));
  PERFORM pg_temp.ok('and it stays an adoption', v LIKE '%governed_record%' AND (SELECT body->>'type' FROM ckp.instances WHERE id = 's111-script') = C||'Adoption', v);
END $$;

-- 6. What was adopted, asked for one module or for all.
SELECT pg_temp.ok('all modules without a field', r->>'ok' = 'true' AND jsonb_array_length(r->'modules') = 2, r::text) FROM (SELECT pg_temp.act('adoption.check', '{}') r) x;
SELECT pg_temp.ok('the one that is named', r->>'ok' = 'true' AND jsonb_array_length(r->'modules') = 1 AND r->'modules'->0->>'module' = 'urn:ckp:module:s111-b'
                  AND r->'modules'->0->>'exists' = 'true' AND r->>'drifted' = 'false', r::text)
  FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-b","action":"adoption.check","timestamp":"2026-12-29T00:00:00Z","req":"1"}') r) x;
SELECT pg_temp.ok('one that is not adopted is no error', r->>'ok' = 'true' AND r->'modules' = '[]', r::text) FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-c"}') r) x;
-- 0.6.4: and what an adoption of it needs, without a check of everything and a dry run
SELECT pg_temp.ok('what it is here', r->'available'->>'sourceDigest' = (SELECT source_sha256 FROM pgrdf._pgrdf_graphs WHERE iri = 'urn:ckp:module:s111-c') AND r->'available' ? 'structuralDigest', r::text) FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-c"}') r) x;
SELECT pg_temp.ok('null when it is not here, and nothing is made by asking', r->'available' = 'null' AND pgrdf.graph_id('urn:ckp:module:s111-none') IS NULL, r::text) FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-none"}') r) x;
SELECT pg_temp.ok('not said of one that is adopted, or of all', NOT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-b"}') ? 'available' AND NOT pg_temp.act('adoption.check', '{}') ? 'available');
SELECT pg_temp.ok('the epoch is the same everywhere', a->'epoch' = s->'epoch' AND m->'epoch' = s->'epoch' AND jsonb_typeof(s->'epoch') = 'number', concat_ws(' ', a->'epoch', m->'epoch', s->'epoch'))
  FROM (SELECT pg_temp.act('adoption.check', '{}') a, pg_temp.act('authority.mine', '{}') m, pg_temp.act('surface.check', '{}') s) x;
SELECT pg_temp.ok('a field it does not know: '||w, r->>'ok' = 'false' AND r->>'error' = want AND r->>'hint' ~ f, r::text) FROM (VALUES
  ('module',      'invalid_param', 'module', pg_temp.act('adoption.check', '{"module":"urn:ckp:module:s111-b"}')),
  ('a number',    'invalid_param', 'adopts', pg_temp.act('adoption.check', '{"adopts":7}')),
  ('no IRI',      'not_an_iri',    'adopts', pg_temp.act('adoption.check', '{"adopts":"s111 b"}'))) v(w, want, f, r);
SELECT pg_temp.ok('how often a module was loaded', r->'reference' ? 'sourceLoads' AND (r->'reference'->>'sourceLoads')::int = 1, r::text)
  FROM (SELECT pg_temp.act('instance.validate', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s111-c', 'intoProject', 'urn:ckp:project:s111', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0)) r) x;
SELECT pg_temp.ok('and null where nobody noted it', r->'reference' ? 'sourceLoads' AND r->'reference'->'sourceLoads' = 'null', r::text)
  FROM (SELECT pg_temp.act('instance.validate', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s111-none', 'intoProject', 'urn:ckp:project:s111', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0)) r) x;

-- A replaced claim about a module is not the one that is compared, and every name of a record counts.
SELECT pg_temp.ok('taken back by its other name', r->>'ok' = 'true' AND pg_temp.has() = 'b', r::text)
  FROM (SELECT pg_temp.drop_it('urn:ckp:instance:'||(r->>'id'), 's111') r FROM took WHERE m = 'a') x;
DO $$
DECLARE
  C   text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v   text;
  r   jsonb;
  v_b text := (SELECT 'ckp://Adoption#'||(t.r->>'id') FROM took t WHERE m = 'b');
BEGIN
  -- a newer claim with another digest is made and taken back: the first one counts again
  r := pg_temp.act('instance.create', jsonb_build_object('type', C||'Adoption', 'adopts', 'urn:ckp:module:s111-b', 'intoProject', 'urn:ckp:project:s111', 'sourceDigest', repeat('b', 64), 'intoEpoch', 0));
  r := pg_temp.drop_it('ckp://Adoption#'||(r->>'id'), 's111');
  v := pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-b"}')->'modules'->0->>'sourceDigest';
  PERFORM pg_temp.ok('the claim in force is compared', v = repeat('a', 64), v);
  -- and what another kernel says about the same module is not this one's
  r := pg_temp.act('instance.create', jsonb_build_object('type', C||'Adoption', 'adopts', 'urn:ckp:module:s111-b', 'intoProject', 'urn:ckp:project:s111z', 'sourceDigest', repeat('c', 64), 'intoEpoch', 0), 's111z', 'local-zoe-s111z_a');
  v := pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-b"}')->'modules'->0->>'sourceDigest';
  PERFORM pg_temp.ok('and it is this kernel''s', r->>'ok' = 'true' AND v = repeat('a', 64), v);
END $$;

-- There is one way to end an adoption. Retired it was answered with ok and stayed in force.
CREATE TEMP TABLE again AS SELECT pg_temp.adopt('c', 's111') r;
SELECT pg_temp.ok('a module once more', r->>'ok' = 'true' AND pg_temp.has() = 'bc', r::text) FROM again;
SELECT pg_temp.ok('an adoption is not retired', r->>'ok' = 'false' AND r->>'code' = 'governed_record' AND r->>'hint' LIKE '%Supersession%ckp://Adoption#%' AND pg_temp.has() = 'bc', r::text)
  FROM (SELECT pg_temp.act('instance.retire', jsonb_build_object('id', r->>'id', 'reason', 'not needed')) r FROM again) x;
CREATE TEMP TABLE gone AS SELECT pg_temp.drop_it('ckp://Adoption#'||(r->>'id'), 's111') r FROM again;
SELECT pg_temp.ok('it is replaced', r->>'ok' = 'true' AND pg_temp.has() = 'b', r::text) FROM gone;
SELECT pg_temp.ok('and that is not retired either', r->>'ok' = 'false' AND r->>'code' = 'governed_record' AND r->>'hint' LIKE '%Adopt the module again%', r::text)
  FROM (SELECT pg_temp.act('instance.retire', jsonb_build_object('id', r->>'id', 'reason', 'not needed')) r FROM gone) x;

-- A module that is gone is not "unchanged", and asking for it does not bring it back.
BEGIN;
SELECT pgrdf.drop_graph(pgrdf.graph_id('urn:ckp:module:s111-b')) \g /dev/null
SELECT pg_temp.ok('a module that is gone', r->>'ok' = 'true' AND r->'modules'->0->>'exists' = 'false' AND r->'modules'->0->>'drifted' = 'true' AND r->>'drifted' = 'true'
                  AND r->'modules'->0->'graphDigestNow' = 'null' AND r->'modules'->0->>'graphDigestPinned' IS NOT NULL
                  AND pgrdf.graph_id('urn:ckp:module:s111-b') IS NULL, r::text) FROM (SELECT pg_temp.act('adoption.check', '{}') r) x;
DELETE FROM ckp.adoption_pins WHERE graph_iri = 'urn:ckp:module:s111-b';
SELECT pg_temp.ok('and nothing to compare it with is said to be unknown', r->'modules'->0->>'exists' = 'false' AND r->'modules'->0->'drifted' = 'null' AND r->'drifted' = 'null', r::text)
  FROM (SELECT pg_temp.act('adoption.check', '{}') r) x;
SELECT pg_temp.ok('its rules are not left out in silence', r->>'ok' = 'false' AND r->>'error' LIKE '%absent or empty%' AND pgrdf.graph_id('urn:ckp:module:s111-b') IS NULL, r::text)
  FROM (SELECT pg_temp.act('surface.typecheck', jsonb_build_object('type', pg_temp.c('Decision'))) r) x;
ROLLBACK;
SELECT pgrdf.shmem_reset() \g /dev/null

-- 7. A built-in verb is not computed by a formula either, and a plan is run as what it is.
DO $$
DECLARE v text;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s111_a', true), set_config('ckp.project', 's111', true);
  BEGIN
    PERFORM ckp.register_derived_affordance(jsonb_build_object('proposalDetail', jsonb_build_object('verb', 'kernel.vote', 'formula', 'sum', 'scope',
      jsonb_build_object('type', 'urn:ckp:s111/type/Pen', 'about_prop', 'urn:ckp:s111/type/name'))), 's111', 0);
  EXCEPTION WHEN insufficient_privilege THEN v := SQLERRM; END;
  PERFORM pg_temp.ok('no formula for a built-in verb', v LIKE '%verb_is_built_in%' AND ckp.registry_lookup('s111', 'kernel.vote')->>'kernel' = 'pgck', v);
END $$;
INSERT INTO ckp.plans (kernel, verb, epoch, plan) SELECT 's111', 's111.odd', epoch, '{"kind":"sparql","statement":"SELECT 1 AS n","params":[]}' FROM ckp.kernel_epoch WHERE kernel = 's111';
SELECT pg_temp.ok('a question to the store is not run as SQL', r->>'ok' = 'false' AND r->>'error' = 'no_plan', r::text) FROM (SELECT ckp.plan_exec('s111', 's111.odd', '{}') r) x;
DELETE FROM ckp.plans WHERE kernel = 's111' AND verb = 's111.odd';

-- 8. A type may be named with colons alone. Its record is in the graph like any other.
SELECT pg_temp.ok('a type with colons', r->>'state' = 'applied', r::text) FROM (SELECT pg_temp.act('kernel.propose_change',
  '{"op":"add_class","detail":{"class":"urn:s111:Pen","properties":[{"path":"urn:s111:name","minCount":1}]}}') r) x;
SELECT pg_temp.ok('its fields have short names', d->'declared' = '{"name":"urn:s111:name"}' AND v->>'conforms' = 'true' AND v->'warnings' = '[]', concat_ws(' ', d, v))
  FROM (SELECT pg_temp.act('surface.declared', '{"type":"urn:s111:Pen"}') d, pg_temp.act('instance.validate', '{"type":"urn:s111:Pen","name":"A"}') v) x;
CREATE TEMP TABLE nib AS SELECT t, pg_temp.act('instance.create', jsonb_build_object('type', t, 'name', 'A', 'colour', 'red')) r FROM (VALUES ('urn:s111:Pen')) v(t);
SELECT pg_temp.ok('its record is in the graph', r->>'ok' = 'true' AND r->>'id' LIKE 'pen-%' AND i.body->>'@id' = 'ckp://Pen#'||i.id AND i.body->>'urn:s111:colour' = 'red'
                  AND pg_temp.said('urn:ckp:s111/instances', i.body->>'@id') > 5, concat_ws(' ', r, i.body)) FROM nib JOIN ckp.instances i ON i.id = r->>'id';
SELECT pg_temp.ok('and it is changed by its short names', r->>'ok' = 'true' AND i.body->>'urn:s111:name' = 'B', r::text)
  FROM (SELECT pg_temp.act('instance.update', jsonb_build_object('id', n.r->>'id', 'patch', '{"name":"B"}'::jsonb)) r, n.r->>'id' id FROM nib n) x, LATERAL (SELECT * FROM pg_temp.rec(x.id, x.r)) i;
SELECT pg_temp.ok('names with a path are as they were', ckp._local_name('urn:ckp:s111/type/Pen') = 'Pen' AND ckp._local_name('https://e.org/a#b') = 'b' AND ckp._local_name('urn:a:b/c:d') = 'c:d'
                  AND ckp._local_name('ckp://Pen#x') = 'x');

-- 9. A refusal has its code in a field of its own, whether a verb gave it or the seal.
SELECT pg_temp.ok('the code of '||w, r->>'ok' = 'false' AND r->>'refused' = 'true' AND r->>'code' = want, r::text) FROM (VALUES
  ('a shape',            'shape_violation',   pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Pen"}')),
  ('a shape, on update', 'shape_violation',   pg_temp.act('instance.update', jsonb_build_object('id', (SELECT r->>'id' FROM pen), 'patch', '{"size":null}'::jsonb))),
  ('an unknown type',    'type_not_admitted', pg_temp.act('instance.create', '{"type":"urn:ckp:s111/type/Ink","name":"A"}')),
  ('an unknown record',  'unknown_instance',  pg_temp.act('instance.update', '{"id":"nothing","patch":{"name":"A"}}')),
  ('reading one',        'unknown_instance',  pg_temp.act('instance.get', '{"id":"nothing"}')),
  ('reading none',       'id_required',       pg_temp.act('instance.get', '{}')),
  ('a filter, no list',  'invalid_param',     pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","filter":{"op":"eq","value":"A"}}')),
  ('a filter of words',  'invalid_operator',  pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","filter":["name"]}')),
  ('one without an op',  'invalid_operator',  pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","filter":[{"key":"name","value":"A"}]}')),
  ('a limit in words',   'invalid_param',     pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","limit":"all"}')),
  ('an unknown field',   'invalid_param',     pg_temp.act('adoption.check', '{"module":"x"}')),
  ('a governed record',  'governed_record',   pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Seat'))))) v(w, want, r);
SELECT pg_temp.ok('whose it is, as fields: '||w, r->>'code' = want AND r->>'kernel' = 's111' AND (want = 'not_your_workspace' OR r->>'type' = 'urn:ckp:s111/type/Pen' AND r ? 'id'), r::text) FROM (VALUES
  ('a module', 'not_your_workspace', pg_temp.adopt('c', 's111z')),
  ('a record', 'not_your_record',    pg_temp.act('instance.update', jsonb_build_object('id', (SELECT r->>'id' FROM pen), 'patch', '{"name":"A"}'::jsonb), 's111z', 'local-zoe-s111z_a')),
  ('replaced', 'not_your_record',    pg_temp.drop_it('ckp://Pen#'||(SELECT r->>'id' FROM pen), 's111z'))) v(w, want, r);
SELECT pg_temp.ok('and it says which field that was', r->>'param' = 'limit' AND r->>'hint' LIKE '%param: limit%' AND r->>'sqlstate' = '22P02', r::text)
  FROM (SELECT pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","limit":"all"}') r) x;
SELECT pg_temp.ok('what was said before is still said', g->>'error' LIKE '%no instance resolves%' AND g->>'sqlstate' = '42704' AND n->>'ok' = 'true', concat_ws(' ', g, n))
  FROM (SELECT pg_temp.act('instance.get', '{"id":"nothing"}') g, pg_temp.act('instance.query', '{"type":"urn:ckp:s111/type/Pen","filter":null}') n) x;
-- A client keeps the list of codes until its digest changes. It was made from the names alone, so a new text never arrived.
BEGIN;
CREATE TEMP TABLE reg AS SELECT pg_temp.act('surface.refusals', '{}') r;
SELECT pg_temp.ok('the same list has the same digest', r->>'registryDigest' = pg_temp.act('surface.refusals', '{}')->>'registryDigest' AND r->>'note' LIKE '%`code`%', r->>'registryDigest') FROM reg;
UPDATE ckp.refusal_registry SET teaches = teaches||' (new)' WHERE code = 'id_required';
SELECT pg_temp.ok('a new text changes it', r->>'registryDigest' <> n->>'registryDigest' AND r->'count' = n->'count', n->>'registryDigest') FROM reg, LATERAL (SELECT pg_temp.act('surface.refusals', '{}') n) x;
ROLLBACK;
SELECT pg_temp.ok('an answer has no code', NOT r ? 'code', r::text) FROM (SELECT pg_temp.act('adoption.check', '{}') r) x;
CREATE FUNCTION pg_temp.try(p_type text, p_more jsonb, p_who text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.validate', jsonb_build_object('type', pg_temp.c(p_type)) || p_more, p_who, CASE p_who WHEN 's111' THEN 'local-kay-s111_a' ELSE 'local-zoe-s111z_a' END) $$;
SELECT pg_temp.ok('a dry run says who may: '||w, r->>'ok' = 'true' AND r->>'conforms' = 'true' AND r->'reference'->'refusal'->>'code' IS NOT DISTINCT FROM want
                  AND (want IS NULL OR r->'reference'->'refusal'->>'hint' IS NOT NULL), r::text)
  FROM (VALUES ('its own', NULL, pg_temp.try('Adoption', jsonb_build_object('adopts', 'urn:ckp:module:s111-c', 'intoProject', 'urn:ckp:project:s111', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0), 's111')),
               ('another''s', 'not_your_workspace', pg_temp.try('Adoption', jsonb_build_object('adopts', 'urn:ckp:module:s111-c', 'intoProject', 'urn:ckp:project:s111', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0), 's111z')),
               ('nobody''s', 'unknown_kernel', pg_temp.try('Adoption', jsonb_build_object('adopts', 'urn:ckp:module:s111-c', 'intoProject', 'urn:ckp:project:s111-none', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0), 's111')),
               ('taking out its own', NULL, pg_temp.try('Supersession', jsonb_build_object('supersedes', (SELECT 'ckp://Adoption#'||(r->>'id') FROM took WHERE m = 'b')), 's111')),
               ('taking out another''s', 'not_your_workspace', pg_temp.try('Supersession', jsonb_build_object('supersedes', (SELECT 'ckp://Adoption#'||(r->>'id') FROM took WHERE m = 'b')), 's111z'))) v(w, want, r);

-- 10. A vote and a proposal are made by their verbs. By hand they were kept and counted for nothing.
SELECT pg_temp.ok('no '||t||' by hand', r->>'ok' = 'false' AND r->>'code' = 'governed_record' AND r->>'hint' LIKE '%'||verb||'%', r::text)
  FROM (SELECT *, pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c(t)) || more) r FROM (VALUES
    ('Vote',     'kernel.vote',           '{"about":"ckp://Proposal#x","voteValue":"approve"}'::jsonb),
    ('Proposal', 'kernel.propose_change', '{"about":"urn:ckp:s111/kernel/ck","proposalState":"applied","proposalOp":"add_class","requiresQuorum":"1"}')) v(t, verb, more)) x;
CREATE TEMP TABLE cap AS SELECT pg_temp.act('kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s111/type/Cap","properties":[{"path":"urn:ckp:s111/type/name","minCount":1}]}}') p;
SELECT pg_temp.ok('and by their verbs as before', p->>'state' = 'applied' AND (SELECT count(*) FROM ckp.instances
  WHERE body->>'type' = pg_temp.c('Vote') AND body->>pg_temp.c('about') = 'ckp://Proposal#'||(p->>'id')) = 1, p::text) FROM (SELECT p || jsonb_build_object('id', (SELECT id FROM ckp.instances WHERE body->>'type' = pg_temp.c('Proposal') ORDER BY ts_created DESC LIMIT 1)) p FROM cap) x;
