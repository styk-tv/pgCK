-- s92 — THE TICK SEALS UNDER THE LAW IT COMPUTES FOR, AND A DISPATCH LEAVES NO KERNEL BEHIND
--
-- 0.4.113. finding-1790252500067489000 (pgck-mcp; confirmed by ckh and by the
-- pgck seat's own tap, 2026-09-24): score.tick Runs minted under pgck-mcp's
-- namespace carried producedBy ckh, pgck and another rostered-only name — whichever kernel the
-- bgworker's session had LAST dispatched for. Mechanism: inbound_dispatch sets
-- ckp.project transaction-local, ckp._dispatch_route re-set it SESSION-wide, and
-- the orbit tick ran later in the same backend, so ckp.seal's M2 stamp read the
-- leftover while the Run's @id and runOf used the orbit job's kernel. Two
-- sources for one seal. Consequence: every READ through the door primed the next
-- tick to write into the reader's kernel graph — a merely-rostered name acquired
-- a graph and a per-minute Run history before anyone sealed a Kernel (the
-- `ghosts` population ck_reach reports).
--
-- Three controls, each of which FAILS on 0.4.112:
--   (a) a dispatch as one kernel leaves ckp.project unchanged for the SESSION
--   (b) the read-only-seat case, exactly how it was found: a read dispatch as a
--       kernel that holds a graph but no sealed Kernel, then a tick for another
--       kernel — the Run's producedBy must equal runOf's kernel, and NOTHING may
--       land under the read-only name
--   (c) score_tick pins ckp.project to the kernel it computes for even inside a
--       transaction that named another, and restores it on exit
\set ON_ERROR_STOP 1

-- (a) CROSS-TRANSACTION LEAK PROBE. Top-level statements on purpose: the leak is
-- invisible inside one DO block, where local and session are the same thing.
SELECT set_config('ckp.requester', 'svc:s92', false);
SELECT set_config('ckp.project', 's92-baseline', false);
BEGIN;
SELECT set_config('ckp.project', 's92k', true);
SELECT (ckp.germinate_kernel('s92k', 's92', 'personal'))->>'ok' AS s92_fixture_germinate;
SELECT (ckp.dispatch('surface.check', '{}'::jsonb))->>'ok' AS s92_a_dispatch_as_s92k;
COMMIT;
DO $$
BEGIN
  IF current_setting('ckp.project', true) IS DISTINCT FROM 's92-baseline' THEN
    RAISE EXCEPTION 's92 (a) FAIL — a dispatch as s92k left ckp.project = % on the SESSION; the next tick in this backend would seal under it',
      current_setting('ckp.project', true);
  END IF;
  RAISE NOTICE 's92 (a) PASS — the dispatch was transaction-local; ckp.project is back to the session value';
END $$;

-- (b) THE READ-ONLY-SEAT CASE. A ghost: a kernel graph with quads and no sealed
-- Kernel — what ck_reach lists under `ghosts`, and what every rostered name is
-- before germination. The route resolves it (clause: non-empty kernel graph),
-- exactly as the door resolved two read-only seats on 2026-09-24.
SELECT set_config('ckp.project', '', false);
SELECT pgrdf.parse_turtle('<urn:ckp:s92ghost/kernel> <http://www.w3.org/2000/01/rdf-schema#label> "s92 ghost" .',
                          pgrdf.add_graph('urn:ckp:s92ghost/kernel/ck'), 'urn:ckp:s92ghost/kernel/ck#') AS s92_b_ghost_quads;
SELECT pgrdf.materialize(pgrdf.add_graph('urn:ckp:s92ghost/kernel/ck')) AS s92_b_ghost_materialized;
BEGIN;
SELECT set_config('ckp.project', 's92ghost', true);
SELECT (ckp.dispatch('surface.check', '{}'::jsonb))->>'ok' AS s92_b_read_as_ghost;
COMMIT;
DO $$
DECLARE C text := 'https://conceptkernel.org/ontology/v3.11/core#'; r jsonb; v_run jsonb; n int;
BEGIN
  -- the tick, in a LATER transaction than the ghost's read, for a real kernel
  r := ckp.score_tick('s92k');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's92 (b) FIXTURE FAIL — the tick refused: %', r; END IF;
  SELECT i.body INTO v_run FROM ckp.instances i WHERE i.body->>'@id' = r->>'run';
  IF v_run IS NULL THEN
    RAISE EXCEPTION 's92 (b) FIXTURE FAIL — the tick''s Run % is not in the ledger', r->>'run'; END IF;
  IF v_run->>(C||'producedBy') IS DISTINCT FROM 'urn:ckp:s92k/kernel/ck' THEN
    RAISE EXCEPTION 's92 (b) FAIL — the Run is runOf % but producedBy %: a read by a ghost seat primed the tick to seal under the ghost',
      v_run->>(C||'runOf'), v_run->>(C||'producedBy');
  END IF;
  SELECT count(*) INTO n FROM ckp.instances i WHERE i.body->>(C||'producedBy') = 'urn:ckp:s92ghost/kernel/ck';
  IF n <> 0 THEN
    RAISE EXCEPTION 's92 (b) FAIL — % fact(s) landed under the read-only name s92ghost: a ghost graph was manufactured', n; END IF;
  RAISE NOTICE 's92 (b) PASS — a read as a ghost primed nothing; the Run''s producedBy equals runOf''s kernel and the ghost holds no facts';
END $$;

-- (c) THE TICK PINS ITS OWN KERNEL, and gives the caller's back.
DO $$
DECLARE C text := 'https://conceptkernel.org/ontology/v3.11/core#'; r jsonb; v_run jsonb; v_after text;
BEGIN
  -- a caller that names its kernel, exactly as the door's transport does
  PERFORM set_config('ckp.project', 's92o', true);
  r := ckp.germinate_kernel('s92o', 's92 other', 'personal');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's92 (c) FIXTURE FAIL — germination refused: %', r; END IF;
  r := ckp.score_tick('s92k');
  v_after := current_setting('ckp.project', true);
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's92 (c) FIXTURE FAIL — the tick refused: %', r; END IF;
  SELECT i.body INTO v_run FROM ckp.instances i WHERE i.body->>'@id' = r->>'run';
  IF v_run->>(C||'producedBy') IS DISTINCT FROM 'urn:ckp:s92k/kernel/ck' THEN
    RAISE EXCEPTION 's92 (c) FAIL — computed under s92k''s law, stamped producedBy %', v_run->>(C||'producedBy'); END IF;
  IF v_run->>(C||'runOf') IS DISTINCT FROM 'urn:ckp:s92k/kernel/ck' THEN
    RAISE EXCEPTION 's92 (c) FAIL — runOf drifted to %', v_run->>(C||'runOf'); END IF;
  IF v_after IS DISTINCT FROM 's92o' THEN
    RAISE EXCEPTION 's92 (c) FAIL — score_tick did not give the caller''s ckp.project back (now %)', v_after; END IF;
  RAISE NOTICE 's92 (c) PASS — producedBy equals runOf''s kernel under a foreign session kernel, and the caller''s kernel is restored';
  DELETE FROM ckp.orbit_job WHERE kernel LIKE 's92%';
END $$;

\echo 's92 PASS — the tick seals under its own law; a dispatch leaves no kernel behind; a ghost''s read manufactures nothing'
