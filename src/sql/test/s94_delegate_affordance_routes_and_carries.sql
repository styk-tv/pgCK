-- s94 — A DELEGATED VERB ROUTES, AND THE CALL IS CARRIED TO THE TOOL TIER
--
-- 0.4.113. finding-1790274701975363000 (ck-dev, 2026-09-24): a sealed delegate
-- core#Affordance answered unknown_affordance 42704, not verb_delegated 0A000,
-- and no frame crossed event.kernel.<k>.> — the door had a vocabulary for a
-- delegated verb (delegate, inTopic, outTopic, 0A000) and no path that routed
-- one. Two causes, both here: (1) ckp._dispatch_route resolves ONLY the
-- registry, and no door path could write a delegate=true row — propose_change
-- refused add_affordance without detail.query; (2) even a reached 0A000 branch
-- CARRIED NOTHING: the reply named the tool tier and nobody told the tool.
--
-- The law kept: the registry stays the SOLE routing authority — a declaration
-- sealed outside governance is a fact, not a route (a). The route opened: a
-- governed add_affordance with delegate:true and no query registers the row AND
-- seals the declaration in one apply, both halves or neither (b, d). The call
-- carried: the delegate branch answers 0A000 AND enqueues ONE frame on
-- event.kernel.<k>.<verb> — the subject family every seat of that kernel can
-- already subscribe to — with {verb, payload, requester, kernel, req,
-- affordance, at} and X-User-ID = the CALLING seat (e, f). Agreed line with the
-- harness kernel (ckh) and the reviewing seat, 2026-09-24.
--
-- The request is ATTRIBUTED (e, g). A frame is not a fact: the outbox row is
-- deleted on drain, so a call with effects in the tool tier left no sealed
-- record of who asked — the serving kernel's Run says who DID it. Before the
-- frame, the carrier seals a spawned ckp:Run (createdBy the calling seat,
-- producedBy the serving kernel's law, realizes the routed Affordance) and the
-- frame carries its @id under `run`, additive to the agreed keys. The frame's
-- outbox row references THAT Run's ledger row, so every call has its own.
--
-- quorum 1 throughout: this is REHEARSAL of governance, said out loud.
\set ON_ERROR_STOP 1

DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r jsonb; v_pid text; v_aff jsonb; v_row record; v_applied jsonb; v_ob record; v_body jsonb; n int;
BEGIN
  PERFORM set_config('ckp.requester', 'svc:s94', true);
  DELETE FROM ckp.affordance_registry WHERE kernel = 's94k';
  r := ckp.germinate_kernel('s94k', 's94', 'personal');
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 FIXTURE FAIL — germination refused: %', r; END IF;
  PERFORM set_config('ckp.project', 's94k', true);

  -- (a) NEGATIVE CONTROL — a declaration sealed via instance.create is NOT a route.
  r := ckp.dispatch('instance.create', jsonb_build_object(
    'type', C||'Affordance',
    'inTopic', 'input.kernel.s94k.action.s94.unrouted', 'outTopic', 'result.kernel.s94k.s94.unrouted',
    'plane', 'instance', 'delegate', true, 'derivedBy', 'urn:ckp:s94k/organ/tool',
    'affordanceName', 's94.unrouted'));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (a) FIXTURE FAIL — the unrouted declaration would not seal: %', r; END IF;
  r := ckp.dispatch('s94.unrouted', jsonb_build_object('s94:path', 'x'));
  IF r->>'error' IS DISTINCT FROM 'unknown_affordance' THEN
    RAISE EXCEPTION 's94 (a) FAIL — an instance.create''d Affordance became a route: %', r; END IF;
  RAISE NOTICE 's94 (a) PASS — a declaration sealed outside governance is a fact, not a route';

  -- (b) a delegate WITHOUT a query is accepted at PROPOSE.
  r := ckp.dispatch('kernel.propose_change', jsonb_build_object(
    'op', 'add_affordance', 'about', 'urn:ckp:s94k/kernel/ck', 'requires_quorum', 1,
    'detail', jsonb_build_object('verb', 's94.mk', 'delegate', true)));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (b) FAIL — a delegate without a query was refused at propose: %', r; END IF;
  v_pid := r->>'proposal_iri';
  -- 0.5.2: a personal kernel settles its own bot's proposal in the same call.
  v_applied := r->'applied';
  RAISE NOTICE 's94 (b) PASS — add_affordance {verb, delegate:true} proposes';

  -- (c) NEGATIVE CONTROL — a delegate WITH a query is refused: the tool computes, the
  -- substrate does not hold a body for it.
  r := ckp.dispatch('kernel.propose_change', jsonb_build_object(
    'op', 'add_affordance', 'about', 'urn:ckp:s94k/kernel/ck', 'requires_quorum', 1,
    'detail', jsonb_build_object('verb', 's94.both', 'delegate', true, 'query', 'SELECT 1')));
  IF r->>'error' IS DISTINCT FROM 'delegate_carries_no_query' OR (r->>'refused')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (c) FAIL — delegate+query was not refused by name: %', r; END IF;
  RAISE NOTICE 's94 (c) PASS — a delegate carrying a query is refused with the clause named';

  -- (d) BOTH HALVES IN ONE ACT. The older vote + apply that follow still answer ok.
  r := ckp.dispatch('kernel.vote', jsonb_build_object('about', v_pid, 'value', 'approve'));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (d) FIXTURE FAIL — vote refused: %', r; END IF;
  r := ckp.dispatch('kernel.apply', jsonb_build_object('about', v_pid));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (d) FAIL — apply refused: %', r; END IF;
  IF v_applied->>'delegate_affordance' IS DISTINCT FROM 's94.mk' THEN
    RAISE EXCEPTION 's94 (d) FAIL — the enactment did not report the delegate registration: %', v_applied; END IF;
  SELECT * INTO v_row FROM ckp.affordance_registry WHERE kernel = 's94k' AND verb = 's94.mk';
  IF v_row IS NULL THEN
    RAISE EXCEPTION 's94 (d) FAIL — no registry row: the verb does not route'; END IF;
  IF v_row.delegate IS NOT TRUE OR v_row.in_topic IS DISTINCT FROM 'input.kernel.s94k.action.s94.mk'
     OR v_row.out_topic IS DISTINCT FROM 'result.kernel.s94k.s94.mk' THEN
    RAISE EXCEPTION 's94 (d) FAIL — the row is not a delegate with the declared topics: delegate=% in=% out=%',
      v_row.delegate, v_row.in_topic, v_row.out_topic; END IF;
  SELECT i.body INTO v_aff FROM ckp.instances i
   WHERE i.body->>'@id' = 'ckp://Affordance#s94k.s94.mk' AND i.body->>'type' = C||'Affordance';
  IF v_aff IS NULL THEN
    RAISE EXCEPTION 's94 (d) FAIL — the routed delegate did not seal its declaration: the #56 gap regrown'; END IF;
  IF (v_aff->>(C||'delegate'))::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (d) FAIL — the declaration does not say delegate'; END IF;
  IF v_aff->>(C||'conformsToShape') IS DISTINCT FROM C||'AffordanceShape' THEN
    RAISE EXCEPTION 's94 (d) FAIL — the declaration was not judged by AffordanceShape (M4 = %)', v_aff->>(C||'conformsToShape'); END IF;
  IF NOT EXISTS (SELECT 1 FROM ckp.instances m
                  WHERE m.body->>'@id' = v_aff->>(C||'derivedBy') AND m.body->>'type' = C||'Materialization') THEN
    RAISE EXCEPTION 's94 (d) FAIL — derivedBy % is not a sealed Materialization', v_aff->>(C||'derivedBy'); END IF;
  RAISE NOTICE 's94 (d) PASS — one apply: a delegate registry row AND a judged core#Affordance whose derivedBy resolves';

  -- (e) DISPATCH ANSWERS 0A000 AND CARRIES THE CALL. The caller's identity is a
  -- different seat than the kernel's own — the harness refuses its own acts.
  PERFORM set_config('ckp.requester', 'svc:s94-caller', true);
  DELETE FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk';
  r := ckp.dispatch('s94.mk', jsonb_build_object('s94:path', 'proj/final', 'req', 's94-req-1'));
  IF r->>'sqlstate' IS DISTINCT FROM '0A000' OR r->>'error' IS DISTINCT FROM 'verb_delegated'
     OR (r->>'delegate')::boolean IS NOT TRUE OR (r->>'refused')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (e) FAIL — the routed delegate did not answer verb_delegated 0A000: %', r; END IF;
  IF r->>'carriedOn' IS DISTINCT FROM 'event.kernel.s94k.s94.mk' THEN
    RAISE EXCEPTION 's94 (e) FAIL — the reply does not say where the call was carried: %', r; END IF;
  SELECT * INTO v_ob FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk' ORDER BY seq DESC LIMIT 1;
  IF v_ob IS NULL THEN
    RAISE EXCEPTION 's94 (e) FAIL — 0A000 answered but nothing was carried: the tool tier can never hear this call'; END IF;
  v_body := convert_from(v_ob.payload, 'UTF8')::jsonb;
  IF v_body->>'verb' IS DISTINCT FROM 's94.mk' OR v_body->>'kernel' IS DISTINCT FROM 's94k'
     OR v_body->'payload'->>'s94:path' IS DISTINCT FROM 'proj/final'
     OR v_body->'payload' ? 'req'
     OR v_body->>'req' IS DISTINCT FROM 's94-req-1'
     OR v_body->>'affordance' IS DISTINCT FROM 'ckp://Affordance#s94k.s94.mk'
     OR v_body->>'requester' IS DISTINCT FROM 'urn:ckp:participant:'||ckp._slug('svc:s94-caller')
     OR v_body->>'at' IS NULL THEN
    RAISE EXCEPTION 's94 (e) FAIL — the carried frame is not the agreed line: %', v_body; END IF;
  IF v_ob.headers->>'X-User-ID' IS DISTINCT FROM 'svc:s94-caller' OR v_ob.headers->>'Ck-Req' IS DISTINCT FROM 's94-req-1' THEN
    RAISE EXCEPTION 's94 (e) FAIL — headers must name the CALLING seat and the req: %', v_ob.headers; END IF;
  -- the request is a SEALED, ATTRIBUTED fact, and the frame names it.
  IF COALESCE(v_body->>'run', '') = '' OR r->>'run' IS DISTINCT FROM v_body->>'run' THEN
    RAISE EXCEPTION 's94 (e) FAIL — no spawned Run named on the frame, or reply and frame disagree: reply % frame %', r->>'run', v_body->>'run'; END IF;
  SELECT i.body INTO v_aff FROM ckp.instances i WHERE i.body->>'@id' = v_body->>'run';
  IF v_aff IS NULL OR v_aff->>'type' IS DISTINCT FROM C||'Run' THEN
    RAISE EXCEPTION 's94 (e) FAIL — the frame names % but no ckp:Run is sealed there: the request left no record', v_body->>'run'; END IF;
  IF v_aff->>(C||'createdBy') IS DISTINCT FROM 'urn:ckp:participant:'||ckp._slug('svc:s94-caller')
     OR v_aff->>(C||'producedBy') IS DISTINCT FROM 'urn:ckp:s94k/kernel/ck'
     OR v_aff->>(C||'realizes') IS DISTINCT FROM 'ckp://Affordance#s94k.s94.mk'
     OR v_aff->>(C||'runOf') IS DISTINCT FROM 'urn:ckp:s94k/kernel/ck'
     OR v_aff->>(C||'runState') IS DISTINCT FROM 'spawned'
     OR v_aff->>(C||'conformsToShape') IS DISTINCT FROM C||'RunShape' THEN
    RAISE EXCEPTION 's94 (e) FAIL — the spawned Run does not attribute the request to the caller under the serving kernel''s law: %', v_aff; END IF;
  IF v_ob.ledger_seq IS DISTINCT FROM (SELECT max(l.seq) FROM ckp.ledger l JOIN ckp.instances i ON i.id = l.instance_id
                                         WHERE i.body->>'@id' = v_body->>'run') THEN
    RAISE EXCEPTION 's94 (e) FAIL — the frame''s outbox row does not reference the call''s own Run'; END IF;
  RAISE NOTICE 's94 (e) PASS — verb_delegated 0A000; a spawned Run sealed as the caller; ONE frame on event.kernel.s94k.s94.mk carrying the agreed line plus that Run, X-User-ID = the caller';

  -- (f) a caller that sends no req still gets a dedupe key, minted by the door.
  DELETE FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk';
  r := ckp.dispatch('s94.mk', jsonb_build_object('s94:path', 'proj/other'));
  SELECT * INTO v_ob FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk' ORDER BY seq DESC LIMIT 1;
  v_body := convert_from(v_ob.payload, 'UTF8')::jsonb;
  IF COALESCE(v_body->>'req', '') = '' OR r->>'req' IS DISTINCT FROM v_body->>'req' THEN
    RAISE EXCEPTION 's94 (f) FAIL — no req on the carried frame, or reply and frame disagree: reply % frame %', r->>'req', v_body->>'req'; END IF;
  SELECT count(*) INTO n FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk';
  IF n <> 1 THEN RAISE EXCEPTION 's94 (f) FAIL — % frames for one call', n; END IF;
  RAISE NOTICE 's94 (f) PASS — a req is minted when absent, echoed in the reply, one frame per call';

  -- (g) NEGATIVE CONTROL — an unattributed call carries nothing and seals nothing.
  DELETE FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk';
  SELECT count(*) INTO n FROM ckp.instances WHERE body->>'type' = C||'Run' AND body->>(C||'realizes') = 'ckp://Affordance#s94k.s94.mk';
  PERFORM set_config('ckp.requester', '', true);
  r := ckp.dispatch('s94.mk', jsonb_build_object('s94:path', 'proj/anon'));
  PERFORM set_config('ckp.requester', 'svc:s94', true);
  IF r->>'error' IS DISTINCT FROM 'unattributed_call' OR r->>'sqlstate' IS DISTINCT FROM '42501' OR (r->>'refused')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's94 (g) FAIL — an unattributed delegated call was not refused by name: %', r; END IF;
  IF EXISTS (SELECT 1 FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk')
     OR (SELECT count(*) FROM ckp.instances WHERE body->>'type' = C||'Run' AND body->>(C||'realizes') = 'ckp://Affordance#s94k.s94.mk') <> n THEN
    RAISE EXCEPTION 's94 (g) FAIL — the refused call still carried a frame or sealed a Run'; END IF;
  RAISE NOTICE 's94 (g) PASS — no identity, no carry, no Run';

  DELETE FROM ckp.outbox WHERE subject = 'event.kernel.s94k.s94.mk';
END $$;

\echo 's94 PASS — a governed delegate routes with both halves in one act; the request seals as the caller and is carried on event.kernel.<k>.<verb>; a bare declaration stays a fact, not a route'
