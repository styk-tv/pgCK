-- s107_a_full_door.sql — WHAT A CALL COSTS DOES NOT GROW WITH THE DOOR (0.6.0).
--
-- Every workspace brings three graphs, and each graph is a table of its own. A query that does
-- not say which one it means opens them all. On a small store nobody notices, with 2,000 graphs
-- it takes half a second. PostgreSQL locks what a transaction opens, so it can be counted.
--
-- Counted is the worst of the calls 2 to 8. The first one may have something to make. At the sixth
-- use of a kept query PostgreSQL makes a plan for any graph, which opens them all, and may stay
-- with it: a claim then took 330 ms more for as long as the worker lived, and no new connection
-- ever showed it.
--
-- The other thing that grows is the table of records. PostgreSQL counts how often a table was
-- read from end to end. With enable_seqscan off it does that only where no index fits.
--
-- And no call refreshes the statistics of all graphs. That is right after a bulk load. A change
-- of a type did it seven times, 190 ms each with 2,000 graphs.
\set ON_ERROR_STOP 1
\set QUIET 1
SET enable_seqscan TO off;

SELECT ckp.arrive('local-kay-s107-one_a', 'bot', 'local-kay', 's107-one', 'x/s107-one') \g /dev/null
SELECT count(pgrdf.add_graph('urn:s107:g'||n)) FROM generate_series(1, 200) n \g /dev/null

CREATE TEMP TABLE s107 (what text, writes boolean, opened int, read_all bigint, refreshed int, reply text);
CREATE FUNCTION pg_temp.read_all() RETURNS bigint LANGUAGE sql AS
  $$ SELECT COALESCE(pg_stat_get_xact_numscans('ckp.instances'::regclass), 0) $$;
CREATE PROCEDURE pg_temp.count_opened(p_what text, p_call text, p_writes boolean DEFAULT false) LANGUAGE plpgsql AS $$
DECLARE v_r text; v_n int; v_worst int; v_was bigint; v_all bigint := 0; v_ref int := 0;
BEGIN
  FOR i IN 1..8 LOOP
    COMMIT;
    PERFORM set_config('ckp.requester', 'local-kay-s107-one_a', true), set_config('ckp.project', 's107-one', true);
    v_was := pg_temp.read_all();
    EXECUTE 'SELECT ('||replace(p_call, '@n', i::text)||')::text' INTO v_r;
    v_all := v_all + pg_temp.read_all() - v_was;
    SELECT count(DISTINCT c.oid) INTO v_n FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
     WHERE l.pid = pg_backend_pid() AND c.relkind = 'r' AND c.relname ~ '^_pgrdf_quads_g[0-9]+$';
    v_ref := GREATEST(v_ref, (SELECT count(DISTINCT c.oid) FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
     WHERE l.pid = pg_backend_pid() AND c.relkind = 'r' AND c.relname ~ '^_pgrdf_quads_g[0-9]+$' AND l.mode = 'ShareUpdateExclusiveLock'));
    IF i > 1 THEN v_worst := GREATEST(v_worst, v_n); END IF;
  END LOOP;
  COMMIT;
  INSERT INTO s107 VALUES (p_what, p_writes, v_worst, v_all, v_ref, v_r);
END $$;

-- The instrument itself: a query over the whole store and one over all records are seen.
CALL pg_temp.count_opened('the whole store', 'SELECT count(*) FROM pgrdf._pgrdf_quads');
CALL pg_temp.count_opened('a refresh', $q$SELECT (pgrdf.parse_turtle('<urn:s107:x> a <urn:s107:A> . <urn:s107:A> <http://www.w3.org/2000/01/rdf-schema#subClassOf> <urn:s107:B@n> .', pgrdf.graph_id('urn:s107:g3')), pgrdf.materialize(pgrdf.graph_id('urn:s107:g3')))$q$);
CALL pg_temp.count_opened('every record', $q$SELECT count(*) FROM ckp.instances WHERE body->>'n' = 'x'$q$);

