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
SELECT pg_temp.ok('nor moves an adoption there', r->>'ok' = 'false' AND r->>'error' LIKE '%not_your_workspace%' AND pg_temp.has() = 'ab', r::text)
  FROM (SELECT pg_temp.act('instance.update', jsonb_build_object('id', pg_temp.adopt('c', 's111z', 'urn:ckp:project:s111z')->>'id',
                 'patch', '{"intoProject":"urn:ckp:project:s111"}'::jsonb), 's111z', 'local-zoe-s111z_a') r) x;
SELECT pg_temp.ok('nor takes one out', r->>'ok' = 'false' AND r->>'error' LIKE 'ckp.seal: not_your_workspace — %' AND pg_temp.has() = 'ab', r::text)
  FROM (SELECT pg_temp.drop_it('ckp://Adoption#'||(r->>'id'), 's111z') r FROM took WHERE m = 'a') x;
SELECT pg_temp.ok('nor declares any other record replaced', r->>'ok' = 'false' AND r->>'error' LIKE 'ckp.seal: not_your_record — %', r::text)
  FROM (SELECT pg_temp.drop_it('ckp://Pen#'||(r->>'id'), 's111z') r FROM pen) x;
SELECT pg_temp.ok('an adoption for nobody is reported, as before', r->>'ok' = 'true' AND r->'reference'->>'targetHasGraphs' = 'false', r::text)
  FROM (SELECT pg_temp.adopt('a', 's111z', 'urn:ckp:project:s111-nobody') r) x;

-- 6. What was adopted, asked for one module or for all.
SELECT pg_temp.ok('all modules without a field', r->>'ok' = 'true' AND jsonb_array_length(r->'modules') = 2, r::text) FROM (SELECT pg_temp.act('adoption.check', '{}') r) x;
SELECT pg_temp.ok('the one that is named', r->>'ok' = 'true' AND jsonb_array_length(r->'modules') = 1 AND r->'modules'->0->>'module' = 'urn:ckp:module:s111-b'
                  AND r->'modules'->0->>'exists' = 'true' AND r->>'drifted' = 'false', r::text)
  FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-b","action":"adoption.check","timestamp":"2026-12-29T00:00:00Z","req":"1"}') r) x;
SELECT pg_temp.ok('one that is not adopted is no error', r->>'ok' = 'true' AND r->'modules' = '[]', r::text) FROM (SELECT pg_temp.act('adoption.check', '{"adopts":"urn:ckp:module:s111-c"}') r) x;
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
