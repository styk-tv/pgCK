-- s105_reads_go_first.sql — WHAT OVERTAKES THE WRITES OF OTHERS ONLY LOOKS (0.6.0).
--
-- The worker answers these verbs before the writes that others have waiting. Here each of them
-- runs in a transaction that cannot write, so PostgreSQL itself refuses one that does. The Rust
-- test `every_read_is_checked_against_the_database` keeps this list and the worker's the same.
\set ON_ERROR_STOP 1
\set QUIET 1

SELECT ckp.arrive('local-kay-s105-one_a', 'bot', 'local-kay', 's105-one', 'x/s105-one') \g /dev/null
CREATE TEMP TABLE s105_id (id text);
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s105-one_a', true), set_config('ckp.project', 's105-one', true);
  r := ckp._dispatch_safe('decision.record', '{"topic":"wood","decision":"Use oak","reason":"r"}');
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION 's105 FAIL (setup): %', r; END IF;
  INSERT INTO s105_id VALUES (r->>'id');
  -- wave.signals reads a module that a kernel adopts first
  IF NOT EXISTS (SELECT 1 FROM pgrdf._pgrdf_graphs WHERE iri = 'urn:ckp:module:wave') THEN
    PERFORM pgrdf.parse_turtle('<urn:s105:a> <urn:s105:b> <urn:s105:c> .', pgrdf.add_graph('urn:ckp:module:wave'));
  END IF;
  r := ckp._dispatch_safe('instance.create', jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Adoption',
    'https://conceptkernel.org/ontology/v3.11/core#adopts', 'urn:ckp:module:wave',
    'https://conceptkernel.org/ontology/v3.11/core#intoProject', 'urn:ckp:project:s105-one',
    'https://conceptkernel.org/ontology/v3.11/core#sourceDigest', repeat('a',64),
    'https://conceptkernel.org/ontology/v3.11/core#intoEpoch', 0));
  IF NOT (r->>'ok')::boolean THEN RAISE EXCEPTION 's105 FAIL (adoption): %', r; END IF;
END $$;
INSERT INTO ckp.grants VALUES ('local-kay-s105-one', 'snapshot') ON CONFLICT DO NOTHING;
-- The exception: every chat begins with authority.mine, and it notes when the chat was last seen.
SELECT pg_stat_force_next_flush() \g /dev/null
DO $$
DECLARE v_changed text;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s105-one_a', true), set_config('ckp.project', 's105-one', true);
  PERFORM ckp._dispatch_safe('authority.mine', '{}');
  SELECT string_agg(schemaname||'.'||relname, ', ') INTO v_changed FROM pg_stat_xact_all_tables
   WHERE n_tup_ins + n_tup_upd + n_tup_del > 0;
  IF v_changed IS DISTINCT FROM 'ckp.chats' THEN RAISE EXCEPTION 's105 FAIL (authority.mine writes to %)', v_changed; END IF;
  RAISE NOTICE 's105 PASS (authority.mine writes only when the chat was seen)';
END $$;

-- A record is found by its id and by the @id that every reply shows.
DO $$
DECLARE
  v_id   text := (SELECT id FROM s105_id);
  v_verb text;
  v_ref  text;
  r      jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s105-one_a', true), set_config('ckp.project', 's105-one', true);
  FOREACH v_verb IN ARRAY ARRAY['instance.verify', 'instance.explain', 'provenance'] LOOP
    FOREACH v_ref IN ARRAY ARRAY[v_id, substring(v_id FROM '#(.*)$')] LOOP
      r := ckp._dispatch_safe(v_verb, jsonb_build_object('id', v_ref));
      IF (r->>'ok')::boolean IS NOT TRUE OR (r->>'verified')::boolean IS FALSE THEN
        RAISE EXCEPTION 's105 FAIL (% finds %): %', v_verb, v_ref, r;
      END IF;
    END LOOP;
    RAISE NOTICE 's105 PASS (% finds a record by both names)', v_verb;
  END LOOP;
END $$;

BEGIN READ ONLY;
DO $$
DECLARE
  C     text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_id  text := (SELECT id FROM s105_id);
  v     record;
  r     jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'local-kay-s105-one_a', true), set_config('ckp.project', 's105-one', true);
  FOR v IN SELECT * FROM (VALUES
    ('adoption.check',    '{}'::jsonb),
    ('affordances',       '{}'),
    ('chat.recall',       '{}'),
    ('concept.match',     '{"term":"Decision"}'),
    ('decision.in_force', '{}'),
    ('decision.recall',   '{"topic":"wood"}'),
    ('fleet.adoptions',   '{}'),
    ('instance.explain',  jsonb_build_object('id', v_id)),
    ('instance.get',      jsonb_build_object('id', v_id)),
    ('instance.provenance', jsonb_build_object('id', v_id)),
    ('instance.query',    jsonb_build_object('type', C||'Decision')),
    ('instance.reach',    jsonb_build_object('from', 'urn:ckp:s105-one/kernel', 'via', C||'inProject')),
    ('instance.snapshot', '{}'),
    ('instance.verify',   jsonb_build_object('id', v_id)),
    ('instances.count',   '{}'),
    ('instances.last',    '{}'),
    ('code.graphs',       '{}'),
    ('code.query',        '{"query":"ASK { GRAPH <urn:s105:g> { ?s ?p ?o } }"}'),
    ('kernel.copy',       '{}'),
    ('instances.list',    '{}'),
    ('kernels.list',      '{}'),
    ('project.resolve',   '{"kernel":"s105-one"}'),
    ('proposal.recall',   '{"state":"all"}'),
    ('provenance',        jsonb_build_object('id', v_id)),
    ('snapshot.board',    '{}'),
    ('surface.check',     '{}'),
    ('surface.declared',  jsonb_build_object('type', C||'Decision')),
    ('surface.explain',   jsonb_build_object('type', C||'Decision')),
    ('surface.grounding', '{}'),
    ('surface.refusals',  '{}'),
    ('surface.typecheck', jsonb_build_object('type', C||'Decision')),
    ('surface.unshaped',  '{}'),
    ('wave.signals',      '{}'),
    ('wave.status',       '{}')
  ) x(verb, payload) LOOP
    r := ckp._dispatch_safe(v.verb, v.payload);
    -- without a database for code graphs these two say only that; s123 opens one
    IF (r->>'ok')::boolean IS NOT TRUE AND NOT (v.verb LIKE 'code.%' AND r->>'error' = 'code_closed') THEN RAISE EXCEPTION 's105 FAIL (%): %', v.verb, r; END IF;
    RAISE NOTICE 's105 PASS (% writes nothing)', v.verb;
  END LOOP;
  -- explain tells about this record, not about the store
  r := ckp._dispatch_safe('instance.explain', jsonb_build_object('id', v_id))->'materialization';
  IF (r->>'direct')::int NOT BETWEEN 5 AND 40 THEN RAISE EXCEPTION 's105 FAIL (what is known of one record): %', r; END IF;
  RAISE NOTICE 's105 PASS (explain counts what is said about the record)';
  -- and the check itself can fail
  r := ckp._dispatch_safe('decision.record', '{"topic":"steel","decision":"d","reason":"r"}');
  IF r->>'sqlstate' IS DISTINCT FROM '25006' THEN RAISE EXCEPTION 's105 FAIL (a write goes through): %', r; END IF;
  RAISE NOTICE 's105 PASS (a write is refused here)';
END $$;
COMMIT;
