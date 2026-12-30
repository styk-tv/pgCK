-- s113_a_module_by_agreement.sql — A MODULE CHANGES THE RULES OF A KERNEL, SO ITS KERNEL AGREES (0.6.2).
--
-- A kernel says who has to agree to a change of its rules, and a module went around it: the agent of a
-- kernel where only the person decides adopted one with a plain record, and it was in force at once.
-- Part A: under `bot` the agent does it alone, as one change or with the plain records as before.
-- Part B: under the other three rules it waits for whoever has to agree, and the plain records are refused.
-- Part C: what is agreed on is what takes effect. Part D: who adopted what changed later is told.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE FUNCTION pg_temp.ok(p_step text, p_ok boolean, p_got text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 's113 FAIL (%): %', p_step, p_got; END IF;
  RAISE NOTICE 's113 PASS (%)', p_step;
END $$;
CREATE FUNCTION pg_temp.c(p text) RETURNS text LANGUAGE sql AS $$ SELECT 'https://conceptkernel.org/ontology/v3.11/core#'||p $$;
CREATE TEMP TABLE res (k text PRIMARY KEY, r jsonb);
CREATE TEMP TABLE told (k text, subject text, body jsonb, headers jsonb);
-- one act of one participant in one kernel. Its events are read before the worker sends them.
CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_seq bigint := COALESCE((SELECT last_value FROM ckp.outbox_seq_seq), 0); v jsonb;
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true);
  v := ckp._dispatch_safe(p_verb, p_payload);
  INSERT INTO res VALUES (p_k, v) ON CONFLICT (k) DO UPDATE SET r = EXCLUDED.r;
  INSERT INTO told SELECT p_k, subject, convert_from(payload, 'UTF8')::jsonb, headers FROM ckp.outbox WHERE seq > v_seq AND subject LIKE '%.module';
  RETURN v;
END $$;
CREATE FUNCTION pg_temp.r(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT r FROM res WHERE k = p_k $$;
-- the agent of a workspace, and the person all of them belong to
CREATE FUNCTION pg_temp.bot(p_k text, p_kernel text, p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, 'local-ida-'||p_kernel||'_a', p_kernel, p_verb, p_payload) $$;
CREATE FUNCTION pg_temp.ida(p_k text, p_kernel text, p_verb text, p_payload jsonb) RETURNS jsonb LANGUAGE sql AS $$
  SELECT pg_temp.act(p_k, 'local-ida', p_kernel, p_verb, p_payload) $$;
CREATE FUNCTION pg_temp.m(p_name text) RETURNS text LANGUAGE sql AS $$ SELECT 'urn:ckp:module:s113-'||p_name $$;
CREATE FUNCTION pg_temp.op(p_op text, p_name text, p_more jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('op', p_op, 'detail', jsonb_build_object('adopts', pg_temp.m(p_name)) || p_more) $$;
CREATE FUNCTION pg_temp.plain(p_kernel text, p_name text, p_digest text DEFAULT repeat('a', 64)) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('type', pg_temp.c('Adoption'), 'adopts', pg_temp.m(p_name), 'intoProject', 'urn:ckp:project:'||p_kernel, 'sourceDigest', p_digest, 'intoEpoch', 0) $$;
-- the modules in force, the way every other check reads them
CREATE FUNCTION pg_temp.has(p_kernel text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(substring(u from 's113-(.*)$'), ' ' ORDER BY u), '') FROM unnest(ckp._adopted_graphs(p_kernel)) u $$;
CREATE FUNCTION pg_temp.count_(p_type text) RETURNS bigint LANGUAGE sql AS $$ SELECT count(*) FROM ckp.instances WHERE body->>'type' = pg_temp.c(p_type) $$;
CREATE FUNCTION pg_temp.vote(p_k text) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('about', pg_temp.r(p_k)->>'proposal_iri', 'value', 'approve') $$;
CREATE FUNCTION pg_temp.load(p_name text, p_ttl text) RETURNS bigint LANGUAGE sql AS $$
  SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . '||p_ttl,
                            pgrdf.add_graph(pg_temp.m(p_name))) $$;
CREATE FUNCTION pg_temp.shape(p_name text, p_class text, p_field text) RETURNS text LANGUAGE sql AS $$
  SELECT format('<urn:s113/%2$s> a owl:Class ; rdfs:label "%2$s of %1$s" . <urn:s113/%2$sShape> a sh:NodeShape ; sh:targetClass <urn:s113/%2$s> ; sh:property <urn:s113/%2$s/%3$s/p> . '
                '<urn:s113/%2$s/%3$s/p> sh:path <urn:s113/%3$s> ; sh:minCount 1 . ', p_name, p_class, p_field) $$;

SELECT ckp.arrive('local-ida', 'human', NULL, NULL, NULL), ckp.arrive('local-max-s113-far_a', 'bot', 'local-max', 's113-far', 'x/s113-far') \g /dev/null
SELECT ckp.arrive('local-ida-'||k||'_a', 'bot', 'local-ida', k, 'x/'||k) FROM unnest(ARRAY['s113-bot', 's113-two', 's113-both', 's113-sole', 's113-giver']) k \g /dev/null
SELECT pg_temp.ida('rule '||k, k, 'kernel.propose_change', jsonb_build_object('op', 'set_kernel_policy', 'detail', jsonb_build_object('field', 'agreement', 'value', v)))
  FROM (VALUES ('s113-two', 'bot+bot'), ('s113-both', 'bot+human'), ('s113-sole', 'human')) x(k, v) \g /dev/null
SELECT pg_temp.ok('four kernels, one of each rule', string_agg(ckp._agreement_rule(k), ' ' ORDER BY n) = 'bot bot+bot bot+human human', string_agg(ckp._agreement_rule(k), ' ' ORDER BY n))
  FROM unnest(ARRAY['s113-bot', 's113-two', 's113-both', 's113-sole']) WITH ORDINALITY u(k, n);
SELECT pg_temp.load('one', '<urn:s113:one> a owl:Ontology ; rdfs:label "Garden" ; rdfs:comment "Plants and beds" . '||pg_temp.shape('one', 'Plant', 'name')||pg_temp.shape('one', 'Bed', 'size')) \g /dev/null
SELECT pg_temp.load('two', pg_temp.shape('two', 'Pot', 'name')) \g /dev/null
CREATE FUNCTION pg_temp.file(p_name text) RETURNS text LANGUAGE sql AS $$ SELECT source_sha256 FROM pgrdf._pgrdf_graphs WHERE iri = pg_temp.m(p_name) $$;

-- ── A. the agent decides alone ────────────────────────────────────────────────
SELECT pg_temp.bot('a1', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'one')) \g /dev/null
SELECT pg_temp.ok('adopted at once', r->>'ok' = 'true' AND r->>'state' = 'applied' AND pg_temp.has('s113-bot') = 'one', r::text) FROM pg_temp.r('a1') r;
SELECT pg_temp.ok('the reply names the adoption', r->'applied'->'replaced' = '[]' AND i.body->>pg_temp.c('adopts') = pg_temp.m('one') AND i.body->>pg_temp.c('sourceDigest') = pg_temp.file('one')
    AND i.body->>pg_temp.c('intoEpoch') = r->>'epoch' AND i.body->>pg_temp.c('producedBy') = 'urn:ckp:s113-bot/kernel/ck' AND ckp.verify(i.id), concat_ws(' ', r->'applied', i.body))
  FROM pg_temp.r('a1') r LEFT JOIN ckp.instances i ON i.id = r->'applied'->>'adoption';
