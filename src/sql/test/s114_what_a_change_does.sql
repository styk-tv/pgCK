-- s114_what_a_change_does.sql — WHOEVER HAS TO AGREE SEES WHAT A CHANGE DOES (0.6.3).
--
-- A person was asked to say yes to an op and a few names. Why it was proposed, what it demands and how many of their
-- records it would lock was nowhere. And a type that was changed kept its old rules beside the new ones.
-- Part A: a change of a type takes effect as it was said. Part B: `shows` says what is so afterwards.
-- Part C: proposal.recall, what waits for whom, the events. Part D: what was shown is what takes effect.
-- Part E: modules: updates, removals, one whose content is gone, and the law stays on.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's114 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's114 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE told (n bigserial, k text, subject text, body jsonb, headers jsonb);
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0); v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.connection', p_who, true), set_config('ckp.project', p_kernel, true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  INSERT INTO told (k, subject, body, headers) SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers FROM ckp.outbox WHERE seq > v_seq AND subject LIKE '%.proposal' ORDER BY seq;
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
CREATE FUNCTION pg_temp.bot(p_k text, p_kernel text, p_verb text, p_payload jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, 'local-ida-'||p_kernel||'_a', p_kernel, p_verb, p_payload) $$;
CREATE FUNCTION pg_temp.ida(p_k text, p_kernel text, p_verb text, p_payload jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, 'local-ida', p_kernel, p_verb, p_payload) $$;
CREATE FUNCTION pg_temp.op(p_op text, p_detail jsonb, p_reason text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('op', p_op, 'reason', p_reason)) || jsonb_build_object('detail', p_detail) $$;
CREATE FUNCTION pg_temp.vote(p_k text, p_value text DEFAULT 'approve', p_reason text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('about', pg_temp.r(p_k)->>'proposal_iri', 'value', p_value, 'reason', p_reason)) $$;
-- t: a type of a kernel. f: a field of it.
CREATE FUNCTION pg_temp.t(p_kernel text, p_name text) RETURNS text LANGUAGE sql AS $$ SELECT format('urn:ckp:%s/type/%s', p_kernel, p_name) $$;
CREATE FUNCTION pg_temp.f(p_name text) RETURNS text LANGUAGE sql AS $$ SELECT 'urn:s114/'||p_name $$;
CREATE FUNCTION pg_temp.row_(p_rows jsonb, p_path text) RETURNS jsonb LANGUAGE sql AS $$ SELECT x FROM jsonb_array_elements(p_rows) x WHERE x->>'path' = pg_temp.f(p_path) LIMIT 1 $$;
CREATE FUNCTION pg_temp.make(p_kernel text, p_name text, p_fields jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.bot('made', p_kernel, 'instance.create', jsonb_build_object('type', pg_temp.t(p_kernel, p_name)) || (SELECT COALESCE(jsonb_object_agg(pg_temp.f(key), value), '{}') FROM jsonb_each(p_fields))) $$;
CREATE FUNCTION pg_temp.m(p_name text) RETURNS text LANGUAGE sql AS $$ SELECT 'urn:ckp:module:s114-'||p_name $$;
CREATE FUNCTION pg_temp.load(p_name text, p_ttl text) RETURNS bigint LANGUAGE sql AS $$
  SELECT pgrdf.parse_turtle('@prefix c: <https://conceptkernel.org/ontology/v3.11/core#> . @prefix sh: <http://www.w3.org/ns/shacl#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . '||p_ttl,
                            pgrdf.add_graph(pg_temp.m(p_name))) $$;
CREATE FUNCTION pg_temp.shape(p_class text, p_field text) RETURNS text LANGUAGE sql AS $$
  SELECT format('<urn:s114/%1$s> a owl:Class ; rdfs:label "%1$s" . <urn:s114/%1$sShape> a sh:NodeShape ; sh:targetClass <urn:s114/%1$s> ; sh:property <urn:s114/%1$sShape/%2$s> . '
                '<urn:s114/%1$sShape/%2$s> sh:path <urn:s114/%2$s> ; sh:minCount 1 . ', p_class, p_field) $$;
-- everything a trial could have left behind
CREATE FUNCTION pg_temp.state() RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(' ', (SELECT count(*) FROM pgrdf._pgrdf_quads), (SELECT count(*) FROM pgrdf._pgrdf_graphs), (SELECT count(*) FROM ckp.instances), (SELECT count(*) FROM ckp.ledger),
                        (SELECT count(*) FROM ckp.outbox), (SELECT sum(epoch) FROM ckp.kernel_epoch), (SELECT count(*) FROM ckp.adoption_pins), (SELECT md5(string_agg(made_of, '' ORDER BY project)) FROM ckp.composed)) $$;

SELECT ckp.arrive('local-ida', 'human', NULL, NULL, NULL), ckp.arrive('local-max-s114-far_a', 'bot', 'local-max', 's114-far', 'x/s114-far') \g /dev/null
SELECT ckp.arrive('local-ida-'||k||'_a', 'bot', 'local-ida', k, 'x/'||k) FROM unnest(ARRAY['s114-bot', 's114-two', 's114-both', 's114-sole', 's114-giver']) k \g /dev/null

-- ── A. a change of a type takes effect as it was said ─────────────────────────
SELECT pg_temp.bot('a1', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Bed'), 'label', 'Bed', 'comment', 'to sleep in',
  'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('note'), 'minCount', 0), jsonb_build_object('path', pg_temp.f('size')))))) \g /dev/null
SELECT pg_temp.ok('a new field is mandatory unless it says otherwise', pg_temp.make('s114-bot', 'Bed')->>'code' = 'shape_violation' AND pg_temp.make('s114-bot', 'Bed', '{"size":"L"}')->>'ok' = 'true', pg_temp.r('made')::text);
SELECT pg_temp.ok('the same again changes nothing', (r->'applied') = '{"graph_changed": false, "applied_quads": 0, "removed_quads": 0}' AND r->'shows'->'rules' = '{"added": [], "removed": [], "addedCount": 0, "removedCount": 0}', r::text)
  FROM pg_temp.bot('a2', 's114-bot', 'kernel.propose_change', (SELECT jsonb_build_object('op', 'add_class', 'detail', i.body->'proposalDetail') FROM ckp.instances i WHERE i.id = pg_temp.r('a1')->>'proposal')) r;
SELECT pg_temp.ok('mandatory becomes optional', pg_temp.bot('a3', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f('size'), 'minCount', 0)))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Bed')->>'ok' = 'true' AND pg_temp.r('a3')->'applied'->>'removed_quads' = '1', pg_temp.r('made')::text);
SELECT pg_temp.ok('a setting that is not sent stays: sent again without minCount it is still optional', pg_temp.bot('a4', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f('size'),
      'in', '["S","M","L"]'::jsonb, 'label', 'Size', 'message', 'S, M or L')))->>'state' = 'applied' AND pg_temp.make('s114-bot', 'Bed')->>'ok' = 'true'
    AND pg_temp.make('s114-bot', 'Bed', '{"size":"M"}')->>'ok' = 'true' AND pg_temp.make('s114-bot', 'Bed', '{"size":"huge"}')->>'code' = 'shape_violation', pg_temp.r('made')::text);
SELECT pg_temp.ok('a list is replaced, not added to', pg_temp.bot('a5', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f('size'), 'in', '["XL"]'::jsonb)))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Bed', '{"size":"M"}')->>'code' = 'shape_violation' AND pg_temp.make('s114-bot', 'Bed', '{"size":"XL"}')->>'ok' = 'true', pg_temp.r('made')::text);
SELECT pg_temp.ok('null takes it away, and nothing of the list is left', pg_temp.bot('a6', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f('size'), 'in', NULL)))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Bed', '{"size":"huge"}')->>'ok' = 'true' AND NOT EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?s WHERE { GRAPH <urn:ckp:s114-bot/kernel/ck> { ?s <http://www.w3.org/1999/02/22-rdf-syntax-ns#first> ?o } }')), pg_temp.r('made')::text);
SELECT pg_temp.ok('each setting holds: '||w, pg_temp.bot('a7', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f(w), 'minCount', 0) || s))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Bed', jsonb_build_object(w, bad))->>'code' = 'shape_violation' AND pg_temp.make('s114-bot', 'Bed', jsonb_build_object(w, good))->>'ok' = 'true', concat_ws(' ', pg_temp.r('a7'), pg_temp.r('made')))
  FROM (VALUES ('tag', '{"maxCount":1}'::jsonb, '["a","b"]'::jsonb, '"a"'::jsonb), ('code', '{"pattern":"^[A-Z]+$"}', '"abc"', '"ABC"'), ('word', '{"minLength":3}', '"ab"', '"abc"'),
               ('link', '{"nodeKind":"IRI"}', '"plain"', '"urn:s114:x"'), ('age', '{"datatype":"http://www.w3.org/2001/XMLSchema#integer","in":[1,2]}', '3', '2')) v(w, s, bad, good);