CALL pg_temp.count_opened('authority.mine',   $q$ckp._dispatch_safe('authority.mine', '{}')$q$);
CALL pg_temp.count_opened('affordances',      $q$ckp._dispatch_safe('affordances', '{}')$q$);
CALL pg_temp.count_opened('decision.recall',  $q$ckp._dispatch_safe('decision.recall', '{}')$q$);
CALL pg_temp.count_opened('decision.in_force', $q$ckp._dispatch_safe('decision.in_force', '{}')$q$);
CALL pg_temp.count_opened('kernel.copy', $q$ckp._dispatch_safe('kernel.copy', '{}')$q$);
CALL pg_temp.count_opened('chat.recall', $q$ckp._dispatch_safe('chat.recall', '{"chat":"a"}')$q$);
CALL pg_temp.count_opened('wave.status',      $q$ckp._dispatch_safe('wave.status', '{}')$q$);
CALL pg_temp.count_opened('surface.check',    $q$ckp._dispatch_safe('surface.check', '{}')$q$);
CALL pg_temp.count_opened('surface.declared', $q$ckp._dispatch_safe('surface.declared', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}')$q$);
CALL pg_temp.count_opened('its marks',        $q$ckp._graph_marks(ARRAY['urn:ckp:s107-one/kernel/ck'])$q$);

-- 0.6.1: every other verb that only looks, in a kernel that has adopted a module. The list of adoptions
-- opened all graphs three times for each one: 43 s for seven of them with 4,000 graphs.
SELECT pgrdf.parse_turtle('<urn:s107:m> a <http://www.w3.org/2002/07/owl#Class> .', pgrdf.add_graph('urn:ckp:module:s107')) \g /dev/null
SELECT set_config('ckp.requester', 'local-kay-s107-one_a', false), set_config('ckp.project', 's107-one', false) \g /dev/null
SELECT ckp._dispatch_safe('decision.record', '{"topic":"first","decision":"d","reason":"r"}')->>'id' AS claim,
       ckp._dispatch_safe('instance.create', jsonb_build_object('type', 'https://conceptkernel.org/ontology/v3.11/core#Adoption', 'adopts', 'urn:ckp:module:s107',
         'intoProject', 'urn:ckp:project:s107-one', 'sourceDigest', repeat('a', 64), 'intoEpoch', 0))->>'ok' AS adopted \gset
SELECT format('CALL pg_temp.count_opened(%L, %L)', verb, format('ckp._dispatch_safe(%L, %L)', verb, replace(payload, 'CLAIM', :'claim'))) FROM (VALUES
  ('adoption.check', '{}'), ('fleet.adoptions', '{}'), ('concept.match', '{"term":"Decision"}'), ('instance.explain', '{"id":"CLAIM"}'), ('instance.get', '{"id":"CLAIM"}'),
  ('instance.query', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}'), ('instance.verify', '{"id":"CLAIM"}'), ('provenance', '{"id":"CLAIM"}'),
  ('instance.reach', '{"from":"urn:ckp:s107-one/kernel","via":"https://conceptkernel.org/ontology/v3.11/core#inProject"}'), ('kernels.list', '{}'),
  ('project.resolve', '{"kernel":"s107-one"}'), ('proposal.recall', '{}'), ('snapshot.board', '{}'), ('surface.explain', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}'),
  ('surface.grounding', '{}'), ('surface.refusals', '{}'), ('surface.typecheck', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}'),
  ('surface.unshaped', '{}')) v(verb, payload) \gexec

-- 0.6.2: what is looked up before a module is proposed, and what has changed since it was adopted. The
-- plans are made as the door has them made.
SET plan_cache_mode TO force_custom_plan;
CALL pg_temp.count_opened('what a module is', $q$jsonb_build_object('takes', ckp._module_card('urn:ckp:module:s107'), 'now', ckp._module_now('urn:ckp:module:s107'),
  'leaves', ckp._module_detail('drop_module', '{"adopts":"urn:ckp:module:s107"}', 's107-one'), 'changed', ckp._changed_modules('s107-one'))$q$);
-- and what is not here at all. A number that is NULL says nothing about which graph is meant
CALL pg_temp.count_opened('what is not here', $q$jsonb_build_object('card', ckp._module_card('urn:s107:none', 's107-one'), 'marks', ckp._graph_marks(ARRAY['urn:s107:none']), 'no', ckp._adoption_refusal(
  '{"type":"https://conceptkernel.org/ontology/v3.11/core#Adoption","https://conceptkernel.org/ontology/v3.11/core#intoProject":"urn:ckp:project:s107-none"}', 'urn:ckp:participant:local-kay-s107-one_a'))$q$);
-- 0.6.3: what a change does is read from the rules, before and after it
CALL pg_temp.count_opened('what a change does', $q$jsonb_build_object('book', ckp._book(NULL), 'here', ckp._book(pgrdf.graph_id('urn:ckp:s107-one/shapes/composed')), 'speaks', ckp._speaks_of(NULL, ARRAY['urn:ckp:core', 'urn:s107:none']),
  'below', ckp._and_below(ARRAY['urn:s107:A'], NULL), 'called', ckp._called('urn:s107:A', NULL), 'states', ckp._state_map('urn:s107:A', NULL), 'closed', ckp._own_closed('urn:s107:A', NULL), 'said', ckp._said_in(NULL),
  'types', ckp._datatypes(NULL, NULL), 'types2', ckp._datatypes(NULL, ARRAY['urn:s107:x']), 'types3', ckp._datatypes(pgrdf.graph_id('urn:ckp:s107-one/shapes/composed')::int, ARRAY['https://conceptkernel.org/ontology/v3.11/core#about']), 'gone', ckp._gone_modules('s107-one'), 'weak', ckp._weakens_law('urn:s107:none'), 'weak2', ckp._weakens_law('urn:ckp:module:s107'), 'cards', ckp._type_cards(ARRAY['urn:s107:A'], NULL), 'two', ckp._two_paths('urn:ckp:module:s107', 's107-one', 'urn:s107:none'), 'ahead', ckp._speaks_ahead('urn:ckp:module:s107', 's107-one'), 'used', ckp._used_by('s107-one', ARRAY['urn:s107:A']))$q$);
RESET plan_cache_mode;

-- Calls that judge a record go through pgrdf.validate.
SELECT pgrdf.graph_id('urn:s107:g1') AS g1, pgrdf.graph_id('urn:s107:g2') AS g2 \gset
-- 0.6.4: which rules are about it, asked in every check, and what goes before it
CALL pg_temp.count_opened('the rules about it', $q$jsonb_build_object('read', ckp._sort_rules(pgrdf.graph_id('urn:ckp:core'), 's107'), 'for', ckp._rules_for(pgrdf.graph_id('urn:s107:g3'), pgrdf.graph_id('urn:ckp:core'), 's107'),
  'none', ckp._rules_for(NULL, pgrdf.graph_id('urn:ckp:core'), 's107'), 'clear', ckp._clear(NULL), 'forward', ckp._only_forward(pgrdf.graph_id('urn:ckp:core')), 'forward2', ckp._only_forward(NULL), 'law', ckp._law_stays_on(pgrdf.graph_id('urn:s107:g3'), pgrdf.graph_id('urn:ckp:core'), NULL, false), 'law2', ckp._law_stays_on(pgrdf.graph_id('urn:s107:g3'), pgrdf.graph_id('urn:ckp:core'), NULL, true), 'clear2', ckp._clear(pgrdf.graph_id('urn:ckp:validate-scratch:'||pg_backend_pid()||':law')), 'mine', ckp._adoptions('s107-one'), 'said', (SELECT count(*) FROM ckp._said('ckp://Proposal#none')))$q$, true);
CALL pg_temp.count_opened('pgrdf.validate',    format('pgrdf.validate(%s, %s, strict => false)', :g1, :g2));
CALL pg_temp.count_opened('decision.record',   $q$ckp._dispatch_safe('decision.record', '{"topic":"t@n","decision":"d","reason":"r"}')$q$, true);
CALL pg_temp.count_opened('instance.validate', $q$ckp._dispatch_safe('instance.validate', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}')$q$, true);
CALL pg_temp.count_opened('a type change',   $q$ckp._dispatch_safe('kernel.propose_change', '{"op":"add_class","detail":{"class":"urn:ckp:s107-one/type/T@n"}}')$q$, true);
CALL pg_temp.count_opened('a module',        $q$ckp._dispatch_safe('kernel.propose_change', jsonb_build_object('op', CASE WHEN @n % 2 = 0 THEN 'adopt_module' ELSE 'drop_module' END,
  'detail', '{"adopts":"urn:ckp:module:s107"}'::jsonb))$q$, true);
CALL pg_temp.count_opened('a new workspace',   $q$ckp.arrive('local-kay-s107-w@n_a', 'bot', 'local-kay', 's107-w@n', 'x/s107-w@n')$q$, true);

DO $$
DECLARE v record; v_engine int;
BEGIN
  SELECT opened INTO v_engine FROM s107 WHERE what = 'the whole store';
  IF v_engine < 200 THEN RAISE EXCEPTION 's107 FAIL: the count sees % graphs of more than 200', v_engine; END IF;
  RAISE NOTICE 's107 PASS (a query over the whole store is counted with % graphs)', v_engine;
  IF (SELECT read_all FROM s107 WHERE what = 'every record') <> 8 THEN RAISE EXCEPTION 's107 FAIL: eight readings of all records are not seen'; END IF;
  IF (SELECT refreshed FROM s107 WHERE what = 'a refresh') < 200 THEN RAISE EXCEPTION 's107 FAIL: a refresh of all graphs is not seen'; END IF;
  SELECT opened INTO v_engine FROM s107 WHERE what = 'pgrdf.validate';
  FOR v IN SELECT * FROM s107 WHERE what NOT IN ('the whole store', 'every record', 'a refresh', 'pgrdf.validate') LOOP
    IF v.reply LIKE '{%"ok": false%' THEN RAISE EXCEPTION 's107 FAIL (%): %', v.what, v.reply; END IF;
    -- asks every kernel, so that a link into another one is found
    IF v.what = 'instance.reach' THEN CONTINUE; END IF;
    -- a list of all records reads them all
    IF v.what IN ('snapshot.board', 'surface.unshaped') THEN NULL;
    ELSIF v.read_all > 0 THEN RAISE WARNING 's107 FAIL (% reads every record, % times in 8 calls)', v.what, v.read_all;
    ELSE RAISE NOTICE 's107 PASS (% finds its records by an index)', v.what; END IF;
    IF v.refreshed > 12 THEN RAISE EXCEPTION 's107 FAIL (% refreshes the statistics of % graphs)', v.what, v.refreshed; END IF;
    IF v.opened <= 12 THEN RAISE NOTICE 's107 PASS (% opens % graphs)', v.what, v.opened;
    ELSIF v.writes AND v_engine > 12 THEN
      RAISE NOTICE 's107 not judged (% opens % graphs, because pgrdf.validate alone opens %)', v.what, v.opened, v_engine;
    ELSE RAISE WARNING 's107 FAIL (% opens % graphs)', v.what, v.opened; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM s107 WHERE opened > 12 AND what NOT IN ('the whole store', 'every record', 'a refresh', 'pgrdf.validate', 'instance.reach')
                                  AND NOT (writes AND v_engine > 12)) THEN
    RAISE EXCEPTION 's107 FAIL: a call opens every graph'; END IF;
  IF EXISTS (SELECT 1 FROM s107 WHERE read_all > 0 AND what NOT IN ('every record', 'snapshot.board', 'surface.unshaped')) THEN
    RAISE EXCEPTION 's107 FAIL: a call reads every record'; END IF;
END $$;
-- After its first query in a transaction pgRDF has PostgreSQL join in the order a query is written.
-- That made one question go through the list of all graphs once for every graph.
SET enable_seqscan TO on;
CREATE FUNCTION pg_temp.lists() RETURNS bigint LANGUAGE sql AS $$
  SELECT sum(pg_stat_get_xact_numscans(c.oid)) FROM pg_class c
   WHERE c.oid = 'pgrdf._pgrdf_graphs'::regclass OR c.oid IN (SELECT indexrelid FROM pg_index WHERE indrelid = 'pgrdf._pgrdf_graphs'::regclass) $$;
DO $$
DECLARE v_was bigint; v_n bigint;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s107-one_a', true), set_config('ckp.project', 's107-one', true);
  v_was := pg_temp.lists();
  PERFORM ckp._dispatch_safe('surface.check', '{}');
  v_n := pg_temp.lists() - v_was;
  IF v_n > 150 THEN RAISE EXCEPTION 's107 FAIL (surface.check looks % times at the list of graphs)', v_n; END IF;
  RAISE NOTICE 's107 PASS (surface.check looks % times at the list of graphs, not once for each)', v_n;
END $$;

-- 0.6.4: a new workspace got every table of the door granted again, and each was written into the catalog anew.
CREATE TEMP TABLE s107_tables AS SELECT c.oid, c.ctid::text AS place FROM pg_class c WHERE c.relnamespace = 'pgrdf'::regnamespace AND c.relkind IN ('r', 'p', 'S');
SELECT ckp.arrive('local-kay-s107-new_a', 'bot', 'local-kay', 's107-new', 'x/s107-new') \g /dev/null
DO $$
DECLARE v_n int; v_shut text;
BEGIN
  IF NOT ckp._has_kernel('s107-new') OR ckp._has_kernel('s107-none') THEN RAISE EXCEPTION 's107 FAIL: no kernel for the new workspace, or one for a name nobody has'; END IF;
  SELECT count(*) INTO v_n FROM s107_tables t JOIN pg_class c ON c.oid = t.oid WHERE c.ctid::text <> t.place;
  IF v_n > 10 THEN RAISE EXCEPTION 's107 FAIL (for a new workspace % tables of others are written into the catalog again)', v_n; END IF;
  RAISE NOTICE 's107 PASS (a new workspace leaves the tables of others alone: % written)', v_n;
  SELECT string_agg(c.relname, ' ') INTO v_shut FROM pg_class c WHERE c.relnamespace = 'pgrdf'::regnamespace AND c.relkind IN ('r', 'p') AND NOT (has_table_privilege('ck_substrate', c.oid, 'SELECT') AND has_table_privilege('ck_substrate', c.oid, 'INSERT') AND has_table_privilege('ck_substrate', c.oid, 'DELETE'))
    AND EXISTS (SELECT 1 FROM pgrdf._pgrdf_graphs g WHERE g.iri = 'urn:ckp:s107-new/kernel/ck' AND c.relname = '_pgrdf_quads_g'||g.graph_id);
  IF v_shut IS NOT NULL THEN RAISE EXCEPTION 's107 FAIL (what reads the graphs may not read %)', v_shut; END IF;
  RAISE NOTICE 's107 PASS (and its own can be read)';
END $$;
-- What an update of the engine leaves with somebody else is let in at the next start, and stops nothing.
BEGIN;
CREATE TABLE pgrdf.s107_foreign (a int);
CREATE SEQUENCE pgrdf.s107_foreign_seq;
CALL ckp.boot();
DO $$
BEGIN
  IF NOT has_table_privilege('ck_substrate', 'pgrdf.s107_foreign', 'SELECT') OR NOT has_sequence_privilege('ck_substrate', 'pgrdf.s107_foreign_seq', 'USAGE') THEN
    RAISE EXCEPTION 's107 FAIL (a table of somebody else stays shut after a start)'; END IF;
  RAISE NOTICE 's107 PASS (a table of somebody else is let in at the next start)';
END $$;
ROLLBACK;
SELECT count(pgrdf.drop_graph(pgrdf.graph_id('urn:s107:g'||n), true)) FROM generate_series(1, 200) n \g /dev/null

-- 0.6.3: the engine keeps a count for each graph. After a write to its table that it did not do itself it trusts none
-- of them, and whoever asks for the list of graphs counts them all again.
SELECT pgrdf.recount_graph(g.graph_id) FROM pgrdf.graph_inventory() g WHERE NOT g.counts_verified \g /dev/null
SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . <https://conceptkernel.org/ontology/v3.11/core#SignalShape> sh:deactivated true .', pgrdf.graph_id('urn:ckp:module:s107')) \g /dev/null
SELECT ckp._dispatch_safe('kernel.propose_change', jsonb_build_object('op', op, 'detail', d::jsonb || '{"targetClass":"urn:ckp:s107-one/type/T1"}'))->>'state' AS state FROM (VALUES ('add_property', '{"path":"urn:s107:f","in":["a","b"]}'),
  ('add_property', '{"path":"urn:s107:f","minCount":0,"in":["c"]}'), ('set_transition_map', '{"map":{"planned":["done"]}}'), ('set_transition_map', '{"map":{"planned":[]}}')) v(op, d) \g /dev/null
DO $$
DECLARE v_n int;
BEGIN
  SELECT count(*) INTO v_n FROM pgrdf.graph_inventory() g WHERE NOT g.counts_verified AND g.graph_id > 0;
  IF v_n > 0 THEN RAISE EXCEPTION 's107 FAIL (after a change the engine does not trust % of its counts)', v_n; END IF;
  IF NOT EXISTS (SELECT 1 FROM ckp._weakening(pgrdf.graph_id('urn:ckp:module:s107'), pgrdf.graph_id('urn:ckp:core'))) THEN RAISE EXCEPTION 's107 FAIL: nothing was taken out of the joined rules'; END IF;
  RAISE NOTICE 's107 PASS (a change of the rules leaves the counts of the engine as they are)';
END $$;