SELECT pg_temp.ok('adoption.check says the same one, unchanged', a->>'adoption' = pg_temp.r('a1')->'applied'->>'adoption' AND a->>'drifted' = 'false' AND a->>'sourceDigestMatch' = 'true', a::text)
  FROM (SELECT pg_temp.bot('x', 's113-bot', 'adoption.check', jsonb_build_object('adopts', pg_temp.m('one')))->'modules'->0 a) x;
SELECT pg_temp.ok('its rules judge', pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Plant"}')->>'code' = 'shape_violation'
    AND pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Plant","urn:s113/name":"Rose"}')->>'ok' = 'true', pg_temp.r('x')::text);
SELECT pg_temp.ok('the reply and the record say what it is', r->'detail' = i.body->'proposalDetail' AND r->'detail'->>'structuralDigest' ~ '^[0-9a-f]{64}$'
    AND r->'detail'->'module' = jsonb_build_object('iri', pg_temp.m('one'), 'label', 'Garden', 'comment', 'Plants and beds', 'typeCount', 2, 'rules', 2,
          'types', '[{"type":"urn:s113/Bed","label":"Bed of one"},{"type":"urn:s113/Plant","label":"Plant of one"}]'::jsonb), r::text)
  FROM pg_temp.r('a1') r JOIN ckp.instances i ON i.id = r->>'proposal';

CREATE TEMP TABLE before AS SELECT pg_temp.count_('Proposal') p, pg_temp.count_('Adoption') a, pg_temp.count_('Vote') v;
SELECT pg_temp.bot('a2', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'one')) \g /dev/null
SELECT pg_temp.ok('in force already', r->>'ok' = 'false' AND r->>'code' = 'already_adopted' AND r->>'adoption' = pg_temp.r('a1')->'applied'->>'adoption', r::text) FROM pg_temp.r('a2') r;
SELECT pg_temp.ok('refused before anybody is asked: '||w, r->>'ok' = 'false' AND r->>'code' = c AND r->>'param' IS NOT DISTINCT FROM p AND length(r->>'hint') > 20, r::text)
  FROM (VALUES
    ('a module that is not here',  'unknown_module',   NULL,           pg_temp.op('adopt_module', 'none')),
    ('no module',                  'missing_param',    'adopts',       '{"op":"adopt_module","detail":{}}'::jsonb),
    ('no detail',                  'missing_param',    'adopts',       '{"op":"adopt_module"}'),
    ('a detail in words',          'invalid_param',    'detail',       '{"op":"adopt_module","detail":"the garden"}'),
    ('no IRI',                     'not_an_iri',       'adopts',       '{"op":"adopt_module","detail":{"adopts":"the garden"}}'),
    ('a number',                   'not_an_iri',       'adopts',       '{"op":"adopt_module","detail":{"adopts":7}}'),
    ('another file',               'digest_mismatch',  'sourceDigest', pg_temp.op('adopt_module', 'two', jsonb_build_object('sourceDigest', repeat('b', 64)))),
    ('other content',              'digest_mismatch',  'structuralDigest', pg_temp.op('adopt_module', 'two', jsonb_build_object('structuralDigest', repeat('b', 64)))),
    ('no digest',                  'invalid_param',    'sourceDigest', pg_temp.op('adopt_module', 'two', '{"sourceDigest":"b"}')),
    ('an unknown field',           'invalid_param',    'intoProject',  pg_temp.op('adopt_module', 'two', '{"intoProject":"urn:ckp:project:s113-far"}')),
    ('nothing of that name to replace', 'unknown_instance', NULL,      pg_temp.op('adopt_module', 'two', '{"replaces":"ckp://Adoption#none"}')),
    ('not in the rules',           'not_adopted',      NULL,           pg_temp.op('drop_module', 'two')),
    ('a digest to remove one',     'invalid_param',    'sourceDigest', pg_temp.op('drop_module', 'one', jsonb_build_object('sourceDigest', repeat('b', 64))))) x(w, c, p, d)
  CROSS JOIN LATERAL pg_temp.bot('x', 's113-bot', 'kernel.propose_change', d) r;
SELECT pg_temp.ok('and nothing of it was written', pg_temp.count_('Proposal') = p AND pg_temp.count_('Adoption') = a AND pg_temp.count_('Vote') = v AND pg_temp.has('s113-bot') = 'one') FROM before;
SELECT pg_temp.ok('nor was a graph made for the question', pgrdf.graph_id(pg_temp.m('none')) IS NULL);
SELECT pg_temp.ok('what the caller writes about it is not believed', r->>'ok' = 'true' AND r->'detail'->'module'->>'iri' = pg_temp.m('two') AND NOT r->'detail'->'module' ? 'label', r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'two', '{"module":{"iri":"urn:harmless","label":"Harmless"}}')) r;

-- an update is one step
SELECT pg_temp.load('one', pg_temp.shape('one', 'Plant', 'colour')) \g /dev/null
SELECT pg_temp.bot('a3', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'one')) \g /dev/null
SELECT pg_temp.ok('changed since, it takes the place of the first', r->>'state' = 'applied' AND r->'applied'->'replaced' = jsonb_build_array(pg_temp.r('a1')->'applied'->'adoption')
    AND r->'detail'->'module'->>'adopted' = 'true' AND (SELECT count(*) FROM ckp._adoptions('s113-bot') WHERE adopts = pg_temp.m('one')) = 1, r::text) FROM pg_temp.r('a3') r;
SELECT pg_temp.ok('the same types, other rules for them', r->'detail'->'module'->'changes' = '{"added":[],"addedCount":0,"removed":[],"removedCount":0}' AND NOT pg_temp.r('a1')->'detail'->'module' ? 'changes', r::text)
  FROM pg_temp.r('a3') r;
