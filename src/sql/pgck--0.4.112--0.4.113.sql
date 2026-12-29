-- pgck 0.4.112 -> 0.4.113
--
-- FIVE FINDINGS FROM ONE EVENING ON pgck.localhost (2026-09-24), each gated by a
-- test that fails on 0.4.112:
--
--   s92  finding-1790252500067489000 — the orbit tick sealed Runs under whichever
--        kernel the bgworker last dispatched for: _dispatch_route set ckp.project
--        SESSION-wide, the tick ran later in the same backend, and ckp.seal's M2
--        stamp read the leftover. A read by a merely-rostered seat primed the next
--        tick to write into that seat's graph (the `ghosts`). The route now sets it
--        transaction-local; score_tick pins the kernel it computes for.
--   s93  finding-1790274706957174000 — germinate wrote the label into Turtle with
--        SQL quoting (%L); an apostrophe faulted it XX000. ckp._ttl_string (NEW).
--   s94  finding-1790274701975363000 — a delegated verb could be described and
--        never routed. add_affordance {verb, delegate:true} now projects the route
--        and seals its declaration in one apply (ckp.register_delegate_affordance,
--        NEW); dispatch of it seals the request as a spawned Run created by the
--        calling seat, answers verb_delegated 0A000, and carries one frame on
--        event.kernel.<k>.<verb> (ckp._carry_delegated, NEW).
--   s95  finding-1790275356381905000 — validate and create minted undeclared keys
--        silently; both now report {code: undeclared_key, key, mintedAs} (B4).
--
--   s96  found by THIS release's own upgrade gate — the closing floor pass,
--        ckp._enforce_internal_floor(), never hardened FUNCTIONS: a function new in
--        an upgrade kept PUBLIC EXECUTE (callable by ck_participant past the door),
--        its upgrader as owner, and possibly SECURITY INVOKER. Fresh installs were
--        right (the completeness file's Ring-1 loop); upgrades were not. The pass
--        now hardens every off-floor ckp function and re-pins the door.
--
-- NOT HERE: finding-1790275058888880000 (module.place) needs an operator scope the
-- door does not have; it is a SECURITY-spec item first.
--
-- Generated from sql/pgck-baseline.sql by scripts/gen-upgrade-from-baseline.sh —
-- the two delivery routes are the same bytes by construction.

-- Refusal registry, data half: the codes the new sites return, registered in the
-- same act, and the delegate marker's teaching corrected (it described a carry
-- that did not exist).
INSERT INTO ckp.refusal_registry (code, sqlstate, teaches) VALUES
  ('verb_delegated',             '0A000', 'delegate marker, not a gate refusal: 0A000 = not served at THIS tier. The door SEALS the request (a spawned core#Run created by the calling seat, the reply''s run) and CARRIES the call: one frame on event.kernel.<k>.<verb> (the reply''s carriedOn) with {verb, payload, requester, kernel, req, affordance, run, at}, X-User-ID = the calling seat; the tool answers by sealing a completed core#Run whose realizes cites the routed Affordance @id'),
  ('delegate_carries_no_query',  '22023', 'add_affordance with delegate:true projects a ROUTE, not a query: the tool tier computes and the substrate holds no body for it. Send {verb, delegate:true} (inTopic/outTopic optional), or a query WITHOUT delegate'),
  ('unattributed_call',          '42501', 'a delegated verb has effects in the tool tier and travels under the CALLING seat''s identity; no verified identity, no carry — the door derives it from the connection, direct SQL sets ckp.requester'),
  ('affordance_undeclared',      '42704', 'the verb routes (registry row) but no ckp:Affordance declares it, so there is no sealed authority for the carrier frame to reference — the #56 gap; ckp.declare_routed_affordances() closes it for germinated kernels')
ON CONFLICT (code) DO UPDATE SET sqlstate = EXCLUDED.sqlstate, teaches = EXCLUDED.teaches;
UPDATE ckp.refusal_registry SET plane = 'declared'   WHERE code IN ('delegate_carries_no_query','affordance_undeclared');
UPDATE ckp.refusal_registry SET plane = 'procedural' WHERE code = 'unattributed_call';

CREATE OR REPLACE PROCEDURE ckp._enforce_internal_floor()
 LANGUAGE plpgsql
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $procedure$
BEGIN
  -- Single idempotent statement set: applies to EVERY table/sequence currently in
  -- schema ckp (config + dictionary now; instances/ledger/proof/outbox after
  -- bootstrap; plans after CI-C-4). No PUBLIC; ck_substrate is the operating role.
  REVOKE ALL ON ALL TABLES    IN SCHEMA ckp FROM PUBLIC;
  REVOKE ALL ON ALL SEQUENCES IN SCHEMA ckp FROM PUBLIC;
  GRANT  ALL ON ALL TABLES    IN SCHEMA ckp TO ck_substrate;
  GRANT  ALL ON ALL SEQUENCES IN SCHEMA ckp TO ck_substrate;
  -- Schema USAGE for the operating roles (measured missing from zero,
  -- 2026-08-08): the ring-1 definer set runs as ck_substrate and resolves
  -- ckp.* by name, and the outbox drain connects as ck_drainer — without
  -- USAGE both die on a FRESH install ('permission denied for schema ckp')
  -- while every long-lived bench works, because its grants predate the
  -- completeness file. The completeness pass grants ckp USAGE to
  -- ck_participant only; these two were only ever granted by hand.
  GRANT  USAGE ON SCHEMA ckp TO ck_substrate;
  GRANT  USAGE ON SCHEMA ckp TO ck_drainer;
  -- PROCEDURES (measured 2026-08-10, B2): 'ALL FUNCTIONS' does not cover
  -- procedures, so boot/import_module/load_kernel/bootstrap_kernel kept
  -- default PUBLIC EXECUTE on every route — mitigated only accidentally by
  -- their pg_read_file superuser gate. Revoke PUBLIC (explicit role grants
  -- survive a PUBLIC revoke untouched); ck_substrate keeps EXECUTE.
  REVOKE ALL ON ALL PROCEDURES IN SCHEMA ckp FROM PUBLIC;
  REVOKE ALL ON ALL PROCEDURES IN SCHEMA ckp FROM ck_participant;
  GRANT  EXECUTE ON ALL PROCEDURES IN SCHEMA ckp TO ck_substrate;

  -- 0.4.113 — FUNCTIONS TOO (s96). Every migration closes by calling this pass
  -- and saying it "re-asserts owner + REVOKE-from-PUBLIC over everything in
  -- ckp". For FUNCTIONS it did neither: only the fresh-install completeness
  -- file's Ring-1 loop hardens them. So a function NEW in an upgrade arrived
  -- owned by whoever ran ALTER EXTENSION, possibly SECURITY INVOKER, with
  -- PostgreSQL's default PUBLIC EXECUTE — callable by ck_participant past the
  -- one door. Measured on the 0.4.113 upgrade gate (three functions open) and
  -- NOT on the fresh install of the same version. This mirrors the completeness
  -- file's §3/§4 for functions, touching only what is OFF the floor, so on an
  -- already-hardened install (and at runtime, from bootstrap_kernel) the loop
  -- finds nothing and needs no privilege it does not already have.
  DECLARE p record;
  BEGIN
    FOR p IN
      SELECT pr.oid FROM pg_proc pr JOIN pg_namespace n ON n.oid = pr.pronamespace
       WHERE n.nspname = 'ckp' AND pr.prokind = 'f'
         AND (pg_get_userbyid(pr.proowner) <> 'ck_substrate'
              OR NOT pr.prosecdef
              OR NOT COALESCE(pr.proconfig @> ARRAY['search_path=ckp, public, pg_temp'], false))
    LOOP
      EXECUTE format('ALTER FUNCTION %s OWNER TO ck_substrate', p.oid::regprocedure);
      EXECUTE format('ALTER FUNCTION %s SECURITY DEFINER SET search_path = ckp, public, pg_temp', p.oid::regprocedure);
    END LOOP;
    IF EXISTS (SELECT 1 FROM pg_proc pr JOIN pg_namespace n ON n.oid = pr.pronamespace
                WHERE n.nspname = 'ckp' AND pr.prokind = 'f'
                  AND (has_function_privilege('public', pr.oid, 'execute')
                       OR (pr.proname <> 'dispatch' AND has_function_privilege('ck_participant', pr.oid, 'execute')))) THEN
      REVOKE ALL ON ALL FUNCTIONS IN SCHEMA ckp FROM PUBLIC;
      REVOKE ALL ON ALL FUNCTIONS IN SCHEMA ckp FROM ck_participant;
      GRANT  EXECUTE ON ALL FUNCTIONS IN SCHEMA ckp TO ck_substrate;
      -- the door, re-pinned exactly: every ckp.dispatch overload, nothing else.
      FOR p IN
        SELECT pr.oid FROM pg_proc pr JOIN pg_namespace n ON n.oid = pr.pronamespace
         WHERE n.nspname = 'ckp' AND pr.proname = 'dispatch' AND pr.prokind = 'f'
      LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO ck_participant', p.oid::regprocedure);
      END LOOP;
    END IF;
  END;
END;
$procedure$
;