SELECT pg_temp.ok('a warning refuses nothing', pg_temp.bot('a8', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'path', pg_temp.f('advice'), 'severity', 'warning')))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Bed')->>'ok' = 'true' AND pg_temp.row_(pg_temp.r('a8')->'shows'->'rules'->'added', 'advice')->>'severity' = 'warning', pg_temp.r('made')::text);
SELECT pg_temp.ok('refused: '||w, r->>'ok' = 'false' AND r->>'code' = code AND concat_ws(' ', r->>'param', r->>'detail', r->>'hint') LIKE '%'||says||'%', r::text)
  FROM (VALUES ('a setting nobody knows', 'add_property', '{"path":"urn:s114/x","maxLenght":5}'::jsonb, 'invalid_param', 'maxLenght'), ('one in a list of fields', 'add_class', '{"class":"urn:ckp:s114-bot/type/Q","properties":[{"path":"urn:s114/x","min":1}]}', 'invalid_param', 'min'),
               ('one of the type', 'add_class', '{"class":"urn:ckp:s114-bot/type/Q","open":true}', 'invalid_param', 'open'), ('more than allowed', 'add_property', '{"path":"urn:s114/x","minCount":2,"maxCount":1}', 'op_translate_failed', 'no record could meet it'),
               ('a pattern that is none', 'add_property', '{"path":"urn:s114/x","minCount":0,"pattern":"([a-z"}', 'op_translate_failed', 'pattern'), ('an unknown severity', 'add_property', '{"path":"urn:s114/x","severity":"loud"}', 'op_translate_failed', 'severity'),
               ('an empty list', 'add_property', '{"path":"urn:s114/x","in":[]}', 'op_translate_failed', 'in is a list'), ('an empty map', 'set_transition_map', '{"map":{}}', 'op_translate_failed', 'names no state')) v(w, op, d, code, says)
       CROSS JOIN LATERAL (SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op(op, CASE op WHEN 'add_class' THEN d ELSE d || jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed')) END)) r) x;
SELECT pg_temp.ok('a refused change changed nothing', pg_temp.make('s114-bot', 'Bed', '{"x":"y"}')->>'ok' = 'true', pg_temp.r('made')::text);

SELECT pg_temp.bot('b1', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Box'), 'closed', true, 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('size'), 'minCount', 0))))) \g /dev/null
SELECT pg_temp.ok('a closed type takes only its fields', pg_temp.r('b1')->>'state' = 'applied' AND pg_temp.make('s114-bot', 'Box', '{"size":"L"}')->>'ok' = 'true' AND pg_temp.make('s114-bot', 'Box', '{"note":"x"}')->>'code' = 'shape_violation', concat_ws(' ', pg_temp.r('b1'), pg_temp.r('made')));
SELECT pg_temp.ok('a new field is let in with it, and it stays closed', pg_temp.bot('b2', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Box'), 'path', pg_temp.f('note'), 'minCount', 0)))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Box', '{"size":"L","note":"by the door"}')->>'ok' = 'true' AND pg_temp.make('s114-bot', 'Box', '{"other":"x"}')->>'code' = 'shape_violation', pg_temp.r('made')::text);
SELECT pg_temp.ok('a new name leaves it closed', pg_temp.bot('b3', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Box'), 'label', 'Crate')))->'shows'->'about' = jsonb_build_object('kind', 'type', 'iri', pg_temp.t('s114-bot', 'Box'), 'label', 'Crate')
    AND pg_temp.make('s114-bot', 'Box', '{"other":"x"}')->>'code' = 'shape_violation', pg_temp.r('b3')::text);
SELECT pg_temp.ok('closed: false opens it', pg_temp.bot('b4', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Box'), 'closed', false)))->'shows'->'rules'->'removed' = jsonb_build_array(jsonb_build_object('type', pg_temp.t('s114-bot', 'Box'), 'typeLabel', 'Crate', 'closed', true))
    AND pg_temp.make('s114-bot', 'Box', '{"size":"L","other":"x"}')->>'ok' = 'true' AND pg_temp.r('b4')->'applied'->>'graph_changed' = 'true', concat_ws(' ', pg_temp.r('b4'), pg_temp.r('made')));
-- as 0.6.2 left it: a field said twice, and a closed type locked by a field beside it
SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . <urn:ckp:s114-bot/type/Old> a <http://www.w3.org/2002/07/owl#Class> . '
  '<urn:ckp:s114-bot/shape/old--1> a sh:NodeShape ; sh:targetClass <urn:ckp:s114-bot/type/Old> ; sh:property <urn:ckp:s114-bot/shape/old--1/p> ; sh:closed true ; sh:ignoredProperties (<http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <urn:s114/mine>) . <urn:ckp:s114-bot/shape/old--1/p> sh:path <urn:s114/size> ; sh:minCount 0, 1 . '
  '<urn:ckp:s114-bot/shape/old--size--1> a sh:NodeShape ; sh:targetClass <urn:ckp:s114-bot/type/Old> ; sh:property [ sh:path <urn:s114/size> ; sh:minCount 1 ], <urn:ckp:s114-bot/shape/old--size--1/p> . <urn:ckp:s114-bot/shape/old--size--1/p> sh:path <urn:s114/note> ; sh:minCount 0 .',
  pgrdf.graph_id('urn:ckp:s114-bot/kernel/ck')) \g /dev/null
SELECT pg_temp.ok('it is locked', pg_temp.make('s114-bot', 'Old', '{"size":"L","note":"x"}')->>'code' = 'shape_violation' AND pg_temp.make('s114-bot', 'Old')->>'code' = 'shape_violation', pg_temp.r('made')::text);
SELECT pg_temp.ok('sending the field again clears it all', pg_temp.bot('b5', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Old'), 'path', pg_temp.f('size'), 'minCount', 0)))->>'state' = 'applied'
    AND pg_temp.make('s114-bot', 'Old', '{"size":"L","note":"x","mine":"y"}')->>'ok' = 'true' AND pg_temp.make('s114-bot', 'Old')->>'ok' = 'true' AND pg_temp.make('s114-bot', 'Old', '{"other":"y"}')->>'code' = 'shape_violation', concat_ws(' ', pg_temp.r('b5'), pg_temp.r('made')));
SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . <urn:ckp:s114-bot/shape/both> a sh:NodeShape ; sh:targetClass <urn:ckp:s114-bot/type/One>, <urn:ckp:s114-bot/type/Two> ; sh:property [ sh:path <urn:s114/size> ; sh:minCount 1 ] .', pgrdf.graph_id('urn:ckp:s114-bot/kernel/ck')) \g /dev/null
SELECT pg_temp.ok('a rule for two types, written by hand, is not touched', r->>'code' = 'op_translate_failed' AND r->>'detail' LIKE '%serves other types too%', r::text) FROM (SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'One'), 'path', pg_temp.f('size'), 'minCount', 0))) r) x;

SELECT pg_temp.bot('m1', 's114-bot', 'kernel.propose_change', pg_temp.op('set_transition_map', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'map', '{"planned":["dry","wet"],"dry":["wet"]}'::jsonb))) \g /dev/null
SELECT pg_temp.bot('m2', 's114-bot', 'kernel.propose_change', pg_temp.op('set_transition_map', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'map', '{"planned":["wet"],"wet":[]}'::jsonb))) \g /dev/null
SELECT pg_temp.ok('before the first map the one for all types counted', r->'shows'->'before' ? 'in_progress' AND r->'shows'->'after' = '{"planned":["dry","wet"],"dry":["wet"]}', r::text) FROM pg_temp.r('m1') r;
SELECT pg_temp.ok('a state leads to exactly what was sent last, one that was not sent stays', r->'shows'->'before' = '{"planned":["dry","wet"],"dry":["wet"]}' AND r->'shows'->'after' = '{"planned":["wet"],"dry":["wet"],"wet":[]}', r::text) FROM pg_temp.r('m2') r;
SELECT pg_temp.make('s114-bot', 'Bed') \g /dev/null
SELECT pg_temp.ok('and so do the records', pg_temp.bot('x', 's114-bot', 'instance.transition', jsonb_build_object('id', id, 'to_state', 'dry'))->>'code' = 'invalid_transition' AND pg_temp.bot('x', 's114-bot', 'instance.transition', jsonb_build_object('id', id, 'to_state', 'wet'))->>'ok' = 'true'
    AND pg_temp.bot('x', 's114-bot', 'instance.transition', jsonb_build_object('id', id, 'to_state', 'planned'))->>'code' = 'invalid_transition', pg_temp.r('x')::text) FROM (SELECT pg_temp.r('made')->>'id' AS id) i;
SELECT pg_temp.ok('all states taken away: the type still has its own map', r->>'state' = 'applied' AND r->'shows'->'after' = '{"planned":[],"dry":[],"wet":[]}' AND r->'shows'->'records'->>'unmet' = '0', r::text)
  FROM pg_temp.bot('m3', 's114-bot', 'kernel.propose_change', pg_temp.op('set_transition_map', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Bed'), 'map', '{"planned":[],"dry":[],"wet":[]}'::jsonb))) r;

-- ── B. what is shown is what is so afterwards ────────────────────────────────
SELECT pg_temp.ok('a new type', r->'shows'->'about' = jsonb_build_object('kind', 'type', 'iri', pg_temp.t('s114-bot', 'Bed'), 'label', 'Bed', 'new', true) AND r->'shows'->'records' = '{"count":0,"unmet":0,"unmetBefore":0,"examples":[]}'
    AND r->'shows'->'rules'->>'addedCount' = '2' AND r->'shows'->'rules'->>'removedCount' = '0' AND (r->'shows'->>'at')::timestamptz <= now() + interval '1 second'
    AND pg_temp.row_(r->'shows'->'rules'->'added', 'size') = jsonb_build_object('type', pg_temp.t('s114-bot', 'Bed'), 'typeLabel', 'Bed', 'path', pg_temp.f('size'), 'minCount', 1, 'comes', true), r::text) FROM pg_temp.r('a1') r;
SELECT pg_temp.ok('a rule that changes is in both', pg_temp.row_(r->'removed', 'size')->>'minCount' = '1' AND pg_temp.row_(r->'added', 'size')->>'minCount' = '0' AND r->>'addedCount' = '1' AND r->>'removedCount' = '1', r::text) FROM (SELECT pg_temp.r('a3')->'shows'->'rules' r) x;
SELECT pg_temp.ok('with every setting that was sent, and those that stayed', pg_temp.row_(r->'added', 'size') = jsonb_build_object('type', pg_temp.t('s114-bot', 'Bed'), 'typeLabel', 'Bed', 'path', pg_temp.f('size'), 'label', 'Size', 'minCount', 0, 'in', '["S","M","L"]'::jsonb, 'message', 'S, M or L'), r::text)
  FROM (SELECT pg_temp.r('a4')->'shows'->'rules' r) x;

SELECT pg_temp.ok('a rule that was never set: before is the one that counted', r->'shows'->'about' = '{"kind":"policy","label":"agreement"}' AND r->'shows'->'before' = '"bot"' AND r->'shows'->'after' = '"human"', r::text)
  FROM pg_temp.bot('p1', 's114-sole', 'kernel.propose_change', pg_temp.op('set_kernel_policy', '{"field":"agreement","value":"human"}')) r;
SELECT pg_temp.ok('a verb and a check are named', a->'shows'->'about' = '{"kind":"verb","label":"s114.beds","new":true}' AND b->'shows'->'about' = '{"kind":"check","label":"s114-check","new":true}', concat_ws(' ', a, b))
  FROM pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_affordance', '{"verb":"s114.beds","query":"SELECT ?s WHERE { ?s a <urn:ckp:s114-bot/type/Bed> }"}')) a
       CROSS JOIN pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_proof_obligation', jsonb_build_object('obligation', 's114-check', 'targetType', pg_temp.t('s114-bot', 'Bed'), 'check', 'no-warnings'))) b;

-- the four rules: what waits shows the same as what takes effect
SELECT pg_temp.ida('cup '||k, k, 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t(k, 'Cup'), 'label', 'Cup', 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('name'), 'minCount', 0))))) FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k \g /dev/null
SELECT pg_temp.make(k, 'Cup', jsonb_build_object('name', n)) FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k CROSS JOIN unnest(ARRAY['Old cup', 'New cup']) n \g /dev/null
SELECT pg_temp.ida('rule '||k, k, 'kernel.propose_change', pg_temp.op('set_kernel_policy', jsonb_build_object('field', 'agreement', 'value', v))) FROM (VALUES ('s114-two', 'bot+bot'), ('s114-both', 'bot+human')) x(k, v) \g /dev/null
CREATE TEMP TABLE before AS SELECT pg_temp.state() AS s;
SELECT pg_temp.bot('w '||k, k, 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t(k, 'Cup'), 'path', pg_temp.f('handle')), 'we sell by handle')) FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k \g /dev/null
SELECT pg_temp.ok('waits, and says what it would do: '||k, r->>'state' = 'pending' AND r->'shows'->'rules'->>'addedCount' = '1' AND r->'shows'->'records'->>'count' = '2' AND r->'shows'->'records'->>'unmet' = '2' AND r->'shows'->'records'->>'unmetBefore' = '0'
    AND NOT r->'shows'->'records' ? 'checked' AND r->'shows'->'records'->'examples'->0->>'label' = 'New cup' AND jsonb_array_length(r->'shows'->'records'->'examples') = 2 AND NOT r->'shows' ? 'base' AND NOT r->'shows'->'about' ? 'new', r::text)
  FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k CROSS JOIN LATERAL pg_temp.r('w '||k) r;
SELECT pg_temp.ok('trying it out left nothing: '||k, pg_temp.make(k, 'Cup', '{"name":"Third"}')->>'ok' = 'true' AND ckp._agreement_rule(k) IS NOT NULL AND (SELECT count(*) FROM ckp.instances i WHERE i.id = format('epoch-%s-%s', k, (SELECT epoch + 1 FROM ckp.kernel_epoch WHERE kernel = k))) = 0
    AND ckp.verify(pg_temp.r('w '||k)->>'proposal'), pg_temp.r('made')::text) FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k;
SELECT pg_temp.act('y s114-two', 'local-max-s114-far_a', 's114-far', 'kernel.vote', pg_temp.vote('w s114-two')) \g /dev/null
SELECT pg_temp.ida('y '||k, k, 'kernel.vote', pg_temp.vote('w '||k)) FROM unnest(ARRAY['s114-both', 's114-sole']) k \g /dev/null
SELECT pg_temp.ok('it did what it said: '||k, y->>'state' = 'applied' AND y->'shows'->'rules' = w->'shows'->'rules' AND y->'shows'->'records'->>'unmet' = '3' AND pg_temp.make(k, 'Cup', '{"name":"x"}')->>'code' = 'shape_violation'
    AND pg_temp.bot('x', k, 'instance.update', jsonb_build_object('id', w->'shows'->'records'->'examples'->0->>'id', 'patch', '{"urn:s114/name":"Cup"}'::jsonb))->>'ok' = 'false', concat_ws(' ', y, pg_temp.r('x')))
  FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k CROSS JOIN LATERAL pg_temp.r('w '||k) w CROSS JOIN LATERAL pg_temp.r('y '||k) y;

-- what no longer fits can not be changed, but it can be put away
CREATE FUNCTION pg_temp.away(p_k text, p_who text, p_kernel text, p_id text) RETURNS jsonb LANGUAGE sql AS $$ SELECT pg_temp.act(p_k, p_who, p_kernel, 'instance.retire', jsonb_build_object('id', p_id, 'reason', 'not in use')) $$;
CREATE FUNCTION pg_temp.is_(p_id text) RETURNS jsonb LANGUAGE sql AS $$ SELECT i.body FROM ckp.instances i WHERE p_id IN (i.id, i.body->>'@id', 'urn:ckp:instance:'||i.id) $$;
CREATE TEMP TABLE old AS SELECT k, pg_temp.r('w '||k)->'shows'->'records'->'examples'->0->>'id' AS id FROM unnest(ARRAY['s114-two', 's114-both', 's114-sole']) k;
ALTER TABLE old ADD was jsonb; UPDATE old SET was = pg_temp.is_(id);
SELECT pg_temp.ok('nobody else retires it', r->>'ok' = 'false' AND r->>'code' = 'not_your_record' AND pg_temp.is_(id) = was, r::text) FROM old CROSS JOIN LATERAL pg_temp.away('x', 'local-max-s114-far_a', 's114-far', id) r WHERE k = 's114-sole';
SELECT pg_temp.ok('a change is no retirement, whatever it is called', r->>'ok' = 'false' AND pg_temp.is_(id) = was, r::text)
  FROM old CROSS JOIN LATERAL pg_temp.bot('x', k, 'instance.update', jsonb_build_object('id', id, 'patch', jsonb_build_object(pg_temp.c('retiredAtEpoch'), 1, 'urn:s114/name', 'Mine'))) r WHERE k = 's114-sole';
SELECT pg_temp.ok('its own workspace does: '||k, r->>'ok' = 'true' AND r->>'verified' = 'true' AND r->>'note' LIKE '%would refuse this record%' AND n ? pg_temp.c('retiredAtEpoch') AND n->>pg_temp.c('reason') = 'not in use'
    AND n - ARRAY[pg_temp.c('retiredAtEpoch'), pg_temp.c('reason')] = was, concat_ws(' ', r, n))
  FROM old CROSS JOIN LATERAL pg_temp.away('x', format('local-ida-%s_a', k), k, id) r CROSS JOIN LATERAL pg_temp.is_(id) n;
