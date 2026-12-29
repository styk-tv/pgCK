-- s108_one_check_for_the_proofs.sql — THE LEDGER ENTRY AND ITS PROOFS ARE JUDGED TOGETHER (0.6.0).
--
-- Each record is judged by its kernel's rules, and then its ledger entry and every proof by the
-- law. A check of the law costs the same for one of them as for all, so there is one. When it
-- says no, they are judged one by one, and the refusal names the one that failed.
\set ON_ERROR_STOP 1
\set QUIET 1
SET track_functions TO 'all';

SELECT ckp.arrive('local-kay-s108_a', 'bot', 'local-kay', 's108', 'x/s108') \g /dev/null
CREATE FUNCTION pg_temp.checks() RETURNS bigint LANGUAGE sql AS
  $$ SELECT COALESCE(pg_stat_get_xact_function_calls('pgrdf.validate(bigint,bigint,text,boolean)'::regprocedure), 0) $$;
CREATE FUNCTION pg_temp.record(p_topic text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT ckp._dispatch_safe('decision.record', jsonb_build_object('topic', p_topic, 'decision', 'd', 'reason', 'r')) $$;
CREATE FUNCTION pg_temp.as_s108() RETURNS void LANGUAGE sql AS
  $$ SELECT set_config('ckp.requester', 'local-kay-s108_a', true), set_config('ckp.project', 's108', true); $$;

-- 1. Two checks for a record, and the rows it always had.
DO $$
DECLARE v_was bigint; v jsonb; v_id text;
BEGIN
  PERFORM pg_temp.as_s108();
  v_was := pg_temp.checks(); v := pg_temp.record('plain');
  IF v->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's108 FAIL (1): %', v; END IF;
  IF pg_temp.checks() - v_was <> 2 THEN RAISE EXCEPTION 's108 FAIL (1): a claim takes % checks instead of 2', pg_temp.checks() - v_was; END IF;
  RAISE NOTICE 's108 PASS (a claim takes two checks: the record, and its entry with the proof)';
  SELECT id INTO v_id FROM ckp.instances WHERE body->>'@id' = v->>'id' OR id = v->>'id';
  IF (SELECT array_agg(method ORDER BY id) FROM ckp.proof WHERE about = v_id) IS DISTINCT FROM ARRAY['hmac+sha256']
     OR (SELECT count(*) FROM ckp.ledger WHERE instance_id = v_id) <> 1 OR NOT ckp.verify(v_id) THEN
    RAISE EXCEPTION 's108 FAIL (1): entry, proof or signature of % is not what it was', v_id; END IF;
  RAISE NOTICE 's108 PASS (it has one entry and one proof, and verifies)';
END $$;

-- What follows gives each record two agreed checks and the two marks of who acted, five proofs.
BEGIN;
CREATE OR REPLACE FUNCTION ckp._run_proof_obligations(p_instance_id text, p_type text, p_body jsonb, p_project text)
 RETURNS jsonb LANGUAGE sql AS $$ SELECT '{"satisfied": ["one", "two"]}'::jsonb $$;
CREATE FUNCTION pg_temp.with_marks() RETURNS void LANGUAGE sql AS $$
  SELECT pg_temp.as_s108(), set_config('ckp.token_residue', repeat('ab', 32), true), set_config('ckp.grant_ref', 'urn:ckp:s108/grant/g', true); $$;

DO $$
DECLARE v_was bigint; v jsonb; v_id text; v_m text[];
BEGIN
  PERFORM pg_temp.with_marks();
  v_was := pg_temp.checks(); v := pg_temp.record('marked');
  IF v->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's108 FAIL (2): %', v; END IF;
  IF pg_temp.checks() - v_was <> 2 THEN RAISE EXCEPTION 's108 FAIL (2): five proofs take % checks instead of 2', pg_temp.checks() - v_was; END IF;
  RAISE NOTICE 's108 PASS (five proofs take no check more)';
  SELECT id INTO v_id FROM ckp.instances WHERE body->>'@id' = v->>'id' OR id = v->>'id';
  SELECT array_agg(method ORDER BY id) INTO v_m FROM ckp.proof WHERE about = v_id;
  IF v_m IS DISTINCT FROM ARRAY['hmac+sha256', 'obligation:one', 'obligation:two', 'token-residue', 'grant-ref:urn:ckp:s108/grant/g'] THEN
    RAISE EXCEPTION 's108 FAIL (2): proofs %', v_m; END IF;
  IF (SELECT digest FROM ckp.proof WHERE about = v_id AND method = 'token-residue') <> repeat('ab', 32)
     OR (SELECT count(DISTINCT digest) FROM ckp.proof WHERE about = v_id AND method <> 'token-residue') <> 1 THEN
    RAISE EXCEPTION 's108 FAIL (2): a proof carries the wrong digest'; END IF;
  RAISE NOTICE 's108 PASS (all five are written, in their order, each with its digest)';
END $$;

-- 3. The law refuses one of them: the refusal names it, and nothing of the record is written.
DO $$
DECLARE
  P text := '@prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> . @prefix sh: <http://www.w3.org/ns/shacl#> . ';
  v record; v_got jsonb; v_text text; v_n bigint := (SELECT count(*) FROM ckp.ledger); v_core bigint := (SELECT c.v::bigint FROM ckp.config c WHERE c.k = 'core_graph_id');
BEGIN
  FOR v IN SELECT * FROM (VALUES
      ('ckp:LedgerEntryShape sh:property [ sh:path ckp:sig ; sh:maxCount 0 ] .',                              'ledger entry fails ckp:LedgerEntryShape (core governance)'),
      ('ckp:ProofShape sh:property [ sh:path ckp:method ; sh:in ( "none" ) ] .',                              'proof fails ckp:ProofShape (core governance)'),
      ('ckp:ProofShape sh:property [ sh:path ckp:method ; sh:in ( "hmac+sha256" "obligation:one" ) ] .',      'obligation proof two fails ckp:ProofShape (core governance)'),
      ('ckp:ProofShape sh:property [ sh:path ckp:method ; sh:in ( "hmac+sha256" "obligation:one" "obligation:two" ) ] .', 'token-residue proof fails ckp:ProofShape (core governance)'),
      ('ckp:ProofShape sh:property [ sh:path ckp:method ; sh:in ( "hmac+sha256" "obligation:one" "obligation:two" "token-residue" ) ] .', 'grant-ref proof fails ckp:ProofShape (core governance)')
    ) t(rule, says) LOOP
    BEGIN
      PERFORM pg_temp.with_marks();
      PERFORM pgrdf.parse_turtle(P||v.rule, v_core);
      v_got := pg_temp.record('refused');
      IF EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#topic' = 'refused')
         OR (SELECT count(*) FROM ckp.ledger) <> v_n THEN RAISE EXCEPTION 'something of it was written'; END IF;
      RAISE EXCEPTION '%', v_got->>'error';   -- takes the changed law back too
    EXCEPTION WHEN OTHERS THEN v_text := SQLERRM; END;
    PERFORM pgrdf.shmem_reset();
    IF v_text IS DISTINCT FROM 'ckp.seal: '||v.says THEN RAISE EXCEPTION 's108 FAIL (3): "%" instead of "%"', v_text, v.says; END IF;
    RAISE NOTICE 's108 PASS (refused: %)', v.says;
  END LOOP;
END $$;
ROLLBACK;
SELECT pgrdf.shmem_reset() \g /dev/null
