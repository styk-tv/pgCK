-- s27_ci_d3_apply_cascade.sql — what a settled change does, and what kernel.apply is for.
--
-- A change that settles is sealed `applied`, advances the kernel epoch and keeps its proof chain.
-- kernel.apply decides nothing: below the quorum it is refused, on a change already in force it
-- answers so and moves nothing, and an id that is no proposal is refused.
--
-- Run (booted by the smoke): psql … < s27_ci_d3_apply_cascade.sql

\set ON_ERROR_STOP 1
CALL ckp.bootstrap_kernel();
-- a kernel of its own, whose owner is the identity these tests act as
SELECT ckp.germinate_kernel('s27-test')->>'ok' AS kernel;
CREATE TEMP TABLE IF NOT EXISTS s27 (piri text, piri2 text, e0 int, e1 int);
TRUNCATE s27;

-- (a) the owner's agent proposes: settled in the same call → applied + epoch advances + proof.
DO $$
DECLARE res jsonb; r2 jsonb; e int := COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = 's27-test'), 0);
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.propose_change', '{"op":"add_class","about":"urn:ckp:s27-test/kernel/ck","detail":{"class":"urn:ckp:s27-test/type/S27"}}'::jsonb);
  -- P2 asks for a second voice and has none yet
  r2 := ckp.dispatch('kernel.propose_change', '{"op":"add_property","about":"urn:ckp:s27-test/kernel/ck","requires_quorum":2,"detail":{"targetClass":"urn:ckp:s27-test/type/S27","path":"urn:ckp:s27-test/type/s27p"}}'::jsonb);
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' OR res->>'state' <> 'applied' THEN RAISE EXCEPTION 's27 FAIL: not in force after its proposal: %', res; END IF;
  IF (res->>'epoch')::int IS DISTINCT FROM e + 1 THEN RAISE EXCEPTION 's27 FAIL: epoch did not advance by one (%, %)', e, res->>'epoch'; END IF;
  IF (res->>'verified') IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's27 FAIL: applied proposal not verified: %', res; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM ckp.instances
    WHERE body->>'@id' = res->>'proposal_iri' AND body->>'https://conceptkernel.org/ontology/v3.11/core#proposalState' = 'applied'
  ) THEN RAISE EXCEPTION 's27 FAIL: proposal instance not sealed applied'; END IF;
  INSERT INTO s27 VALUES (res->>'proposal_iri', r2->>'proposal_iri', e, (res->>'epoch')::int);
END $$;

-- (b) applying a below-quorum Proposal is rejected (no change).
DO $$
DECLARE res jsonb; r s27 := (SELECT x FROM s27 x);
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.apply', jsonb_build_object('about', r.piri2));
  RESET ROLE;
  IF res->>'error' IS DISTINCT FROM 'quorum_not_met' THEN RAISE EXCEPTION 's27 FAIL: below-quorum apply not rejected: %', res; END IF;
  IF (SELECT epoch FROM ckp.kernel_epoch WHERE kernel = 's27-test') <> r.e1 THEN RAISE EXCEPTION 's27 FAIL: the refused apply moved the epoch'; END IF;
END $$;

-- (c) applying what is already in force says so, and does nothing again.
DO $$
DECLARE res jsonb; r s27 := (SELECT x FROM s27 x);
BEGIN
  SET LOCAL ROLE ck_participant;
  res := ckp.dispatch('kernel.apply', jsonb_build_object('about', r.piri));
  RESET ROLE;
  IF (res->>'ok') IS DISTINCT FROM 'true' OR res->>'already' IS DISTINCT FROM 'true' OR (res->>'epoch')::int <> r.e1 THEN
    RAISE EXCEPTION 's27 FAIL: re-apply: %', res; END IF;
  IF (SELECT epoch FROM ckp.kernel_epoch WHERE kernel = 's27-test') <> r.e1 THEN RAISE EXCEPTION 's27 FAIL: re-apply moved the epoch'; END IF;
END $$;

-- (d) an id that is no proposal, and (e) a proposal from an older release about a kernel that
-- was never created: both are refused by name, by vote and by apply.
DO $$
DECLARE res jsonb; C text := 'https://conceptkernel.org/ontology/v3.11/core#'; verb text;
BEGIN
  DELETE FROM ckp.instances WHERE id = 's27-orphan';
  INSERT INTO ckp.instances(id, body) VALUES ('s27-orphan', jsonb_build_object('type', C||'Proposal', '@id', 'ckp://Proposal#s27-orphan',
    C||'about', 'urn:ckp:s27-nobody/kernel/ck', C||'proposalState', 'pending', C||'proposalOp', 'add_class', C||'requiresQuorum', '1'));
  FOREACH verb IN ARRAY ARRAY['kernel.apply', 'kernel.vote'] LOOP
    res := ckp.dispatch(verb, '{"about":"ckp://Proposal#nope","value":"approve"}'::jsonb);
    IF res->>'error' IS DISTINCT FROM 'unknown_proposal' THEN RAISE EXCEPTION 's27 FAIL: % on an unknown proposal: %', verb, res; END IF;
    res := ckp.dispatch(verb, '{"about":"ckp://Proposal#s27-orphan","value":"approve"}'::jsonb);
    IF res->>'error' IS DISTINCT FROM 'unknown_kernel' THEN RAISE EXCEPTION 's27 FAIL: % on a kernel that does not exist: %', verb, res; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'type' = C||'Vote' AND body->>(C||'about') = 'ckp://Proposal#s27-orphan') THEN
    RAISE EXCEPTION 's27 FAIL: the refused vote was sealed'; END IF;
  DELETE FROM ckp.instances WHERE id = 's27-orphan';
END $$;

\echo s27_ci_d3_apply_cascade: PASS