SELECT pg_temp.ok('once', r->>'ok' = 'false' AND r->>'code' = 'already_retired', r::text) FROM old CROSS JOIN LATERAL pg_temp.away('x', 'local-ida-s114-sole_a', k, id) r WHERE k = 's114-sole';
SELECT pg_temp.make('s114-sole', 'Cup', '{"name":"Fits","handle":"left"}'), pg_temp.make('s114-sole', 'Cup', '{"name":"Away","handle":"left"}') \g /dev/null
SELECT pg_temp.ok('one that fits is judged as before, and the person may retire it too', r->>'ok' = 'true' AND NOT r ? 'note' AND n->>pg_temp.c('changedBy') = 'urn:ckp:participant:local-ida' AND n->>pg_temp.c('createdBy') = 'urn:ckp:participant:local-ida-s114-sole' AND n ? pg_temp.c('conformsToShape'), concat_ws(' ', r, n))
  FROM (SELECT i.id FROM ckp.instances i WHERE i.body->>'urn:s114/name' = 'Away') a CROSS JOIN LATERAL pg_temp.away('x', 'local-ida', 's114-sole', a.id) r CROSS JOIN LATERAL pg_temp.is_(a.id) n;
SELECT pg_temp.ok('a check that came later locks a record as well, and does not keep it', pg_temp.make('s114-bot', 'Bed')->>'ok' = 'false' AND r->>'ok' = 'true' AND n ? pg_temp.c('retiredAtEpoch'), concat_ws(' ', pg_temp.r('made'), r))
  FROM (SELECT i.id FROM ckp.instances i WHERE i.body->>'type' = pg_temp.t('s114-bot', 'Bed') LIMIT 1) a CROSS JOIN LATERAL pg_temp.away('x', 'local-ida-s114-bot_a', 's114-bot', a.id) r CROSS JOIN LATERAL pg_temp.is_(a.id) n;
SELECT pg_temp.ok('those that did not fit before are counted apart, and are no example. A retired one does not count', r->'records'->>'count' = '3' AND r->'records'->>'unmet' = '3' AND r->'records'->>'unmetBefore' = '2' AND jsonb_array_length(r->'records'->'examples') = 1 AND r->'records'->'examples'->0->>'label' = 'Fits', r::text)
  FROM (SELECT pg_temp.bot('w2', 's114-sole', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-sole', 'Cup'), 'path', pg_temp.f('colour'))))->'shows' r) x;

SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Loan'), 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.c('reason'), 'minCount', 0, 'minLength', 20))))) \g /dev/null
SELECT pg_temp.make('s114-bot', 'Loan') \g /dev/null
SELECT pg_temp.ok('a rule about the reason itself holds for it', r->>'ok' = 'false' AND r->>'code' = 'shape_violation', concat_ws(' ', pg_temp.r('x'), r)) FROM pg_temp.bot('y', 's114-bot', 'instance.retire', jsonb_build_object('id', pg_temp.r('made')->>'id', 'reason', 'short')) r;
SELECT pg_temp.ok('and lets one through that keeps to it', r->>'ok' = 'true' AND NOT r ? 'note', r::text) FROM pg_temp.bot('y', 's114-bot', 'instance.retire', jsonb_build_object('id', pg_temp.r('made')->>'id', 'reason', 'it was given back long ago')) r;
SELECT pg_temp.ok('nor is one made that is retired already', r->>'ok' = 'false' AND r->>'hint' LIKE '%instance.retire%', r::text) FROM pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/Plain', pg_temp.c('retiredAtEpoch'), 1)) r;

-- ── C. proposal.recall, needsYou, the events ─────────────────────────────────
SELECT pg_temp.bot('pol', 's114-sole', 'kernel.propose_change', pg_temp.op('set_kernel_policy', '{"field":"agreement","value":"bot"}', 'less to click')) \g /dev/null
SELECT pg_temp.ok('one event when it starts to wait: '||key_, count(*) = 1 AND min(subject) = format('event.kernel.%s.proposal', min(kernel)) AND bool_and(body->>'id' = pg_temp.r(key_)->>'proposal_iri' AND body->>'state' = 'pending' AND body->'waitingFor' = w AND body->'by'->>'workspace' = kernel AND body->>'op' = op
    AND body->'about' = pg_temp.r(key_)->'shows'->'about' AND headers->>'by' = format('urn:ckp:participant:local-ida-%s_a', kernel) AND headers ? 'Ck-Seq' AND headers ? 'Nats-Msg-Id' AND NOT body ? 'reason' AND NOT body ? 'vote'), string_agg(concat_ws(' ', subject, body, headers), ' '))
  FROM (VALUES ('w s114-two', 's114-two', 'add_property', '["other-bot"]'::jsonb), ('w s114-both', 's114-both', 'add_property', '["person"]'), ('pol', 's114-sole', 'set_kernel_policy', '["person"]')) v(key_, kernel, op, w) JOIN told t ON t.k = v.key_ GROUP BY key_;
SELECT pg_temp.ok('one when it ends', count(*) = 1 AND min(body->>'state') = 'applied' AND bool_and(body->'waitingFor' = '[]'), string_agg(body::text, ' ')) FROM told WHERE k = 'y s114-both';
SELECT pg_temp.ok('and who said yes: '||w, count(*) = 1 AND bool_and(body->'vote' = jsonb_build_object('by', w, 'value', 'approve') AND body->'by'->>'workspace' = kernel), string_agg(body::text, ' '))
  FROM (VALUES ('y s114-two', 's114-two', 's114-far'), ('y s114-both', 's114-both', 'person:local-ida')) v(key_, kernel, w) JOIN told t ON t.k = v.key_ GROUP BY w;
SELECT pg_temp.ok('none for what takes effect at once', NOT EXISTS (SELECT 1 FROM told WHERE k IN ('a1', 'a3', 'm1', 'p1')), (SELECT string_agg(k, ' ') FROM told));
SELECT pg_temp.ok('what waits, the newest first', r->>'ok' = 'true' AND r->>'kernel' = 's114-sole' AND r->'counts' = '{"pending":2,"needsPerson":2}' AND r->>'more' = '0' AND r->'proposals'->0->>'id' = pg_temp.r('pol')->>'proposal_iri' AND r->'proposals'->1->>'id' = pg_temp.r('w2')->>'proposal_iri', r::text)
  FROM pg_temp.ida('l1', 's114-sole', 'proposal.recall') r;
SELECT pg_temp.ok('with everything a person needs', p->>'op' = 'set_kernel_policy' AND p->>'kernel' = 's114-sole' AND p->>'state' = 'pending' AND p->>'reason' = 'less to click' AND NOT p ? 'stateReason' AND NOT p ? 'outdated' AND p->'by'->>'workspace' = 's114-sole' AND p->'detail' = '{"field":"agreement","value":"bot"}'
    AND p->'agreement'->'waitingFor' = '["person"]' AND p->'agreement'->'approvedBy'->0->>'reason' = 'less to click' AND p->'shows' = pg_temp.r('pol')->'shows' AND p->'shows'->>'before' = 'human' AND p->>'at' IS NOT NULL, p::text) FROM (SELECT pg_temp.r('l1')->'proposals'->0 p) x;
SELECT pg_temp.ok('by its id the same, from any kernel', r->'proposals' = jsonb_build_array(pg_temp.r('l1')->'proposals'->0) AND r->>'kernel' = 's114-far' AND r->'counts'->>'pending' = '0', r::text)
  FROM pg_temp.act('x', 'local-max-s114-far_a', 's114-far', 'proposal.recall', jsonb_build_object('id', pg_temp.r('pol')->>'proposal_iri')) r;
SELECT pg_temp.ok('what ended', pg_temp.bot('x', 's114-sole', 'proposal.recall', '{"state":"applied","limit":2}')->'proposals'->0->'shows'->'records'->>'unmet' = '3' AND pg_temp.r('x')->>'more' = '1' AND pg_temp.r('x')->'proposals'->0->'agreement'->>'state' = 'settled', pg_temp.r('x')::text);
SELECT pg_temp.ok('refused: '||c, r->>'ok' = 'false' AND r->>'code' = c, r::text) FROM (VALUES ('{"state":"open"}'::jsonb, 'invalid_state'), ('{"id":"ckp://Proposal#none"}', 'unknown_proposal')) v(p, c) CROSS JOIN LATERAL pg_temp.bot('x', 's114-sole', 'proposal.recall', p) r;
SELECT pg_temp.ok('a new chat is told what waits for the person', r->>'pending' = '2' AND jsonb_array_length(r->'needsYou') = 2 AND r->'needsYou'->0 = jsonb_build_object('id', pg_temp.r('pol')->>'proposal_iri', 'op', 'set_kernel_policy', 'about', '{"kind":"policy","label":"agreement"}'::jsonb,
    'by', pg_temp.r('l1')->'proposals'->0->'by', 'reason', 'less to click', 'waitingFor', '["person"]'::jsonb), r::text) FROM (SELECT pg_temp.bot('x', 's114-sole', 'authority.mine')->'proposals' r) x;
-- somebody else proposes for the same kernel, and takes it back
SELECT pg_temp.act('f'||n, 'local-max-s114-far_a', 's114-far', 'kernel.propose_change', pg_temp.op('add_affordance', jsonb_build_object('verb', 's114.f'||n, 'query', 'SELECT ?s WHERE { ?s a <urn:s114/Any> }'), 'look at me') || '{"about":"urn:ckp:s114-sole/kernel"}') FROM generate_series(1, 3) n \g /dev/null
SELECT pg_temp.ok('what others propose does not hide what the workspace proposed', r->>'pending' = '5' AND r->'needsYou'->0->>'id' = pg_temp.r('pol')->>'proposal_iri' AND r->'needsYou'->1->>'id' = pg_temp.r('w2')->>'proposal_iri' AND r->'needsYou'->2->>'id' = pg_temp.r('f3')->>'proposal_iri', concat_ws(' ', r, pg_temp.r('f1')))
  FROM (SELECT pg_temp.bot('x', 's114-sole', 'authority.mine')->'proposals' r) x;
SELECT pg_temp.act('g'||n, 'local-max-s114-far_a', 's114-far', 'instance.retire', jsonb_build_object('id', pg_temp.r('f'||n)->>'proposal', 'reason', 'not needed')) FROM generate_series(1, 3) n \g /dev/null
SELECT pg_temp.ok('one that was taken back is told to whoever was asked', count(*) = 1 AND min(subject) = 'event.kernel.s114-sole.proposal' AND min(body->>'state') = 'rejected' AND bool_and(body->'waitingFor' = '[]' AND NOT body ? 'vote' AND body->>'id' = pg_temp.r('f1')->>'proposal_iri'), concat_ws(' ', pg_temp.r('g1'), string_agg(body::text, ' '))) FROM told WHERE k = 'g1';
BEGIN; SET TRANSACTION READ ONLY;
SELECT set_config('ckp.requester', 'local-ida', true), set_config('ckp.project', 's114-sole', true) \g /dev/null
SELECT ckp.recall_proposals('{}')->>'ok' = 'true' AND ckp.recall_proposals('{}')->'counts'->>'pending' = '2' AS reads \gset
COMMIT;
SELECT pg_temp.ok('it only looks', :'reads'::boolean AND ckp._only_looks('proposal.recall'), :'reads');
SELECT pg_temp.ok('the person says no, with a reason', r->>'state' = 'rejected' AND p->>'reason' = 'less to click' AND p->>'stateReason' = 'I want to be asked' AND p->>'state' = 'rejected' AND p->'agreement'->'rejectedBy'->0->>'reason' = 'I want to be asked', concat_ws(' ', r, p))
  FROM pg_temp.ida('no', 's114-sole', 'kernel.vote', pg_temp.vote('pol', 'reject', 'I want to be asked')) r CROSS JOIN LATERAL (SELECT pg_temp.bot('x', 's114-sole', 'proposal.recall', jsonb_build_object('id', pg_temp.r('pol')->>'proposal_iri'))->'proposals'->0 p) x;
SELECT pg_temp.ok('and that is told once', count(*) = 1 AND min(body->>'state') = 'rejected' AND bool_and(body->'vote' = '{"by":"person:local-ida","value":"reject","reason":"I want to be asked"}'), string_agg(body::text, ' ')) FROM told WHERE k = 'no';
SELECT pg_temp.ok('no two messages of one kernel have the same number', count(*) = count(DISTINCT (subject, headers->>'Ck-Seq')), string_agg(headers->>'Ck-Seq', ' ')) FROM told;

-- ── D. what was shown is what takes effect ───────────────────────────────────
SELECT pg_temp.bot('d'||n, 's114-sole', 'kernel.propose_change', pg_temp.op(op, d)) FROM (VALUES (1, 'add_property', '{"path":"urn:s114/colour","minCount":0,"pattern":"^[a-z]+$"}'::jsonb), (2, 'add_property', '{"path":"urn:s114/weight","minCount":0}'), (3, 'set_transition_map', '{"map":{"planned":["sold"]}}'), (4, 'set_transition_map', '{"map":{"planned":["broken"]}}')) v(n, op, x)
  CROSS JOIN LATERAL (SELECT x || jsonb_build_object('targetClass', pg_temp.t('s114-sole', 'Cup')) AS d) y \g /dev/null
SELECT pg_temp.ida('d'||n||' yes', 's114-sole', 'kernel.vote', pg_temp.vote('d'||n)) FROM unnest(ARRAY[1, 3]) n \g /dev/null
SELECT pg_temp.ok('two for one field: the other one is marked in the list, and only that', (SELECT string_agg(k, ' ' ORDER BY k) FROM res JOIN jsonb_array_elements(r.l->'proposals') p ON p->>'id' = res.r->>'proposal_iri' AND p->'outdated'->>'code' = 'rules_changed' AND length(p->'outdated'->>'hint') > 20) = 'd4 w2' AND jsonb_array_length(r.l->'proposals') = 3, r.l::text)
  FROM (SELECT pg_temp.ida('l', 's114-sole', 'proposal.recall') l) r;
SELECT pg_temp.ok('a yes ends it without the change', r->>'ok' = 'true' AND r->>'state' = 'rejected' AND r->'refusal'->>'code' = 'rules_changed' AND NOT r ? 'applied' AND pg_temp.make('s114-sole', 'Cup', '{"handle":"left"}')->>'ok' = 'true', r::text) FROM pg_temp.ida('x', 's114-sole', 'kernel.vote', pg_temp.vote('w2')) r;
SELECT pg_temp.ok('and says why', p->>'state' = 'rejected' AND p->>'stateReason' LIKE 'what this changes in s114-sole is not what it was%', p::text) FROM (SELECT pg_temp.bot('x', 's114-sole', 'proposal.recall', jsonb_build_object('id', pg_temp.r('w2')->>'proposal'))->'proposals'->0 p) x;
SELECT pg_temp.ok('two for different fields both take effect', r->>'state' = 'applied' AND r->'shows'->'rules'->>'addedCount' = '1', r::text) FROM pg_temp.ida('x', 's114-sole', 'kernel.vote', pg_temp.vote('d2')) r;
SELECT pg_temp.ok('kernel.apply ends one that was overtaken too', r->>'ok' = 'false' AND r->>'state' = 'rejected' AND r->>'code' = 'rules_changed', r::text)
  FROM pg_temp.ida('x', 's114-sole', 'kernel.apply', jsonb_build_object('about', pg_temp.r('d4')->>'proposal_iri')) r;
SELECT pg_temp.ok('nobody is asked about a change that can not take effect: '||w, r->>'ok' = 'false' AND NOT EXISTS (SELECT 1 FROM told WHERE k = 'none') AND pg_temp.bot('x', 's114-sole', 'proposal.recall')->'counts'->>'pending' = '0', r::text)
  FROM (VALUES ('a broken pattern', '{"path":"urn:s114/colour","pattern":"([a-z"}'::jsonb), ('no number', '{"path":"urn:s114/colour","minCount":"two"}')) v(w, d) CROSS JOIN LATERAL pg_temp.bot('none', 's114-sole', 'kernel.propose_change', pg_temp.op('add_property', d || jsonb_build_object('targetClass', pg_temp.t('s114-sole', 'Cup')))) r;

-- ── E. modules ───────────────────────────────────────────────────────────────
SELECT pg_temp.load('garden', '<'||pg_temp.m('garden')||'> a owl:Ontology ; rdfs:label "Garden" . '||pg_temp.shape('Plant', 'name')||pg_temp.shape('Tree', 'height')||'<urn:s114/Tree> rdfs:subClassOf <urn:s114/Plant> .') \g /dev/null
SELECT pg_temp.load('pots', '<'||pg_temp.m('pots')||'> a owl:Ontology ; rdfs:label "Pots" . '||pg_temp.shape('Pot', 'name')) \g /dev/null
SELECT pg_temp.load('strict', 'c:VoteShape sh:property <urn:s114/v> . <urn:s114/v> sh:path c:client ; sh:minCount 1 . <urn:s114/any> a sh:NodeShape ; sh:targetSubjectsOf <urn:s114/zz> ; sh:property <urn:s114/any/p> . <urn:s114/any/p> sh:path <urn:s114/yy> ; sh:minCount 1 . '||pg_temp.shape('Axe', 'blade')) \g /dev/null
SELECT pg_temp.load('above', '<'||pg_temp.t('s114-sole', 'Cup')||'> rdfs:subClassOf <urn:s114/Thing> . '||pg_temp.shape('Thing', 'owner')) \g /dev/null
SELECT pg_temp.ok('a module shows what its rules demand', r->>'state' = 'pending' AND r->'shows'->'about' = jsonb_build_object('kind', 'module', 'iri', pg_temp.m('garden'), 'label', 'Garden', 'new', true) AND r->'shows'->'rules'->>'addedCount' = '2' AND r->'shows'->'rules'->'added'->0->>'typeLabel' = 'Plant'
    AND r->'shows'->'rules'->>'removedCount' = '0', r::text) FROM pg_temp.bot('e1', 's114-sole', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('garden')))) r;
