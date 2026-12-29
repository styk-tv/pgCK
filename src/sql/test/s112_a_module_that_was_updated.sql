-- s112_a_module_that_was_updated.sql — WHAT WAS ADOPTED IS WHAT IS COMPARED (0.6.1).
--
-- The fingerprint of a module was taken once for the whole door, by whoever adopted it first. A
-- module that was updated exactly as advised, with a new Adoption and a Supersession, was reported
-- as changed behind the workspace's back from then on. The fingerprint belongs to the adoption now.
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s112_a', 'bot', 'local-kay', 's112', 'x/s112'), ckp.arrive('local-zoe-s112z_a', 'bot', 'local-zoe', 's112z', 'x/s112z') \g /dev/null
CREATE FUNCTION pg_temp.act(p_verb text, p_payload jsonb, p_kernel text DEFAULT 's112') RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', CASE p_kernel WHEN 's112' THEN 'local-kay-s112_a' ELSE 'local-zoe-s112z_a' END, true), set_config('ckp.project', p_kernel, true);
  RETURN ckp._dispatch_safe(p_verb, p_payload);
END $$;
CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's112 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's112 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE FUNCTION pg_temp.load(p_property text) RETURNS void LANGUAGE sql AS $$
  SELECT pgrdf.parse_turtle(format('@prefix sh: <http://www.w3.org/ns/shacl#> . <urn:s112:S> a sh:NodeShape ; sh:targetClass <urn:s112/T> ; sh:property <urn:s112:%1$s> . <urn:s112:%1$s> sh:path <urn:s112/%1$s> ; sh:minCount 1 .', p_property),
                            pgrdf.add_graph('urn:ckp:module:s112')) $$;
CREATE FUNCTION pg_temp.adopt(p_kernel text, p_into text DEFAULT NULL) RETURNS text LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s112', 'intoProject', COALESCE(p_into, 'urn:ckp:project:'||p_kernel),
    'sourceDigest', repeat('a', 64), 'intoEpoch', 0), p_kernel)->>'id' $$;
CREATE FUNCTION pg_temp.drop_it(p_id text, p_kernel text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act('instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', 'ckp://Adoption#'||p_id), p_kernel) $$;
-- what both reports say about the module: adoption.check, and surface.check in its findings
CREATE FUNCTION pg_temp.moved(p_kernel text) RETURNS text LANGUAGE plpgsql VOLATILE AS $$
DECLARE s jsonb := pg_temp.act('surface.check', '{}', p_kernel); a jsonb := pg_temp.act('adoption.check', '{}', p_kernel);
BEGIN RETURN concat_ws(' ', a->>'drifted', a->'modules'->0->>'drifted', (s->'findings')::text LIKE '%MODULE DRIFT%'); END $$;

SELECT pg_temp.load('a') \g /dev/null
CREATE TEMP TABLE one AS SELECT k, pg_temp.adopt(k) id FROM (VALUES ('s112'), ('s112z')) v(k);
SELECT pg_temp.ok('adopted, nothing has moved: '||k, id IS NOT NULL AND pg_temp.moved(k) = 'false false f', concat_ws(' ', id, pg_temp.moved(k))) FROM one;
SELECT pg_temp.load('b') \g /dev/null
SELECT pg_temp.ok('changed under an adoption, both are told: '||k, pg_temp.moved(k) = 'true true t', pg_temp.moved(k)) FROM one;

-- the way the reports advise: adopt it once more, replace the old adoption
CREATE TEMP TABLE two AS SELECT pg_temp.adopt('s112') id;
SELECT pg_temp.ok('adopted again as it is now', pg_temp.moved('s112') = 'false false f', pg_temp.moved('s112'));
SELECT pg_temp.ok('and the old adoption replaced', pg_temp.drop_it(id, 's112')->>'ok' = 'true') FROM one WHERE k = 's112';
SELECT pg_temp.ok('nothing has moved', pg_temp.moved('s112') = 'false false f', pg_temp.moved('s112'));
SELECT pg_temp.ok('the other one has not adopted it again and is still told', pg_temp.moved('s112z') = 'true true t', pg_temp.moved('s112z'));
SELECT pg_temp.ok('the list of all adoptions gives each its own', f->'s112' IS DISTINCT FROM f->'s112z' AND f->>'s112' ~ '^[0-9a-f]{64}$' AND f->>'s112z' ~ '^[0-9a-f]{64}$', f::text)
  FROM (SELECT jsonb_object_agg(split_part(a->>'intoProject', ':', 4), a->'structuralPin') f
          FROM jsonb_array_elements(pg_temp.act('fleet.adoptions', '{}')->'adoptions') a WHERE a->>'adopts' = 'urn:ckp:module:s112') x;

-- the next change is seen as well, and an adoption that is taken back leaves the older one's in force
SELECT pg_temp.load('c') \g /dev/null
SELECT pg_temp.ok('the next change is seen', pg_temp.moved('s112') = 'true true t', pg_temp.moved('s112'));
CREATE TEMP TABLE three AS SELECT pg_temp.adopt('s112') id;
SELECT pg_temp.ok('adopted a third time', pg_temp.moved('s112') = 'false false f', pg_temp.moved('s112'));
SELECT pg_temp.ok('and taken back', pg_temp.drop_it(id, 's112')->>'ok' = 'true') FROM three;
SELECT pg_temp.ok('the second one counts again, with its own fingerprint', pg_temp.moved('s112') = 'true true t', pg_temp.moved('s112'));

-- It costs nothing when nothing changed: one fingerprint per adoption, and no new one for a question.
SELECT pg_temp.ok('one for each adoption', count(*) = 4 AND count(DISTINCT adoption) = 4, count(*)::text) FROM ckp.adoption_pins WHERE graph_iri = 'urn:ckp:module:s112';

-- It is taken with the adoption, however the kernel is written and wherever its person was at the time. Taken
-- at the next look, it was what the module said by then, and a change in between was never told.
SELECT ckp.arrive('local-kay-s112b_a', 'bot', 'local-kay', 's112b', 'x/s112b'), ckp.arrive('local-kay-s112c_a', 'bot', 'local-kay', 's112c', 'x/s112c'), ckp.arrive('local-kay', 'human', 'local-kay', NULL, NULL) \g /dev/null
CREATE FUNCTION pg_temp.as_kay(p_kernel text, p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('ckp.requester', 'local-kay', true), set_config('ckp.project', p_kernel, true); RETURN ckp._dispatch_safe(p_verb, p_payload); END $$;
CREATE TEMP TABLE far AS SELECT k, pg_temp.as_kay(at, 'instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', 'urn:ckp:module:s112', 'intoProject', f, 'sourceDigest', repeat('a', 64), 'intoEpoch', 0)) r
  FROM (VALUES ('s112b', 's112b', 'urn:ckp:s112b'), ('s112c', 's112', 'urn:ckp:project:s112c')) v(k, at, f);
SELECT pg_temp.load('d') \g /dev/null
SELECT pg_temp.ok('a change right after it is seen: '||k, r->>'ok' = 'true' AND a->>'drifted' = 'true', concat_ws(' ', r, a))
  FROM (SELECT k, r, pg_temp.as_kay(k, 'adoption.check', '{}') a FROM far) x;
DELETE FROM ckp.adoption_pins WHERE graph_iri = 'urn:ckp:module:s112';
SELECT 's112 PASS — an adoption is compared with what was adopted';
