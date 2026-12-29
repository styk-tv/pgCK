-- s96 — THE UPGRADE PATH'S FLOOR COVERS FUNCTIONS, NOT ONLY TABLES AND PROCEDURES
--
-- 0.4.113. Measured while gating this release: after ALTER EXTENSION pgck UPDATE
-- TO '0.4.113', the three functions NEW in the version were owned by the role
-- that ran the upgrade, SECURITY INVOKER (one of them), and EXECUTE-able by
-- PUBLIC — so ck_participant could call them directly, past the one door. A fresh
-- install of the same version showed none of it: the completeness file's Ring-1
-- loop hardens every ckp function, while the upgrade path's closing pass,
-- ckp._enforce_internal_floor(), revoked PUBLIC from tables, sequences and
-- procedures and never from functions. Every migration since 0.4.1x has closed
-- with "the closing pass re-asserts owner + REVOKE-from-PUBLIC over everything in
-- ckp" — true for fresh installs, false for upgrades. The upgrade path and the
-- fresh install must mean the same thing.
--
-- (a) a function created the way an upgrade script creates one is brought onto
--     the floor by the closing pass: owner ck_substrate, SECURITY DEFINER, pinned
--     search_path, no PUBLIC / ck_participant EXECUTE. FAILS on 0.4.112.
-- (b) NEGATIVE CONTROL — the door stays open: ck_participant keeps EXECUTE on
--     every ckp.dispatch overload, and ck_substrate keeps EXECUTE on the probe.
\set ON_ERROR_STOP 1

CREATE OR REPLACE FUNCTION ckp._s96_probe() RETURNS int LANGUAGE sql AS $f$ SELECT 96 $f$;
CALL ckp._enforce_internal_floor();

DO $$
DECLARE r record;
BEGIN
  SELECT pg_get_userbyid(p.proowner) AS owner, p.prosecdef AS secdef, p.proconfig AS cfg,
         has_function_privilege('public', p.oid, 'execute') AS pub,
         has_function_privilege('ck_participant', p.oid, 'execute') AS part,
         has_function_privilege('ck_substrate', p.oid, 'execute') AS subst
    INTO r
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'ckp' AND p.proname = '_s96_probe';
  IF r.pub OR r.part THEN
    RAISE EXCEPTION 's96 (a) FAIL — after the closing floor pass a new ckp function is EXECUTE-able by PUBLIC=% / ck_participant=%: the door is bypassable on the upgrade path', r.pub, r.part; END IF;
  IF r.owner IS DISTINCT FROM 'ck_substrate' OR r.secdef IS NOT TRUE
     OR NOT (r.cfg @> ARRAY['search_path=ckp, public, pg_temp']) THEN
    RAISE EXCEPTION 's96 (a) FAIL — a new ckp function is off Ring-1: owner %, secdef %, config %', r.owner, r.secdef, r.cfg; END IF;
  RAISE NOTICE 's96 (a) PASS — the closing pass puts a new function on the floor: ck_substrate, definer, pinned, no PUBLIC or participant EXECUTE';

  IF NOT r.subst THEN
    RAISE EXCEPTION 's96 (b) FAIL — ck_substrate lost EXECUTE on the probe'; END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
              WHERE n.nspname = 'ckp' AND p.proname = 'dispatch' AND p.prokind = 'f'
                AND NOT has_function_privilege('ck_participant', p.oid, 'execute')) THEN
    RAISE EXCEPTION 's96 (b) FAIL — the floor pass closed the door: ck_participant lost EXECUTE on a ckp.dispatch overload'; END IF;
  RAISE NOTICE 's96 (b) PASS — the door stays open: ck_participant keeps EXECUTE on every ckp.dispatch overload';
END $$;

DROP FUNCTION ckp._s96_probe();

\echo 's96 PASS — the upgrade path''s closing floor pass hardens functions exactly as a fresh install does'