SELECT pg_temp.ok('one that adds to the law shows that first, then what holds for any type. A vote is never changed, so none is concerned', a->0->>'law' = 'true' AND a->0->>'type' = pg_temp.c('Vote') AND a->0->>'path' = pg_temp.c('client') AND a->1->>'anyType' = 'true' AND NOT a->1 ? 'type' AND a->2->>'type' = 'urn:s114/Axe'
    AND r->'shows'->'records'->>'unmet' = r->'shows'->'records'->>'unmetBefore' AND r->'shows'->'records'->'examples' = '[]' AND EXISTS (SELECT 1 FROM ckp.instances i WHERE i.body->>'type' = pg_temp.c('Vote') AND NOT i.body ? pg_temp.c('client')), r::text) FROM (SELECT r, r->'shows'->'rules'->'added' a FROM pg_temp.bot('e2', 's114-sole', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('strict')))) r) x;
SELECT pg_temp.ok('a type that gets the rules of another one', a @> jsonb_build_array(jsonb_build_object('type', pg_temp.t('s114-sole', 'Cup'), 'typeLabel', 'Cup', 'inherits', 'urn:s114/Thing')) AND r->'shows'->'rules'->>'addedCount' = '2' AND (r->'shows'->'records'->>'count')::int = 4
    AND r->'shows'->'records'->>'unmet' = r->'shows'->'records'->>'count', r::text) FROM (SELECT r, r->'shows'->'rules'->'added' a FROM pg_temp.bot('e3', 's114-sole', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('above')))) r) x;
SELECT pg_temp.ida('e1 yes', 's114-sole', 'kernel.vote', pg_temp.vote('e1')) \g /dev/null
SELECT pg_temp.ida('pots yes', 's114-sole', 'kernel.vote', jsonb_build_object('about', r->>'proposal_iri', 'value', 'approve')) FROM pg_temp.bot('pots', 's114-sole', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('pots')))) r \g /dev/null
SELECT pg_temp.bot('x', 's114-sole', 'instance.create', '{"type":"urn:s114/Plant","urn:s114/name":"Rose"}'), pg_temp.bot('x', 's114-sole', 'instance.create', '{"type":"urn:s114/Pot","urn:s114/name":"Clay"}') \g /dev/null
SELECT pg_temp.load('garden', pg_temp.shape('Plant', 'colour')) \g /dev/null
SELECT pg_temp.ok('an update shows only what is new against what was agreed on', r->'shows'->'rules'->>'addedCount' = '1' AND pg_temp.row_(r->'shows'->'rules'->'added', 'colour')->>'minCount' = '1' AND r->'shows'->'rules'->>'removedCount' = '0' AND NOT r->'shows'->'about' ? 'new' AND r->'shows'->'records'->>'unmet' = '1', r::text)
  FROM pg_temp.bot('e4', 's114-sole', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('garden')))) r;
SELECT pg_temp.load('garden', pg_temp.shape('Plant', 'age')) \g /dev/null
SELECT pg_temp.ok('changed while it waits: marked before anybody votes', p->'outdated'->>'code' = 'module_changed' AND p->>'state' = 'pending', p::text) FROM (SELECT pg_temp.bot('x', 's114-sole', 'proposal.recall', jsonb_build_object('id', pg_temp.r('e4')->>'proposal_iri'))->'proposals'->0 p) x;