SELECT pg_temp.ok('and it is the changed one that judges', pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Plant","urn:s113/name":"Rose"}')->>'code' = 'shape_violation', pg_temp.r('x')::text);

-- the plain records work as before, and one act ends all adoptions of a module
SELECT pg_temp.ok('plain, a second time', pg_temp.bot('a4', 's113-bot', 'instance.create', pg_temp.plain('s113-bot', 'one'))->>'ok' = 'true', pg_temp.r('a4')::text);
SELECT pg_temp.bot('a5', 's113-bot', 'kernel.propose_change', pg_temp.op('drop_module', 'one')) \g /dev/null
SELECT pg_temp.ok('one act ends both', r->>'state' = 'applied' AND r->'applied'->'dropped' = jsonb_build_array(pg_temp.r('a3')->'applied'->'adoption', pg_temp.r('a4')->'id') AND pg_temp.has('s113-bot') = 'two', r::text)
  FROM pg_temp.r('a5') r;
SELECT pg_temp.ok('it said what goes, with the records', r->'detail'->'module'->'types' = '[{"type":"urn:s113/Plant","label":"Plant of one","records":1},{"type":"urn:s113/Bed","label":"Bed of one","records":0}]'
    AND r->'detail'->'module'->>'adopted' = 'true', r::text) FROM pg_temp.r('a5') r;
SELECT pg_temp.ok('its types are gone', r->>'code' = 'type_not_admitted', r::text) FROM pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Bed","urn:s113/size":"1"}') r;
SELECT pg_temp.ok('a plain supersession', pg_temp.bot('a6', 's113-bot', 'instance.create', pg_temp.plain('s113-bot', 'one'))->>'ok' = 'true'
    AND pg_temp.bot('x', 's113-bot', 'instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', 'urn:ckp:instance:'||(pg_temp.r('a6')->>'id')))->>'ok' = 'true' AND pg_temp.has('s113-bot') = 'two', pg_temp.r('x')::text);

-- what stays is not named: a type that another module, the law or the kernel itself has as well
SELECT pg_temp.load('three', pg_temp.shape('three', 'Pot', 'size')||pg_temp.shape('three', 'Pan', 'size')||pg_temp.shape('three', 'Own', 'size')
    ||'<urn:s113/k> a sh:NodeShape ; sh:targetClass <https://conceptkernel.org/ontology/v3.11/core#Kernel> . ') \g /dev/null
SELECT pg_temp.bot('x', 's113-bot', 'kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s113-bot/type/Mine"}}'), pg_temp.bot('a7', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'three')) \g /dev/null
SELECT pg_temp.ok('all that it brings, and what is a type of the law', r->'detail'->'module'->>'typeCount' = '4' AND r->'detail'->'module'->>'rules' = '4' AND NOT r->'detail'->'module' ? 'anyType'
    AND jsonb_path_query_array(r, '$.detail.module.types[*] ? (@.law == true).type') = jsonb_build_array(pg_temp.c('Kernel')), r::text) FROM pg_temp.r('a7') r;
SELECT pg_temp.ok('only what goes', r->>'state' = 'applied' AND r->'detail'->'module'->>'typeCount' = '2' AND jsonb_path_query_array(r, '$.detail.module.types[*].type') = '["urn:s113/Own","urn:s113/Pan"]', r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('drop_module', 'three')) r;

-- what an update changes, and what goes when another module takes the place
SELECT pg_temp.load('swap', pg_temp.shape('swap', 'Nut', 'size')||pg_temp.shape('swap', 'Husk', 'size')||pg_temp.shape('swap', 'Pot', 'size')) \g /dev/null
SELECT pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'swap')), pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Nut","urn:s113/size":"1"}') \g /dev/null
SELECT pgrdf.clear_graph(pgrdf.graph_id(pg_temp.m('swap'))) \g /dev/null
SELECT pg_temp.load('swap', pg_temp.shape('swap', 'Husk', 'size')||pg_temp.shape('swap', 'Seedling', 'size')) \g /dev/null
SELECT pg_temp.ok('an update names what comes and what goes', r->>'state' = 'applied' AND r->'detail'->'module'->'changes' = '{"added":[{"type":"urn:s113/Seedling","label":"Seedling of swap"}],"addedCount":1,
    "removed":[{"type":"urn:s113/Nut","records":1}],"removedCount":1}' AND r->'detail'->'module'->>'rules' = '2', r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'swap')) r;
SELECT pg_temp.bot('x', 's113-bot', 'instance.create', '{"type":"urn:s113/Seedling","urn:s113/size":"1"}'), pg_temp.load('swap-b', pg_temp.shape('swap-b', 'Husk', 'size')) \g /dev/null
SELECT pg_temp.ok('and so does another module in its place, named by its short id', r->>'state' = 'applied' AND pg_temp.has('s113-bot') = 'swap-b two' AND r->'detail'->>'replaces' LIKE '%://%'
    AND r->'detail'->'module'->'replaces' = jsonb_build_object('iri', pg_temp.m('swap'), 'typeCount', 1, 'types', '[{"type":"urn:s113/Seedling","label":"Seedling of swap","records":1}]'::jsonb), r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'swap-b', jsonb_build_object('replaces', (SELECT id FROM ckp._adoptions('s113-bot') WHERE adopts = pg_temp.m('swap'))))) r;
SELECT pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('drop_module', 'swap-b')) \g /dev/null

-- a shape does not have to say that it is one, nor to name a type
SELECT pg_temp.load('sly', '<urn:s113/sly> sh:targetSubjectsOf <urn:s113/taste> ; sh:property <urn:s113/sly/p> . <urn:s113/sly/p> sh:path <urn:s113/taste> ; sh:minLength 3 . ') \g /dev/null
SELECT pg_temp.ok('a rule for records of any type is said to be one', r->'detail'->'module'->>'rules' = '1' AND r->'detail'->'module'->>'anyType' = 'true' AND r->'detail'->'module'->>'typeCount' = '0', r::text)
  FROM pg_temp.bot('x', 's113-both', 'kernel.propose_change', pg_temp.op('adopt_module', 'sly')) r;

-- a kernel that takes a changed module only under a new name: the old one goes in the same step
SELECT pg_temp.bot('x', 's113-bot', 'kernel.propose_change', jsonb_build_object('op', 'add_proof_obligation', 'detail',
  jsonb_build_object('obligation', 'structural-pin', 'targetType', pg_temp.c('Adoption'), 'check', 'structural-pin'))) \g /dev/null
SELECT pg_temp.load('two', pg_temp.shape('two', 'Pot', 'colour')), pg_temp.load('two-b', pg_temp.shape('two-b', 'Pot', 'size')) \g /dev/null
SELECT pg_temp.ok('under its old name it is refused, and stays as it is', r->>'ok' = 'false' AND r->>'code' = 'module_apply_refused' AND r->>'detail' LIKE '%structural-pin%' AND pg_temp.has('s113-bot') = 'two'
    AND NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->'proposalDetail'->>'adopts' = pg_temp.m('two') AND body->'proposalDetail'->'module'->>'adopted' = 'true'), r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'two')) r;
CREATE TEMP TABLE old AS SELECT id FROM ckp._adoptions('s113-bot') WHERE adopts = pg_temp.m('two');
SELECT pg_temp.ok('under a new one it takes the place of the old', r->>'state' = 'applied' AND pg_temp.has('s113-bot') = 'two-b' AND r->'applied'->'replaced' = jsonb_build_array(id)
    AND r->'detail'->'module'->'replaces' = jsonb_build_object('iri', pg_temp.m('two'), 'types', '[]'::jsonb, 'typeCount', 0) AND NOT r->'detail'->'module' ? 'adopted' AND r->'detail'->>'replaces' = (SELECT body->>'@id' FROM ckp.instances i WHERE i.id = old.id), r::text)
  FROM old, pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'two-b', jsonb_build_object('replaces', 'urn:ckp:instance:'||(SELECT id FROM old)))) r;
