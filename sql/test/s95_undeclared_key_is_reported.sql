-- s95 — AN UNDECLARED KEY IS REPORTED, ON THE DRY-RUN AND AT THE ACT
--
-- 0.4.113. finding-1790275356381905000 (ck-dev, 2026-09-24): instance.validate
-- of a core#Run carrying `title` — a key core#Run's seven declared properties do
-- not include — answered conforms:true with data_triples 14 vs 13 and no warning,
-- so a caller could believe a parameter travelled when the gate never judged it.
-- The other half, unmeasured there, measured here: instance.create MINTS the same
-- key under the type's namespace, silently. Parity held — both were silent.
--
-- B4: REPORT, never gate. An undeclared key now rides the `warnings` band on both
-- verbs as {code: undeclared_key, key, mintedAs}; `conforms` is unchanged (the
-- SHAPE did not refuse it, and validate must predict seal, which seals it).
-- Refusing at create is a separate governed decision, not taken here.
--
-- (a) validate reports; (b) create reports the same; (c) NEGATIVE CONTROL — a body
-- of only declared keys carries no such warning on either verb.
\set ON_ERROR_STOP 1

DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r jsonb; v_body jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s95', true);
  r := ckp.germinate_kernel('s95k', 's95', 'personal');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's95 FIXTURE FAIL — germination refused: %', r; END IF;
  PERFORM set_config('ckp.project', 's95k', true);

  v_body := jsonb_build_object('type', C||'Run',
    'runOf', 'urn:ckp:s95k/kernel/ck', 'realizes', 'urn:ckp:s95k/organ/tool',
    'startedAt', '2026-09-24T18:00:00Z', 'runState', 'completed');

  -- (a) THE DRY-RUN SAYS SO.
  r := ckp.dispatch('instance.validate', v_body || jsonb_build_object('title', 'proj/final'));
  IF (r->>'ok')::boolean IS NOT TRUE OR (r->>'conforms')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's95 (a) FIXTURE FAIL — the Run body itself must conform: %', r; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(r->'warnings', '[]'::jsonb)) w
                  WHERE w->>'code' = 'undeclared_key' AND w->>'key' = 'title'
                    AND w->>'mintedAs' = C||'title') THEN
    RAISE EXCEPTION 's95 (a) FAIL — validate said conforms and nothing about `title`, which core#Run does not declare: %', r; END IF;
  RAISE NOTICE 's95 (a) PASS — the dry-run reports the undeclared key and where it would be minted';

  -- (b) THE ACT SAYS THE SAME.
  r := ckp.dispatch('instance.create', v_body || jsonb_build_object('title', 'proj/final'));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's95 (b) FIXTURE FAIL — the seal refused: %', r; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(r->'warnings', '[]'::jsonb)) w
                  WHERE w->>'code' = 'undeclared_key' AND w->>'key' = 'title'
                    AND w->>'mintedAs' = C||'title') THEN
    RAISE EXCEPTION 's95 (b) FAIL — create minted `title` under % and said nothing: %', C, r; END IF;
  IF NOT EXISTS (SELECT 1 FROM ckp.instances i WHERE i.id = r->>'id' AND i.body ? (C||'title')) THEN
    RAISE EXCEPTION 's95 (b) FAIL — the warning names a mint that did not happen'; END IF;
  RAISE NOTICE 's95 (b) PASS — the seal stands (B4) and the reply reports the mint';

  -- (c) NEGATIVE CONTROL — declared keys only: no undeclared_key on either verb.
  r := ckp.dispatch('instance.validate', v_body);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(r->'warnings', '[]'::jsonb)) w WHERE w->>'code' = 'undeclared_key') THEN
    RAISE EXCEPTION 's95 (c) FAIL — validate warned about a declared key: %', r->'warnings'; END IF;
  r := ckp.dispatch('instance.create', v_body);
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's95 (c) FIXTURE FAIL — the clean seal refused: %', r; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(COALESCE(r->'warnings', '[]'::jsonb)) w WHERE w->>'code' = 'undeclared_key') THEN
    RAISE EXCEPTION 's95 (c) FAIL — create warned about a declared key: %', r->'warnings'; END IF;
  RAISE NOTICE 's95 (c) PASS — a body of declared keys carries no undeclared_key warning';
END $$;

\echo 's95 PASS — an undeclared key is reported on the dry-run and at the act; declared keys are not'
