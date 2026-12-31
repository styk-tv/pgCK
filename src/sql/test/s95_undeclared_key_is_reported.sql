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

-- (d) 0.6.5 — WHO ASKS FOR IT IS REFUSED, and nothing is written. In the record or beside its body.
BEGIN;
DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r jsonb; v_body jsonb; v_with jsonb; v_n bigint; v_l bigint;
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s95', true), set_config('ckp.project', 's95k', true);
  v_body := jsonb_build_object('type', C||'Run', 'runOf', 'urn:ckp:s95k/kernel/ck', 'realizes', 'urn:ckp:s95k/organ/tool',
    'startedAt', '2026-09-24T18:00:00Z', 'runState', 'completed');
  SELECT count(*) INTO v_n FROM ckp.instances; SELECT count(*) INTO v_l FROM ckp.ledger;
  FOREACH v_with IN ARRAY ARRAY[
      v_body || jsonb_build_object('title', 'x', C||'colour', 'red', '@onlyDeclared', true),
      jsonb_build_object('body', v_body || jsonb_build_object('title', 'x', C||'colour', 'red'), '@onlyDeclared', true)] LOOP
    r := ckp.dispatch('instance.create', v_with);
    IF r->>'error' IS DISTINCT FROM 'undeclared_key' OR r->>'sqlstate' IS DISTINCT FROM '42704' OR r->>'refused' IS DISTINCT FROM 'true'
       OR NOT (r->'keys' @> to_jsonb(ARRAY['title', C||'colour']) AND jsonb_array_length(r->'keys') = 2)
       OR NOT r->'declared' ? 'runState' OR r->>'hint' NOT LIKE '%title%runState%' THEN RAISE EXCEPTION 's95 (d) FAIL — %', r; END IF;
  END LOOP;
  IF (SELECT count(*) FROM ckp.instances) <> v_n OR (SELECT count(*) FROM ckp.ledger) <> v_l THEN RAISE EXCEPTION 's95 (d) FAIL — something was written'; END IF;
  RAISE NOTICE 's95 (d) PASS — with @onlyDeclared both fields are named, and nothing is written';

  -- (e) The word itself is no field: a record of declared ones is taken, and it does not say it.
  r := ckp.dispatch('instance.create', v_body || '{"@onlyDeclared": true}');
  IF r->>'ok' IS DISTINCT FROM 'true' OR r ? 'warnings' OR EXISTS (SELECT 1 FROM ckp.instances i, jsonb_object_keys(i.body) k WHERE i.id = r->>'id' AND k LIKE '%onlyDeclared%') THEN
    RAISE EXCEPTION 's95 (e) FAIL — %', r; END IF;
  r := ckp.dispatch('instance.validate', v_body || '{"title": "x", "@onlyDeclared": true}');
  IF r->>'conforms' IS DISTINCT FROM 'true' OR (SELECT jsonb_agg(w->'key') FROM jsonb_array_elements(r->'warnings') w) IS DISTINCT FROM '["title"]' THEN RAISE EXCEPTION 's95 (e) FAIL — looking: %', r; END IF;
  -- only true is a yes
  r := ckp.dispatch('instance.create', v_body || '{"title": "x", "@onlyDeclared": false}');
  IF r->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's95 (e) FAIL — false: %', r; END IF;
  r := ckp.dispatch('authority.mine', '{}');
  IF r->'accepts'->'instance.create' IS DISTINCT FROM '["@onlyDeclared"]' THEN RAISE EXCEPTION 's95 (e) FAIL — a client is not told: %', r->'accepts'; END IF;
  RAISE NOTICE 's95 (e) PASS — the word is no field, and authority.mine says that it is understood';
END $$;

-- (f) 0.6.5 — A RECORD CAN HAVE A NAME. The door reads rdfs:label of any record, so that is no invented field. A type
-- that is closed refuses it by its shape, and a word that only looks like it is refused as before.
SELECT pgrdf.parse_turtle('@prefix sh: <http://www.w3.org/ns/shacl#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> . @prefix : <urn:s95/> .
  :Open a owl:Class . :O a sh:NodeShape ; sh:targetClass :Open ; sh:property [ sh:path :size ; sh:maxCount 1 ] .
  :Shut a owl:Class . :S a sh:NodeShape ; sh:targetClass :Shut ; sh:closed true ; sh:ignoredProperties ( rdf:type ) ; sh:property [ sh:path :size ; sh:maxCount 1 ] .',
  pgrdf.add_graph('urn:ckp:s95k/kernel/ck')) \g /dev/null
DO $$
DECLARE
  L text := 'http://www.w3.org/2000/01/rdf-schema#label'; r jsonb; v jsonb; v_strict jsonb;
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s95', true), set_config('ckp.project', 's95k', true);
  FOREACH v_strict IN ARRAY ARRAY['{}', '{"@onlyDeclared": true}']::jsonb[] LOOP
    v := ckp.dispatch('instance.validate', jsonb_build_object('type', 'urn:s95/Open', 'size', '3', L, 'Mug'));
    r := ckp.dispatch('instance.create', jsonb_build_object('type', 'urn:s95/Open', 'size', '3', L, 'Mug') || v_strict);
    IF r->>'ok' IS DISTINCT FROM 'true' OR r ? 'warnings' OR v->'warnings' <> '[]' OR (SELECT i.body->>L FROM ckp.instances i WHERE i.id = r->>'id') IS DISTINCT FROM 'Mug' THEN
      RAISE EXCEPTION 's95 (f) FAIL — a name with %: % / %', v_strict, r, v->'warnings'; END IF;
  END LOOP;
  r := ckp.dispatch('instance.update', jsonb_build_object('id', r->>'id', 'patch', jsonb_build_object(L, 'Cup')));
  IF r->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's95 (f) FAIL — a name cannot be corrected: %', r; END IF;
  r := ckp.dispatch('instance.create', jsonb_build_object('type', 'urn:s95/Open', L||'s', 'Mug', '@onlyDeclared', true));
  IF r->>'error' IS DISTINCT FROM 'undeclared_key' THEN RAISE EXCEPTION 's95 (f) FAIL — a word that looks like it: %', r; END IF;
  r := ckp.dispatch('instance.create', jsonb_build_object('type', 'urn:s95/Shut', L, 'Mug', '@onlyDeclared', true));
  IF r->>'ok' IS DISTINCT FROM 'false' OR r::text NOT LIKE '%Closed%' THEN RAISE EXCEPTION 's95 (f) FAIL — a closed type: %', r; END IF;
  RAISE NOTICE 's95 (f) PASS — a record can have a name, and a closed type still says no';
END $$;
ROLLBACK;

\echo 's95 PASS — an undeclared key is reported on the dry-run and at the act; declared keys are not'