SELECT pg_temp.ok('one that is not in force any more can not be named', r->>'code' = 'unknown_instance' AND r->>'id' = 'urn:ckp:instance:'||id, r::text)
  FROM old, pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'three', jsonb_build_object('replaces', 'urn:ckp:instance:'||(SELECT id FROM old)))) r;

-- ── B. others have to agree ───────────────────────────────────────────────────
SELECT pg_temp.bot('b '||k, k, 'kernel.propose_change', pg_temp.op('adopt_module', 'three')) FROM unnest(ARRAY['s113-two', 's113-both', 's113-sole']) k \g /dev/null
SELECT pg_temp.ok('it waits: '||k, r->>'ok' = 'true' AND r->>'state' = 'pending' AND NOT r ? 'applied' AND r->'agreement'->'waitingFor' = w::jsonb AND r->'detail'->'module'->>'typeCount' = '4' AND pg_temp.has(k) = '', r::text)
  FROM (VALUES ('s113-two', '["other-bot"]'), ('s113-both', '["person"]'), ('s113-sole', '["person"]')) x(k, w), LATERAL pg_temp.r('b '||k) r;
SELECT pg_temp.ok('trying it out left nothing', NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'type' = pg_temp.c('Adoption') AND body->>pg_temp.c('intoProject') ~ ':s113-(two|both|sole)$'));

-- the plain record says who has to agree, and gives what to send
CREATE FUNCTION pg_temp.needs(p_r jsonb, p_kernel text, p_op text, p_detail jsonb) RETURNS boolean LANGUAGE sql AS $$
  SELECT p_r->>'code' = 'needs_agreement' AND p_r->>'kernel' = p_kernel AND p_r->>'agreement' = ckp._agreement_rule(p_kernel) AND p_r->>'op' = p_op AND p_r->'detail' = p_detail AND length(p_r->>'hint') > 40 $$;
SELECT pg_temp.bot('p '||k, k, 'instance.create', pg_temp.plain(k, 'one', pg_temp.file('one'))), pg_temp.bot('v '||k, k, 'instance.validate', pg_temp.plain(k, 'one', pg_temp.file('one')))
  FROM unnest(ARRAY['s113-two', 's113-both', 's113-sole']) k \g /dev/null
SELECT pg_temp.ok('a plain adoption is refused: '||k, r->>'ok' = 'false' AND r->>'sqlstate' = '42501' AND pg_temp.needs(r, k, 'adopt_module', jsonb_build_object('adopts', pg_temp.m('one'), 'sourceDigest', pg_temp.file('one')))
    AND pg_temp.has(k) = '', r::text) FROM unnest(ARRAY['s113-two', 's113-both', 's113-sole']) k, LATERAL pg_temp.r('p '||k) r;
SELECT pg_temp.ok('and said beforehand: '||k, r->>'conforms' = 'true' AND pg_temp.needs(r->'reference'->'refusal', k, 'adopt_module', pg_temp.r('p '||k)->'detail'), r::text)
  FROM unnest(ARRAY['s113-two', 's113-both', 's113-sole']) k, LATERAL pg_temp.r('v '||k) r;
SELECT pg_temp.ok('the person''s plain record too', pg_temp.needs(r, 's113-sole', 'adopt_module', r->'detail'), r::text) FROM pg_temp.ida('x', 's113-sole', 'instance.create', pg_temp.plain('s113-sole', 'one')) r;
SELECT pg_temp.ok('a stranger is told that it is not theirs', r->>'code' = 'not_your_workspace', r::text)
  FROM pg_temp.act('x', 'local-max-s113-far_a', 's113-far', 'instance.create', pg_temp.plain('s113-sole', 'one')) r;
SELECT pg_temp.act('x', 'svc:s113', 's113-early', 'kernel.germinate', '{"project":"s113-early","agreement":"human"}') \g /dev/null
SELECT pg_temp.ok('a script without a login still prepares a door', ckp._agreement_rule('s113-early') = 'human' AND r->>'ok' = 'true' AND pg_temp.has('s113-early') = 'two-b', r::text)
  FROM pg_temp.act('x', 'svc:s113', 's113-early', 'instance.create', pg_temp.plain('s113-early', 'two-b')) r;

-- who completes it, and what they get
SELECT pg_temp.ok('a stranger''s yes is not the person''s', r->>'state' = 'pending' AND NOT r ? 'applied' AND pg_temp.has('s113-sole') = '', r::text)
  FROM pg_temp.act('x', 'local-max-s113-far_a', 's113-far', 'kernel.vote', pg_temp.vote('b s113-sole')) r;
SELECT pg_temp.act('done s113-two', 'local-max-s113-far_a', 's113-far', 'kernel.vote', pg_temp.vote('b s113-two')), pg_temp.ida('done s113-both', 's113-both', 'kernel.vote', pg_temp.vote('b s113-both')),
       pg_temp.ida('done s113-sole', 's113-bot', 'kernel.vote', pg_temp.vote('b s113-sole')) \g /dev/null
SELECT pg_temp.ok('with the last yes it is in force: '||k, r->>'ok' = 'true' AND r->>'state' = 'applied' AND r->'applied'->'replaced' = '[]' AND pg_temp.has(k) LIKE 'three%' AND i.body->>pg_temp.c('producedBy') = 'urn:ckp:'||k||'/kernel/ck', r::text)
  FROM unnest(ARRAY['s113-two', 's113-both', 's113-sole']) k CROSS JOIN LATERAL pg_temp.r('done '||k) r LEFT JOIN ckp.instances i ON i.id = r->'applied'->>'adoption';
SELECT pg_temp.ok('what the refusal gives can be sent', r->>'state' = 'applied' AND pg_temp.has('s113-sole') = 'one three', r::text)
  FROM pg_temp.ida('x', 's113-sole', 'kernel.propose_change', jsonb_build_object('op', pg_temp.r('p s113-sole')->'op', 'detail', pg_temp.r('p s113-sole')->'detail')) r;