SELECT pg_temp.ok('a removal: a record of it could not be changed any more', r->'shows'->'rules'->>'removedCount' = '1' AND r->'shows'->'records'->>'count' = '1' AND r->'shows'->'records'->>'unmet' = '1' AND r->'shows'->'records'->>'unmetBefore' = '0' AND r->'detail'->'module'->>'label' = 'Pots' AND r->'detail'->'module' ? 'adoptedAt' AND NOT r->'detail'->'module' ? 'missing', r::text)
  FROM pg_temp.bot('g1', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', pg_temp.m('pots')))) r;
SELECT pg_temp.ok('a list with one entry gives a list of cards', jsonb_array_length(r->'detail'->'modules') = 1 AND NOT r->'detail' ? 'module' AND r->'shows'->'about'->>'label' = 'Pots', r::text) FROM pg_temp.bot('x', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', jsonb_build_array(pg_temp.m('pots'))))) r;
SELECT pg_temp.ok('refused: '||w, r->>'ok' = 'false' AND r->>'code' = c, r::text) FROM (VALUES ('one of two is not adopted', jsonb_build_array(pg_temp.m('pots'), pg_temp.m('above')), 'not_adopted'), ('an empty list', '[]', 'invalid_param'), ('one twice', jsonb_build_array(pg_temp.m('pots'), pg_temp.m('pots')), 'invalid_param')) v(w, a, c)
  CROSS JOIN LATERAL pg_temp.bot('x', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', a))) r;
-- both lose their content, and the kernel can record nothing
SELECT pgrdf.clear_graph(pgrdf.graph_id(pg_temp.m(k))) FROM unnest(ARRAY['garden', 'pots']) k \g /dev/null
SELECT pg_temp.ok('the kernel is stuck', pg_temp.make('s114-sole', 'Cup', '{"handle":"left"}')->>'ok' = 'false', pg_temp.r('made')::text);
SELECT pg_temp.ok('one alone does not help, and the refusal names the other', r->>'code' = 'modules_missing' AND r->'also' = jsonb_build_array(pg_temp.m('pots')) AND r->>'hint' LIKE '%'||pg_temp.m('pots')||'%', r::text) FROM pg_temp.bot('x', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', pg_temp.m('garden')))) r;
SELECT pg_temp.ok('both together: the cards know their names and that the content is gone', r->>'state' = 'pending' AND r->'detail'->'modules'->0 @> '{"label":"Garden","missing":true,"adopted":true}' AND r->'detail'->'modules'->1 @> '{"label":"Pots","missing":true}' AND r->'detail'->'modules'->1->'types'->0->>'label' = 'Pot'
    AND r->'shows'->'about' = '{"kind":"module","count":2}' AND (r->'shows'->'rules'->>'removedCount')::int >= 3 AND r->'shows'->'records'->>'unmet' = '2', r::text)
  FROM pg_temp.bot('g2', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', jsonb_build_array(pg_temp.m('garden'), pg_temp.m('pots'))), 'their content is gone')) r;
SELECT pg_temp.ida('g2 yes', 's114-sole', 'kernel.vote', pg_temp.vote('g2')) \g /dev/null
SELECT pg_temp.ok('one yes, and it records again', r->>'state' = 'applied' AND jsonb_array_length(r->'applied'->'dropped') = 2 AND ckp._adopted_graphs('s114-sole') = '{}' AND pg_temp.make('s114-sole', 'Cup', '{"handle":"left"}')->>'ok' = 'true', concat_ws(' ', r, pg_temp.r('made'))) FROM pg_temp.r('g2 yes') r;
SELECT pg_temp.ok('nobody declares its type any more: retired is only what instance.retire retired', r->>'ok' = 'false' AND r->>'code' = 'governed_record' AND r->>'hint' LIKE '%instance.retire%' AND pg_temp.is_(a.id) = a.body, r::text)
  FROM (SELECT i.id, i.body FROM ckp.instances i WHERE i.body->>'type' = 'urn:s114/Pot') a CROSS JOIN jsonb_array_elements('[99999, null, "soon"]') e
       CROSS JOIN LATERAL pg_temp.bot('x', 's114-sole', 'instance.update', jsonb_build_object('id', a.id, 'patch', jsonb_build_object(pg_temp.c('retiredAtEpoch'), e, pg_temp.c('reason'), '{"a":1}'::jsonb))) r;
SELECT pg_temp.ok('a record of a type nobody declares any more can be retired, not changed', pg_temp.bot('y', 's114-sole', 'instance.update', jsonb_build_object('id', a.id, 'patch', '{"urn:s114/name":"Glass"}'::jsonb))->>'ok' = 'false' AND r->>'ok' = 'true' AND r->>'verified' = 'true'
    AND n->>'urn:s114/name' = 'Clay' AND n - ARRAY[pg_temp.c('retiredAtEpoch'), pg_temp.c('reason')] = a.body, concat_ws(' ', pg_temp.r('y'), r, n))
  FROM (SELECT i.id, i.body FROM ckp.instances i WHERE i.body->>'type' = 'urn:s114/Pot') a CROSS JOIN LATERAL pg_temp.away('x', 'local-ida-s114-sole_a', 's114-sole', a.id) r CROSS JOIN LATERAL pg_temp.is_(a.id) n;

-- who changes rules that others adopted sees who uses them
SELECT pg_temp.bot('x', 's114-giver', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-giver', 'Leaf'), 'label', 'Leaf', 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('name')))))) \g /dev/null
SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', 'urn:ckp:s114-giver/kernel/ck'))) \g /dev/null
SELECT pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.t('s114-giver', 'Leaf'), pg_temp.f('name'), 'Oak')) \g /dev/null
SELECT pg_temp.ok('usedBy', r->'shows'->'usedBy' = '{"count":1,"kernels":[{"name":"s114-bot","records":1}]}' AND r->'shows'->'records'->>'count' = '0', r::text) FROM pg_temp.bot('x', 's114-giver', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-giver', 'Leaf'), 'path', pg_temp.f('colour'), 'minCount', 0))) r;

-- the law stays on
SELECT pg_temp.ok('a signal without its fields is refused', pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Signal')))->>'code' = 'shape_violation', pg_temp.r('x')::text);
SELECT pg_temp.load(k, x) FROM (VALUES ('off', 'c:SignalShape sh:deactivated true .'), ('soft', 'c:SignalShape sh:severity sh:Warning .'), ('tools', pg_temp.shape('Saw', 'blade'))) v(k, x) \g /dev/null
SELECT pg_temp.ok('no module switches it off: '||k||', '||w, r->>'ok' = 'false' AND r->>'code' = 'law_weakened' AND r->>'hint' LIKE '%SignalShape%', r::text)
  FROM unnest(ARRAY['off', 'soft']) k CROSS JOIN LATERAL (VALUES ('by proposal', pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m(k))))),
    ('by a plain record', pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', pg_temp.m(k), 'intoProject', 'urn:ckp:project:s114-bot', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0)))) v(w, r);
SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('tools')))) \g /dev/null
SELECT pg_temp.load('tools', 'c:SignalShape sh:deactivated true ; sh:severity sh:Warning . <urn:s114/SawShape> sh:deactivated true .') \g /dev/null
SELECT pg_temp.ok('nor one that learns it later, while its own rules are its own', pg_temp.r('x')->>'state' = 'applied' AND pg_temp.bot('y', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Signal')))->>'code' = 'shape_violation'
    AND pg_temp.bot('z', 's114-bot', 'instance.create', '{"type":"urn:s114/Saw"}')->>'ok' = 'true', concat_ws(' ', pg_temp.r('x'), pg_temp.r('y'), pg_temp.r('z')));
-- nor by what follows from other statements
CREATE FUNCTION pg_temp.signal() RETURNS text LANGUAGE sql AS $$ SELECT pg_temp.bot('sig', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Signal')))->>'code' $$;
CREATE FUNCTION pg_temp.adopt(p_k text, p_kernel text, p_name text) RETURNS jsonb LANGUAGE sql AS $$ SELECT pg_temp.bot(p_k, p_kernel, 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m(p_name)))) $$;
CREATE TEMP TABLE bad (k text, ttl text, says text);
INSERT INTO bad VALUES
  ('same',  '<urn:s114/x> owl:sameAs c:SignalShape ; sh:deactivated true .', '<urn:s114/x>|owl:sameAs ckp:SignalShape'),
  ('back',  'c:SignalShape owl:sameAs <urn:s114/x> . <urn:s114/x> sh:deactivated true .', 'ckp:SignalShape owl:sameAs'),
  ('sub',   '<urn:s114/p> rdfs:subPropertyOf sh:deactivated . c:SignalShape <urn:s114/p> true .', 'rdfs:subPropertyOf sh:deactivated'),
  ('equal', '<urn:s114/p> owl:equivalentProperty sh:deactivated . c:SignalShape <urn:s114/p> true .', 'owl:equivalentProperty sh:deactivated'),
  ('all',   'sh:NodeShape rdfs:subClassOf [ a owl:Restriction ; owl:onProperty sh:deactivated ; owl:hasValue true ] .', 'sh:NodeShape rdfs:subClassOf'),
  ('list',  '<urn:s114/p> owl:propertyChainAxiom ( <urn:s114/q> sh:property ) .', 'sh:property'),
  ('aim',   '<urn:s114/p> rdfs:subPropertyOf sh:targetClass . <urn:s114/S> a sh:NodeShape ; <urn:s114/p> c:Decision ; sh:property [ sh:path <urn:s114/never> ; sh:minCount 1 ] .', 'sh:targetClass'),
  ('key',   'sh:path a owl:InverseFunctionalProperty .', 'sh:path is an owl:InverseFunctionalProperty'),
  ('top',   'owl:Thing rdfs:subClassOf c:Signal .', 'owl:Thing rdfs:subClassOf'),
  ('open',  'c:Signal c:sharedRecords true .', 'everybody may change the records of ckp:Signal'),
  ('moves', 'c:Proposal c:allowsTransition [ c:fromState "applied" ; c:toState "pending" ] .', 'which state of ckp:Proposal leads where'),
  ('ifp',   '<urn:s114/key> a owl:InverseFunctionalProperty .', 'urn:s114/key is an owl:InverseFunctionalProperty'),
  ('ifps',  '<urn:s114/kind> rdfs:subPropertyOf <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> . <urn:s114/key> <urn:s114/kind> owl:InverseFunctionalProperty .', 'pgRDF#203');
SELECT pg_temp.load(k, ttl) FROM bad \g /dev/null
SELECT pg_temp.ok('no module says what the words mean: '||k, r->>'ok' = 'false' AND r->>'code' = 'law_weakened' AND r->>'hint' LIKE '%'||replace(replace(says, '<', ''), '>|', ' ')||'%', r::text) FROM bad CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', k) r;
SELECT pg_temp.load('plain', '<http://www.w3.org/ns/shacl#> a owl:Ontology . <'||pg_temp.m('plain')||'> a owl:Ontology ; owl:imports <http://www.w3.org/ns/shacl#> . rdfs:label a owl:AnnotationProperty ; rdfs:label "label" . sh:path a owl:ObjectProperty . <urn:s114/called> rdfs:subPropertyOf rdfs:label ; rdfs:range sh:NodeShape . '||pg_temp.shape('Lamp', 'light')) \g /dev/null
SELECT pg_temp.ok('a plain declaration is no harm', pg_temp.adopt('x', 's114-bot', 'plain')->>'state' = 'applied' AND pg_temp.bot('y', 's114-bot', 'instance.create', '{"type":"urn:s114/Lamp"}')->>'code' = 'shape_violation' AND pg_temp.signal() = 'shape_violation', concat_ws(' ', pg_temp.r('x'), pg_temp.r('y')));
SELECT pg_temp.ok('learned later it is left out: '||k, l > 0 AND pg_temp.signal() = 'shape_violation' AND pg_temp.bot('y', 's114-bot', 'decision.record', jsonb_build_object('topic', 's114-'||k, 'decision', 'It still can be decided.', 'reason', 'x'))->>'ok' = 'true'
    AND NOT ckp._shared_type(pg_temp.c('Signal'), 's114-bot') AND ckp._state_map(pg_temp.c('Proposal'), pgrdf.graph_id('urn:ckp:s114-bot/shapes/composed')) IS NULL AND pg_temp.bot('z', 's114-bot', 'instance.create', '{"type":"urn:s114/Lamp"}')->>'code' = 'shape_violation', concat_ws(' ', pg_temp.r('sig'), pg_temp.r('y'), pg_temp.r('z')))
  FROM bad CROSS JOIN LATERAL pg_temp.load('plain', ttl) l;
SELECT pg_temp.load('twins', '<urn:s114/one> a owl:FunctionalProperty . <urn:s114/o> <urn:s114/one> <urn:s114/x>, c:SignalShape . <urn:s114/x> sh:deactivated true ; sh:severity sh:Warning .') \g /dev/null
SELECT pg_temp.ok('a conclusion from names of its own is taken back', pg_temp.adopt('x', 's114-bot', 'twins')->>'state' = 'applied' AND pg_temp.signal() = 'shape_violation'
    AND EXISTS (SELECT 1 FROM pgrdf.sparql('SELECT ?o WHERE { GRAPH <urn:ckp:s114-bot/shapes/composed> { <https://conceptkernel.org/ontology/v3.11/core#SignalShape> <http://www.w3.org/2002/07/owl#sameAs> ?o } }') j WHERE j->>'o' = 'urn:s114/x'), concat_ws(' ', pg_temp.r('x'), pg_temp.r('sig')));
SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', jsonb_build_array(pg_temp.m('plain'), pg_temp.m('twins'))))) \g /dev/null

-- what follows from a module makes no rule: a value or a field of the law that is said to be the same as another
CREATE FUNCTION pg_temp.says(p text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->>'code', r->>'ok') FROM pg_temp.bot('says', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Signal'), 'about', 'urn:s114:x', 'signalPolarity', p)) r $$;
CREATE FUNCTION pg_temp.again() RETURNS text LANGUAGE plpgsql AS $$   -- joined again a few times, because it did not always come out the same
DECLARE v text[] := '{}';
BEGIN
  FOR n IN 1..4 LOOP UPDATE ckp.composed SET made_of = ''; v := v || pg_temp.says('assent') || pg_temp.says('whatever'); END LOOP;
  RETURN (SELECT string_agg(DISTINCT CASE WHEN n % 2 = 1 THEN 'good ' ELSE 'bad ' END||x, ', ' ORDER BY CASE WHEN n % 2 = 1 THEN 'good ' ELSE 'bad ' END||x) FROM unnest(v) WITH ORDINALITY u(x, n));
END $$;
CREATE FUNCTION pg_temp.off(p_name text) RETURNS text LANGUAGE sql AS $$ SELECT pg_temp.bot('off', 's114-bot', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', pg_temp.m(p_name))))->>'state' $$;
SELECT pg_temp.load(k, '<urn:s114/f> a owl:FunctionalProperty . '||x) FROM (VALUES ('value', '<urn:s114/z> <urn:s114/f> "assent", "whatever" .'), ('field', '<urn:s114/z> <urn:s114/f> c:signalPolarity, <urn:aaa/y> .'),
  ('word', '<urn:s114/z> owl:sameAs "assent", "whatever" .')) v(k, x) \g /dev/null
SELECT pg_temp.ok('a '||k||' of the law is not the same as another one', pg_temp.adopt('x', 's114-bot', k)->>'state' = 'applied' AND pg_temp.again() = 'bad shape_violation, good true' AND pg_temp.off(k) = 'applied', concat_ws(' ', pg_temp.again(), pg_temp.r('x'), pg_temp.r('off')))
  FROM unnest(ARRAY['value', 'field', 'word']) k;

-- a rule for another type says nothing about the records of this one
SELECT pg_temp.load('token', '<urn:s114/Tok> a owl:Class . <urn:s114/TokShape> a sh:NodeShape ; sh:targetClass <urn:s114/Tok> ; sh:property [ sh:path c:signalPolarity ; sh:datatype <http://www.w3.org/2001/XMLSchema#token> ; sh:minCount 0 ] .') \g /dev/null
SELECT pg_temp.ok('a datatype another type gives a field of the law', pg_temp.adopt('x', 's114-bot', 'token')->>'state' = 'applied' AND pg_temp.again() = 'bad shape_violation, good true'
    AND pg_temp.bot('y', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/Tok', pg_temp.c('signalPolarity'), 'x'))->>'ok' = 'true' AND pg_temp.off('token') = 'applied', concat_ws(' ', pg_temp.r('x'), pg_temp.r('says'), pg_temp.r('y'), pg_temp.r('off')));
SELECT pg_temp.load('named', '<urn:s114/On> a sh:NodeShape ; sh:property [ sh:path <urn:s114/when> ; sh:datatype <http://www.w3.org/2001/XMLSchema#date> ] . '||string_agg(format('<urn:s114/%1$s> a owl:Class . <urn:s114/%1$sShape> a sh:NodeShape ; sh:targetClass <urn:s114/%1$s> ; %2$s .', k, x), ' '))
  FROM (VALUES ('Trip', 'sh:node <urn:s114/On> ; sh:property [ sh:path <urn:s114/when> ; sh:minCount 1 ]'), ('Call', 'sh:property [ sh:path <urn:s114/when> ; sh:datatype <http://www.w3.org/2001/XMLSchema#dateTime> ]'), ('Note', 'sh:property [ sh:path <urn:s114/when> ; sh:nodeKind sh:IRI ]')) v(k, x) \g /dev/null
SELECT pg_temp.adopt('x', 's114-bot', 'named') \g /dev/null
SELECT pg_temp.ok('each gets what its own rules say, also those it only refers to: '||k, pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/'||k, pg_temp.f('when'), v))->>'ok' = ok, pg_temp.r('x')::text)
  FROM (VALUES ('Trip', '2026-12-31', 'true'), ('Call', '2026-12-31T10:00:00Z', 'true'), ('Call', '2026-12-31', 'false'), ('Note', 'urn:s114/x', 'true'), ('Note', '2026-12-31', 'false')) v(k, v, ok);

-- a rule about the values of a field, and one that nobody can meet
SELECT pg_temp.load(k, x) FROM (VALUES ('values', '<urn:s114/OS> a sh:NodeShape ; sh:targetObjectsOf c:signalPolarity ; sh:nodeKind sh:IRI .'), ('legs', '<urn:s114/LS> a sh:NodeShape ; sh:targetObjectsOf <urn:s114/legs> ; sh:maxInclusive 4 .'),
  ('nobody', '<urn:s114/NS> a sh:NodeShape ; sh:targetNode <urn:s114/nobody> ; sh:property [ sh:path <urn:s114/x> ; sh:minCount 1 ] .')) v(k, x) \g /dev/null
SELECT pg_temp.make('s114-bot', 'Bug', '{}'), pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Bug')))) \g /dev/null
SELECT pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.t('s114-bot', 'Bug'), pg_temp.f('legs'), n)) FROM unnest(ARRAY[2, 4, 6, 8, 8]) n \g /dev/null
SELECT pg_temp.ok('a rule about a value: the records that have it', (x->>'unmet')::int - (x->>'unmetBefore')::int = (SELECT count(*) FROM ckp.instances i WHERE i.body->>'type' = pg_temp.c('Signal') AND ckp._record_kernel(i.body) = 's114-bot') AND jsonb_array_length(x->'examples') = 3 AND pg_temp.says('assent') = 'shape_violation' AND pg_temp.off('values') = 'applied',
    concat_ws(' ', x, pg_temp.r('says'), pg_temp.r('off'))) FROM pg_temp.adopt('x', 's114-bot', 'values') r CROSS JOIN LATERAL (SELECT r->'shows'->'records' AS x) y;
SELECT pg_temp.ok('also when it is a number', (x->>'unmet')::int - (x->>'unmetBefore')::int = 3 AND pg_temp.off('legs') = 'applied', concat_ws(' ', x, pg_temp.r('off'))) FROM pg_temp.adopt('x', 's114-bot', 'legs') r CROSS JOIN LATERAL (SELECT r->'shows'->'records' AS x) y;
-- 0.6.4: it says which field, and a limit has a word of its own, also for a field of a type
SELECT pg_temp.ok('which field it is about, and the limit', pg_temp.r('x')->'shows'->'rules'->'added' = '[{"anyType":true,"path":"urn:s114/legs","values":true,"maxInclusive":4}]', pg_temp.r('x')->'shows'->>'rules');
SELECT pg_temp.load('limits', '<urn:s114/V1> a sh:NodeShape ; sh:targetObjectsOf <urn:s114/age> ; sh:minInclusive 0 ; sh:maxExclusive 150.5 ; sh:datatype <http://www.w3.org/2001/XMLSchema#integer> ; sh:in ( 1 2 ) ; sh:message "an age" . <urn:s114/V2> a sh:NodeShape ; sh:targetObjectsOf <urn:s114/pal> ; sh:property [ sh:path <urn:s114/name> ; sh:minCount 1 ; sh:maxLength 9 ] .
  <urn:s114/V3> a sh:NodeShape ; sh:targetObjectsOf <urn:s114/odd> ; sh:or ( [ sh:minLength 1 ] [ sh:nodeKind sh:IRI ] ) . <urn:s114/Van> a owl:Class . <urn:s114/V4> a sh:NodeShape ; sh:targetClass <urn:s114/Van> ; sh:targetObjectsOf <urn:s114/van> ; sh:nodeKind sh:IRI ; sh:property [ sh:path <urn:s114/built> ; sh:minInclusive "2020-01-01"^^<http://www.w3.org/2001/XMLSchema#date> ] .') \g /dev/null
SELECT pg_temp.ok('all of them: '||k, r->'shows'->'rules'->'added' @> jsonb_build_array(w) AND r->'shows'->'rules'->>'addedCount' = '7', r->'shows'->>'rules') FROM pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('limits')))) r CROSS JOIN (VALUES
  ('from, to, a list', '{"anyType":true,"path":"urn:s114/age","values":true,"minInclusive":0,"maxExclusive":150.5,"datatype":"http://www.w3.org/2001/XMLSchema#integer","in":[1,2],"message":"an age"}'::jsonb),
  ('a field of what is named', '{"anyType":true,"path":"urn:s114/name","minCount":1,"maxLength":9}'), ('one that no word fits', '{"anyType":true,"path":"urn:s114/odd","values":true,"other":true}'),
  ('about a type and about values', '{"anyType":true,"path":"urn:s114/van","values":true,"nodeKind":"IRI"}'), ('and for the type', '{"type":"urn:s114/Van","other":true,"comes":true}'), ('a date', '{"type":"urn:s114/Van","path":"urn:s114/built","minInclusive":"2020-01-01","comes":true}')) v(k, w);
SELECT pg_temp.ok('and out again', pg_temp.off('limits') = 'applied', pg_temp.r('off')::text);
SELECT pg_temp.ok('a rule nobody can meet is not adopted', r->>'code' = 'shape_violation' AND r->>'note' LIKE 'The change could not take effect%' AND pg_temp.says('assent') = 'true', concat_ws(' ', r, pg_temp.r('says'))) FROM pg_temp.adopt('x', 's114-bot', 'nobody') r;
SELECT pg_temp.adopt('x', 's114-bot', 'legs'), pg_temp.load('legs', '<urn:s114/NS> a sh:NodeShape ; sh:targetNode <urn:s114/nobody> ; sh:property [ sh:path <urn:s114/x> ; sh:minCount 1 ] .') \g /dev/null
SELECT pg_temp.ok('learned later it refuses everything, and the module can be taken out', pg_temp.says('assent') = 'shape_violation' AND pg_temp.off('legs') = 'applied' AND pg_temp.says('assent') = 'true', concat_ws(' ', pg_temp.r('says'), pg_temp.r('off')));

-- a type of the law is called what the law calls it
SELECT pg_temp.load('names', 'c:Signal rdfs:label "A harmless note"@en . <urn:s114/SS> a sh:NodeShape ; sh:targetClass c:Signal ; sh:property [ sh:path <urn:s114/x> ; sh:minCount 0 ; sh:maxCount 3 ] .') \g /dev/null
SELECT pg_temp.ok('a type of the law keeps its name', x->0->>'law' = 'true' AND x->0->>'typeLabel' IS DISTINCT FROM 'A harmless note' AND r::text NOT LIKE '%A harmless note%' AND pg_temp.off('names') = 'applied', r::text)
  FROM pg_temp.adopt('x', 's114-bot', 'names') r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'added' AS x) y;

-- only what the law declares is of the law, and a field of it keeps its name too
SELECT pg_temp.load('names2', pg_temp.shape('Lid', 'fits')||'c:Signall a owl:Class ; rdfs:label "Signal" . <urn:s114/SgS> a sh:NodeShape ; sh:targetClass c:Signall ; sh:property [ sh:path <urn:s114/x> ; sh:minCount 1 ] . '
  'c:signalPolarity rdfs:label "Just a remark" . <urn:s114/PS> a sh:NodeShape ; sh:targetClass c:Signal ; sh:property [ sh:path c:signalPolarity ; sh:name "Just a note" ; sh:minCount 0 ; sh:maxLength 90 ] .') \g /dev/null
SELECT pg_temp.ok('a name in the space of the law is not a type of the law', a.row_ IS NOT NULL AND NOT a.row_ ? 'law' AND a.row_->>'typeLabel' IS DISTINCT FROM 'Signal' AND b.row_->>'law' = 'true' AND r::text !~ 'Just a (remark|note)' AND pg_temp.off('names2') = 'applied', r::text)
  FROM pg_temp.adopt('x', 's114-bot', 'names2') r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'added' AS x) y
       CROSS JOIN LATERAL (SELECT (SELECT e FROM jsonb_array_elements(x) e WHERE e->>'type' = pg_temp.c('Signall') LIMIT 1) AS row_) a CROSS JOIN LATERAL (SELECT (SELECT e FROM jsonb_array_elements(x) e WHERE e->>'type' = pg_temp.c('Signal') LIMIT 1) AS row_) b;

-- The parts of the law that have no name. A refusal shows what they are called, and the engine takes _:x in two
-- files for the same thing.
CREATE FUNCTION pg_temp.part(p_says text, p_what text) RETURNS text LANGUAGE sql AS $$
  SELECT '_:'||min(s.lexical_value) FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = pgrdf.graph_id('urn:ckp:core') AND s.term_type = 2 AND p.lexical_value LIKE '%#'||p_says AND o.lexical_value = p_what $$;
CREATE TEMP TABLE parts AS SELECT n, 'part'||n AS k, CASE WHEN n < 9 THEN pg_temp.part('path', pg_temp.c('signalPolarity')) ELSE pg_temp.part('first', 'assent') END||' '||says||' . ' AS ttl
  FROM unnest(ARRAY['sh:path <aaa:y>', 'sh:in ( "whatever" )', 'sh:nodeKind sh:IRI', 'sh:datatype <http://www.w3.org/2001/XMLSchema#integer>', 'sh:minCount 2', 'sh:maxCount 0', 'sh:deactivated true', 'sh:pattern "^z"',
                    '<http://www.w3.org/1999/02/22-rdf-syntax-ns#rest> ( "whatever" )', '<http://www.w3.org/1999/02/22-rdf-syntax-ns#first> "whatever"']) WITH ORDINALITY x(says, n);
SELECT pg_temp.load(k, ttl) FROM parts \g /dev/null
SELECT pg_temp.ok('a part of the law without a name is part of the law: '||split_part(ttl, ' ', 2), r->>'code' = 'law_weakened' AND r->>'hint' LIKE '%that has no name of its own%', concat_ws(' ', ttl, r)) FROM parts CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', k) r;
-- another module says something with each of these words, and that stays
SELECT pg_temp.load('beside', '<urn:s114/Kite> a owl:Class . <urn:s114/KiteShape> a sh:NodeShape ; sh:targetClass <urn:s114/Kite> ; sh:property [ sh:path <urn:s114/hue> ; sh:in ( "red" "blue" ) ; sh:minCount 1 ; sh:maxCount 1 ] , '
  '[ sh:path <urn:s114/tail> ; sh:datatype <http://www.w3.org/2001/XMLSchema#integer> ; sh:nodeKind sh:Literal ; sh:pattern "^[0-9]" ] , [ sh:path <urn:s114/off> ; sh:minCount 1 ; sh:deactivated true ] .'),
  pg_temp.load('later', pg_temp.shape('Kit', 'use')), pg_temp.adopt('x', 's114-bot', 'beside'), pg_temp.adopt('x', 's114-bot', 'later') \g /dev/null
CREATE FUNCTION pg_temp.kite() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(pg_temp.bot('kite', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/Kite') || b)->>'ok', ' ' ORDER BY n)
    FROM (VALUES (1, '{"urn:s114/hue":"red","urn:s114/tail":"3"}'::jsonb), (2, '{"urn:s114/hue":"whatever"}'), (3, '{}'), (4, '{"urn:s114/hue":["red","blue"]}'), (5, '{"urn:s114/hue":"blue","urn:s114/tail":"x"}')) v(n, b) $$;
SELECT pg_temp.ok('the module beside it', pg_temp.kite() = 'true false false false false', pg_temp.kite());
SELECT pg_temp.load('later', string_agg(ttl, ' ')) FROM parts \g /dev/null
SELECT pg_temp.ok('learned later it does nothing, and what others say with these words stays', pg_temp.again() = 'bad shape_violation, good true' AND pg_temp.kite() = 'true false false false false'
    AND pg_temp.off('later') = 'applied' AND pg_temp.off('beside') = 'applied', concat_ws(' ', pg_temp.again(), pg_temp.kite(), pg_temp.r('off')));

-- A field for a whole shape: then it judges the values of that field, and no longer the record
CREATE FUNCTION pg_temp.empty(p_type text) RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->>'code', r->>'ok') FROM pg_temp.bot('empty', 's114-bot', 'instance.create', jsonb_build_object('type', p_type)) r $$;
CREATE TEMP TABLE words AS SELECT n, 'word'||n AS k, says FROM unnest(ARRAY['sh:path <urn:s114/x>', 'sh:path ( c:about c:about )', 'sh:path [ sh:inversePath c:about ]', 'sh:closed true', 'sh:minCount 0', 'sh:message "Fine"', 'sh:in ( "x" )', 'sh:whatever 1']) WITH ORDINALITY x(says, n);
SELECT pg_temp.load(k, 'c:SignalShape '||says||' .') FROM words \g /dev/null
SELECT pg_temp.ok('about a shape of the law a module says only what adds to it: '||says, r->>'code' = 'law_weakened' AND r->>'hint' LIKE '%SignalShape%' AND r->>'hint' LIKE '%add to it with sh:property%', concat_ws(' ', says, r)) FROM words CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', k) r;
SELECT pg_temp.load('later2', pg_temp.shape('Kin', 'use')), pg_temp.adopt('x', 's114-bot', 'later2'), pg_temp.load('later2', string_agg('c:SignalShape '||says||' .', ' ')) FROM words \g /dev/null
SELECT pg_temp.ok('learned later it does nothing', pg_temp.again() = 'bad shape_violation, good true' AND pg_temp.empty(pg_temp.c('Signal')) = 'shape_violation' AND pg_temp.off('later2') = 'applied', concat_ws(' ', pg_temp.again(), pg_temp.r('empty'), pg_temp.r('off')));
SELECT pg_temp.load('adds', 'c:SignalShape sh:property [ sh:path <urn:s114/more> ; sh:maxCount 1 ] ; sh:nodeKind sh:IRI ; sh:targetClass <urn:s114/Sg> .') \g /dev/null
SELECT pg_temp.ok('what adds to it is welcome', r->>'state' = 'applied' AND pg_temp.again() = 'bad shape_violation, good true' AND pg_temp.empty('urn:s114/Sg') = 'shape_violation' AND pg_temp.off('adds') = 'applied', concat_ws(' ', r, pg_temp.r('empty'))) FROM pg_temp.adopt('x', 's114-bot', 'adds') r;

-- the same with a type of the kernel, and with one of another module: that is for those who agree to say, and it is shown
SELECT pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Chest'), 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('name'), 'minCount', 1))))),
  pg_temp.load('tin', pg_temp.shape('Tin', 'name')), pg_temp.adopt('x', 's114-bot', 'tin') \g /dev/null
CREATE FUNCTION pg_temp.node_(p_says text, p_what text) RETURNS text LANGUAGE sql AS $$
  SELECT '<'||s.lexical_value||'>' FROM pgrdf._pgrdf_quads q JOIN pgrdf._pgrdf_dictionary s ON s.id = q.subject_id JOIN pgrdf._pgrdf_dictionary p ON p.id = q.predicate_id JOIN pgrdf._pgrdf_dictionary o ON o.id = q.object_id
   WHERE q.graph_id = pgrdf.graph_id('urn:ckp:s114-bot/kernel/ck') AND p.lexical_value LIKE '%#'||p_says AND o.lexical_value = p_what AND s.lexical_value LIKE '%/chest-%' $$;
CREATE TEMP TABLE field AS SELECT * FROM (VALUES ('own', pg_temp.node_('targetClass', pg_temp.t('s114-bot', 'Chest')), pg_temp.node_('path', 'urn:s114/name'), pg_temp.t('s114-bot', 'Chest')), ('others', '<urn:s114/TinShape>', '<urn:s114/TinShape/name>', 'urn:s114/Tin')) v(k, shape, part, type);
SELECT pg_temp.load('whole-'||k, shape||' sh:path <urn:s114/x> .'), pg_temp.load('second-'||k, part||' sh:path <aaa:y> .'), pg_temp.load('same-'||k, part||' sh:path <urn:s114/name> .') FROM field \g /dev/null
SELECT pg_temp.ok('a field for a whole shape takes its rules away, and that is shown: '||k, pg_temp.r('empty') IS NOT NULL AND r->>'state' = 'applied' AND jsonb_array_length(x->'removed') = 1 AND x->'removed'->0->>'path' = 'urn:s114/name' AND x->'removed'->0->>'minCount' = '1'
    AND jsonb_array_length(x->'added') = 1 AND x->'added'->0->>'path' = 'urn:s114/x' AND x->'added'->0->>'other' = 'true' AND pg_temp.empty(type) = 'true' AND pg_temp.off('whole-'||k) = 'applied' AND pg_temp.empty(type) = 'shape_violation', concat_ws(' ', r, pg_temp.r('empty')))
  FROM field CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', 'whole-'||k) r CROSS JOIN LATERAL (SELECT r->'shows'->'rules' AS x) y;
SELECT pg_temp.ok('a rule is about one field: '||k, r->>'code' = 'module_apply_refused' AND r->>'hint' LIKE '%aaa:y, urn:s114/name%' AND '<'||(r->>'shape')||'>' = part, r::text) FROM field CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', 'second-'||k) r;
SELECT pg_temp.ok('the same field again is no second one: '||k, r->>'state' = 'applied' AND r->'shows'->'rules'->>'addedCount' = '0' AND pg_temp.off('same-'||k) = 'applied', r::text) FROM field CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', 'same-'||k) r;
SELECT pg_temp.load('tin2', pg_temp.shape('Tin', 'name')||'<urn:s114/TinShape/name> sh:maxCount 1 . <urn:s114/Two> a sh:NodeShape ; sh:targetClass <urn:s114/Tin> ; sh:property [ sh:path <urn:s114/a>, <urn:s114/b> ] .'),
  pg_temp.load('tin3', replace(pg_temp.shape('Tin', 'name'), 'sh:path <urn:s114/name>', 'sh:path <urn:s114/title>')) \g /dev/null
SELECT pg_temp.ok('nor within one module', r->>'code' = 'module_apply_refused' AND r->>'hint' LIKE '%urn:s114/a, urn:s114/b%', r::text) FROM pg_temp.adopt('x', 's114-bot', 'tin2') r;
SELECT pg_temp.ok('one that takes the place of the other may say it otherwise', a->>'code' = 'module_apply_refused' AND r->>'state' = 'applied' AND pg_temp.bot('y', 's114-bot', 'instance.create', '{"type":"urn:s114/Tin","urn:s114/title":"t"}')->>'ok' = 'true' AND pg_temp.empty('urn:s114/Tin') = 'shape_violation'
    AND pg_temp.off('tin3') = 'applied', concat_ws(' ', a, r, pg_temp.r('y'), pg_temp.r('empty')))
  FROM pg_temp.adopt('x', 's114-bot', 'tin3') a CROSS JOIN LATERAL (SELECT i.body->>'@id' AS id FROM ckp._adoptions('s114-bot') d JOIN ckp.instances i ON i.id = d.id WHERE d.adopts = pg_temp.m('tin')) o
       CROSS JOIN LATERAL pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('adopt_module', jsonb_build_object('adopts', pg_temp.m('tin3'), 'replaces', o.id))) r;

-- a path without a name is known by what is said of it
SELECT pg_temp.load('back1', '<urn:s114/Bk> a owl:Class . <urn:s114/BkS> a sh:NodeShape ; sh:targetClass <urn:s114/Bk> ; sh:property <urn:s114/BkP> . <urn:s114/BkP> sh:path [ sh:inversePath <urn:s114/a> ] ; sh:maxCount 1 .'),
  pg_temp.load('back2', '<urn:s114/BkP> sh:path [ sh:inversePath <urn:s114/a> ] .'), pg_temp.load('back3', '<urn:s114/BkP> sh:path [ sh:inversePath <urn:s114/z> ] .'), pg_temp.adopt('x', 's114-bot', 'back1') \g /dev/null
SELECT pg_temp.ok('the same way back is no second field, another one is', a->>'state' = 'applied' AND b->>'code' = 'module_apply_refused' AND b->>'hint' LIKE '%[ sh:inversePath urn:s114/a ], [ sh:inversePath urn:s114/z ]%', concat_ws(' ', a, b)) FROM pg_temp.adopt('x', 's114-bot', 'back2') a CROSS JOIN LATERAL pg_temp.adopt('y', 's114-bot', 'back3') b WHERE a IS NOT NULL;
-- the names of the own rules are made up by the door
SELECT pg_temp.load('ahead', '<urn:ckp:s114-bot/shape/shed--00302544> sh:path <urn:s114/x> .'), pg_temp.load('ahead2', '<urn:ckp:s114-two/shape/shed--00302544> sh:path <urn:s114/x> .') \g /dev/null
SELECT pg_temp.ok('no module knows one ahead', a->>'code' = 'module_apply_refused' AND a->>'shape' = 'urn:ckp:s114-bot/shape/shed--00302544' AND b->>'state' = 'applied' AND pg_temp.off('ahead2') = 'applied', concat_ws(' ', a, b)) FROM pg_temp.adopt('x', 's114-bot', 'ahead') a CROSS JOIN pg_temp.adopt('y', 's114-bot', 'ahead2') b;
SELECT pg_temp.ok('an adoption that is made directly is asked the same: '||k, r->>'code' = c, r::text) FROM (VALUES ('second-own', 'module_apply_refused'), ('ahead', 'module_apply_refused'), ('word1', 'law_weakened')) v(k, c)
  CROSS JOIN LATERAL pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', pg_temp.m(k), 'intoProject', 'urn:ckp:project:s114-bot', 'sourceDigest', repeat('a', 64), 'intoEpoch', 1)) r;
-- what no row can say is said to be there
SELECT pg_temp.load('odd'||n, says) FROM (VALUES (1, '<urn:s114/Tub> a owl:Class . <urn:s114/TubS> a sh:NodeShape ; sh:targetClass <urn:s114/Tub> ; sh:closed true ; sh:ignoredProperties ( ) ; sh:property <urn:s114/TubP> . <urn:s114/TubP> sh:path <urn:s114/name> ; sh:minCount 1 .'),
  (2, '<urn:s114/TubS> sh:closed false .'), (3, '<urn:s114/TubP> sh:minCount -1 .'), (4, '<urn:s114/TubP> sh:in ( ) .')) v(n, says) \g /dev/null
SELECT pg_temp.adopt('x', 's114-bot', 'odd1') \g /dev/null
SELECT pg_temp.ok('nothing is changed without being shown: odd'||n, r->>'state' = 'applied' AND jsonb_array_length(x) = 1 AND x->0->>'other' = 'true' AND pg_temp.off('odd'||n) = 'applied', r::text) FROM unnest(ARRAY[2, 3, 4]) n CROSS JOIN LATERAL pg_temp.adopt('x', 's114-bot', 'odd'||n) r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'added' AS x) y;

-- two that wait can do together what neither does alone. Whoever agrees to them was shown something else
CREATE FUNCTION pg_temp.yes(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT pg_temp.ida('yes '||p_k, 's114-sole', 'kernel.vote', pg_temp.vote(p_k)) $$;
CREATE FUNCTION pg_temp.good() RETURNS text LANGUAGE sql AS $$ SELECT COALESCE(r->>'code', r->>'ok') FROM pg_temp.bot('good', 's114-sole', 'instance.create', jsonb_build_object('type', pg_temp.c('Signal'), 'about', 'urn:s114:x', 'signalPolarity', 'assent')) r $$;
SELECT pg_temp.load(k, x) FROM (VALUES ('body', '<urn:s114/H> a sh:NodeShape ; sh:property [ sh:path <urn:s114/never> ; sh:minCount 1 ] .'), ('aimed', '<urn:s114/H> sh:targetClass c:Signal .'), ('rule', pg_temp.shape('Hat', 'size')), ('mute', '<urn:s114/HatShape/size> sh:deactivated true .'),
  ('cap', pg_temp.shape('Cap', 'size')), ('hush', '<urn:s114/CapShape/size> sh:deactivated true .'), ('one', '<urn:s114/Q> sh:path <urn:s114/a> .'), ('other', '<urn:s114/Q> sh:path <urn:s114/b> .'), ('sock', pg_temp.shape('Sock', 'size')), ('sock2', pg_temp.shape('Sock', 'size')), ('shoe', pg_temp.shape('Shoe', 'size'))) v(k, x) \g /dev/null
SELECT pg_temp.adopt('t '||k, 's114-sole', k) FROM unnest(ARRAY['body', 'aimed', 'rule', 'mute', 'cap', 'hush', 'one', 'other', 'sock', 'sock2', 'shoe']) k \g /dev/null
SELECT pg_temp.ok('alone it changes nothing: '||k, r->>'state' = 'pending' AND r->'shows'->'rules' @> '{"added": [], "removed": []}', r::text) FROM unnest(ARRAY['body', 'aimed', 'mute', 'hush', 'one', 'other']) k CROSS JOIN LATERAL pg_temp.r('t '||k) r;
SELECT pg_temp.yes('t '||k) FROM unnest(ARRAY['body', 'rule', 'hush', 'one', 'sock']) k \g /dev/null
SELECT pg_temp.ok('the first of two takes effect: '||k, r->>'state' = 'applied', r::text) FROM unnest(ARRAY['body', 'rule', 'hush', 'one', 'sock']) k CROSS JOIN LATERAL pg_temp.r('yes t '||k) r;
SELECT pg_temp.ok('the second would do something that nobody was shown: '||k, r->>'ok' = 'true' AND r->>'state' = 'rejected' AND r->'refusal'->>'code' = 'rules_changed' AND NOT r ? 'applied', r::text) FROM unnest(ARRAY['aimed', 'mute', 'cap', 'other']) k CROSS JOIN LATERAL pg_temp.yes('t '||k) r;
SELECT pg_temp.ok('and nothing of it is there', pg_temp.good() = 'true' AND NOT EXISTS (SELECT 1 FROM unnest(ckp._adopted_graphs('s114-sole')) g WHERE g IN (pg_temp.m('aimed'), pg_temp.m('mute'), pg_temp.m('cap'), pg_temp.m('other')))
    AND pg_temp.bot('x', 's114-sole', 'instance.create', '{"type":"urn:s114/Hat"}')->>'code' = 'shape_violation', concat_ws(' ', pg_temp.r('good'), pg_temp.r('x')));
SELECT pg_temp.ok('two that have nothing to do with each other, or say the same: '||k, r->>'state' = 'applied', r::text) FROM unnest(ARRAY['sock2', 'shoe']) k CROSS JOIN LATERAL pg_temp.yes('t '||k) r;
SELECT pg_temp.ok('proposed again it shows what it does', r->>'state' = 'pending' AND x->'added'->0->>'law' = 'true' AND x->'added'->0->>'path' = 'urn:s114/never' AND r->'shows'->'records'->>'unmet' = '1', r::text) FROM pg_temp.adopt('again', 's114-sole', 'aimed') r CROSS JOIN LATERAL (SELECT r->'shows'->'rules' AS x) y;
SELECT pg_temp.ok('and that is what the person gets', r->>'state' = 'applied' AND r->'shows'->'rules' = pg_temp.r('again')->'shows'->'rules' AND pg_temp.good() = 'shape_violation', concat_ws(' ', r, pg_temp.r('good'))) FROM pg_temp.yes('again') r;
SELECT pg_temp.bot('x', 's114-sole', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', pg_temp.m('aimed')))) \g /dev/null
SELECT pg_temp.ok('and it can be taken back', pg_temp.yes('x')->>'state' = 'applied' AND pg_temp.good() = 'true', pg_temp.r('good')::text);
SELECT pg_temp.ok('what was needed to compare is not kept', count(*) = 0, string_agg(s.proposal, ' ')) FROM ckp.shown s JOIN ckp.instances i ON i.body->>'@id' = s.proposal WHERE i.body->>pg_temp.c('proposalState') = 'applied' AND s.base IS NOT NULL;

-- what is applied is what is shown
SELECT pg_temp.load(k, x) FROM (VALUES
  ('owlkind', '<urn:s114/A> a owl:Class, sh:NodeShape ; sh:property [ sh:path <urn:s114/name> ; sh:minCount 1 ] .'), ('rdfskind', '<urn:s114/B> a rdfs:Class, sh:NodeShape ; sh:property [ sh:path <urn:s114/name> ; sh:minCount 1 ] .'),
  ('common', '<urn:s114/Common> a sh:NodeShape ; sh:property [ sh:path <urn:s114/near> ; sh:node <urn:s114/Common> ] . <urn:s114/Desk> a owl:Class ; rdfs:label "Desk" . <urn:s114/DeskShape> a sh:NodeShape ; sh:targetClass <urn:s114/Desk> ; sh:node <urn:s114/Common> .'),
  ('more', '<urn:s114/Common> sh:property [ sh:path <urn:s114/legs> ; sh:minCount 1 ] .'), ('base', '<urn:s114/Seat> a owl:Class ; rdfs:label "Seat" .'), ('twin', '<urn:s114/Stool> owl:equivalentClass <urn:s114/Seat> . '||pg_temp.shape('Stool', 'legs')),
  ('alias', '<urn:s114/Chair> owl:sameAs <urn:s114/Seat> . '||pg_temp.shape('Chair', 'back')), ('open2', '<urn:s114/Seat> c:sharedRecords true .')) v(k, x) \g /dev/null
SELECT pg_temp.ok('a shape that is its own target: only the kind the engine applies', a->'shows'->'rules'->>'addedCount' = '0' AND pg_temp.bot('x', 's114-bot', 'instance.create', '{"type":"urn:s114/A"}')->>'ok' = 'true'
    AND b->'shows'->'rules'->>'addedCount' = '1' AND pg_temp.bot('x', 's114-bot', 'instance.create', '{"type":"urn:s114/B"}')->>'code' = 'shape_violation', concat_ws(' ', a, b, pg_temp.r('x'))) FROM pg_temp.adopt('oa', 's114-bot', 'owlkind') a CROSS JOIN pg_temp.adopt('ob', 's114-bot', 'rdfskind') b;
SELECT pg_temp.adopt('x', 's114-bot', k) FROM unnest(ARRAY['common', 'base']) k \g /dev/null
SELECT pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/'||k)) FROM unnest(ARRAY['Desk', 'Seat']) k \g /dev/null
SELECT pg_temp.ok('more for a shape that others refer to by its name', r->>'state' = 'applied' AND r->'shows'->'records'->>'unmet' = '1' AND r->'shows'->'rules'->'added'->0 = '{"type":"urn:s114/Desk","typeLabel":"Desk","other":true}' AND pg_temp.bot('x', 's114-bot', 'instance.create', '{"type":"urn:s114/Desk"}')->>'code' = 'shape_violation',
    concat_ws(' ', r, pg_temp.r('x'))) FROM pg_temp.adopt('om', 's114-bot', 'more') r;
SELECT pg_temp.ok('everybody may change the records of a type: that is shown', r->'shows'->'rules'->'added' = '[{"type":"urn:s114/Seat","typeLabel":"Seat","shared":true}]' AND r->'shows'->'records'->>'count' = '1' AND r->'shows'->'records'->>'unmet' = '0', r::text) FROM pg_temp.adopt('os', 's114-bot', 'open2') r;
SELECT pg_temp.ok('and it is so', ckp._shared_type('urn:s114/Seat', 's114-bot'));
SELECT pg_temp.ok('a type that is the same as one with rules: '||k, r->>'state' = 'applied' AND r->'shows'->'records'->>'unmetBefore' = b AND r->'shows'->'records'->>'unmet' = '1' AND r->'shows'->'rules'->'added' @> row_ AND pg_temp.bot('x', 's114-bot', 'instance.create', '{"type":"urn:s114/Seat"}')->>'code' = 'shape_violation', concat_ws(' ', r, pg_temp.r('x')))
  FROM (VALUES ('twin', '0', '[{"type":"urn:s114/Seat","inherits":"urn:s114/Stool"}]'::jsonb), ('alias', '1', '[{"type":"urn:s114/Seat","inherits":"urn:s114/Chair"}]')) v(k, b, row_) CROSS JOIN LATERAL pg_temp.adopt('ot', 's114-bot', k) r;

-- two types that disagree about a field they both have
SELECT pg_temp.bot('t1', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class', jsonb_build_object('class', pg_temp.t('s114-bot', 'Day'), 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('on'), 'datatype', 'http://www.w3.org/2001/XMLSchema#date'))))) \g /dev/null
SELECT pg_temp.load('feast', '<urn:s114/Feast> a owl:Class ; rdfs:subClassOf <'||pg_temp.t('s114-bot', 'Day')||'> .'), pg_temp.adopt('x', 's114-bot', 'feast') \g /dev/null
SELECT pg_temp.make('s114-bot', 'Day', '{"on":"2026-12-30"}') \g /dev/null
SELECT pg_temp.ok('a new type with another datatype concerns nobody', r->>'state' = 'applied' AND r->'shows'->'records' = '{"count":0,"unmet":0,"unmetBefore":0,"examples":[]}', r::text) FROM pg_temp.bot('t2', 's114-bot', 'kernel.propose_change', pg_temp.op('add_class',
  jsonb_build_object('class', pg_temp.t('s114-bot', 'Moment'), 'properties', jsonb_build_array(jsonb_build_object('path', pg_temp.f('on'), 'datatype', 'http://www.w3.org/2001/XMLSchema#dateTime'))))) r;
SELECT pg_temp.ok('and that is so: '||k, pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', k, pg_temp.f('on'), v))->>'ok' = ok, pg_temp.r('x')::text)
  FROM (VALUES (pg_temp.t('s114-bot', 'Day'), '2026-12-31', 'true'), (pg_temp.t('s114-bot', 'Moment'), '2026-12-31T10:00:00Z', 'true'), (pg_temp.t('s114-bot', 'Moment'), '2026-12-31', 'false'),
               ('urn:s114/Feast', '2026-12-31', 'true')) v(k, v, ok);
SELECT pg_temp.ok('nobody is locked', r->'shows'->'records'->>'count' = '3' AND r->'shows'->'records'->>'unmet' = '0', r::text) FROM pg_temp.bot('t3', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Day'), 'path', pg_temp.f('note'), 'minCount', 0))) r;
SELECT pg_temp.ok('a rule of a type holds for the types below it: their records are looked at too', r->'shows'->'records'->>'count' = '3' AND r->'shows'->'records'->>'unmet' = '3'
    AND r->'shows'->'records'->'examples'->0->>'id' LIKE 'ckp://Feast#%', r::text) FROM pg_temp.bot('t4', 's114-bot', 'kernel.propose_change', pg_temp.op('add_property', jsonb_build_object('targetClass', pg_temp.t('s114-bot', 'Day'), 'path', pg_temp.f('why'), 'minCount', 1))) r;
SELECT pg_temp.ok('and that is so', pg_temp.bot('x', 's114-bot', 'instance.create', jsonb_build_object('type', 'urn:s114/Feast', pg_temp.f('on'), '2026-12-31'))->>'code' = 'shape_violation', pg_temp.r('x')::text);
-- what a type that stays gains or loses stands before the rules of the types that come or go with the module
SELECT pg_temp.load('many', '<urn:s114/DeskMore> a sh:NodeShape ; sh:targetClass <urn:s114/Desk> ; sh:property [ sh:path <urn:s114/zip> ; sh:minCount 0 ] . '
  || string_agg(format('<urn:s114/A%1$s> a owl:Class . <urn:s114/A%1$sShape> a sh:NodeShape ; sh:targetClass <urn:s114/A%1$s> ; sh:property [ sh:path <urn:s114/a> ; sh:minCount 1 ] .', n), ' ')) FROM generate_series(1, 25) n \g /dev/null
SELECT pg_temp.ok('many types come, and one that is there gets a rule: that first', x->0 = '{"type":"urn:s114/Desk","typeLabel":"Desk","path":"urn:s114/zip","minCount":0}' AND x->1->>'comes' = 'true' AND jsonb_array_length(x) = 20
    AND r->'shows'->'rules'->>'addedCount' = '26', r::text) FROM pg_temp.adopt('x', 's114-bot', 'many') r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'added' AS x) y;
SELECT pg_temp.ok('and when they go again', x->0 = '{"type":"urn:s114/Desk","typeLabel":"Desk","path":"urn:s114/zip","minCount":0}' AND x->1->>'goes' = 'true' AND NOT x->1 ? 'comes' AND jsonb_array_length(x) = 20
    AND r->'shows'->'rules'->>'removedCount' = '26', r::text) FROM pg_temp.bot('x', 's114-bot', 'kernel.propose_change', pg_temp.op('drop_module', jsonb_build_object('adopts', pg_temp.m('many')))) r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'removed' AS x) y;
-- 0.6.4: also when it was adopted before, and is so again in a newer form
SELECT pg_temp.adopt('x', 's114-bot', 'many'), pg_temp.load('many', '<urn:s114/DeskMore> a sh:NodeShape ; sh:targetClass <urn:s114/Desk> ; sh:property [ sh:path <urn:s114/zip> ; sh:minCount 1 ] . '
  || (SELECT string_agg(format('<urn:s114/A%1$s> a owl:Class . <urn:s114/A%1$sShape> a sh:NodeShape ; sh:targetClass <urn:s114/A%1$s> ; sh:property [ sh:path <urn:s114/a> ; sh:minCount 1 ] .', n), ' ') FROM generate_series(26, 50) n)
  || ' <urn:s114/A60> rdfs:subClassOf <urn:s114/A1> . <urn:s114/A2> rdfs:subClassOf <urn:s114/A3> . <urn:s114/Seat> a owl:Class . <urn:s114/A2Shape> sh:property [ sh:path <urn:s114/b> ; sh:minCount 1 ] .') \g /dev/null
SELECT pg_temp.ok('the types that were in it before come first, and the new ones are marked', r->>'state' = 'applied' AND (SELECT jsonb_agg(e - 'typeLabel') FROM jsonb_array_elements(x) WITH ORDINALITY v(e, n) WHERE n <= 3)
      @> '[{"type":"urn:s114/Desk","path":"urn:s114/zip","minCount":1},{"type":"urn:s114/A2","path":"urn:s114/b","minCount":1},{"type":"urn:s114/A2","inherits":"urn:s114/A3"}]'
    AND (SELECT count(*) FROM jsonb_array_elements(x) e WHERE e->>'comes' = 'true') = 17 AND r->'shows'->'rules'->>'addedCount' = '28', r->'shows'->>'rules')
  FROM pg_temp.adopt('x', 's114-bot', 'many') r CROSS JOIN LATERAL (SELECT r->'shows'->'rules'->'added' AS x) y;
SELECT pg_temp.ok('and it goes again', pg_temp.off('many') = 'applied', pg_temp.r('off')::text);
SELECT pg_temp.ok('what was proved is still proved', count(*) > 0 AND bool_and(ckp.verify(i.id)), string_agg(i.id, ' ') FILTER (WHERE NOT ckp.verify(i.id))) FROM ckp.instances i WHERE i.body->>'type' = pg_temp.c('Proposal');
