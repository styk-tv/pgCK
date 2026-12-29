-- s26_ci_d4_vote_quorum.sql — CI-D-4 (SPEC.ROADMAP.v3.9.CHECKLIST index 9).
--
-- kernel.vote seals a ckp:Vote about a pending Proposal and reports how many voices agreed
-- against the Proposal's sealed requiresQuorum. Confirms: proposing is the first voice, the same
-- identity voting again stays one voice (1/2), a second one meets it (2/2) and the change takes
-- effect; an invalid vote value and a vote about an unknown proposal are both rejected (typed,
-- no seal).
--
-- Run (booted + kernel loaded by the smoke): psql … < s26_ci_d4_vote_quorum.sql

\set ON_ERROR_STOP 1
CALL ckp.bootstrap_kernel();
-- a kernel of its own, whose owner is the identity these tests act as
SELECT ckp.germinate_kernel('s26-test')->>'ok' AS kernel;
CREATE TEMP TABLE IF NOT EXISTS s26 (piri text);
TRUNCATE s26;

-- propose a change requiring 2 approvals. Uses add_class (a projectored op) —
-- #28 refuses projectorless ops at propose, and quorum-counting is independent
-- of which op carries requires_quorum.
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.propose_change',
    '{"op":"add_class","about":"urn:ckp:s26-test/kernel/ck","requires_quorum":2,"detail":{"class":"urn:ckp:s26-test/type/S26Quorum"}}'::jsonb);
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's26 FAIL: propose failed: %', res; END IF;
  INSERT INTO s26 VALUES (res->>'proposal_iri');
END $$;

-- (a) the proposer approves too → still one voice, quorum NOT met (1 of 2).
DO $$
DECLARE res jsonb; piri text := (SELECT piri FROM s26);
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.vote', jsonb_build_object('about', piri, 'value', 'approve'));
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's26 FAIL: first vote not ok: %', res; END IF;
  IF (res->>'approvals')::int <> 1 THEN RAISE EXCEPTION 's26 FAIL: approvals=% (want 1)', res->>'approvals'; END IF;
  IF (res->>'quorum_met')::boolean IS NOT FALSE THEN RAISE EXCEPTION 's26 FAIL: quorum met too early: %', res; END IF;
END $$;

-- (b) a second identity approves → quorum MET (2 of 2), and the change is in force.
DO $$
DECLARE res jsonb; piri text := (SELECT piri FROM s26);
BEGIN
  SET LOCAL ROLE ck_participant;
  -- 0.4.62 golden migration: approvals count DISTINCT accountable parties, so
  -- the second approval must come from a SECOND identity — one voter twice was
  -- two approvals under the old count, which was the defect, not the contract.
  PERFORM set_config('ckp.requester', 'svc:s26-voter-two', true);
  res := ckp.dispatch('kernel.vote', jsonb_build_object('about', piri, 'value', 'approve'));
  RESET ROLE;
  IF (res->>'approvals')::int <> 2 THEN RAISE EXCEPTION 's26 FAIL: approvals=% (want 2)', res->>'approvals'; END IF;
  IF (res->>'quorum_met')::boolean IS NOT TRUE THEN RAISE EXCEPTION 's26 FAIL: quorum not met at 2: %', res; END IF;
  IF res->>'state' IS DISTINCT FROM 'applied' THEN RAISE EXCEPTION 's26 FAIL: the voice that settled it did not put it in force: %', res; END IF;
  IF (res->>'verified') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's26 FAIL: vote not verified: %', res; END IF;
END $$;

-- (c) an invalid vote value is rejected (no seal).
DO $$
DECLARE res jsonb; piri text := (SELECT piri FROM s26);
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.vote', jsonb_build_object('about', piri, 'value', 'maybe'));
  RESET ROLE;
  IF res->>'error' <> 'invalid_vote_value' THEN RAISE EXCEPTION 's26 FAIL: bad vote value not rejected: %', res; END IF;
END $$;

-- (d) a vote about an unknown proposal is rejected.
DO $$
DECLARE res jsonb;
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.vote', '{"about":"ckp://Proposal#nope","value":"approve"}'::jsonb);
  RESET ROLE;
  IF res->>'error' <> 'unknown_proposal' THEN RAISE EXCEPTION 's26 FAIL: unknown proposal not rejected: %', res; END IF;
END $$;

\echo s26_ci_d4_vote_quorum: PASS