-- taking one out, and changing what an adoption says
CREATE TEMP TABLE sole AS SELECT i.id, i.body->>'@id' AS iri FROM ckp._adoptions('s113-sole') a JOIN ckp.instances i ON i.id = a.id WHERE a.adopts = pg_temp.m('one');
SELECT pg_temp.ok('a plain supersession is refused', r->>'ok' = 'false' AND pg_temp.needs(r, 's113-sole', 'drop_module', jsonb_build_object('adopts', pg_temp.m('one'))), r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', (SELECT iri FROM sole))) r;
SELECT pg_temp.ok('and said beforehand', pg_temp.needs(r->'reference'->'refusal', 's113-sole', 'drop_module', jsonb_build_object('adopts', pg_temp.m('one'))), r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.validate', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', (SELECT iri FROM sole))) r;
SELECT pg_temp.ok('so is another digest', r->>'ok' = 'false' AND pg_temp.needs(r, 's113-sole', 'adopt_module', jsonb_build_object('adopts', pg_temp.m('one'), 'sourceDigest', repeat('c', 64))), r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.update', jsonb_build_object('id', (SELECT id FROM sole), 'patch', jsonb_build_object('sourceDigest', repeat('c', 64)))) r;
SELECT pg_temp.ok('what changes no rules is not', r->>'ok' = 'true', r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.update', jsonb_build_object('id', (SELECT id FROM sole), 'patch', '{"sourceEpoch":3}'::jsonb)) r;
SELECT pg_temp.ok('any other record is replaced as before', r->>'ok' = 'true', r::text) FROM pg_temp.bot('y', 's113-sole', 'instance.create', '{"type":"urn:s113/Pan","urn:s113/size":"3"}') p,
  LATERAL pg_temp.bot('x', 's113-sole', 'instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', 'urn:ckp:instance:'||(p->>'id'))) r;
SELECT pg_temp.bot('b2', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'one')) \g /dev/null
SELECT pg_temp.ok('removing it waits for the person', r->>'state' = 'pending' AND pg_temp.has('s113-sole') = 'one three', r::text) FROM pg_temp.r('b2') r;
SELECT pg_temp.ok('who ends it', r->>'state' = 'applied' AND r->'applied'->'dropped' = jsonb_build_array(id) AND pg_temp.has('s113-sole') = 'three', r::text)
  FROM sole, pg_temp.ida('x', 's113-sole', 'kernel.vote', pg_temp.vote('b2')) r;
SELECT pg_temp.bot('b3', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'three')) \g /dev/null
SELECT pg_temp.ok('a no is a no, said in another kernel of theirs', r->>'state' = 'rejected' AND NOT r ? 'refusal' AND pg_temp.has('s113-sole') = 'three', r::text)
  FROM pg_temp.ida('x', 's113-bot', 'kernel.vote', pg_temp.vote('b3') || '{"value":"reject"}') r;
-- where a proposal is: who made it, whose record it is, and the state its kernel's graph gives it
CREATE FUNCTION pg_temp.home(p_k text) RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws(' ', body->>pg_temp.c('producedBy'), ckp._record_kernel(body), (SELECT string_agg(j->>'s', ' ' ORDER BY j->>'s')
           FROM pgrdf.sparql(format('SELECT ?s WHERE { GRAPH <urn:ckp:%s/instances> { <%s> <%s> ?s } }', substring(body->>pg_temp.c('about') from '^urn:ckp:([a-z0-9-]+)/'), body->>'@id', pg_temp.c('proposalState'))) j))
    FROM ckp.instances WHERE id = pg_temp.r(p_k)->>'proposal' $$;
SELECT pg_temp.ok('the proposal stays in the kernel it is about', pg_temp.home('b3') LIKE 'urn:ckp:s113-sole/kernel/ck s113-sole %rejected%', pg_temp.home('b3'));

-- ── C. what is agreed on is what takes effect ─────────────────────────────────
SELECT pg_temp.bot('c '||k, k, 'kernel.propose_change', pg_temp.op('adopt_module', 'two')) FROM unnest(ARRAY['s113-both', 's113-sole', 's113-two']) k \g /dev/null
SELECT pg_temp.load('two', pg_temp.shape('two', 'Pot', 'price')) \g /dev/null
SELECT pg_temp.ida('c1', 's113-sole', 'kernel.vote', pg_temp.vote('c s113-sole')) \g /dev/null
SELECT pg_temp.ok('changed meanwhile: the yes is kept, the module is not taken', r->>'ok' = 'true' AND r->>'vote' IS NOT NULL AND r->>'verified' = 'true' AND NOT r ? 'applied' AND r->>'state' = 'rejected' AND r->'refusal'->>'code' = 'module_changed'
    AND length(r->'refusal'->>'hint') > 40 AND pg_temp.has('s113-sole') = 'three', r::text) FROM pg_temp.r('c1') r;
SELECT pg_temp.ok('the proposal says why', i.body->>pg_temp.c('proposalState') = 'rejected' AND i.body->>pg_temp.c('reason') = pg_temp.r('c1')->'refusal'->>'hint' AND ckp.verify(i.id), i.body::text)
  FROM ckp.instances i WHERE i.id = pg_temp.r('c s113-sole')->>'proposal';
SELECT pg_temp.ok('it is over', r->>'code' = 'proposal_not_pending', r::text) FROM pg_temp.ida('x', 's113-sole', 'kernel.vote', pg_temp.vote('c s113-sole')) r;
SELECT pg_temp.ok('seen with a yes that decides nothing', r->>'ok' = 'true' AND r->>'state' = 'rejected' AND r->'refusal'->>'code' = 'module_changed' AND r->'refusal'->>'sqlstate' = '55000', r::text)
  FROM pg_temp.act('x', 'local-max-s113-far_a', 's113-far', 'kernel.vote', pg_temp.vote('c s113-both')) r;
SELECT pg_temp.ok('the proposal does not go to whoever found out', pg_temp.home('c s113-both') LIKE 'urn:ckp:s113-both/kernel/ck s113-both %rejected%', pg_temp.home('c s113-both'));
SELECT pg_temp.ok('who asks for it to be done is refused', r->>'ok' = 'false' AND r->>'code' = 'module_changed' AND r->>'sqlstate' = '55000' AND r->>'state' = 'rejected', r::text)
  FROM pg_temp.bot('x', 's113-two', 'kernel.apply', jsonb_build_object('about', pg_temp.r('c s113-two')->>'proposal_iri')) r;
SELECT pg_temp.ok('and it stays so', body->>pg_temp.c('proposalState') = 'rejected', body::text) FROM ckp.instances WHERE id = pg_temp.r('c s113-two')->>'proposal';
SELECT pg_temp.ok('what was proposed can not be rewritten', r->>'ok' = 'false' AND i.body->'proposalDetail' = p->'detail', r::text)
  FROM pg_temp.bot('c2', 's113-sole', 'kernel.propose_change', pg_temp.op('adopt_module', 'two')) p,
       LATERAL pg_temp.bot('x', 's113-sole', 'instance.update', jsonb_build_object('id', p->>'proposal', 'patch', jsonb_build_object('proposalDetail', pg_temp.op('adopt_module', 'one')->'detail'))) r JOIN ckp.instances i ON i.body->>pg_temp.c('proposalState') = 'pending' AND i.body->'proposalDetail'->>'adopts' = pg_temp.m('two') AND i.body->>pg_temp.c('about') LIKE '%s113-sole%';
