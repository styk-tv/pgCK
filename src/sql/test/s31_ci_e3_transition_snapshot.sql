-- s31_ci_e3_transition_snapshot.sql — CI-E-3 (SPEC.ROADMAP.v3.9.CHECKLIST index 3).
--
-- instance.transition gate + authz'd snapshot. Confirms: a transition whose to_state is in the
-- sealed transition map seals the new state; an out-of-map transition is rejected; instance.snapshot
-- without a grant is denied (F-E closed) and succeeds with a grant; the legacy snapshot.board keeps
-- its un-gated behavior during the alias window.
--
-- Run (booted + kernel loaded by the smoke): psql … < s31_ci_e3_transition_snapshot.sql

\set ON_ERROR_STOP 1
CALL ckp.bootstrap_kernel();

-- Declare the test type in the kernel/ck graph (#27): transition re-seals the
-- instance, so its type must be admitted — the old direct INSERT leaned on the
-- vacuous pass this gate removes. A bare class declaration is enough (no props
-- to constrain here; the transition machinery is what's under test).
DO $decl$ DECLARE g int; BEGIN
  g := pgrdf.add_graph('urn:ckp:demo/kernel/ck');
  PERFORM pgrdf.parse_turtle('<urn:test:Doc> a <http://www.w3.org/2000/01/rdf-schema#Class> .',
                             g, 'urn:test#');
  PERFORM pgrdf.materialize(g);
  GRANT ALL ON ALL TABLES    IN SCHEMA pgrdf TO ck_substrate;
  GRANT ALL ON ALL SEQUENCES IN SCHEMA pgrdf TO ck_substrate;
END $decl$;

INSERT INTO ckp.instances(id, body) VALUES ('urn:doc:1', '{"type":"urn:test:Doc","state":"draft"}'::jsonb)
  ON CONFLICT (id) DO UPDATE SET body=EXCLUDED.body;

-- (a) a valid transition (draft → review) seals the new state.
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('instance.transition', '{"id":"urn:doc:1","to_state":"review"}'::jsonb);
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's31 FAIL: valid transition not ok: %', res; END IF;
  IF (SELECT body->>'state' FROM ckp.instances WHERE id='urn:doc:1') <> 'review' THEN RAISE EXCEPTION 's31 FAIL: state not updated to review'; END IF;
END $$;

-- (b) an out-of-map transition (review → done) is rejected.
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('instance.transition', '{"id":"urn:doc:1","to_state":"done"}'::jsonb);
  RESET ROLE;
  IF res->>'error' <> 'invalid_transition' THEN RAISE EXCEPTION 's31 FAIL: invalid transition not rejected: %', res; END IF;
END $$;

-- (c) instance.snapshot WITHOUT a grant is denied (closes F-E).
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('instance.snapshot', '{"requester":"alice"}'::jsonb);
  RESET ROLE;
  IF res->>'error' <> 'snapshot_not_granted' THEN RAISE EXCEPTION 's31 FAIL: ungranted snapshot not denied: %', res; END IF;
END $$;

-- (d) WITH a grant, the snapshot succeeds.
DO $$
DECLARE res jsonb;
BEGIN
  INSERT INTO ckp.grants(grantee, permission) VALUES ('alice','snapshot') ON CONFLICT DO NOTHING;
  SET LOCAL ROLE ck_participant;
  PERFORM set_config('ckp.requester', 'alice', true);
  res := ckp.dispatch('instance.snapshot', '{}'::jsonb);
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's31 FAIL: granted snapshot not ok: %', res; END IF;
  IF (res->>'count')::int < 1 THEN RAISE EXCEPTION 's31 FAIL: snapshot empty: %', res; END IF;
END $$;

-- (d2) 0.6.4: whose permission it is, is said by the login and never by the message.
DO $$
DECLARE res jsonb; who text; verb text;
BEGIN
  SET LOCAL ROLE ck_participant;
  FOREACH verb IN ARRAY ARRAY['instance.snapshot', 'snapshot.bodies'] LOOP
    FOREACH who IN ARRAY ARRAY['mallory', ''] LOOP
      PERFORM set_config('ckp.requester', who, true);
      res := ckp.dispatch(verb, '{"requester":"alice"}'::jsonb);
      IF res->>'error' IS DISTINCT FROM 'snapshot_not_granted' OR res ?| ARRAY['instances', 'bodies'] THEN RAISE EXCEPTION 's31 FAIL: "%" gets % by naming alice: %', who, verb, left(res::text, 200); END IF;
    END LOOP;
    PERFORM set_config('ckp.requester', 'alice', true);
    res := ckp.dispatch(verb, '{}'::jsonb);
    IF res->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's31 FAIL: alice may, and % says %', verb, left(res::text, 200); END IF;
  END LOOP;
  RESET ROLE;
END $$;

-- (d4) 0.6.5: a full copy comes in parts, each record once, and what was made meanwhile is left out.
BEGIN;
INSERT INTO ckp.instances(id, body, ts_created) SELECT 's31-part-'||lpad(n::text, 5, '0'), jsonb_build_object('type', 'urn:s31/Many'), now() - interval '1 minute' FROM generate_series(1, 5003) n;
DO $$
DECLARE res jsonb; v_as_of jsonb; v_after text; v_ids text[] := '{}'; v_parts int[] := '{}'; v_all text[] := (SELECT array_agg(id ORDER BY id) FROM ckp.instances);
BEGIN
  PERFORM set_config('ckp.requester', 'alice', true);
  -- who does not ask for parts gets all of it, and would not know that a part is one
  res := ckp.dispatch('instance.snapshot', '{}');
  IF (res->>'count')::int <> array_length(v_all, 1) OR res ? 'next' THEN RAISE EXCEPTION 's31 FAIL: % of % records without a word about it', res->>'count', array_length(v_all, 1); END IF;
  FOR v_limit IN 1..2 LOOP                                  -- 1: as much as there may be, 2: in parts of 2000
    v_after := NULL; v_as_of := NULL; v_ids := '{}'; v_parts := '{}';
    LOOP
      SET LOCAL ROLE ck_participant;
      res := ckp.dispatch('instance.snapshot', jsonb_strip_nulls(jsonb_build_object('after', v_after, 'asOf', v_as_of, 'limit', CASE v_limit WHEN 2 THEN 2000 ELSE 1000000 END)));
      RESET ROLE;
      IF res->>'ok' IS DISTINCT FROM 'true' OR (res->>'count')::int <> jsonb_array_length(res->'instances') OR res->'asOf' IS NULL
         OR v_as_of IS DISTINCT FROM NULL AND v_as_of <> res->'asOf' THEN RAISE EXCEPTION 's31 FAIL: a part says %', res - 'instances'; END IF;
      IF v_as_of IS NULL THEN                               -- made after the first part, one of them before `after`
        INSERT INTO ckp.instances(id, body, ts_created) SELECT x||v_limit, '{"type": "urn:s31/Late"}', clock_timestamp() FROM unnest(ARRAY['s31-aaa', 'zzz']) x; END IF;
      v_ids := v_ids || ARRAY(SELECT x->>'id' FROM jsonb_array_elements(res->'instances') WITH ORDINALITY t(x, n) ORDER BY n); v_parts := v_parts || (res->>'count')::int;
      v_as_of := res->'asOf'; v_after := res->>'next';
      EXIT WHEN v_after IS NULL OR array_length(v_parts, 1) > 9;
    END LOOP;
    DELETE FROM ckp.instances WHERE body->>'type' = 'urn:s31/Late';
    IF v_ids IS DISTINCT FROM v_all THEN RAISE EXCEPTION 's31 FAIL: % records in %, there are %', array_length(v_ids, 1), v_parts, array_length(v_all, 1); END IF;
    IF v_parts[1] <> (CASE v_limit WHEN 1 THEN 5000 ELSE 2000 END) OR array_length(v_parts, 1) < 2 THEN RAISE EXCEPTION 's31 FAIL: parts of %', v_parts; END IF;
  END LOOP;
  -- nothing after the last one: an empty part, and no next
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('instance.snapshot', jsonb_build_object('after', v_all[array_length(v_all, 1)], 'limit', 1000000));
  IF res->>'count' <> '0' OR res ? 'next' THEN RAISE EXCEPTION 's31 FAIL: after the last one: %', left(res::text, 300); END IF;
  RESET ROLE;
END $$;
ROLLBACK;

-- (d3) 0.6.4: a list is no way around it. It ends at 1000 records and says that there are more.
BEGIN;
INSERT INTO ckp.instances(id, body) SELECT 's31-many-'||n, jsonb_build_object('type', 'urn:s31/Many') FROM generate_series(1, 1005) n;
DO $$
DECLARE res jsonb; verb text;
BEGIN
  SET LOCAL ROLE ck_participant;
  PERFORM set_config('ckp.requester', 'mallory', true);
  FOREACH verb IN ARRAY ARRAY['instances.list', 'instances.last'] LOOP
    res := ckp.dispatch(verb, '{"limit":1000000}'::jsonb);
    IF jsonb_array_length(res->'instances') <> 1000 OR res->'completeness'->>'verdict' IS DISTINCT FROM 'truncated' THEN
      RAISE EXCEPTION 's31 FAIL: % gives % records, %', verb, jsonb_array_length(res->'instances'), res->'completeness'; END IF;
    res := ckp.dispatch(verb, '{"limit":3}'::jsonb);
    IF jsonb_array_length(res->'instances') <> 3 THEN RAISE EXCEPTION 's31 FAIL: % does not keep to a limit of 3', verb; END IF;
  END LOOP;
  RESET ROLE;
END $$;
ROLLBACK;

-- (e) the legacy snapshot.board still works (alias window — no grant required).
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('snapshot.board', '{}'::jsonb);
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's31 FAIL: legacy snapshot.board broke: %', res; END IF;
END $$;

\echo s31_ci_e3_transition_snapshot: PASS
