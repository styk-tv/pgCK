-- s93 — A KERNEL LABEL IS A TURTLE LITERAL, NOT A SQL LITERAL
--
-- 0.4.113. finding-1790274706957174000 (ck-dev, 2026-09-24): kernel.germinate
-- with the label "forge-alpha — germinated from ck-forge (the mkdir app's home)"
-- faulted with XX000 — load_turtle: "'s home)' is not a valid subject or graph
-- name" — and sealed nothing. Cause: germinate_kernel interpolated the label with
-- format('%L'), which is SQL-literal quoting (an apostrophe becomes ''), while
-- Turtle escapes one as \'. The doubled quote closed the literal early, exactly
-- at the column the parser named. Nothing else in the template was caller text;
-- the label was the one free-text field and the one unescaped one.
--
-- The fixture carries every character class the Turtle string grammar escapes:
-- an apostrophe, a double quote, a backslash, a newline, and a non-ASCII dash.
-- (a) FAILS on 0.4.112 with XX000. (b) is the round trip: the graph must hold the
-- bytes the caller sent, not an escaped rendering of them. (c) is the control.
\set ON_ERROR_STOP 1

DO $$
DECLARE
  r jsonb; v_lbl text;
  v_want text := E's93 — the mkdir app''s home ("quoted", back\\slash)\nsecond line';
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s93', true);

  -- (a) the label from the finding, and worse.
  r := ckp.germinate_kernel('s93k', v_want, 'personal');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's93 (a) FAIL — a label carrying an apostrophe faulted germination: %', r; END IF;
  RAISE NOTICE 's93 (a) PASS — a label with an apostrophe, a quote, a backslash and a newline germinates';

  -- (b) ROUND TRIP through the kernel GRAPH (the Turtle path — the seal is JSON
  -- and was never the problem).
  SELECT j->>'l' INTO v_lbl FROM pgrdf.sparql(
    'PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#> '
    'SELECT ?l WHERE { GRAPH <urn:ckp:s93k/kernel/ck> { <urn:ckp:s93k/kernel> rdfs:label ?l } }') j;
  IF v_lbl IS DISTINCT FROM v_want THEN
    RAISE EXCEPTION 's93 (b) FAIL — the kernel graph holds label % — the caller sent %', v_lbl, v_want; END IF;
  RAISE NOTICE 's93 (b) PASS — the graph holds the label byte-for-byte';

  -- (c) NEGATIVE CONTROL — a plain label is unaffected.
  r := ckp.germinate_kernel('s93plain', 's93 plain', 'personal');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's93 (c) FAIL — a plain label no longer germinates: %', r; END IF;
  SELECT j->>'l' INTO v_lbl FROM pgrdf.sparql(
    'PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#> '
    'SELECT ?l WHERE { GRAPH <urn:ckp:s93plain/kernel/ck> { <urn:ckp:s93plain/kernel> rdfs:label ?l } }') j;
  IF v_lbl IS DISTINCT FROM 's93 plain' THEN
    RAISE EXCEPTION 's93 (c) FAIL — plain label round-trips as %', v_lbl; END IF;
  RAISE NOTICE 's93 (c) PASS — the plain label round-trips unchanged';
END $$;

\echo 's93 PASS — a kernel label is a Turtle literal: every escapable character round-trips through the kernel graph'