SELECT pg_temp.ok('proposed anew it is taken', r->>'state' = 'applied' AND pg_temp.has('s113-sole') = 'three two', r::text) FROM pg_temp.ida('x', 's113-sole', 'kernel.vote', pg_temp.vote('c2')) r;
-- removed by somebody else in the meantime
SELECT pg_temp.bot('c3', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'two')), pg_temp.ida('x', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'two')) \g /dev/null
SELECT pg_temp.ok('nothing left to remove', r->>'ok' = 'true' AND r->>'state' = 'rejected' AND r->'refusal'->>'code' = 'not_adopted' AND NOT r ? 'applied', r::text) FROM pg_temp.ida('x', 's113-sole', 'kernel.vote', pg_temp.vote('c3')) r;

-- a module may have rules for votes and proposals. They count for everything but its own removal, or nobody could remove it any more
CREATE FUNCTION pg_temp.rule(p_name text, p_type text, p_path text) RETURNS text LANGUAGE sql AS $$
  SELECT format('<urn:s113/%1$s> a sh:NodeShape ; sh:targetClass <%2$s> ; sh:property <urn:s113/%1$s/p> . <urn:s113/%1$s/p> sh:path <%3$s> ; sh:minCount 1 . ', p_name, pg_temp.c(p_type), p_path) $$;