-- 0.4.113 — A TURTLE STRING LITERAL, NOT A SQL ONE (finding-1790274706957174000).
-- germinate_kernel interpolated the caller's label with format('%L'): SQL-literal
-- quoting, which doubles an apostrophe ('') and switches to E'…' when a backslash
-- is present. Turtle escapes an apostrophe as \' inside a single-quoted literal
-- and knows no E-prefix, so "the mkdir app's home" closed the literal at the
-- apostrophe and the parser refused the rest — XX000, nothing sealed, and the
-- same label without the apostrophe went through. The label was the one
-- free-text field in the template and the one unescaped one. This is the same
-- escaping _body_to_ttl already applies to every JSON string it serialises;
-- it lives in one place now so the next template cannot pick the wrong quoting.
CREATE OR REPLACE FUNCTION ckp._ttl_string(p_text text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE STRICT
AS $function$
  SELECT '"' || replace(replace(replace(replace(replace(p_text,
           '\', '\\'), '"', '\"'), chr(10), '\n'), chr(13), '\r'), chr(9), '\t') || '"';
$function$;

CREATE OR REPLACE FUNCTION ckp.germinate_kernel(p_project text, p_label text DEFAULT NULL,
                                                -- 0.4.81: DEFAULT NULL, not
                                                -- 'personal'. NULL is the ABSENCE
                                                -- itself; ProjectShape then refuses
                                                -- on minCount/sh:in and names the
                                                -- clause, instead of the substrate
                                                -- choosing a kind nobody asked for.
                                                p_kind text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_law_epoch boolean;
  v_sub   text := NULLIF(current_setting('ckp.requester', true), '');
  v_owner text;
  v_label text := COALESCE(p_label, p_project);
  v_iri   text := format('urn:ckp:%s/kernel/ck', p_project);
  v_g     int;
  v_ttl   text;
  v_base  text := format('urn:ckp:%s', p_project);
  v_kid   text := format('urn:ckp:%s/kernel', p_project);
  v_pid   text := format('urn:ckp:project:%s', p_project);
  v_prior text;
  v_seeded boolean;
BEGIN
  IF p_project IS NULL OR btrim(p_project) = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'project required', 'sqlstate', '22004');
  END IF;
  -- The transport segment is one NATS token. A dotted name can never be granted
  -- (configured_kernels drops it), so germinating one would build a kernel nobody
  -- can ever reach. Refuse at the door with the slug it should use.
  -- p_project is ONE transport segment, not an IRI. The metacharacter test alone
  -- let ':' and '/' through, so a caller passing the project URN
  -- ('urn:ckp:project:ck-lib-js') germinated a graph named
  -- <urn:ckp:urn:ckp:project:ck-lib-js/kernel/ck> -- structurally valid, and
  -- reachable by nobody. Measured on the bench: 22 asserted triples in exactly
  -- that graph. Require a bare segment; the metacharacter case keeps its own
  -- message because the slug is actionable there.
  IF p_project ~ '[.*> \t\r\n]' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '22023', 'error', format('kernel id %L carries a NATS subject metacharacter, so it can never be granted. Use %L.',
                      p_project, ckp._slug(p_project)));
  END IF;
  IF p_project !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '22023', 'error', format('kernel id %L is not canonical. A project name is lowercase, dashes optional, one transport segment -- use %L.',
                      p_project, ckp._slug(regexp_replace(p_project, '^.*[:/]', ''))));
  END IF;
  -- IDENTITY IS SERVER-DERIVED. No verified connection, no owner, no germination —
  -- fail closed rather than mint an unowned project or invent an owner.
  IF v_sub IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '42501', 'error', 'germination requires a verified identity: ckp.ownedBy is stamped from the connection, never supplied. Anonymous callers cannot own a project.');
  END IF;
  v_owner := 'urn:ckp:participant:' || ckp._slug(v_sub);

  -- 0.4.89 (F-TAKEOVER, finding-1788052032938005000): germination CLEARS the kernel
  -- graph and re-stamps ownedBy, and until now nothing refused a SECOND germination
  -- of a project someone else owns. Every verified identity holds publish on every
  -- ROSTERED segment (auth_callout::permissions_for mints input.kernel.<k>.id.<own
  -- sub>.action.> per roster entry, measured), so any bot on a shared door could
  -- wipe a live kernel's graph and stamp itself as its owner. The act was always
  -- ATTRIBUTED — the four stamps never lie — but attribution is a record, not a
  -- refusal, and a destructive act must be refused. It also blocked the bootstrap
  -- cure for finding-1788051883233705000: a self-grant on your own segment is only
  -- safe once re-germination is gated, or the hazard goes from bounded to open.
  --
  -- Ownership lives on the sealed ckp:Project (ckp:ownedBy); existence is the sealed
  -- ckp:Kernel. FAIL CLOSED on the destructive path: an existing kernel whose owner
  -- this ledger cannot name refuses too, rather than being clearable by anyone.
  SELECT i.body->>'https://conceptkernel.org/ontology/v3.11/core#ownedBy' INTO v_prior
    FROM ckp.instances i
   WHERE i.body->>'@id' = v_pid
     AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Project'
   ORDER BY i.ts_created DESC LIMIT 1;
  SELECT EXISTS(SELECT 1 FROM ckp.instances i
                 WHERE i.body->>'@id' = v_kid
                   AND i.body->>'type' = 'https://conceptkernel.org/ontology/v3.11/core#Kernel')
    INTO v_seeded;
  IF v_seeded AND COALESCE(v_prior, '') IS DISTINCT FROM v_owner THEN
    RETURN jsonb_build_object('ok', false, 'refused', true,
      'sqlstate', '42501',
      'error', format('kernel %L is already germinated and owned by %s. Germination CLEARS the kernel graph, so re-germinating a kernel you do not own is refused -- ask its owner, or germinate a name you own.',
                      p_project, COALESCE(v_prior, 'an owner this ledger cannot name')));
  END IF;

  -- 1. the structure — Kernel + three organs, counted dependencies, gated authorities.
  -- 0.4.104 (C-13): the epoch stamp follows the LOADED law — ckp:epoch where the
  -- loaded KernelShape still forces it (an upgraded door whose core predates the
  -- rename), germinatedAtEpoch where the revised law is loaded. Emitting against
  -- the other door's law is a MinCount refusal — the 0.4.88 G-1 defect class.
  v_law_epoch := ckp._law_forces_kernel_epoch();
  v_g := pgrdf.add_graph(v_iri);
  PERFORM pgrdf.clear_graph(v_g);
  v_ttl := format($ttl$
@prefix ckp:  <https://conceptkernel.org/ontology/v3.11/core#> .
@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
<%1$s/kernel> a ckp:Kernel ; rdfs:label %2$s ; %4$s 0 ;
  ckp:inProject <%3$s> ;
  ckp:hasOrgan <%1$s/organ/ck> , <%1$s/organ/tool> , <%1$s/organ/data> .
<%1$s/organ/ck>   a ckp:Organ , ckp:CK   ; ckp:organKind "ck"   ; ckp:writeAuthority "governed-only" .
<%1$s/organ/tool> a ckp:Organ , ckp:TOOL ; ckp:organKind "tool" ; ckp:writeAuthority "readonly-on-ontology" ;
  ckp:dependsOn <%1$s/organ/ck> .
<%1$s/organ/data> a ckp:Organ , ckp:DATA ; ckp:organKind "data" ; ckp:writeAuthority "readwrite" ;
  ckp:dependsOn <%1$s/organ/ck> , <%1$s/organ/tool> .
$ttl$, v_base, ckp._ttl_string(v_label), v_pid,
    CASE WHEN v_law_epoch THEN 'ckp:epoch' ELSE 'ckp:germinatedAtEpoch' END);
  PERFORM pgrdf.parse_turtle(v_ttl, v_g, v_iri || '#');
  PERFORM pgrdf.materialize(v_g);
  GRANT ALL ON ALL TABLES    IN SCHEMA pgrdf TO ck_substrate;
  GRANT ALL ON ALL SEQUENCES IN SCHEMA pgrdf TO ck_substrate;

  -- 0.4.90 (§2): seed the epoch ledger at germination so the row EXISTS from the
  -- kernel's first moment. Both planes then read a real 0 rather than each
  -- rendering an absent row by its own convention.
  INSERT INTO ckp.kernel_epoch(kernel, epoch) VALUES (p_project, 0)
    ON CONFLICT (kernel) DO NOTHING;

  -- 2. the Project — ownedBy STAMPED, never supplied. This is the triple a client
  --    cannot write and the reason germination is a governed verb at all.
  PERFORM ckp.seal(v_pid, jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Project',
    '@id',  v_pid,
    'http://www.w3.org/2000/01/rdf-schema#label', v_label,
    'https://conceptkernel.org/ontology/v3.11/core#projectKind', p_kind,
    'https://conceptkernel.org/ontology/v3.11/core#ownedBy', v_owner));

  -- 3. the Kernel as a SEALED, ATTRIBUTED fact — so the kernel exists in the ledger
  --    and not only as quads a stranger could have written.
  PERFORM ckp.seal(v_kid, jsonb_build_object(
    'type', 'https://conceptkernel.org/ontology/v3.11/core#Kernel',
    '@id',  v_kid,
    'http://www.w3.org/2000/01/rdf-schema#label', v_label,
    CASE WHEN v_law_epoch THEN 'https://conceptkernel.org/ontology/v3.11/core#epoch'
         ELSE 'https://conceptkernel.org/ontology/v3.11/core#germinatedAtEpoch' END, 0,
    'https://conceptkernel.org/ontology/v3.11/core#inProject', v_pid,
    -- 0.4.88 (G-1): the wire form is the SUBSTRATE's, derived from the id the caller
    -- already named and this function already validated at the canonical guard above.
    -- KernelShape gained transportSegment with minCount 1 in root 97f97cb2…; this
    -- emitter did not move with it, so germination refused itself on every door
    -- carrying that root — MinCountConstraintComponent, value null, fleet-wide.
    -- Not caller-supplied ON PURPOSE: a payload-supplied segment is one more place
    -- two names could disagree, and the caller has already said which project it means.
    'https://conceptkernel.org/ontology/v3.11/core#transportSegment', p_project,
    'https://conceptkernel.org/ontology/v3.11/core#hasOrgan',
      -- The organs live at <base>/organ/*, NOT <base>/kernel/organ/*. Both the
      -- graph above and pgCK's own kernel use the former; deriving these from
      -- v_kid (which already ends in /kernel) sealed a Kernel whose hasOrgan
      -- pointed at three resources that do not exist. KernelShape only counts
      -- them and checks nodeKind, so the gate passed and the drift was silent.
      jsonb_build_array(v_base||'/organ/ck', v_base||'/organ/tool', v_base||'/organ/data')));

  RETURN jsonb_build_object('ok', true, 'kernel', v_kid, 'graph', v_iri,
                            'project', v_pid, 'ownedBy', v_owner, 'organs', 3);
END;
$function$;

-- 0.4.113 — THE DELEGATE SEAM CARRIES THE CALL (finding-1790274701975363000).
-- A verb whose registry row says delegate=true is served by the TOOL TIER, and
-- the tool tier is a client seat: it hears event.kernel.<k>.> and result.kernel.
-- <k>.> (auth_callout::permissions_for) and publishes only on its own
-- input.kernel.<k>.id.<sub>.action.>. So the call goes out on
-- event.kernel.<k>.<verb> — no .sealed suffix; sealed facts stay on
-- event.kernel.<k>.<Type>.sealed — with the agreed line: {verb, payload,
-- requester, kernel, req, affordance, at}, X-User-ID = the CALLING seat, never
-- the serving kernel's (a serve refuses its own acts). The tool answers by
-- sealing a completed ckp:Run whose realizes cites `affordance` — the publish
-- grant it already holds — and the caller joins on realizes. Agreed with the
-- harness kernel (ckh) and the reviewing seat, 2026-09-24.
--
-- THE REQUEST IS A FACT, NOT ONLY A FRAME. A frame is deleted from the outbox
-- the moment it drains, so a call with effects in the tool tier would leave no
-- sealed record of who ASKED — the serving kernel's completed Run records who
-- DID it. The carrier therefore seals a spawned ckp:Run first: createdBy the
-- calling seat (M1, server-derived), producedBy the serving kernel's law (M2),
-- realizes the routed Affordance, runOf the serving kernel. The frame names it
-- under `run` (additive to the agreed keys) and its outbox row references THAT
-- Run's ledger row, so every call carries its own ledger seq. What is still not
-- sealed is the payload itself: RunShape declares no request property, and a
-- minted key would look judged when it is not — that waits for a governed root
-- property (runRequest), recorded on the v3.12 list.
--
-- KNOWN LIMIT, recorded not hidden: the JetStream arm (publish_drain.rs) keys
-- Nats-Msg-Id on the ledger seq, and the spawned Run's own sealed event shares
-- that seq with this frame, so on a deployment with pgck.nats_js_stream SET one
-- of the two could be dropped as a duplicate. UNSET on every measured door (core
-- publish only); the .so-side fix keys Msg-Id by outbox seq and ships with the
-- next .so. OPEN, for the operator: who MAY call a delegate (any seat rostered
-- for the kernel can today — no role gate applies here), and that the event
-- family broadcasts the payload to every seat subscribed to the kernel.
CREATE OR REPLACE FUNCTION ckp._carry_delegated(p_aff jsonb, p_project text, p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_sub     text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  v_req     text := NULLIF(trim(COALESCE(p_payload->>'req', '')), '');
  v_aid     text := 'ckp://Affordance#'||p_project||'.'||p_verb;
  v_subject text := 'event.kernel.'||p_project||'.'||p_verb;
  v_ns      text := (extract(epoch from clock_timestamp())*1e9)::bigint::text;
  v_rid     text := 'run-delegated-'||replace(p_verb, '.', '-')||'-'||v_ns;
  v_run     text := 'urn:ckp:'||p_project||'/run/'||v_rid;
  v_lseq    bigint;
  v_at      text := to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
  v_frame   jsonb;
BEGIN
  -- A delegated verb has EFFECTS in the tool tier and travels under the calling
  -- seat's identity. No verified identity, no carry — the same rule the seal
  -- applies to a write (0.4.64), for the same reason.
  -- Both refusals keep delegate:true: the route DID resolve a tool-tier verb, and
  -- that fact stays distinguishable from unknown_affordance (s20 c). The
  -- envelope passes delegate replies through untouched, so refused/hint are
  -- stated here.
  IF v_sub IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'delegate', true, 'error', 'unattributed_call', 'sqlstate', '42501', 'verb', p_verb,
                              'hint', (SELECT teaches FROM ckp.refusal_registry WHERE code = 'unattributed_call'));
  END IF;
  -- Both halves or neither: a routed row with no sealed declaration has no
  -- authority for the request to realize. Say so, by name.
  IF NOT EXISTS (SELECT 1 FROM ckp.instances i
                  WHERE i.body->>'@id' = v_aid AND i.body->>'type' = C||'Affordance') THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'delegate', true, 'error', 'affordance_undeclared', 'sqlstate', '42704',
                              'verb', p_verb, 'affordance', v_aid,
                              'hint', (SELECT teaches FROM ckp.refusal_registry WHERE code = 'affordance_undeclared'));
  END IF;
  IF v_req IS NULL THEN
    v_req := 'req-'||v_ns;
  END IF;
  -- THE REQUEST, SEALED. ckp.project is the serving kernel here (the route
  -- resolved it from the transport), so the gate is that kernel's law. A
  -- refusal RAISES on purpose: _dispatch_safe returns it as data and resets the
  -- engine term cache after the aborted seal — catching here would skip that.
  PERFORM ckp.seal(v_rid, jsonb_build_object(
    'type', C||'Run', '@id', v_run,
    C||'realizes',  v_aid,
    C||'runOf',     'urn:ckp:'||p_project||'/kernel/ck',
    C||'startedAt', v_at,
    C||'runState',  'spawned'));
  SELECT max(l.seq) INTO v_lseq FROM ckp.ledger l WHERE l.instance_id = v_rid;
  v_frame := jsonb_build_object(
    'verb',       p_verb,
    'payload',    (p_payload - 'req'),
    'requester',  'urn:ckp:participant:'||ckp._slug(v_sub),
    'kernel',     p_project,
    'req',        v_req,
    'affordance', v_aid,
    'run',        v_run,
    'at',         v_at);
  INSERT INTO ckp.outbox(ledger_seq, subject, payload, headers)
  VALUES (v_lseq, v_subject, convert_to(v_frame::text, 'UTF8'),
          jsonb_build_object('X-User-ID', v_sub, 'Ck-Req', v_req, 'Content-Type', 'application/json'));
  RETURN jsonb_build_object('ok', false, 'refused', true, 'delegate', true,
    'sqlstate', '0A000', 'error', 'verb_delegated', 'verb', p_verb,
    'hint', (SELECT teaches FROM ckp.refusal_registry WHERE code = 'verb_delegated'),
    'carriedOn', v_subject, 'affordance', v_aid, 'run', v_run, 'req', v_req,
    'inTopic', p_aff->>'in_topic', 'outTopic', p_aff->>'out_topic');
END;
$function$;

-- 0.4.113 — THE DELEGATE REGISTRAR (finding-1790274701975363000). The sibling of
-- register_query_affordance for a verb the TOOL TIER serves: no plan, because
-- there is no body to compile — what the proposal projects is the route. The
-- registry row (delegate=true) makes ckp._dispatch_route answer verb_delegated
-- 0A000 AND carry the call (ckp._carry_delegated); the seal makes the capability
-- a FACT judged by AffordanceShape, derivedBy the Materialization this apply
-- sealed. The declared topics follow the fleet convention every other row uses
-- (input.kernel.<k>.action.<verb> / result.kernel.<k>.<verb>); a caller may
-- declare its own, constrained to one NATS subject each. Gate: s94 (d).
CREATE OR REPLACE FUNCTION ckp.register_delegate_affordance(p_prop jsonb, p_project text, p_epoch integer)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C         text  := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_detail  jsonb := COALESCE(p_prop->'proposalDetail', '{}'::jsonb);
  v_verb    text  := v_detail->>'verb';
  v_name_re text  := '^[a-z][a-z0-9_.]*$';
  v_subj_re text  := '^[A-Za-z0-9_.-]+$';   -- one literal NATS subject: no wildcards, no spaces
  v_in      text  := COALESCE(v_detail->>'inTopic',  'input.kernel.'||p_project||'.action.'||v_verb);
  v_out     text  := COALESCE(v_detail->>'outTopic', 'result.kernel.'||p_project||'.'||v_verb);
BEGIN
  IF v_verb IS NULL OR v_verb !~ v_name_re THEN
    RAISE EXCEPTION 'add_affordance: verb must be a safe dotted name, got %', v_verb; END IF;
  IF (v_detail ? 'query') OR (v_detail ? 'formula') THEN
    RAISE EXCEPTION 'add_affordance: a delegate carries no query or formula (delegate_carries_no_query)'; END IF;
  IF v_in !~ v_subj_re OR v_out !~ v_subj_re THEN
    RAISE EXCEPTION 'add_affordance: inTopic/outTopic must each be one literal NATS subject, got % / %', v_in, v_out; END IF;

  -- REGISTER: dispatch resolves the verb to the delegate seam (0A000 + carry).
  INSERT INTO ckp.affordance_registry(kernel, verb, in_topic, out_topic, plane, epoch, delegate)
  VALUES (p_project, v_verb, v_in, v_out, 'instance', p_epoch, true)
  ON CONFLICT (kernel, verb) DO UPDATE SET plane = 'instance', delegate = true, epoch = EXCLUDED.epoch,
    in_topic = EXCLUDED.in_topic, out_topic = EXCLUDED.out_topic, refreshed_at = now();

  -- DECLARE: the same act, the same id form the query registrar and the backfill
  -- use (ckp://Affordance#<kernel>.<verb>), so a harness that resolves the routed
  -- row by @id finds exactly one. A refusal here fails the apply loudly.
  PERFORM ckp.seal('aff-'||p_project||'-'||replace(v_verb,'.','-'), jsonb_build_object(
    'type', C||'Affordance',
    '@id',  'ckp://Affordance#'||p_project||'.'||v_verb,
    C||'inTopic',   v_in,
    C||'outTopic',  v_out,
    C||'plane',     'instance',
    C||'delegate',  true,
    C||'derivedBy', format('urn:ckp:%s/materialization/%s', p_project, p_epoch)));

  RETURN v_verb;
END;
$function$;

CREATE OR REPLACE FUNCTION ckp._dispatch_route(p_verb text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  N      text := 'urn:ckp:board/';
  RL     text := 'http://www.w3.org/2000/01/rdf-schema#label';
  req    jsonb := p_payload->'req';
  res    jsonb;
  v_proj text := ckp._project();
  -- 0.4.80 — NO MANUFACTURED KEY. This COALESCE substituted the literal
  -- 'pgck-localhost' whenever nothing was configured, so absence produced a
  -- shared secret instead of a refusal. The key now comes from ckp.config,
  -- minted per install; ckp.seal already refuses when it is missing, and that
  -- refusal is the point.
  v_idk  text := COALESCE(NULLIF(current_setting('ckp.identity_key', true), ''),
                          (SELECT v FROM ckp.config WHERE k = 'identity_key'));
  v_canon  text;   -- CI-B-2: canonical instance.* name (registry lookup key)
  v_aff    jsonb;  -- CI-B-1: the sealed affordance row (the registry IS the routing authority)
  v_legacy text;   -- CI-B-2: the legacy handler name (alias window)
BEGIN
  -- 0.4.113 — TRANSACTION-LOCAL, NEVER SESSION. These were set with
  -- is_local = false, so a dispatch as kernel X left ckp.project = X on the
  -- SESSION after its transaction committed. The bgworker is one backend: the
  -- inbound relay sets ckp.project local per action (inbound_dispatch.rs), this
  -- line overrode it session-wide, and the orbit tick ran later in the same
  -- session — so ckp.seal's M2 stamp (producedBy, from ckp._project()) named
  -- whichever kernel had LAST dispatched, while the Run's @id and runOf named
  -- the orbit job's kernel. Measured 2026-09-24 (finding-1790252500067489000):
  -- ≥100 pgck-mcp Runs stamped producedBy ckh; a READ by a merely-rostered
  -- seat then primed the next tick to write into that seat's graph, which is
  -- how a never-germinated name acquired 1187 quads (the `ghosts` population).
  -- A dispatch leaves no kernel behind: s92 (a) is the cross-transaction probe.
  PERFORM set_config('ckp.project', v_proj, true);
  PERFORM set_config('ckp.identity_key', v_idk, true);

  -- CI-B-1/B-2 — the sealed registry is the SOLE routing authority. Resolve the canonical
  -- name + its sealed affordance row; an unregistered verb fails typed (unknown_affordance)
  -- with zero payload evaluation (no fallthrough); a delegate=true row is the Tier-2 tool
  -- seam; governance-plane verbs never execute here (proposal/vote/apply — CI-D). Otherwise
  -- resolve the legacy handler name (alias window) so the CASE below is unchanged and v0.3.0
  -- web2 keeps working.
  v_canon := ckp.verb_canon(p_verb);
  -- Resolve against the CALLING project, not a fixed kernel. This asked
  -- registry_lookup('pgck', ...) for every caller, so a verb registered by any
  -- other kernel was invisible and every non-pgck workspace got
  -- unknown_affordance. It looked correct only because the seed and the
  -- registrars were hard-coded to the same literal -- writer and reader wrong
  -- in the same direction. (smoke-s4 s41: registered under 's41-test',
  -- resolved under 'pgck'.)
  v_aff   := ckp.registry_lookup(v_proj, v_canon);
  IF v_aff IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_affordance', 'sqlstate', '42704', 'verb', p_verb)
      || jsonb_build_object('req', req);
  ELSIF COALESCE((v_aff->>'delegate')::boolean, false) THEN
    -- 0.4.113 (finding-1790274701975363000) — THE SEAM CARRIES THE CALL. This
    -- answered 0A000 with prose and told nobody: "the declared inTopic/outTopic
    -- carry the call" was a sentence, not a frame. ckp._carry_delegated answers
    -- verb_delegated AND enqueues one frame on event.kernel.<k>.<verb> — the
    -- subject family every seat of the kernel can already subscribe to — as the
    -- CALLING seat. The route's own req rides first so the carrier's effective
    -- req (the caller's, else minted) wins.
    RETURN jsonb_build_object('req', req) || ckp._carry_delegated(v_aff, v_proj, v_canon, p_payload);
  ELSIF v_aff->>'plane' = 'governance' THEN
    -- CI-D: the governance plane routes to the sealed type-change verbs (propose/vote/apply).
    IF v_canon = 'kernel.propose_change' THEN
      RETURN ckp.propose_change(v_proj, p_payload) || jsonb_build_object('req', req);
    ELSIF v_canon = 'kernel.vote' THEN
      RETURN ckp.vote(p_payload) || jsonb_build_object('req', req);
    ELSIF v_canon = 'kernel.apply' THEN
      RETURN ckp.apply(p_payload) || jsonb_build_object('req', req);
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'governance_plane_unavailable', 'sqlstate', '55000',
      'plane', 'governance', 'verb', p_verb, 'canonical', v_canon)
      || jsonb_build_object('req', req);
  -- Tier 2 (3/3b): a governed query affordance (SPARQL text sealed via the governance plane,
  -- compiled into ckp.plans at apply) routes here. The caller binds typed params only; the query
  -- text is the kernel's OWN sealed fact, never caller input.
  ELSIF v_aff->>'plane' = 'query' THEN
    RETURN ckp.run_query_affordance(v_canon, p_payload) || jsonb_build_object('req', req);
  -- Scoring-loop layer 3: a governed DERIVED-read affordance ({formula, scope} sealed via the
  -- governance plane, compiled into ckp.plans at apply) routes here. The caller binds only the
  -- concept; the formula is the kernel's OWN sealed fact. Returns the band-less {ok, value,
  -- scored, freshness} envelope — the role-floor-reachable read surface the scoring client calls.
  ELSIF v_aff->>'plane' = 'derived' THEN
    RETURN ckp.run_derived_affordance(v_canon, p_payload) || jsonb_build_object('req', req);
  END IF;
  -- CI-E-5: instance.query is the typed derived-QueryShape read (the legacy instances.list alias
  -- keeps its list behavior below — routed by the ORIGINAL verb, not the shared canonical).
  IF p_verb = 'instance.query' THEN
    RETURN ckp.query(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.reach' THEN
    RETURN ckp.reach(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.transition' THEN
    RETURN ckp.transition(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.snapshot' THEN
    RETURN ckp.snapshot(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'concept.match' THEN
    RETURN ckp.concept_match(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.explain' THEN
    RETURN ckp.explain(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.retire' THEN
    RETURN ckp.retire(p_payload) || jsonb_build_object('req', req);
  ELSIF p_verb = 'instance.validate' THEN
    RETURN ckp.validate_instance(p_payload) || jsonb_build_object('req', req);
  -- Tier 2 (v0.4.4): generic typed create. A uniform {type:<class IRI>, …fields} body
  -- routes to the §4 generic path, which seals it against the kernel's OWN declared shape.
  -- The discriminator is a TOP-LEVEL `type`: the legacy concretion forms carry no top-level
  -- `type` (task.create -> {task:{…}}, kernel.create -> {name:…}). `name` is NOT a usable
  -- discriminator here — it is a perfectly ordinary property on a generic type — so a `{task}`
  -- body still wins (the established concretion path) but everything else with a `type` is generic.
  -- 0.4.51: `@type` and a nested `{body:{type}}` route here TOO, so the teaching
  -- refusal is reachable. Without this a caller following JSON-LD habit fell
  -- through to the task.create concretion and was told "kernel and title
  -- required" — an error about a verb it did not call, naming fields it never
  -- heard of. create_typed answers `type_not_readable_here` and names the two
  -- shapes that ARE read. Routing on a key it will then refuse is deliberate:
  -- the alternative is a correct-looking error from the wrong handler, which is
  -- the class of misdirection F9 filed.
  ELSIF p_verb = 'instance.create'
        AND (p_payload ? 'type' OR p_payload ? '@type'
             OR (p_payload ? 'body' AND ((p_payload->'body') ? 'type' OR (p_payload->'body') ? '@type')))
        AND NOT (p_payload ? 'task') THEN
    RETURN ckp.create_typed(p_payload) || jsonb_build_object('req', req);
  -- Tier 2 / v0.5 T4: generic typed update. instance.update with a `patch` sub-object patches
  -- by the type's declared properties (re-sealed); the legacy flat {id,…fields} form falls
  -- through to verb_to_legacy -> task.update.
  ELSIF p_verb = 'instance.update' AND (p_payload ? 'patch') THEN
    RETURN ckp.update_typed(p_payload) || jsonb_build_object('req', req);
  END IF;
  v_legacy := ckp.verb_to_legacy(p_verb, p_payload);

  CASE v_legacy

  -- ---- generic URN-addressed instance ops (the main goal) --------------
  WHEN 'instances.list', 'instances.last', 'instances.count', 'instance.get' THEN
    res := ckp._query(v_legacy, p_payload);

  -- ---- discovery -------------------------------------------------------
  -- B4: the surface in force, checked against the digests its epoch sealed.
  -- A READ, never a gate — a false positive here would take the substrate down,
  -- and legitimate drift exists. Findings name what was measured; empty = pass.
  WHEN 'orbit.next' THEN
    res := ckp.next_crossing(COALESCE(p_payload->>'kernel', v_proj));
  WHEN 'signal.boundary' THEN
    res := ckp.signal_boundary(p_payload);
  WHEN 'score.tick' THEN
    res := ckp.score_tick(COALESCE(p_payload->>'kernel', v_proj));
  WHEN 'surface.check' THEN
    res := ckp.surface_check(v_proj);

  -- B3: the store-level G-1 audit — the cross-node integrity body locality puts
  -- beyond the instance gate (§4.5). B1a: authority resolved by traversal, with
  -- an empty chain reported AS empty (persona spec §3).
  WHEN 'integrity.check' THEN
    res := ckp.integrity_check(v_proj);

  WHEN 'authority.mine' THEN
    res := ckp.authority_of(NULL);

  -- 0.4.51 — THE CHECKER SURFACE. Every one of these answered a question this
  -- kernel had to answer with a hand-written psql probe in PASS-30, which is a
  -- second surface by definition: a check that lives in someone's scratch
  -- directory cannot be re-run by the party who needs it, and it is not a fact.
  -- As governed verbs they are callable by any identity the kernel grants,
  -- their answers are attributable, and the negative control ships WITH the
  -- gate instead of beside it.
  WHEN 'wave.signals' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.signals'),
                    ckp.wave_signals(p_payload));

  -- one-version alias (0.4.63): routes, answers, and says where to go. Removed
  -- next release — nothing tagged ever carried the old name.
  WHEN 'wave.oracle' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.oracle'),
                    ckp.wave_signals(p_payload))
        || jsonb_build_object('deprecated', 'wave.oracle is wave.signals; this alias is removed next release');

  WHEN 'adoption.check' THEN
    res := ckp.adoption_check(p_payload);

  WHEN 'wave.project' THEN
    res := COALESCE(ckp._module_gate(v_proj, 'urn:ckp:module:wave', 'wave.project'),
                    ckp.wave_project_spine(p_payload));

  WHEN 'surface.typecheck' THEN
    res := ckp.surface_typecheck(p_payload, v_proj);

  WHEN 'surface.unshaped' THEN
    res := ckp.surface_unshaped(v_proj);

  -- 0.4.83 (B7) — the refusal registry is itself learnable through the door
  -- (a check that is not a verb does not exist): the closed set of refusal
  -- codes, their typed sqlstate classes, and what each teaches.
  WHEN 'surface.refusals' THEN
    -- 0.4.90 (Q-2 + Q-3, CK.Lib.Js). registryDigest is sha256 over the ORDERED
    -- code set, so a client caches on the digest and re-reads only when the set
    -- actually moves. plane rides per row and is NULL where the classification
    -- would be a guess (see the registry table comment).
    -- NOTE: jsonb_strip_nulls is deliberately NOT applied to plane — a stripped
    -- key and an explicit null are different answers, and "we did not classify
    -- this one" must survive the wire. Only `teaches` is stripped when absent.
    res := jsonb_build_object('ok', true,
      'count', (SELECT count(*) FROM ckp.refusal_registry),
      'registryDigest', (SELECT encode(digest(string_agg(code, E'\n' ORDER BY code), 'sha256'), 'hex')
                           FROM ckp.refusal_registry),
      'planes', (SELECT jsonb_object_agg(k, c) FROM (
                   SELECT COALESCE(plane,'unclassified') k, count(*) c
                     FROM ckp.refusal_registry GROUP BY 1) t),
      'refusals', COALESCE((SELECT jsonb_agg(
                    jsonb_strip_nulls(jsonb_build_object(
                      'code', code, 'sqlstate', sqlstate, 'teaches', teaches))
                    || jsonb_build_object('plane', plane)
                    ORDER BY sqlstate, code)
                  FROM ckp.refusal_registry), '[]'::jsonb),
      'note', 'an ok:false whose error is not in this set is fault-shaped, not a refusal. '
              'plane:null means the classification would be a guess — 22023 and 42704 each '
              'carry codes of both planes; cache on registryDigest, not on count.');

  WHEN 'surface.declared' THEN
    res := ckp.surface_declared(p_payload, v_proj);

  WHEN 'surface.grounding' THEN
    res := ckp.surface_grounding(p_payload, v_proj);

  WHEN 'surface.explain' THEN
    res := ckp.surface_explain(p_payload, v_proj);

  WHEN 'fleet.adoptions' THEN
    res := ckp.fleet_adoptions(p_payload);

  WHEN 'project.resolve' THEN
    res := ckp.project_resolve(p_payload);

  WHEN 'affordances' THEN
    -- B1 (pgCK#56): derived from SEALED ckp:Affordance instances of THIS kernel,
    -- carrying inShape resolved into a real input contract, retirement honoured,
    -- and the registry/sealed drift reported under `unsealed` rather than merged.
    -- Was: an unfiltered SPARQL scan of a graph nobody writes, which returned []
    -- for a substrate holding sealed affordances — reads as "no grants", means
    -- "nothing declared".
    res := ckp.affordances_of(v_proj);

  WHEN 'kernels.list' THEN
    res := jsonb_build_object('ok', true, 'kernels', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('name', COALESCE(body->>RL, regexp_replace(id,'^backlog:','')),
        'id', id, 'urn', 'ckp://Kernel#'||ckp._slug(COALESCE(body->>RL, regexp_replace(id,'^backlog:','')))) ORDER BY id)
      FROM ckp.instances WHERE body->>'type' = N||'Goal' AND id LIKE 'backlog:%'), '[]'::jsonb));
    res := res || ckp._read_verdict(jsonb_array_length(res->'kernels'));

  WHEN 'provenance' THEN
    -- v0.4.15: id-form symmetry — resolve a bare-or-@id ref to the bare id the id-keyed
    -- tables use, so provenance(@id) is no longer a hollow envelope (matches reach/link/get).
    DECLARE tid text := ckp._resolve_id(p_payload->>'id');
    BEGIN
      -- 0.4.66: proofs are PLURAL since obligations (0.4.65). `proof` stays the
      -- byte-proof (the hmac row — what `verified` checks) so existing readers
      -- keep their meaning; `proofs` carries EVERY row, obligations included —
      -- "which agreed checks did this seal pass" must be readable at the door,
      -- or the obligation mark exists only for parties with table access.
      res := jsonb_build_object('ok', true, 'id', tid, 'verified', ckp.verify(tid),
        'body', (SELECT body FROM ckp.instances WHERE id=tid),
        'proof', (SELECT jsonb_build_object('digest',digest,'method',method,'verified_at',verified_at) FROM ckp.proof WHERE about=tid AND method='hmac+sha256' ORDER BY id DESC LIMIT 1),
        'proofs', COALESCE((SELECT jsonb_agg(jsonb_build_object('digest',digest,'method',method,'verified_at',verified_at) ORDER BY id) FROM ckp.proof WHERE about=tid),'[]'::jsonb),
        'ledger', COALESCE((SELECT jsonb_agg(jsonb_build_object('seq',seq,'prev_seq',prev_seq,'body_sha256',body_sha256,'ts',ts) ORDER BY seq) FROM ckp.ledger WHERE instance_id=tid),'[]'::jsonb));
    END;

  WHEN 'instance.verify' THEN
    res := jsonb_build_object('ok', true, 'id', p_payload->>'id', 'verified', ckp.verify(p_payload->>'id'));

  -- ---- participant input (kernel governs by sealing) -------------------
  WHEN 'participant.join' THEN
    res := jsonb_build_object('ok', true, 'sub', p_payload->>'name',
      'urn', 'urn:ckp:participant:'||ckp._slug(p_payload->>'name'));

  -- 0.4.43: germination as a GOVERNED act. kernel.create seals a board Goal and
  -- creates no kernel; the pgRDF route creates a correct kernel that belongs to
  -- nobody. This is the one that does both: client declares structure, substrate
  -- stamps ckp:ownedBy from the verified connection.
  WHEN 'kernel.germinate' THEN
    res := ckp.germinate_kernel(
             COALESCE(p_payload->>'project', p_payload->>'name'),
             p_payload->>'label',
             p_payload->>'projectKind');

  WHEN 'kernel.create' THEN
    DECLARE nm text := p_payload->>'name'; gid text;
    BEGIN
      IF nm IS NULL OR btrim(nm)='' THEN res := jsonb_build_object('ok',false,'error','kernel name required');
      ELSE
        gid := 'backlog:'||nm;
        PERFORM ckp.seal(gid, jsonb_build_object('type', N||'Goal', '@id', 'ckp://Goal#'||gid, N||'goal_id', gid,
          RL, nm, N||'title', nm, N||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"')));
        res := jsonb_build_object('ok',true,'kernel',nm,'id',gid);
      END IF;
    END;

  WHEN 'task.create' THEN
    DECLARE t jsonb := p_payload->'task'; k text := p_payload->'task'->>'target_kernel';
            -- F-A (pgCK#9/#10): identity is SERVER-DERIVED from the verified connection
            -- (the ckp.requester GUC the trusted ingress sets from the NATS-verified bearer),
            -- NEVER the client payload. A payload {sub} is ignored — it cannot forge created_by.
            sub text := current_setting('ckp.requester', true); tid text; qseq int; v_body jsonb;
    BEGIN
      IF k IS NULL OR (p_payload->'task'->>'title') IS NULL THEN
        res := jsonb_build_object('ok',false,'error','kernel and title required');
      ELSE
        SELECT COALESCE(MAX((i.body->>(N||'queue_seq'))::int),0)+1 INTO qseq
          FROM ckp.instances i WHERE i.body->>(N||'target_kernel')=k AND i.body->>'type'=N||'Task';
        tid := 'task-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
        v_body := jsonb_build_object('type', N||'Task', '@id', 'ckp://Task#'||tid, N||'task_id', tid,
          N||'title', t->>'title', N||'part_of_goal', 'backlog:'||k, N||'target_kernel', k,
          N||'lifecycle_state', COALESCE(t->>'lifecycle_state','planned'),
          N||'priority', COALESCE(t->'priority','5'::jsonb), N||'queue_seq', to_jsonb(qseq),
          N||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
        IF sub IS NOT NULL THEN
          v_body := v_body || jsonb_build_object(N||'created_by','urn:ckp:participant:'||ckp._slug(sub),
                                             'participant', jsonb_build_object('sub', sub));
        END IF;
        PERFORM ckp.seal(tid, v_body);
        res := jsonb_build_object('ok',true,'id',tid,'verified',ckp.verify(tid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=tid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(tid);
      END IF;
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
    END;

  WHEN 'task.update' THEN
    DECLARE tid text := p_payload->>'id'; cur jsonb; v_fld text;
    BEGIN
      SELECT body INTO cur FROM ckp.instances WHERE id=tid;
      IF cur IS NULL THEN res := jsonb_build_object('ok',false,'error','instance not found');
      ELSE
        cur := cur - 'participant';
        -- Apply EVERY patchable task field the caller sent (closed allow-list = the task
        -- model's mutable properties; never arbitrary keys), preserving JSON type with ->
        -- not ->> so a number stays a number end-to-end. Pre-0.4.3 this hardcoded only
        -- lifecycle_state + priority — it silently dropped title (CK.Lib.Js report 2.1) and
        -- ->> coerced priority 1 → "1" (report 2.2).
        FOREACH v_fld IN ARRAY ARRAY['title','priority','lifecycle_state','part_of_goal','target_kernel'] LOOP
          IF p_payload ? v_fld THEN
            cur := cur || jsonb_build_object(N||v_fld, p_payload->v_fld);
          END IF;
        END LOOP;
        PERFORM ckp.seal(tid, cur);
        res := jsonb_build_object('ok',true,'id',tid,'verified',ckp.verify(tid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=tid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(tid);
      END IF;
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
    END;

  -- ---- board snapshot (web protocol verb the browser surfaces use) -------
  WHEN 'snapshot.board' THEN
    res := jsonb_build_object('ok', true,
      'kernels', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', i.body->>(N||'title'), 'id', i.id)
                    ORDER BY i.body->>(N||'title')), '[]'::jsonb)
                  FROM ckp.instances i WHERE i.body->>'type' = N||'Goal'),
      'tasks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                  'id', i.id,
                  'title', i.body->>(N||'title'),
                  'target_kernel', i.body->>(N||'target_kernel'),
                  'part_of_goal', i.body->>(N||'part_of_goal'),
                  'lifecycle_state', i.body->>(N||'lifecycle_state'),
                  'priority', i.body->(N||'priority'),
                  'queue_seq', i.body->(N||'queue_seq'),
                  'created_by', i.body->>(N||'created_by'),
                  'proof_digest', (SELECT p.digest FROM ckp.proof p WHERE p.about = i.id ORDER BY p.id DESC LIMIT 1),
                  'verified', ckp.verify(i.id))
                  ORDER BY i.body->>(N||'target_kernel'), NULLIF(i.body->>(N||'queue_seq'),'')::int), '[]'::jsonb)
                FROM ckp.instances i WHERE i.body->>'type' = N||'Task'));

  -- ---- raw instance bodies — bulk replay for CKHexStore + corpus capture ---
  -- returns the literal IRI-keyed JSON-LD bodies (with @id + type), the shape a
  -- browser quad store ingests and a fixture corpus records (SPEC.CK.HEXSTORE Q4).
  WHEN 'snapshot.bodies' THEN
    DECLARE k text := p_payload->>'kernel';
    BEGIN
      res := jsonb_build_object('ok', true,
        'bodies', (SELECT coalesce(jsonb_agg(i.body ORDER BY i.id), '[]'::jsonb)
                   FROM ckp.instances i
                   WHERE k IS NULL OR i.body->>(N||'target_kernel') = k));
    END;

  -- ---- concept link (Edge) — captured so the structure is recoverable ---
  -- 0.4.51 — THE EDGE CLASS IS THE CALLER'S TO NAME, AND WAS A DEFAULT NOTHING
  -- DECLARED. This sealed N||'Edge' = urn:ckp:board/Edge unconditionally. That
  -- class is declared in ONE file, examples/example.kernel.ttl, which no module
  -- can load (import_module knows {task, goal}), so the path COULD NOT SEAL FOR
  -- ANY PARTICIPANT ON ANY KERNEL SURFACE, regardless of grants — measured by
  -- pgCK.MCP as F6 and re-measured here: SELECT ?g ?p WHERE { GRAPH ?g { ?s ?p
  -- <urn:ckp:board/Edge> } } returns ZERO ROWS fleet-wide.
  --
  -- Worse, 0.4.42's own comment in ckp._type_admitted asserted the exit
  -- condition was met — "urn:ckp:board/{Task,Goal,Edge,Message} now carry shapes
  -- in the project kernel graph". They do not. That sentence is deleted with
  -- this default; a comment claiming a gate is a claim, and R1 applies to
  -- claims about our own code exactly as it applies to shapes.
  --
  -- The kernel declares what an edge IS; the substrate refuses what violates
  -- that. So the class comes from the caller and the property IRIs follow ITS
  -- namespace — the same rule create_typed's fallback already uses. A caller
  -- that names no class is REFUSED with the reason, never sealed under a class
  -- nobody declared.
  WHEN 'edge.create' THEN
    DECLARE src text := p_payload->>'source'; pred text := p_payload->>'predicate';
            tgt text := p_payload->>'target'; eid text; topic text;
            v_etype text := NULLIF(btrim(COALESCE(p_payload->>'type','')), '');
            v_ens   text;
            v_dpred jsonb := ckp.declared_predicates(v_proj);   -- T2: declared predicate set
    BEGIN
      IF src IS NULL OR pred IS NULL OR tgt IS NULL THEN
        res := jsonb_build_object('ok',false,'error','source, predicate, target required');
      ELSIF v_etype IS NULL THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','edge_type_required',
          'hint','instance.link requires {type}: the edge class THIS kernel declares (sh:targetClass or a declared rdfs:Class/owl:Class in its composed surface). There is no substrate default — the former one, urn:ckp:board/Edge, is declared by no loadable module and could never seal.');
      ELSIF position(':' in v_etype) = 0 THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','type_must_be_iri',
          'hint','instance.link {type} must be the full class IRI, e.g. urn:ckp:<project>/type/Edge');
      ELSIF src = tgt THEN
        res := jsonb_build_object('ok',false,'error','no self-loops (v3.7 Edge rule)');
      -- T2 (v0.4.9): when the kernel declares predicates, the link predicate MUST be one of them;
      -- a kernel that declares none stays permissive (back-compat).
      ELSIF jsonb_array_length(v_dpred) > 0 AND NOT (v_dpred @> to_jsonb(pred)) THEN
        res := jsonb_build_object('ok',false,'error','undeclared_predicate','predicate',pred,'declared',v_dpred);
      ELSE
        v_ens := regexp_replace(v_etype, '[^/#]*$', '');    -- the declared class's namespace
        eid := 'edge:'||src||'.'||pred||'.'||tgt;
        topic := 'link.'||pred||'.'||src||'.'||tgt;
        PERFORM ckp.seal(eid, jsonb_build_object('type', v_etype, '@id', 'ckp://Edge#'||eid,
          v_ens||'source', src, v_ens||'predicate', pred, v_ens||'target', tgt, v_ens||'topic', topic,
          v_ens||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"')));
        -- Tier 2 (3/3a): also materialize the traversable quad so instance.reach finds
        -- this participant-created link (the Edge instance alone is not traversable).
        res := jsonb_build_object('ok',true,'id',eid,'type',v_etype,'topic',topic,'verified',ckp.verify(eid),
          'reachable', ckp.materialize_edge(src, pred, tgt, v_proj)) || ckp._stamped(eid);
      END IF;
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
    END;

  -- ---- a message over a link (the automated pigeon) — sealed = recoverable
  -- 0.4.51 — the SAME defect as edge.create, one class along, and untested by
  -- the party who found the first: this sealed N||'Message' = urn:ckp:board/
  -- Message, declared by no loadable module, so notify could not seal either.
  -- The class is the caller's to name; the property IRIs follow its namespace.
  WHEN 'notify' THEN
    DECLARE frm text := p_payload->>'from'; tgt text := p_payload->>'to';
            pred text := p_payload->>'predicate';
            -- F-A: server-derived identity (verified connection), never the payload (see task.create).
            bdy text := p_payload->>'body'; sub text := current_setting('ckp.requester', true); mid text; topic text; v_body jsonb;
            v_mtype text := NULLIF(btrim(COALESCE(p_payload->>'type','')), '');
            v_mns   text;
    BEGIN
      IF frm IS NULL OR tgt IS NULL OR bdy IS NULL THEN
        res := jsonb_build_object('ok',false,'error','from, to, body required');
      ELSIF v_mtype IS NULL THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','message_type_required',
          'hint','notify requires {type}: the message class THIS kernel declares. There is no substrate default — the former one, urn:ckp:board/Message, is declared by no loadable module and could never seal.');
      ELSIF position(':' in v_mtype) = 0 THEN
        res := jsonb_build_object('ok',false,'refused',true,'error','type_must_be_iri',
          'hint','notify {type} must be the full class IRI, e.g. urn:ckp:<project>/type/Message');
      ELSE
        v_mns := regexp_replace(v_mtype, '[^/#]*$', '');
        mid := 'msg-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
        topic := 'link.'||pred||'.'||frm||'.'||tgt;
        v_body := jsonb_build_object('type', v_mtype, '@id', 'ckp://Message#'||mid,
          v_mns||'from', frm, v_mns||'to', tgt, v_mns||'predicate', pred, v_mns||'body', bdy, v_mns||'topic', topic,
          v_mns||'created_at', to_char(now() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
        IF sub IS NOT NULL THEN v_body := v_body || jsonb_build_object(v_mns||'created_by','urn:ckp:participant:'||ckp._slug(sub)); END IF;
        PERFORM ckp.seal(mid, v_body);
        res := jsonb_build_object('ok',true,'id',mid,'type',v_mtype,'topic',topic,'verified',ckp.verify(mid),
          'proof_digest',(SELECT digest FROM ckp.proof WHERE about=mid ORDER BY id DESC LIMIT 1))
          || ckp._stamped(mid);
      END IF;
    EXCEPTION WHEN OTHERS THEN res := jsonb_build_object('ok',false,'error',SQLERRM);
    END;

  -- ---- unknown verb = the Tier-2 tool-delegation seam ------------------
  ELSE
    res := jsonb_build_object('ok', false, 'delegate', true,
      'sqlstate', '0A000', 'error', 'verb not governed in-kernel: '||p_verb);
  END CASE;

  RETURN res || jsonb_build_object('req', req);
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.score_tick(p_kernel text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_proj  text := COALESCE(p_kernel, ckp._project());
  v_kbody jsonb;
  v_wa numeric; v_wd numeric; v_wi numeric; v_tau numeric; v_promote numeric;
  v_epoch_before int; v_epoch_after int;
  v_run text; v_now text;
  r record;
  v_scores jsonb := '[]'::jsonb;
  v_drafted jsonb := '[]'::jsonb;
  v_pid text;
  v_prev_proj text := current_setting('ckp.project', true);
BEGIN
  -- 0.4.109 (C-9) — THE TICK MAY DRAFT ONLY. Scores are DERIVED, never
  -- asserted: computed from sealed Signals under the kernel's OWN law
  -- (weights and tau from the sealed Kernel, substrate defaults where the
  -- kernel declares none — 1.0 / -0.8 / 0.5 / 60000ms, each named in the
  -- law's own comments), sealed with wasGeneratedBy naming a real ckp:Run
  -- whose realizes names the sealed score.tick Affordance — every link of
  -- F-P2-5's phantom chain made to resolve. A score crossing
  -- thresholdPromote DRAFTS a Proposal (proposalState 'draft', in the closed
  -- set since wave-3.12-pass-3) and the tick seals NO votes, applies
  -- NOTHING, and bumps NO epoch — promotion to pending is a party's own
  -- sealed act. A kernel declaring no thresholdPromote crosses nothing:
  -- absence imposes nothing, exactly as everywhere else.
  SELECT i.body INTO v_kbody FROM ckp.instances i
   WHERE i.body->>'@id' = 'urn:ckp:'||v_proj||'/kernel' AND i.body->>'type' = C||'Kernel'
   ORDER BY i.ts_created DESC LIMIT 1;
  IF v_kbody IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_instance', 'sqlstate', '42704',
      'hint', format('no sealed ckp:Kernel at urn:ckp:%s/kernel — a score must be computed under SOMEONE''S law', v_proj));
  END IF;
  -- 0.4.113 — THE TICK SEALS UNDER THE LAW IT COMPUTES FOR. Everything below is
  -- derived under v_proj's law, and ckp.seal stamps M2 (producedBy) from
  -- ckp._project(), i.e. the ckp.project GUC — which, in the bgworker, was
  -- whatever the last dispatch left (see _dispatch_route, 0.4.113). Two sources
  -- for one seal is how a Run came to say runOf pgck-mcp / producedBy ckh.
  -- Pin the GUC to the kernel being computed, transaction-local, and hand the
  -- caller's value back on exit (orbit_drain ticks several kernels in one
  -- transaction). A raise between here and the restore unwinds the pin with the
  -- subtransaction — GUC changes are transactional. Gate: s92 (b), (c).
  PERFORM set_config('ckp.project', v_proj, true);
  v_wa      := COALESCE((v_kbody->>(C||'weightAssent'))::numeric,   1.0);
  v_wd      := COALESCE((v_kbody->>(C||'weightDissent'))::numeric, -0.8);
  v_wi      := COALESCE((v_kbody->>(C||'weightImplicit'))::numeric, 0.5);
  v_tau     := COALESCE((v_kbody->>(C||'tauImplicitMillis'))::numeric, 60000);
  v_promote := (v_kbody->>(C||'thresholdPromote'))::numeric;
  SELECT epoch INTO v_epoch_before FROM ckp.kernel_epoch WHERE kernel = v_proj;

  -- one Run for this computation — sealed FIRST so every Score's
  -- wasGeneratedBy resolves the moment it lands.
  v_now := to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
  v_run := 'run-scoretick-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
  PERFORM ckp.seal(v_run, jsonb_build_object(
    'type', C||'Run', '@id', 'urn:ckp:'||v_proj||'/run/'||v_run,
    C||'realizes', 'ckp://Affordance#pgck.score.tick',
    C||'runOf', 'urn:ckp:'||v_proj||'/kernel/ck',
    C||'startedAt', v_now, C||'endedAt', v_now,
    C||'runState', 'completed'));

  FOR r IN
    SELECT i.body->>(C||'about') AS about,
           round(sum(CASE i.body->>(C||'signalPolarity')
                       WHEN 'assent'  THEN v_wa
                       WHEN 'dissent' THEN v_wd
                       WHEN 'implicit' THEN v_wi * (1 - exp(-COALESCE((i.body->>(C||'dwellMillis'))::numeric,0) / v_tau))
                       ELSE 0 END)::numeric, 4) AS score
      FROM ckp.instances i
     WHERE i.body->>'type' = C||'Signal'
       AND i.body->>(C||'producedBy') = 'urn:ckp:'||v_proj||'/kernel/ck'
       AND i.body->>(C||'about') IS NOT NULL
     GROUP BY 1 ORDER BY 1
  LOOP
    PERFORM ckp.seal('score-'||md5(v_proj||r.about)||'-'||COALESCE(v_epoch_before,0), jsonb_build_object(
      'type', C||'Score', '@id', 'ckp://Score#'||md5(v_proj||r.about)||'-'||COALESCE(v_epoch_before,0),
      C||'about', r.about,
      C||'scoreValue', to_jsonb(r.score),
      C||'computedAtEpoch', to_jsonb(COALESCE(v_epoch_before,0)),
      C||'wasGeneratedBy', 'urn:ckp:'||v_proj||'/run/'||v_run));
    v_scores := v_scores || jsonb_build_object('about', r.about, 'score', r.score);
    IF v_promote IS NOT NULL AND r.score >= v_promote
       -- one standing draft per concept: a crossing that has already drafted
       -- does not draft AGAIN on every tick — a queue of identical drafts is
       -- pressure, not information, and the tick must never generate pressure.
       AND NOT EXISTS (SELECT 1 FROM ckp.instances d
                        WHERE d.body->>'type' = C||'Proposal'
                          AND d.body->>(C||'about') = r.about
                          AND d.body->>(C||'proposalState') = 'draft') THEN
      v_pid := 'proposal-draft-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;
      PERFORM ckp.seal(v_pid, jsonb_build_object(
        'type', C||'Proposal', '@id', 'ckp://Proposal#'||v_pid,
        C||'about', r.about,
        C||'proposalState', 'draft',
        C||'proposalOp', 'add_class',
        C||'requiresQuorum', '2',
        'proposalDetail', jsonb_build_object('class', r.about,
          'draftedBecause', format('score %s crossed thresholdPromote %s at epoch %s', r.score, v_promote, COALESCE(v_epoch_before,0)))));
      v_drafted := v_drafted || jsonb_build_object('proposal', v_pid, 'about', r.about, 'score', r.score);
    END IF;
  END LOOP;

  SELECT epoch INTO v_epoch_after FROM ckp.kernel_epoch WHERE kernel = v_proj;
  PERFORM set_config('ckp.project', COALESCE(v_prev_proj, ''), true);
  RETURN jsonb_build_object('ok', true, 'kernel', v_proj,
    'epoch', COALESCE(v_epoch_before,0),
    'epochUnchanged', v_epoch_before IS NOT DISTINCT FROM v_epoch_after,
    'run', 'urn:ckp:'||v_proj||'/run/'||v_run,
    'scores', v_scores, 'drafted', v_drafted,
    'law', jsonb_build_object('weightAssent', v_wa, 'weightDissent', v_wd,
      'weightImplicit', v_wi, 'tauImplicitMillis', v_tau,
      'thresholdPromote', v_promote,
      'defaultsNote', 'values absent from the sealed Kernel are the NAMED substrate defaults, never invented per call'),
    'note', 'the tick may DRAFT only — no vote sealed, nothing applied, no epoch advanced; promotion to pending is a party''s own act');
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.propose_change(p_kernel_urn text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C        text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_core   int  := (SELECT v::int FROM ckp.config WHERE k='core_graph_id');
  -- P0-E (pgCK#28): NO GOVERNED OP WITHOUT A PROJECTOR. An op that cannot
  -- project a change is refused HERE, at propose — never sealed as an inert
  -- "applied" that bumps the epoch and changes nothing. These four have a
  -- projector today: add_class / add_property / set_transition_map translate
  -- via ckp._op_to_ttl; add_affordance registers a query/derived plan at apply.
  -- modify_shape_constraint / set_quorum / set_materialize_policy have none yet
  -- (they would seal and do nothing) — refused until a projector exists,
  -- default-deny per I2. Widening this set requires implementing the projector,
  -- not editing the list. 0.4.65 adds add_proof_obligation (§5b): its projector
  -- is ckp.register_proof_obligation at apply — the obligation registry is the
  -- change it projects, the seal-exit dual of add_affordance's dispatch entry.
  -- 0.4.95 (C-4) — set_kernel_policy joins the closed op set. The law declares
  -- seven Kernel policy properties (weights, decay, thresholds) and states that
  -- each is "an OVERRIDE, sealed only through propose->vote->apply". No projector
  -- could write a Kernel property, so the route the law mandates did not exist and
  -- all seven were unreachable. This is that route.
  v_ops    text[] := ARRAY['add_class','add_property','set_transition_map','add_affordance','add_proof_obligation','set_kernel_policy'];
  v_op     text := p_payload->>'op';
  -- ckp.dispatch calls this with v_proj -- the bare project SEGMENT ('pgck'),
  -- not a URN, despite the parameter name. Defaulting `about` to it produced a
  -- literal where ProposalShape demands sh:IRI, so EVERY proposal that omitted
  -- `about` was refused. Build the kernel IRI when a bare segment arrives.
  v_about  text := COALESCE(p_payload->>'about',
                            CASE WHEN position(':' in p_kernel_urn) > 0 THEN p_kernel_urn
                                 ELSE 'urn:ckp:'||p_kernel_urn||'/kernel/ck' END);
  v_detail jsonb;
  v_quorum int;
  v_pid    text;
  v_body   jsonb;
  v_ttl    text;
  v_report jsonb;
BEGIN
  -- 1. INJECTION-SAFE FIELD GATE (mirrors ProposalShape; makes step 2's TTL construction safe).
  -- P0-E, SECOND HALF. That the OP has a projector is not enough: the DETAIL must
  -- carry something to project. add_affordance with an empty detail sealed as
  -- `applied`, bumped the epoch, registered nothing, and returned ok:true with
  -- graph_changed:false and no error anywhere -- measured on pgck, epoch 5 is
  -- exactly that inert applied. Refuse at propose, which is what P0-E promised.
  IF v_op = 'add_affordance' THEN
    v_detail := COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb);
    -- 0.4.113 — A DELEGATE PROJECTS A ROUTE, NOT A QUERY (finding-1790274701975363000).
    -- The door carried a vocabulary for delegated verbs (delegate, inTopic,
    -- outTopic, the 0A000 seam) and no path that could register one: this gate
    -- demanded detail.query, so the governed route was closed, and a declaration
    -- sealed via instance.create is a fact, never a route (the registry is the
    -- sole routing authority — s94 (a) keeps that). What a delegate projects is
    -- the registry row itself, at apply (ckp.register_delegate_affordance):
    -- that IS a change, so P0-E is honoured. A delegate carrying a query is
    -- refused by name — the tool tier computes; the substrate holds no body.
    IF COALESCE((v_detail->>'delegate')::boolean, false) THEN
      IF NOT (v_detail ? 'verb') THEN
        RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
          'hint', 'a delegate add_affordance needs detail.verb (delegate:true, no query); the apply registers the route and seals its declaration',
          'got', v_detail);
      END IF;
      IF (v_detail ? 'query') OR (v_detail ? 'formula') THEN
        RETURN jsonb_build_object('ok', false, 'error', 'delegate_carries_no_query', 'sqlstate', '22023', 'op', v_op,
          'got', v_detail);
      END IF;
    ELSIF NOT (v_detail ? 'verb') OR NOT (v_detail ? 'query') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
        'hint', 'add_affordance needs detail.verb and detail.query (or detail.verb with delegate:true for a tool-tier verb); without them apply bumps the epoch and registers nothing (P0-E)',
        'got', v_detail);
    END IF;
  END IF;
  -- add_proof_obligation, same P0-E half: an activation must name the obligation,
  -- its target type AND a check from the fixed registry; a deactivation
  -- ({active:false}) needs only the obligation name. The strict parse (IRI
  -- shape, check-in-registry) lives in ckp.register_proof_obligation — refused
  -- again at apply if it fails there; this gate refuses the detail that could
  -- not project anything at all.
  IF v_op = 'add_proof_obligation' THEN
    v_detail := COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb);
    IF NOT (v_detail ? 'obligation')
       OR (COALESCE(v_detail->>'active','true') <> 'false'
           AND (NOT (v_detail ? 'targetType') OR NOT (v_detail ? 'check'))) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'detail_projects_nothing', 'sqlstate', '22023', 'op', v_op,
        'hint', 'add_proof_obligation needs detail.obligation + detail.targetType + detail.check (or detail.obligation + active:false to deactivate); without them apply bumps the epoch and registers nothing (P0-E)',
        'got', v_detail);
    END IF;
  END IF;
  IF v_op IS NULL OR NOT (v_op = ANY(v_ops)) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_has_no_projector', 'sqlstate', '22023', 'op', v_op,
                              -- 0.4.112 (rule 19): a refusal that closes a route must OPEN the
                              -- intended one. Measured: a stranger seat read the six-op list and
                              -- was left with no next act — the closed world refused correctly
                              -- and taught nothing (USER-EXPERIENCE-PASS-5 D-2).
                              'hint', 'a governed op is refused at propose unless it can project a change (P0-E, pgCK#28). If your intent is ADOPTING A MODULE: adoption is not a governance op — seal a core#Adoption via instance.create (learn the declared keys from surface.declared; dry-run first with instance.validate, which now answers the reference questions too)',
                              'allowed', to_jsonb(v_ops));
  END IF;
  IF v_about IS NULL OR v_about !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_about', 'sqlstate', '22023', 'about', v_about);
  END IF;
  BEGIN
    v_quorum := COALESCE((p_payload->>'requires_quorum')::int, 1);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_requires_quorum', 'sqlstate', '22023',
                              'value', p_payload->>'requires_quorum');
  END;
  -- 0.4.98 (C-1 / L-8): a project that declared `shared` cannot then propose a
  -- change it may approve alone. The refusal names the clause and the cure, and
  -- points at the declaration rather than at a policy nobody can read.
  IF v_quorum < ckp._quorum_floor(p_kernel_urn) THEN
    RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '55000',
      'error', 'invalid_requires_quorum',
      'value', v_quorum,
      'floor', ckp._quorum_floor(p_kernel_urn),
      'hint', format('this project seals ckp:projectKind "shared", whose declared meaning is '
                     '"several members, where governed change clears a quorum". A quorum of %s '
                     'would let the proposer approve its own change. Propose at %s or higher, or '
                     'govern the project to "personal" first — that is a decision with a record, '
                     'which is the point.', v_quorum, ckp._quorum_floor(p_kernel_urn)));
  END IF;
  IF v_quorum < 1 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_requires_quorum', 'sqlstate', '22023', 'value', v_quorum);
  END IF;
  -- 0.4.107 (C-6): a project that sealed Memberships narrows who may propose.
  DECLARE
    v_tgt text := substring(v_about from '^urn:ckp:([a-z0-9-]+)/');
    v_me  text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  BEGIN
    IF v_tgt IS NOT NULL AND NOT ckp._role_permits(v_tgt, 'urn:ckp:participant:'||ckp.urn_normalise(COALESCE(v_me,'')), 'propose') THEN
      RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
        'error', 'role_required', 'action', 'propose', 'project', v_tgt,
        'hint', 'this project seals Memberships, and yours (if any) holds no Role whose Grant carries permAction ''propose''. Roles narrow: ask the owner for a Membership, or propose against a project that has not narrowed itself.');
    END IF;
  END;

  v_pid := 'proposal-'||(extract(epoch from clock_timestamp())*1e9)::bigint::text;

  -- 2. AUTHORITATIVE SHACL GATE — validate against ProposalShape (core graph). Values are
  --    field-validated above, so this string build cannot inject a triple.
  v_ttl := '@prefix ckp: <'||C||'> .'||chr(10)||
           '@prefix xsd: <http://www.w3.org/2001/XMLSchema#> .'||chr(10)||
           '<ckp://Proposal#'||v_pid||'> a ckp:Proposal ; ckp:about <'||v_about||'> ; '||
           'ckp:proposalState "pending" ; ckp:requiresQuorum "'||v_quorum::text||'"^^xsd:integer ; '||
           'ckp:proposalOp "'||v_op||'" .';
  v_report := ckp.validate_report(v_ttl, v_core);
  IF (v_report->>'conforms') IS DISTINCT FROM 'true' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'shape_violation', 'sqlstate', '23514', 'violations', v_report->'violations');
  END IF;

  -- 3. SEAL the Proposal{pending} — DATA about the type, not yet the type. ckp.seal writes the
  --    instance + ledger + proof HMAC chain.
  v_body := jsonb_build_object(
    'type',              C||'Proposal',
    '@id',               'ckp://Proposal#'||v_pid,
    C||'about',          v_about,
    C||'proposalState',  'pending',
    C||'proposalOp',     v_op,
    C||'requiresQuorum', v_quorum::text,
    -- accept BOTH spellings: the door historically took 'detail' while the
    -- sealed key is 'proposalDetail', so a caller using the name it reads back
    -- silently got {}.
    'proposalDetail',    COALESCE(p_payload->'detail', p_payload->'proposalDetail', '{}'::jsonb)
  );
  PERFORM ckp.seal(v_pid, v_body);

  RETURN jsonb_build_object('ok', true, 'proposal', v_pid, 'proposal_iri', 'ckp://Proposal#'||v_pid,
                            'state', 'pending', 'op', v_op, 'verified', ckp.verify(v_pid));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.apply(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  C           text := 'https://conceptkernel.org/ontology/v3.11/core#';
  v_about     text := p_payload->>'about';
  v_proj      text := ckp._project();
  v_prop      jsonb;
  v_pid       text;
  v_op        text;
  v_quorum    int;
  v_approvals int;
  v_epoch     int;
  v_new_body  jsonb;
  v_ttl       text;
  v_ga        jsonb;
  v_applied   jsonb := jsonb_build_object('graph_changed', false);
BEGIN
  IF v_about IS NULL OR v_about !~ '^[A-Za-z][A-Za-z0-9+.:#/_-]*$' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_about', 'sqlstate', '22023', 'about', v_about);
  END IF;
  -- 0.4.99 (C-2) — OWNERSHIP ON APPLY, IN THE SUBSTRATE.
  --
  -- ckp.apply checked that the proposal exists, is pending, and has enough
  -- DISTINCT non-anonymous approvals. That is all. The owner-applies rule lived
  -- only in a client — CK-dev's Action panel offers the button to the owner and
  -- notes that "a counterparty applying lands the change in THEIR graph", which
  -- is the substrate's actual behaviour showing through a screen. A screen is
  -- not a gate: any party with a credential could apply a quorum-met proposal
  -- and land somebody else's governed change wherever they stood.
  --
  -- Quorum answers "did enough parties agree". It does not answer "may THIS
  -- party enact it". Those are different questions and only the first was asked.
  --
  -- Bind only what declared itself, exactly as C-1's quorum floor does: if the
  -- target project seals ckp:ownedBy, the applier must BE that owner; if no
  -- owner is declared, nothing is imposed. Inventing an owner for a project that
  -- never named one would be the substrate choosing on the caller's behalf —
  -- the defect 0.4.81 fixed by defaulting projectKind to NULL.
  DECLARE
    v_about_proj text := substring(v_about from '^urn:ckp:([a-z0-9-]+)/');
    v_owner      text;
    v_me         text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  BEGIN
    IF v_about_proj IS NOT NULL THEN
      SELECT i.body->>(C||'ownedBy') INTO v_owner FROM ckp.instances i
       WHERE i.body->>'@id' = 'urn:ckp:project:'||v_about_proj
         AND i.body->>'type' = C||'Project'
       ORDER BY i.ts_created DESC LIMIT 1;
      IF v_owner IS NOT NULL THEN
        v_me := CASE WHEN v_me IS NULL THEN NULL
                     ELSE 'urn:ckp:participant:'||ckp._slug(v_me) END;
        IF v_me IS DISTINCT FROM v_owner THEN
          RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
            'error', 'not_owner',
            'about', v_about, 'owner', v_owner,
            'hint', format('proposal %L targets %L, which is owned by %s. Quorum answers whether '
                           'enough parties AGREED; it does not answer whether THIS party may enact '
                           'the change. Ask the owner to apply, or propose against a project you '
                           'own. Applying from elsewhere would land this change in your own graph, '
                           'which is not what the voters approved.',
                           v_about, v_about_proj, v_owner));
        END IF;
      END IF;
    END IF;
  END;

  -- Placed BEFORE the proposal lookup deliberately. "May this party enact
  -- changes to this about-graph" is answerable from `about` alone, and asking it
  -- first means a stranger learns nothing about whether a proposal exists — an
  -- ownership refusal should not double as an existence oracle.
  SELECT id, body INTO v_pid, v_prop FROM ckp.instances
    WHERE body->>'@id' = v_about AND body->>'type' = C||'Proposal';
  IF v_prop IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'unknown_proposal', 'sqlstate', '42704', 'about', v_about);
  END IF;
  IF v_prop->>(C||'proposalState') <> 'pending' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'proposal_not_pending', 'sqlstate', '55000', 'state', v_prop->>(C||'proposalState'));
  END IF;
  -- 0.4.102 (C-2, SECOND HALF) — THE GATE MUST SIT ON THE PATH THE LIVE VERB
  -- TAKES. The 0.4.99 ownership check above parses the CALLER'S `about` for a
  -- urn:ckp:<proj>/ prefix — but a real apply's `about` is the Proposal @id
  -- (ckp://Proposal#…), which that regex never matches, so the live path was
  -- ungated: any party could apply a quorum-met proposal against an owned
  -- project by addressing the proposal, which is the only way anyone ever
  -- addresses one. Found by the TDD E-1 exercise — the FIRST full
  -- propose→vote→apply the ledger ever ran — not by C-2's probe, which asked
  -- the question in the one spelling the gate could hear. A check that cannot
  -- fail the thing it claims is not a check.
  --
  -- Re-derive the target project from the SEALED proposal's own `about` —
  -- written at propose from server state, never the applier's word — and ask
  -- the same question the pre-lookup gate asks, with the same rule: a declared
  -- owner binds, an undeclared one imposes nothing.
  DECLARE
    v_tgt_proj  text := substring(v_prop->>(C||'about') from '^urn:ckp:([a-z0-9-]+)/');
    v_tgt_owner text;
    v_applier   text := NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), '');
  BEGIN
    IF v_tgt_proj IS NOT NULL THEN
      SELECT i.body->>(C||'ownedBy') INTO v_tgt_owner FROM ckp.instances i
       WHERE i.body->>'@id' = 'urn:ckp:project:'||v_tgt_proj
         AND i.body->>'type' = C||'Project'
       ORDER BY i.ts_created DESC LIMIT 1;
      IF v_tgt_owner IS NOT NULL THEN
        v_applier := CASE WHEN v_applier IS NULL THEN NULL
                          ELSE 'urn:ckp:participant:'||ckp._slug(v_applier) END;
        IF v_applier IS DISTINCT FROM v_tgt_owner THEN
          RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
            'error', 'not_owner',
            'about', v_prop->>(C||'about'), 'owner', v_tgt_owner,
            'hint', format('this proposal targets %s, which is owned by %s. Quorum answers '
                           'whether enough parties AGREED; it does not answer whether THIS '
                           'party may enact the change. Ask the owner to apply.',
                           v_prop->>(C||'about'), v_tgt_owner));
        END IF;
      END IF;
      -- 0.4.107 (C-6): role narrowing on the apply, same target derivation.
      -- Sits AFTER the ownership gate: an owner is never narrowed by the roles
      -- they set, and a non-owner who somehow reaches here (unowned project)
      -- still needs the apply grant where Memberships exist.
      IF NOT ckp._role_permits(v_tgt_proj,
              'urn:ckp:participant:'||ckp.urn_normalise(COALESCE(NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), ''), '')),
              'apply') THEN
        RETURN jsonb_build_object('ok', false, 'refused', true, 'sqlstate', '42501',
          'error', 'role_required', 'action', 'apply', 'project', v_tgt_proj,
          'hint', 'this project seals Memberships, and yours (if any) holds no Role whose Grant carries permAction ''apply''.');
      END IF;
    END IF;
  END;
  -- 0.4.98 (C-1 / L-8): the floor binds at APPLY as well, so a proposal sealed
  -- at quorum 1 before the project declared `shared` — or before this shipped —
  -- cannot still be self-applied. GREATEST, never replacement: a proposal that
  -- asked for MORE than the floor keeps what it asked for.
  v_quorum := GREATEST(COALESCE((v_prop->>(C||'requiresQuorum'))::int, 1),
                       ckp._quorum_floor(v_proj));
  -- 0.4.62 — QUORUM IS DISTINCT ACCOUNTABLE PARTIES. This counted VOTES: one
  -- identity voting twice was two approvals, and ckp.seal mints a FRESH
  -- anon:<uuid> per unattributed call, so N naked-path seals presented as N
  -- distinct parties — one psql caller could manufacture any quorum (ck-dev's
  -- finding-1786732252462817000; measured unexploited, 3 anon votes on 3
  -- proposals). Now: distinct createdBy, anon:* excluded — an identity nobody
  -- can be held to cannot be a party to a decision. The three historical
  -- anon-applied proposals stand as fenced history, not precedent.
  SELECT count(DISTINCT body->>(C||'createdBy')) INTO v_approvals FROM ckp.instances
    WHERE body->>'type' = C||'Vote' AND body->>(C||'about') = v_about AND body->>(C||'voteValue') = 'approve'
      AND COALESCE(body->>(C||'createdBy'),'') NOT LIKE 'urn:ckp:participant:anon:%';
  IF v_approvals < v_quorum THEN
    RETURN jsonb_build_object('ok', false, 'error', 'quorum_not_met', 'sqlstate', '55000', 'approvals', v_approvals, 'quorum', v_quorum);
  END IF;

  v_op := v_prop->>(C||'proposalOp');

  -- 4a. GRAPH APPLY (shape ops) — translate the op into the kernel graph (the §5.2 EFFECT).
  BEGIN
    v_ttl := ckp._op_to_ttl(v_prop);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'op_translate_failed', 'sqlstate', '22023', 'detail', SQLERRM);
  END;
  IF v_ttl IS NOT NULL THEN
    v_ga := ckp.apply_shape_ttl(v_ttl, v_proj);
    IF (v_ga->>'ok') IS DISTINCT FROM 'true' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'graph_apply_failed', 'sqlstate', '55000', 'detail', v_ga);
    END IF;
    v_applied := jsonb_build_object('graph_changed', true, 'applied_quads', v_ga->'applied_quads');
  END IF;

  -- 4a-bis. KERNEL POLICY (0.4.95, C-4). No shape projection — _op_to_ttl returns
  -- NULL for this op and the graph is untouched. The policy lives on the SEALED
  -- Kernel instance, so it is applied as a governed patch through the same path a
  -- client would use, and that is the entire point:
  --
  --   NOTHING HERE CHECKS A RANGE. The law already declares every bound —
  --   weightAssent >= 0, weightDissent <= 0, weightImplicit in [0,1],
  --   decayLambda >= 0, thresholdDefer >= 0, and thresholdDiscard sh:lessThan
  --   thresholdPromote, which is the only cross-property invariant of the seven
  --   and the one no per-property constraint can catch. Measured on the composed
  --   surface before this was written: an in-range set conforms, and each of those
  --   four violations is refused. A projector carrying its own copy of the bounds
  --   would be a second implementation of a rule that already exists — the exact
  --   defect D-1 corrected one layer over. You do not enforce your own shape; you
  --   declare it, and the ground refuses what violates it.
  --
  --   update_typed is composed-aware, so an UNDECLARED field is refused by name
  --   (undeclared_patch_key) rather than minted, and ckp.seal runs the gate that
  --   enforces the bounds. Both halves come for free.
  IF v_op = 'set_kernel_policy' THEN
    DECLARE
      v_kid   text := 'urn:ckp:'||v_proj||'/kernel';
      -- BARE key, matching every other reader (lines 2381, 3151, 3168). The
      -- body stores proposalOp under its full IRI and proposalDetail bare; that
      -- inconsistency is noted at 2441 as a known family and is not mine to fix
      -- here — but writing C||'proposalDetail' would have silently read NULL and
      -- refused every policy proposal with "needs {field, value}".
      v_field text := v_prop->'proposalDetail'->>'field';
      v_val   jsonb := v_prop->'proposalDetail'->'value';
      v_upd   jsonb;
    BEGIN
      IF v_field IS NULL OR v_val IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'error', 'invalid_patch', 'sqlstate', '22023',
          'hint', 'set_kernel_policy needs {field, value}');
      END IF;
      v_upd := ckp.update_typed(jsonb_build_object(
                 'id', v_kid,
                 'patch', jsonb_build_object(C||v_field, v_val)));
      IF (v_upd->>'ok') IS DISTINCT FROM 'true' THEN
        -- the refusal travels VERBATIM. A policy refused by the shape gate must
        -- say which clause refused it, not be flattened into "apply failed".
        RETURN jsonb_build_object('ok', false, 'error', 'policy_apply_refused', 'sqlstate', '55000',
          'field', v_field, 'detail', v_upd);
      END IF;
      v_applied := v_applied || jsonb_build_object('policy', jsonb_build_object('field', v_field, 'value', v_val));
    END;
  END IF;

  -- 4b. CASCADE — epoch advance, and it MUST produce a sealed Materialization
  --     (P0-E, pgCK#28). The epoch is not a counter: the bump recompiles the
  --     plan surface (compile_plans + plan_cache_clear inside bump_epoch), and
  --     the rebuild is SEALED as a first-class ckp:Materialization that
  --     produces a ckp:Epoch carrying the surface digest. All in THIS txn: if
  --     the Materialization or Epoch fails its shape gate, the whole apply
  --     rolls back — a bumped epoch with no valid Materialization cannot
  --     commit. "Show me the Materialization that produced this epoch, and
  --     re-derive the surface at that epoch" is answerable from the seals.
  DECLARE
    -- this project's epoch, not a fixed kernel's: reading one kernel's epoch
    -- while bumping another's makes every other kernel restart from 1.
    -- 0.4.90 (§2): was COALESCE(...,1) while all six read sites use 0 — the two
    -- planes rendered the SAME absent row as different numbers. One convention now.
    v_from   int := COALESCE((SELECT epoch FROM ckp.kernel_epoch WHERE kernel = v_proj), 0);
    v_comp_e int;
    v_srcd   text;
    v_surfd  text;
    v_kiri   text := format('urn:ckp:%s/kernel/ck', v_proj);
    v_eiri   text;
    v_miri   text;
  BEGIN
    -- bump THIS project's epoch. Hard-coded, it advanced one kernel's epoch on
    -- every apply by anyone, so every other kernel's epoch never moved and its
    -- plans were recompiled under a name it does not own.
    v_epoch := ckp.bump_epoch(v_proj);           -- recompiles plans + clears cache (same txn)
    v_comp_e := ckp._composed_shapes(v_proj);    -- rebuild the enforcement surface from the new shapes
    v_srcd  := ckp._surface_digest(pgrdf.add_graph(v_kiri));   -- the governed source shapes
    v_surfd := ckp._surface_digest(v_comp_e);                  -- the enforcement surface produced
    v_eiri  := format('urn:ckp:%s/epoch/%s', v_proj, v_epoch);
    v_miri  := format('urn:ckp:%s/materialization/%s', v_proj, v_epoch);
    -- the Epoch resource: the position, named by the digest of its surface.
    -- 0.4.67: TWO digest planes, each named for what it pins. surfaceDigest is
    -- the COPY plane — this store's bytes, what surface.check compares in-store
    -- and what the digest-match obligation consults; it moves on reload and is
    -- never cross-bench identity. structuralDigest is the plane that survives
    -- reload (first-degree bnode-signature algorithm, fleet-shared) — the one a
    -- third party CAN recompute from the published modules, and the one a
    -- cross-store verifier cites. Nobody minted early: this key ships in the
    -- same act as the code that derives it.
    PERFORM ckp.seal('epoch-'||v_proj||'-'||v_epoch, jsonb_build_object(
      'type', C||'Epoch', '@id', v_eiri,
      C||'epoch', to_jsonb(v_epoch),
      C||'surfaceDigest', v_surfd,
      C||'structuralDigest', ckp._structural_digest(v_comp_e)));
    -- 0.4.97 (E-1): the live epoch row records the surface it ran under, from the
    -- SAME v_surfd that was just sealed into the Epoch. One computation, three
    -- writers — the table cannot drift from the seal, which is the whole failure
    -- D-1 was about one layer over.
    UPDATE ckp.kernel_epoch SET surface_digest = v_surfd WHERE kernel = v_proj;

    -- the Materialization: the sealed rebuild that produced that epoch.
    PERFORM ckp.seal('mat-'||v_proj||'-'||v_epoch, jsonb_build_object(
      'type', C||'Materialization', '@id', v_miri,
      C||'materializes', v_kiri,
      C||'fromEpoch', to_jsonb(v_from),
      C||'toEpoch', to_jsonb(v_epoch),
      C||'sourceDigest', v_srcd,
      C||'surfaceDigest', v_surfd,
      C||'producesEpoch', v_eiri));
  END;

  -- 4c. QUERY AFFORDANCE (Tier 2 3/3b) — an add_affordance carrying query text is compiled into
  --     ckp.plans + registered plane='query', keyed to the new epoch (governed, sealed).
  IF v_op = 'add_affordance' AND (v_prop->'proposalDetail' ? 'query') THEN
    BEGIN
      PERFORM ckp.register_query_affordance(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('query_affordance', v_prop->'proposalDetail'->>'verb');
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'affordance_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  -- 4c-bis. DELEGATE AFFORDANCE (0.4.113, finding-1790274701975363000) — an
  --     add_affordance with delegate:true projects a ROUTE: the registry row
  --     (delegate=true, the declared topics) that ckp._dispatch_route resolves
  --     to the 0A000 seam, and the sealed ckp:Affordance that declares it —
  --     both halves in one act, the 0.4.85/0.4.105 rule. No plan is compiled:
  --     the tool tier computes. Until this branch existed the door could
  --     describe a delegated verb and never route one.
  IF v_op = 'add_affordance' AND COALESCE((v_prop->'proposalDetail'->>'delegate')::boolean, false) THEN
    BEGIN
      PERFORM ckp.register_delegate_affordance(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('delegate_affordance', v_prop->'proposalDetail'->>'verb');
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'affordance_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  -- 4d. PROOF OBLIGATION (0.4.65, §5b) — the seal-exit dual of 4c: where
  --     add_affordance opens a dispatch entry, add_proof_obligation closes the
  --     seal's exit with a check every future seal of the target type must
  --     satisfy. The registry row is the projected change (P0-E honoured);
  --     removal travels the same governed road with detail.active=false.
  IF v_op = 'add_proof_obligation' THEN
    BEGIN
      PERFORM ckp.register_proof_obligation(v_prop, v_proj, v_epoch);
      v_applied := v_applied || jsonb_build_object('proof_obligation', v_prop->'proposalDetail'->>'obligation',
                                                   'obligation_active', COALESCE(v_prop->'proposalDetail'->>'active','true'));
    EXCEPTION WHEN OTHERS THEN
      RETURN jsonb_build_object('ok', false, 'error', 'obligation_register_failed', 'sqlstate', '55000', 'detail', SQLERRM);
    END;
  END IF;

  v_new_body := v_prop || jsonb_build_object(C||'proposalState', 'applied', C||'appliedEpoch', v_epoch::text);
  PERFORM ckp.seal(v_pid, v_new_body);

  -- 0.4.90 (L-6 / R5.3, CK.Lib.Js) — THE SUCCESS PATH CARRIES THE PAIR TOO.
  -- The REFUSAL path returned approvals AND quorum (see quorum_not_met above);
  -- the success path returned approvals alone, so a caller reading a successful
  -- apply could not tell 1-of-1 from 3-of-3 without a second read. The pair is
  -- the whole meaning: an approval count without the bar it cleared is not a
  -- number. `rehearsal` states the standing rule out loud rather than leaving
  -- the reader to infer it — quorum 1 means proposer, voter and applier may be
  -- the same identity, which is a rehearsal of governance, not consensus, and
  -- this substrate says so every time rather than once in a document.
  RETURN jsonb_build_object('ok', true, 'proposal', v_about, 'state', 'applied', 'epoch', v_epoch,
                            'op', v_op, 'approvals', v_approvals, 'quorum', v_quorum,
                            'rehearsal', (v_quorum = 1),
                            'quorumNote', CASE WHEN v_quorum = 1
                              THEN 'quorum 1 — proposer, voter and applier may be one identity. This is REHEARSAL, not consensus.'
                              ELSE format('quorum %s cleared by %s DISTINCT non-anonymous identities', v_quorum, v_approvals) END,
                            'applied', v_applied,
                            'verified', ckp.verify(v_pid));
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.validate_instance(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  v_body    jsonb := COALESCE(p_payload->'body', p_payload);
  v_type    text := v_body->>'type';
  v_proj    text := ckp._project();
  v_subj    text := 'urn:ckp:validate:'||pg_backend_pid();
  v_ns      text;
  v_propmap jsonb;
  v_resolved jsonb;
  v_key text; v_val jsonb; v_kiri text;
  v_scratch bigint;
  v_comp    int;
  v_ttl     text;
  v_report  jsonb;
  v_undecl  jsonb := '[]'::jsonb;   -- 0.4.113: keys the surface does not declare, and where they would be minted
BEGIN
  IF v_type IS NULL THEN
    -- 0.4.51 — the payload IS read as COALESCE(p_payload->'body', p_payload), so
    -- flat {type, …} and nested {body:{type, …}} both work and
    -- {type, body:{…}} is the ONE shape that cannot: the type sits outside the
    -- body this descends into. Saying "type_required" there names the single
    -- field the caller DID supply, and the caller re-sends it. Distinguish.
    IF p_payload ? '@type' OR p_payload ? 'type'
       OR (jsonb_typeof(p_payload->'body') = 'object' AND ((p_payload->'body') ? '@type')) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'type_not_readable_here', 'sqlstate', '42704',
        'hint', 'a type WAS supplied, in a position this verb does not read. Accepted: FLAT {"type": "<class IRI>", "<prop>": …}, or nested {"body": {"type": …, "<prop>": …}}. NOT accepted: @type (never read), or {"type": …, "body": {…}} — that puts the type outside the body this verb descends into.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'the payload is flat: {"type": "<class IRI>", "<prop>": …}');
  END IF;

  -- P0-D mechanism 2 parity (pgCK#27): validate PREDICTS seal. seal refuses an
  -- undeclared type before the SHACL gate; validate must report the same, or
  -- validate <=> seal is a slogan. An undeclared type reports conforms=false
  -- with a violation naming it — never the vacuous conforms=true that let
  -- invented types look valid.
  v_comp := ckp._composed_shapes(v_proj);
  BEGIN
    IF NOT ckp._type_admitted(v_type, v_proj, v_comp) THEN
      RETURN jsonb_build_object('ok', true, 'type', v_type, 'conforms', false,
        'violations', jsonb_build_array(jsonb_build_object(
          'focusNode', v_type, 'resultMessage', 'type is not admitted — no shape targets it and it is declared by no class',
          'sourceConstraintComponent', 'ckp:AdmittedTypeConstraint')),
        'report', jsonb_build_object('conforms', false));
    END IF;
  END;

  -- Resolve the body's short keys to declared property IRIs (mirror ckp.create_typed) so validate
  -- accepts the same {type, …fields} shape as instance.create. Already-IRI keys pass through.
  v_ns := CASE WHEN v_type ~ '[/#]' THEN regexp_replace(v_type, '[^/#]*$', '') ELSE '' END;
  -- 0.4.51: the SAME map create_typed uses. This read composed while create read
  -- the kernel graph — validate ⟺ seal broken one layer below the gate.
  v_propmap := ckp._propmap(v_type, v_proj);
  v_resolved := jsonb_build_object('type', v_type);
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(v_body) LOOP
    CONTINUE WHEN v_key IN ('type', '@id', 'sub');
    -- 0.4.113 (finding-1790275356381905000) — AN UNDECLARED KEY IS REPORTED.
    -- A key the composed surface does not declare was minted under the type's
    -- namespace and the dry-run said conforms:true with no word about it — an
    -- open shape does not refuse an extra predicate — so a caller could believe a
    -- parameter had been judged when nothing had looked at it. It still mints
    -- (B4: report, never gate; the seal mints it too, and validate must predict
    -- seal), but the reply now says so: {code: undeclared_key, key, mintedAs}.
    -- The same band rides instance.create (create_typed), the same rule.
    IF position(':' in v_key) > 0 THEN
      v_kiri := v_key;
      IF NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
        v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_kiri);
      END IF;
    ELSIF v_propmap ? v_key THEN v_kiri := v_propmap->>v_key;
    ELSE
      v_kiri := v_ns || v_key;
      v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_kiri);
    END IF;
    v_resolved := v_resolved || jsonb_build_object(v_kiri, v_val);
  END LOOP;

  -- project the resolved candidate body to RDF in a scratch graph.
  -- 0.4.62 — THE DRY-RUN CANDIDATE IS THE SEAL'S CANDIDATE, all three parts.
  -- This serialized the body alone, so every requirement arriving by PARENT
  -- CLOSURE was invisible: wave:Pass receives EpochShape via wave:Pass ⊑
  -- ckp:Epoch, so epoch and surfaceDigest are demanded at seal — and this
  -- dry-run said conforms:true to a body missing both (ck-dev's escalation
  -- operation-1786642612862085000, reproduced here on 0.4.61 before fixing).
  -- Same root as the 0.4.60 propmap fix, one layer over: ancestors resolved in
  -- the property MAP but never STAMPED on the dry-run candidate. The derived
  -- stamps join too, exactly as seal composes them, so InstanceShape's
  -- requirements are previewed rather than falsely refused.
  v_ttl := ckp._body_to_ttl(v_resolved, v_subj, v_comp)
        || ckp._parent_closure_ttl(v_type, v_subj, v_comp)
        || ckp._stamps_to_ttl(v_subj, ckp._derived_stamps(v_subj, v_type, v_proj,
             NULLIF(trim(COALESCE(current_setting('ckp.requester', true), '')), ''), v_comp));
  v_scratch := pgrdf.add_graph('urn:ckp:validate:'||pg_backend_pid());
  PERFORM pgrdf.clear_graph(v_scratch);
  BEGIN
    PERFORM pgrdf.parse_turtle(v_ttl, v_scratch, 'urn:ckp:validate#');
  EXCEPTION WHEN OTHERS THEN
    PERFORM pgrdf.clear_graph(v_scratch);
    RETURN jsonb_build_object('ok', false, 'error', 'project_error', 'sqlstate', '42704', 'detail', SQLERRM);
  END;

  -- Full native W3C SHACL Core report against the COMPOSED SURFACE -- the graph
  -- ckp.seal actually gates on. This validated against <urn:ckp:%s/kernel/ck>,
  -- which holds a Kernel and three organs and NO shapes: measured on the bench,
  -- 30 triples and 0 sh:targetClass, versus a composed surface of 1258 triples
  -- and 27 targets. Nothing could ever be selected, and the only thing standing
  -- between that and a vacuous conforms:true is the no-target guard.
  -- "validate PREDICTS seal" (pgCK#27) was a slogan on all three axes -- shapes
  -- graph, property map, serializer overload. All three now match seal.
  v_report := pgrdf.validate(v_scratch, v_comp, 'native');
  PERFORM pgrdf.clear_graph(v_scratch);

  -- 0.4.72 — SEVERITY PARITY (validate ⟺ seal, fourth axis). The seal now
  -- refuses on Violations only and surfaces Warnings; a dry-run that reported
  -- conforms=false for a warnings-only body would predict a refusal the seal
  -- does not make — the exact split class this function exists to prevent.
  -- Partition identically: `conforms` reflects Violations; `warnings` carries
  -- the guidance band.
  DECLARE v_viol jsonb; v_warn jsonb; v_ref jsonb;
  BEGIN
    SELECT COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IS DISTINCT FROM 'sh:Warning'
                                           AND r->>'resultSeverity' IS DISTINCT FROM 'sh:Info'), '[]'::jsonb),
           COALESCE(jsonb_agg(r) FILTER (WHERE r->>'resultSeverity' IN ('sh:Warning','sh:Info')), '[]'::jsonb)
      INTO v_viol, v_warn
      FROM jsonb_array_elements(COALESCE(v_report->'results', '[]'::jsonb)) r;
    -- 0.4.112 — PRE: the dry-run answers the REFERENCE questions too, for the
    -- one type whose failures were previously discoverable only downstream.
    -- Same checks the seal reply now carries (AT), so validate PREDICTS seal
    -- holds on the new axis exactly as it holds on shapes. conforms stays
    -- SHAPE-only: the seal does not refuse on reference either (B4), and a
    -- dry-run that predicted a refusal the seal does not make would be the
    -- split class this function exists to prevent.
    IF v_type = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' THEN
      v_ref := ckp._adoption_reference(v_resolved);
      v_warn := v_warn || COALESCE(v_ref->'warnings', '[]'::jsonb);
    END IF;
    RETURN jsonb_build_object('ok', true, 'type', v_type,
      'conforms',   (jsonb_array_length(v_viol) = 0),
      'violations', v_viol,
      'warnings',   v_warn || v_undecl,
      'report',     v_report)
      || CASE WHEN v_ref IS NOT NULL THEN jsonb_build_object('reference', v_ref - 'warnings')
              ELSE '{}'::jsonb END;
  END;
END;
$function$
;

CREATE OR REPLACE FUNCTION ckp.create_typed(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'ckp', 'public', 'pg_temp'
AS $function$
DECLARE
  -- 0.4.51: read the SAME payload shapes ckp.validate_instance reads. It did
  -- COALESCE(p_payload->'body', p_payload) and this did not, so a nested
  -- {body:{type,…}} VALIDATED and then failed to CREATE — validate ⟺ seal
  -- broken at the envelope, one level above where it was broken at the
  -- property map. Both are closed in this version, in the same act, because
  -- fixing one and not the other just moves the disagreement.
  v_in      jsonb := CASE WHEN jsonb_typeof(p_payload->'body') = 'object'
                            AND ((p_payload->'body') ? 'type')
                          THEN p_payload->'body' ELSE p_payload END;
  v_type    text := v_in->>'type';
  v_proj    text := ckp._project();
  -- F-A / P0-C (pgCK#26): identity is SERVER-DERIVED from the verified
  -- connection (the ckp.requester GUC the trusted ingress sets from the
  -- NATS-verified bearer), NEVER the client payload. A payload {sub} is
  -- ignored — it cannot forge created_by or the participant claim. This is
  -- the same rule task.create and notify already carry; the generic path
  -- was the last reader of payload sub (measured: s58's instance.create
  -- case sealed participant:attacker before this fix).
  v_sub     text := current_setting('ckp.requester', true);
  N         text := 'urn:ckp:board/';       -- v3.7 core NS (gate + task.create)
  v_core    text[] := ARRAY['lifecycle_state'];                       -- recognized core keys → core NS
  v_undecl  jsonb  := '[]'::jsonb;                                     -- 0.4.113: undeclared keys, reported not refused
  v_local   text;
  v_ns      text;
  v_iid     text;
  v_propmap jsonb;
  v_body    jsonb;
  v_key     text;
  v_val     jsonb;
  v_keyiri  text;
BEGIN
  IF v_type IS NULL OR btrim(v_type) = '' THEN
    -- 0.4.51 — ABSENT is not the same as PRESENT-BUT-NOT-READABLE-HERE, and the
    -- old error said the first when the second was true. A caller following
    -- JSON-LD habit sends {"@type": …} and is told it gave no type; a caller
    -- nesting {"type": …, "body": {…}} is told the same. Both then re-send the
    -- one field they already sent. pgCK.MCP lost two calls to exactly this
    -- (F9) before reading the spec. Name the shape instead of the field.
    IF p_payload ? '@type' OR (jsonb_typeof(p_payload->'body') = 'object'
                               AND ((p_payload->'body') ? '@type')) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'type_not_readable_here', 'sqlstate', '42704',
        'hint', 'a type WAS supplied, in a position this verb does not read. Accepted: FLAT {"type": "<class IRI>", "<prop>": …}, or nested {"body": {"type": …, "<prop>": …}} — the same two shapes instance.validate reads. NOT accepted: @type, which is never read.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'type_required', 'sqlstate', '22004',
      'hint', 'the payload is flat: {"type": "<class IRI>", "<prop>": …}');
  END IF;
  IF position(':' in v_type) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'type_must_be_iri', 'sqlstate', '22023',
      'hint', 'instance.create {type} must be the full class IRI the kernel declares (sh:targetClass), e.g. urn:ckp:<project>/type/Ship');
  END IF;

  v_local := regexp_replace(v_type, '^.*[/#]', '');
  v_ns    := regexp_replace(v_type, '[^/#]*$', '');
  v_iid   := lower(v_local) || '-' || (extract(epoch from clock_timestamp())*1e9)::bigint::text;

  -- 0.4.51: the SAME map validate_instance uses. It read the kernel graph while
  -- validate read composed, so validate and create could resolve one JSON key to
  -- two different IRIs. See ckp._propmap.
  v_propmap := ckp._propmap(v_type, v_proj);

  v_body := jsonb_build_object('type', v_type, '@id', 'ckp://' || v_local || '#' || v_iid);
  FOR v_key, v_val IN SELECT key, value FROM jsonb_each(v_in)
  LOOP
    CONTINUE WHEN v_key IN ('type', 'sub', '@id', 'participant');     -- control keys, not data (sub/participant: identity is never payload)
    IF position(':' in v_key) > 0 THEN
      v_keyiri := v_key;                                             -- already a full IRI: pass through
      -- 0.4.113 — an IRI the surface does not declare is still a mint; say so.
      IF NOT EXISTS (SELECT 1 FROM jsonb_each_text(v_propmap) m WHERE m.value = v_key) THEN
        v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_keyiri);
      END IF;
    ELSIF v_propmap ? v_key THEN
      v_keyiri := v_propmap->>v_key;                                 -- declared localname -> its path IRI
    ELSIF v_key = ANY(v_core) THEN
      v_keyiri := N || v_key;                                        -- v3.7 core key -> core NS (gate + task.create)
    ELSE
      v_keyiri := v_ns || v_key;                                     -- other undeclared -> under the type's NS
      -- 0.4.113 (finding-1790275356381905000) — MINTED, AND SAID. The seal stands
      -- (B4); the reply carries {code: undeclared_key, key, mintedAs} so a caller
      -- learns the key was never judged. Same band as instance.validate.
      v_undecl := v_undecl || jsonb_build_object('code', 'undeclared_key', 'key', v_key, 'mintedAs', v_keyiri);
    END IF;
    v_body := v_body || jsonb_build_object(v_keyiri, v_val);         -- `->` value: preserves number/bool/object types
  END LOOP;

  v_body := v_body || jsonb_build_object(
    'urn:ckp:board/created_at',
    to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
  IF v_sub IS NOT NULL THEN
    -- created_by from the VERIFIED requester (same shape as task.create), and
    -- the participant claim seal maps to core#participant — also verified.
    v_body := v_body || jsonb_build_object(
      N||'created_by', 'urn:ckp:participant:'||ckp._slug(v_sub),
      'participant', jsonb_build_object('sub', v_sub));
  END IF;

  PERFORM ckp.seal(v_iid, v_body);

  -- 0.4.72: the guidance band rides the reply. ckp.seal parked any
  -- Warning/Info-severity results in a txn-local GUC (cleared at each seal
  -- start); surfacing them here is what makes warning-shapes GUIDANCE instead
  -- of noise — sealed, and told why the fleet would prefer it shaped better.
  -- 0.4.112 — AT: for an Adoption, the reply answers the reference questions
  -- AT THE ACT (operator ruling 2026-09-04: everything needed is in the store
  -- at seal time — one cheap lookup each). WARNINGS, never a gate (B4): the
  -- seal stands; kernels that adopted the obligation pair get refusal there.
  DECLARE v_ref jsonb; v_warnout jsonb;
  BEGIN
    IF v_type = 'https://conceptkernel.org/ontology/v3.11/core#Adoption' THEN
      v_ref := ckp._adoption_reference(v_body);
    END IF;
    v_warnout := COALESCE(NULLIF(current_setting('ckp.last_warnings', true), '')::jsonb, '[]'::jsonb)
              || COALESCE(v_ref->'warnings', '[]'::jsonb)
              || v_undecl;
    RETURN jsonb_build_object('ok', true, 'id', v_iid, 'type', v_type,
      'verified', ckp.verify(v_iid),
      'proof_digest', (SELECT digest FROM ckp.proof WHERE about = v_iid ORDER BY id DESC LIMIT 1))
      || ckp._stamped(v_iid)
      || CASE WHEN jsonb_array_length(v_warnout) > 0
              THEN jsonb_build_object('warnings', v_warnout)
              ELSE '{}'::jsonb END
      || CASE WHEN v_ref IS NOT NULL THEN jsonb_build_object('reference', v_ref - 'warnings')
              ELSE '{}'::jsonb END;
  END;
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM, 'sqlstate', SQLSTATE);
END;
$function$
;

COMMENT ON FUNCTION ckp._ttl_string(text) IS
  'A Turtle double-quoted string literal for p_text: backslash, double quote, newline, '
  'carriage return and tab escaped per the Turtle grammar. Use this — never format(%L), '
  'which is SQL quoting — wherever caller text is written into a Turtle template.';
COMMENT ON FUNCTION ckp._carry_delegated(jsonb, text, text, jsonb) IS
  'The delegate seam of ckp._dispatch_route: seals the request as a spawned ckp:Run created by '
  'the calling seat, answers verb_delegated (0A000) and enqueues the call on '
  'event.kernel.<k>.<verb> naming that Run, so the tool tier can hear it and the ledger records '
  'who asked. Refuses an unattributed call (42501) and a routed verb nobody declared (42704). Internal.';
COMMENT ON FUNCTION ckp.register_delegate_affordance(jsonb, text, integer) IS
  'Apply-time projector for add_affordance {verb, delegate:true}: writes the delegate registry row '
  'and seals the ckp:Affordance in one act. The tool tier hears the call on event.kernel.<k>.<verb> '
  '(see ckp._carry_delegated) and answers by sealing a completed ckp:Run that realizes this @id.';

-- Any function NEW in this version has never been covered by the Ring-1 floor.
-- The closing pass re-asserts owner + REVOKE-from-PUBLIC over everything in ckp,
-- which is the only thing standing between a new SECURITY DEFINER function and
-- PUBLIC EXECUTE — the defect B2 found when `ALL FUNCTIONS` never covered
-- procedures and four routes kept PUBLIC EXECUTE on every upgrade.
CALL ckp._enforce_internal_floor();
