-- s107_a_full_door.sql — WHAT A CALL COSTS DOES NOT GROW WITH THE DOOR (0.6.0).
--
-- Every workspace brings three graphs, and each graph is a table of its own. A query that does
-- not say which one it means opens them all. On a small store nobody notices, with 2,000 graphs
-- it takes half a second. PostgreSQL locks what a transaction opens, so it can be counted.
--
-- Counted is the least of three calls: the first one may have something to make, and PostgreSQL
-- opens everything once, at the sixth use of a kept query, to compare its two kinds of plan.
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s107-one_a', 'bot', 'local-kay', 's107-one', 'x/s107-one') \g /dev/null
SELECT count(pgrdf.add_graph('urn:s107:g'||n)) FROM generate_series(1, 200) n \g /dev/null

CREATE TEMP TABLE s107 (what text, writes boolean, opened int, reply text);
CREATE PROCEDURE pg_temp.count_opened(p_what text, p_call text, p_writes boolean DEFAULT false) LANGUAGE plpgsql AS $$
DECLARE v_r text; v_n int; v_least int;
BEGIN
  FOR i IN 1..3 LOOP
    COMMIT;
    PERFORM set_config('ckp.requester', 'local-kay-s107-one_a', true), set_config('ckp.project', 's107-one', true);
    EXECUTE 'SELECT ('||replace(p_call, '#', i::text)||')::text' INTO v_r;
    SELECT count(DISTINCT c.oid) INTO v_n FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
     WHERE l.pid = pg_backend_pid() AND c.relkind = 'r' AND c.relname ~ '^_pgrdf_quads_g[0-9]+$';
    v_least := LEAST(v_least, v_n);
  END LOOP;
  COMMIT;
  INSERT INTO s107 VALUES (p_what, p_writes, v_least, v_r);
END $$;

-- The instrument itself: a query over the whole store is seen as one.
CALL pg_temp.count_opened('the whole store', 'SELECT count(*) FROM pgrdf._pgrdf_quads');

CALL pg_temp.count_opened('authority.mine',   $q$ckp._dispatch_safe('authority.mine', '{}')$q$);
CALL pg_temp.count_opened('affordances',      $q$ckp._dispatch_safe('affordances', '{}')$q$);
CALL pg_temp.count_opened('decision.recall',  $q$ckp._dispatch_safe('decision.recall', '{}')$q$);
CALL pg_temp.count_opened('wave.status',      $q$ckp._dispatch_safe('wave.status', '{}')$q$);
CALL pg_temp.count_opened('surface.check',    $q$ckp._dispatch_safe('surface.check', '{}')$q$);
CALL pg_temp.count_opened('surface.declared', $q$ckp._dispatch_safe('surface.declared', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}')$q$);
CALL pg_temp.count_opened('the joined graph', $q$ckp._composed_shapes('s107-one')$q$);
CALL pg_temp.count_opened('its marks',        $q$ckp._graph_marks(ARRAY['urn:ckp:s107-one/kernel/ck'])$q$);

-- Calls that judge a record go through pgrdf.validate.
SELECT pgrdf.graph_id('urn:s107:g1') AS g1, pgrdf.graph_id('urn:s107:g2') AS g2 \gset
CALL pg_temp.count_opened('pgrdf.validate',    format('pgrdf.validate(%s, %s, strict => false)', :g1, :g2));
CALL pg_temp.count_opened('decision.record',   $q$ckp._dispatch_safe('decision.record', '{"topic":"t#","decision":"d","reason":"r"}')$q$, true);
CALL pg_temp.count_opened('instance.validate', $q$ckp._dispatch_safe('instance.validate', '{"type":"https://conceptkernel.org/ontology/v3.11/core#Decision"}')$q$, true);
CALL pg_temp.count_opened('a new workspace',   $q$ckp.arrive('local-kay-s107-w#_a', 'bot', 'local-kay', 's107-w#', 'x/s107-w#')$q$, true);

DO $$
DECLARE v record; v_engine int;
BEGIN
  SELECT opened INTO v_engine FROM s107 WHERE what = 'the whole store';
  IF v_engine < 200 THEN RAISE EXCEPTION 's107 FAIL: the count sees % graphs of more than 200', v_engine; END IF;
  RAISE NOTICE 's107 PASS (a query over the whole store is counted with % graphs)', v_engine;
  SELECT opened INTO v_engine FROM s107 WHERE what = 'pgrdf.validate';
  FOR v IN SELECT * FROM s107 WHERE what NOT IN ('the whole store', 'pgrdf.validate') LOOP
    IF v.reply LIKE '{%"ok": false%' THEN RAISE EXCEPTION 's107 FAIL (%): %', v.what, v.reply; END IF;
    IF v.opened <= 12 THEN RAISE NOTICE 's107 PASS (% opens % graphs)', v.what, v.opened;
    ELSIF v.writes AND v_engine > 12 THEN
      RAISE NOTICE 's107 not judged (% opens % graphs, because pgrdf.validate alone opens %)', v.what, v.opened, v_engine;
    ELSE RAISE WARNING 's107 FAIL (% opens % graphs)', v.what, v.opened; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM s107 WHERE opened > 12 AND what NOT IN ('the whole store', 'pgrdf.validate')
                                  AND NOT (writes AND v_engine > 12)) THEN
    RAISE EXCEPTION 's107 FAIL: a call opens every graph'; END IF;
END $$;
SELECT count(pgrdf.drop_graph(pgrdf.graph_id('urn:s107:g'||n), true)) FROM generate_series(1, 200) n \g /dev/null