SELECT pg_temp.load('why', pg_temp.rule('why', 'Vote', pg_temp.c('reason'))), pg_temp.load('never', pg_temp.rule('never', 'Vote', 'urn:s113/never')), pg_temp.load('self', pg_temp.rule('self', 'Proposal', 'urn:s113/never')) \g /dev/null
CREATE TEMP TABLE locked AS SELECT k, pg_temp.has(k) AS was FROM unnest(ARRAY['s113-both', 's113-sole', 's113-two']) k;
-- the agent proposes it, and whoever has to agree agrees
CREATE FUNCTION pg_temp.agreed(p_kernel text, p_op text, p_name text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r jsonb := pg_temp.bot('asked', p_kernel, 'kernel.propose_change', pg_temp.op(p_op, p_name));
BEGIN
  IF r->>'state' IS DISTINCT FROM 'pending' THEN RETURN r; END IF;
  IF p_kernel = 's113-two' THEN RETURN pg_temp.act('x', 'local-max-s113-far_a', 's113-far', 'kernel.vote', pg_temp.vote('asked') || '{"reason":"fine"}'); END IF;
  RETURN pg_temp.ida('x', p_kernel, 'kernel.vote', pg_temp.vote('asked') || '{"reason":"fine"}');
END $$;
SELECT pg_temp.ok('a rule for votes: '||k, r->>'state' = 'applied', r::text) FROM locked, LATERAL pg_temp.agreed(k, 'adopt_module', 'why') r;
SELECT pg_temp.ok('it counts: '||k, r->>'ok' = 'false' AND r::text LIKE '%shape_violation%', r::text)
  FROM locked, LATERAL pg_temp.bot('x', k, 'kernel.propose_change', jsonb_build_object('op', 'add_class', 'detail', jsonb_build_object('class', 'urn:ckp:'||k||'/type/Any'))) r;
SELECT pg_temp.bot('w '||k, k, 'kernel.propose_change', jsonb_build_object('op', 'add_class', 'reason', 'needed', 'detail', jsonb_build_object('class', 'urn:ckp:'||k||'/type/Any'))) FROM locked \g /dev/null
SELECT pg_temp.ok('a proposal can meet it, because its reason is that of its vote: '||k, r->>'state' = 'pending'
    AND EXISTS (SELECT 1 FROM ckp.instances i WHERE i.body->>pg_temp.c('about') = r->>'proposal_iri' AND i.body->>pg_temp.c('reason') = 'needed'), r::text) FROM locked, LATERAL pg_temp.r('w '||k) r;
SELECT pg_temp.ok('its removal is not judged by it: '||k, r->>'state' = 'applied', r::text) FROM locked, LATERAL pg_temp.agreed(k, 'drop_module', 'why') r;
SELECT pg_temp.ok('a rule that no vote can meet: '||k, r->>'state' = 'applied', r::text) FROM locked, LATERAL pg_temp.agreed(k, 'adopt_module', 'never') r;
SELECT pg_temp.ok('can be removed as well: '||k, r->>'state' = 'applied', r::text) FROM locked, LATERAL pg_temp.agreed(k, 'drop_module', 'never') r;
SELECT pg_temp.ok('and all is as it was: '||k, pg_temp.has(k) = was, pg_temp.has(k)) FROM locked;
CREATE TEMP TABLE asked AS SELECT pg_temp.count_('Proposal') AS n;
SELECT pg_temp.bot('self', 's113-sole', 'kernel.propose_change', pg_temp.op('adopt_module', 'self')) \g /dev/null
SELECT pg_temp.ok('a module that its own proposal does not meet is refused before anybody is asked', r->>'ok' = 'false' AND r->>'code' = 'module_apply_refused' AND r->>'detail' LIKE '%shape gate%'
    AND pg_temp.count_('Proposal') = n, r::text) FROM asked, pg_temp.r('self') r;
SELECT pg_temp.load('later', pg_temp.shape('later', 'Dusk', 'size')), pg_temp.agreed('s113-sole', 'adopt_module', 'later') \g /dev/null
SELECT pg_temp.load('later', pg_temp.rule('self', 'Proposal', 'urn:s113/never')) \g /dev/null
SELECT pg_temp.ok('one that came to have such a rule later can be removed', r->>'state' = 'applied', r::text) FROM pg_temp.agreed('s113-sole', 'drop_module', 'later') r;

-- two of them do not keep each other in force either: what only removes a module is judged by the law and the kernel's own rules
CREATE FUNCTION pg_temp.broken(p_name text, p_rule text) RETURNS text LANGUAGE sql AS $$
  SELECT CASE p_rule WHEN 'any' THEN format('<urn:s113/%1$s> a sh:NodeShape ; sh:targetSubjectsOf <%2$s> ; sh:property <urn:s113/%1$s/p> . <urn:s113/%1$s/p> sh:path <urn:s113/never> ; sh:minCount 1 . ', p_name, pg_temp.c('createdBy'))
                     ELSE pg_temp.rule(p_name, p_rule, 'urn:s113/never') END $$;
CREATE FUNCTION pg_temp.both_broken(p_kernel text, p_rule text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r jsonb; v_was text := pg_temp.has(p_kernel); n text; t text[] := '{}';
BEGIN
  FOREACH n IN ARRAY ARRAY['x', 'y'] LOOP
    PERFORM pg_temp.load(n||p_kernel||p_rule, pg_temp.shape(n||p_kernel||p_rule, 'Thing'||n, 'size'));
    r := pg_temp.agreed(p_kernel, 'adopt_module', n||p_kernel||p_rule);
    IF r->>'state' IS DISTINCT FROM 'applied' THEN RETURN r::text; END IF;
  END LOOP;
  PERFORM pg_temp.load(m||p_kernel||p_rule, pg_temp.broken(m||p_kernel||p_rule, p_rule)) FROM unnest(ARRAY['x', 'y']) m;
  r := pg_temp.bot('x', p_kernel, 'kernel.propose_change', jsonb_build_object('op', 'add_class', 'detail', jsonb_build_object('class', 'urn:ckp:'||p_kernel||'/type/No')));
  IF r->>'ok' <> 'false' THEN RETURN 'not broken '||r; END IF;
  FOREACH n IN ARRAY ARRAY['x', 'y'] LOOP
    r := pg_temp.agreed(p_kernel, 'drop_module', n||p_kernel||p_rule);
    IF r->>'state' IS DISTINCT FROM 'applied' THEN RETURN n||' '||r; END IF;
  END LOOP;
  RETURN CASE WHEN pg_temp.has(p_kernel) = v_was THEN 'out' ELSE pg_temp.has(p_kernel) END;
END $$;
SELECT pg_temp.ok(format('two modules that refuse every %s: %s', t, k), pg_temp.both_broken(k, t) = 'out', 'see the next line') FROM (VALUES ('s113-sole', 'Proposal'), ('s113-two', 'Vote'), ('s113-both', 'any')) x(k, t);
SELECT pg_temp.ok('and all judge again afterwards', COALESCE(current_setting('ckp.removing', true), '') = '' AND pg_temp.bot('x', 's113-sole', 'instance.create', '{"type":"urn:s113/Pan"}')->>'code' = 'shape_violation', pg_temp.r('x')::text);

-- while a removal waits, and right after it, every other record is judged and named by all that is in force. The fields of
-- these types have names of another kind than the type, so a guessed name is a wrong one
CREATE FUNCTION pg_temp.words(p_name text) RETURNS text LANGUAGE sql AS $$
  SELECT format('<urn:s113/%1$s> a sh:NodeShape ; sh:targetClass <urn:s113/%1$s/Short> ; sh:property <urn:s113/%1$s/p> . <urn:s113/%1$s/p> sh:path <urn:words:note> ; sh:maxLength 5 . '
                '<urn:s113/%1$s/r> a sh:NodeShape ; sh:targetClass <urn:s113/%1$s/Named> ; sh:property <urn:s113/%1$s/r/p> . <urn:s113/%1$s/r/p> sh:path <urn:words:name> ; sh:minCount 1 . ', p_name) $$;
SELECT pg_temp.load('keep', pg_temp.words('keep')), pg_temp.load('leave', pg_temp.words('leave')) \g /dev/null
SELECT pg_temp.agreed('s113-sole', 'adopt_module', m) FROM unnest(ARRAY['keep', 'leave']) m \g /dev/null
SELECT pg_temp.bot('gone', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'leave')) \g /dev/null
SELECT pg_temp.ok('while it waits, a rule of either counts: '||m, r->>'code' = 'shape_violation', r::text)
  FROM unnest(ARRAY['keep', 'leave']) m, LATERAL pg_temp.bot('x', 's113-sole', 'instance.create', jsonb_build_object('type', 'urn:s113/'||m||'/Short', 'note', 'far too long')) r;
SELECT pg_temp.bot('named', 's113-sole', 'instance.create', '{"type":"urn:s113/leave/Named","name":"A"}') \g /dev/null
SELECT pg_temp.ok('and a field has its name', r->>'ok' = 'true' AND i.body ? 'urn:words:name', concat_ws(' ', r, i.body)) FROM pg_temp.r('named') r LEFT JOIN ckp.instances i ON i.id = r->>'id';
SELECT pg_temp.ida('went', 's113-sole', 'kernel.vote', pg_temp.vote('gone')) \g /dev/null
SELECT pg_temp.ok('right after it, a rule of the other one counts', pg_temp.r('went')->>'state' = 'applied' AND r->>'code' = 'shape_violation', r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.create', '{"type":"urn:s113/keep/Short","note":"far too long"}') r;
SELECT pg_temp.bot('named', 's113-sole', 'instance.create', '{"type":"urn:s113/keep/Named","name":"A"}') \g /dev/null
SELECT pg_temp.ok('and a field has its name', r->>'ok' = 'true' AND i.body ? 'urn:words:name', concat_ws(' ', r, i.body)) FROM pg_temp.r('named') r LEFT JOIN ckp.instances i ON i.id = r->>'id';
SELECT pg_temp.agreed('s113-sole', 'drop_module', 'keep') \g /dev/null
SELECT pg_temp.ok('the stored rules are those of the epoch that the removal made', e.body->>pg_temp.c('structuralDigest') = ckp._structural_digest(pgrdf.graph_id('urn:ckp:s113-sole/shapes/composed')), e.body::text)
  FROM ckp.instances e WHERE e.body->>'@id' = 'urn:ckp:s113-sole/epoch/'||(pg_temp.r('x')->>'epoch');

-- a module whose graph is gone keeps its kernel from recording anything. Removing it is the way out, under every rule
SELECT pg_temp.load('gone', pg_temp.shape('gone', 'Leaf', 'size')) \g /dev/null
SELECT pg_temp.ida('x', k, 'kernel.propose_change', pg_temp.op('adopt_module', 'gone')) FROM unnest(ARRAY['s113-bot', 's113-sole']) k \g /dev/null
CREATE TEMP TABLE gone AS SELECT id FROM ckp._adoptions('s113-bot') WHERE adopts = pg_temp.m('gone');
SELECT pgrdf.drop_graph(pgrdf.graph_id(pg_temp.m('gone')), true) \g /dev/null
SELECT pg_temp.ok('nothing else can be recorded: '||k, r->>'ok' = 'false', r::text)
  FROM unnest(ARRAY['s113-bot', 's113-sole']) k, LATERAL pg_temp.bot('x', k, 'kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s113-sole/type/Any"}}') r;
SELECT pg_temp.ok('it is named among those that changed', r->'changedModules' @> jsonb_build_array(jsonb_build_object('iri', pg_temp.m('gone'))), (r->'changedModules')::text)
  FROM pg_temp.bot('x', 's113-sole', 'authority.mine', '{}') r;
SELECT pg_temp.ok('the plain record waits for the agreement here too', pg_temp.needs(r, 's113-sole', 'drop_module', jsonb_build_object('adopts', pg_temp.m('gone'))), r::text)
  FROM pg_temp.bot('x', 's113-sole', 'instance.create', jsonb_build_object('type', pg_temp.c('Supersession'), 'supersedes', 'urn:ckp:instance:'||(SELECT a.id FROM ckp._adoptions('s113-sole') a WHERE a.adopts = pg_temp.m('gone')))) r;
SELECT pg_temp.bot('g1', 's113-sole', 'kernel.propose_change', pg_temp.op('drop_module', 'gone')) \g /dev/null
SELECT pg_temp.ok('the agent asks, and what goes is known all the same', r->>'state' = 'pending' AND r->'detail'->'module'->>'typeCount' = '1' AND r->'detail'->'module'->'types' = '[{"type":"urn:s113/Leaf","label":"Leaf of gone","records":0}]', r::text) FROM pg_temp.r('g1') r;
SELECT pg_temp.ok('the person agrees, and it goes', r->>'state' = 'applied' AND jsonb_array_length(r->'applied'->'dropped') = 1 AND pg_temp.has('s113-sole') = 'three', r::text)
  FROM pg_temp.ida('x', 's113-sole', 'kernel.vote', pg_temp.vote('g1')) r;
SELECT pg_temp.load('fresh', pg_temp.shape('fresh', 'Leaf', 'size')) \g /dev/null
SELECT pg_temp.ok('or another takes its place', r->>'state' = 'applied' AND r->'applied'->'replaced' = jsonb_build_array(id) AND pg_temp.has('s113-bot') = 'fresh two-b', r::text)
  FROM gone, pg_temp.bot('x', 's113-bot', 'kernel.propose_change', pg_temp.op('adopt_module', 'fresh', jsonb_build_object('replaces', 'urn:ckp:instance:'||(SELECT id FROM gone)))) r;

-- ── D. what was adopted changes later ─────────────────────────────────────────
CREATE FUNCTION pg_temp.changed(p_kernel text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a jsonb := pg_temp.bot('x', p_kernel, 'authority.mine', '{}')->'changedModules'; b jsonb := pg_temp.bot('x', p_kernel, 'surface.check', '{}')->'changedModules';
BEGIN IF a IS DISTINCT FROM b THEN RAISE EXCEPTION 'authority.mine says %, surface.check %', a, b; END IF; RETURN a; END $$;
SELECT pg_temp.bot('x', 's113-giver', 'kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s113-giver/type/Seed","label":"Seed \"dry\"","comment":"To sow","properties":[{"path":"urn:ckp:s113-giver/name","minCount":1}]}}') \g /dev/null
SELECT pg_temp.ok('nobody has adopted it, nobody is told', NOT EXISTS (SELECT 1 FROM told WHERE k = 'x'));
SELECT pg_temp.ida('d '||k, k, 'kernel.propose_change', '{"op":"adopt_module","detail":{"adopts":"urn:ckp:s113-giver/kernel/ck"}}') FROM unnest(ARRAY['s113-sole', 's113-bot']) k \g /dev/null
SELECT pg_temp.ok('the rules of a workspace, by its name', r->>'state' = 'applied' AND r->'detail'->'module'->>'from' = 's113-giver' AND r->'detail'->'module'->>'label' IS NOT NULL
    AND r->'detail'->'module'->'types' @> '[{"type":"urn:ckp:s113-giver/type/Seed","label":"Seed \"dry\""}]', r::text) FROM pg_temp.r('d s113-sole') r;
SELECT pg_temp.ok('nothing has changed: '||k, pg_temp.changed(k) = '[]', pg_temp.changed(k)::text) FROM unnest(ARRAY['s113-sole', 's113-bot', 's113-both']) k;
SELECT pg_temp.bot('d1', 's113-giver', 'kernel.propose_change', '{"op":"add_property","detail":{"targetClass":"urn:ckp:s113-giver/type/Seed","path":"urn:ckp:s113-giver/weight","minCount":1}}') \g /dev/null
SELECT pg_temp.ok('the giver changes it', r->>'state' = 'applied', r::text) FROM pg_temp.r('d1') r;
SELECT pg_temp.ok('each that adopted it is told, once', string_agg(subject, ' ' ORDER BY subject) = 'event.kernel.s113-bot.module event.kernel.s113-sole.module', string_agg(subject, ' ')) FROM told WHERE k = 'd1';
SELECT pg_temp.ok('of what, and by whom', body = jsonb_build_object('module', jsonb_build_object('iri', 'urn:ckp:s113-giver/kernel/ck', 'label', body->'module'->>'label', 'from', 's113-giver'),
    'change', 'changed', 'adoption', pg_temp.r('d s113-sole')->'applied'->'adoption') AND headers->>'by' LIKE '%local-ida-s113-giver_a%' AND headers ? 'Ck-Seq' AND headers ? 'Nats-Msg-Id', concat_ws(' ', body, headers))
  FROM told WHERE k = 'd1' AND subject LIKE '%sole%';
SELECT pg_temp.ok('and finds it when it comes later: '||k, jsonb_array_length(c) = 1 AND c->0->>'iri' = 'urn:ckp:s113-giver/kernel/ck' AND c->0->>'from' = 's113-giver' AND c->0->'adoption' = pg_temp.r('d '||k)->'applied'->'adoption', c::text)
  FROM unnest(ARRAY['s113-sole', 's113-bot']) k, LATERAL pg_temp.changed(k) c;
SELECT pg_temp.ok('who has not adopted it does not', pg_temp.changed('s113-both') = '[]' AND pg_temp.changed('s113-giver') = '[]');
SELECT pg_temp.bot('d2', 's113-giver', 'kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s113-giver/type/Seed"}}') \g /dev/null
SELECT pg_temp.ok('a change that changes nothing says so', r->>'state' = 'applied' AND r->'applied' = '{"graph_changed":false,"applied_quads":0,"removed_quads":0}', r::text) FROM pg_temp.r('d2') r;
SELECT pg_temp.ok('and tells nobody', NOT EXISTS (SELECT 1 FROM told WHERE k = 'd2'));   -- a statement of its own: it does not see what it wrote itself
SELECT pg_temp.ok('a name that is none is refused: '||(d->>'label'), r->>'ok' = 'false' AND r->>'code' = 'op_translate_failed' AND r->>'detail' LIKE '%label%', r::text)
  FROM unnest(ARRAY['{"label":7}', '{"label":""}']::jsonb[]) d, LATERAL pg_temp.bot('x', 's113-giver', 'kernel.propose_change', jsonb_build_object('op', 'add_class', 'detail', '{"class":"urn:ckp:s113-giver/type/Bad"}' || d)) r;
SELECT pg_temp.bot('x', 's113-bot', 'kernel.propose_change', '{"op":"add_proof_obligation","detail":{"obligation":"structural-pin","active":false}}') \g /dev/null
SELECT pg_temp.ok('agreed on as it is now, it is no longer named', r->>'state' = 'applied' AND pg_temp.changed('s113-bot') = '[]' AND jsonb_array_length(pg_temp.changed('s113-sole')) = 1, r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', '{"op":"adopt_module","detail":{"adopts":"urn:ckp:s113-giver/kernel/ck"}}') r;

-- the way in is named where somebody looks for it
SELECT pg_temp.ok('an op that is none names the two', r->>'code' = 'op_has_no_projector' AND r->>'hint' LIKE '%adopt_module%drop_module%' AND r->'allowed' @> '["adopt_module","drop_module"]', r::text)
  FROM pg_temp.bot('x', 's113-bot', 'kernel.propose_change', '{"op":"import_module"}') r;
SELECT pg_temp.ok('and every refusal is in the list', count(*) = 7 AND bool_and(length(teaches) > 40), string_agg(code, ' '))
  FROM ckp.refusal_registry WHERE code IN ('already_adopted', 'not_adopted', 'unknown_module', 'digest_mismatch', 'module_changed', 'needs_agreement', 'module_apply_refused');
SELECT 's113 PASS — a module joins and leaves the rules of a kernel by its agreement';
