-- s82_ownership_patch_guard.sql — THE TRIPLE A CLIENT CANNOT WRITE (0.4.102).
--
-- WHY THIS EXISTS. The germinate guard (0.4.89) decides who may re-germinate by
-- reading ckp:ownedBy; the apply gate (0.4.99) decides who may enact by reading
-- ckp:ownedBy. But ownedBy itself was an ordinary declared property, so ANY
-- party could rewrite it through instance.update and void both gates in one
-- step — measured on a virgin 0.4.101 (TDD E-4): a non-owner moved a Project
-- from tdd-e4-owner to tdd-e4-attacker with one call. Germination's own comment
-- calls ownedBy "the triple a client cannot write"; this file is what makes
-- that sentence a check instead of a hope.
--
-- The controls, and why each exists:
--   (a) CONTROL   a NON-OWNER's ownedBy patch is refused BY NAME (not_your_record since
--                 0.5.6, and their other patches too) — not by a shape accident.
--   (b) CONTROL   the OWNER's ownedBy patch is ALSO refused. The rule is
--                 "server-derived, no transfer path", not "owner-gated" — an
--                 owner-initiated silent transfer would be an ungoverned
--                 hand-over with no receipt. The lawful transfer is a governed
--                 verb that does not exist yet; its absence is the filed
--                 finding.
--   (c) POSITIVE  an unrelated patch by the owner still lands — the guard is a
--                 gate, not a wall.
--   (d)(e)        a projectKind patch is refused for a stranger and for the owner: it
--                 would loosen who has to agree without anyone agreeing.
--   (f) POSITIVE  (E-5) a patch addressed by the stamped @id form lands
--                 identically to the bare form — one id vocabulary, read and
--                 write alike.
--   (g) CONTROL   an unknown id still refuses unknown_instance and names the
--                 accepted forms — resolution must not blur existence.
\set ON_ERROR_STOP 1

DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r jsonb; v_before text; v_after text; v_who text;
BEGIN
  -- FIXTURE: a Project owned by s82-owner, kind shared. Direct INSERT is the
  -- artifact ritual: the fixture must exist BEFORE the door's rules are
  -- measured, and the door has no verb that writes somebody else's project.
  DELETE FROM ckp.instances WHERE id IN ('s82-proj','s82-plain');
  INSERT INTO ckp.instances(id, body) VALUES
    ('s82-proj', jsonb_build_object('@id','urn:ckp:project:s82','type',C||'Project',
       'http://www.w3.org/2000/01/rdf-schema#label','s82',
       C||'projectKind','shared', C||'ownedBy','urn:ckp:participant:s82-owner'));

  -- (a) non-owner ownedBy patch: refused BY NAME.
  PERFORM set_config('ckp.requester','s82-attacker',true);
  r := ckp.update_typed(jsonb_build_object('id','s82-proj',
        'patch', jsonb_build_object(C||'ownedBy','urn:ckp:participant:s82-attacker')));
  SELECT body->>(C||'ownedBy') INTO v_after FROM ckp.instances WHERE id='s82-proj';
  IF (r->>'ok')::boolean IS TRUE OR v_after <> 'urn:ckp:participant:s82-owner' THEN
    RAISE EXCEPTION 's82 (a) FAIL — a non-owner rewrote ownedBy: %', r;
  END IF;
  IF r->>'error' IS DISTINCT FROM 'not_your_record' OR r->>'kernel' IS DISTINCT FROM 's82' THEN
    RAISE EXCEPTION 's82 (a) FAIL — refused, but NOT by the guard (got %). A control that accepts any failure proves nothing', r->>'error';
  END IF;
  RAISE NOTICE 's82 (a) PASS — non-owner ownedBy patch refused BY NAME (not_your_record)';

  -- (b) the OWNER is refused too: server-derived means server-derived.
  PERFORM set_config('ckp.requester','s82-owner',true);
  r := ckp.update_typed(jsonb_build_object('id','s82-proj',
        'patch', jsonb_build_object(C||'ownedBy','urn:ckp:participant:s82-friend')));
  IF r->>'error' IS DISTINCT FROM 'ownership_not_patchable' THEN
    RAISE EXCEPTION 's82 (b) FAIL — the OWNER patched ownedBy (got %): an ungoverned transfer path with no receipt', COALESCE(r->>'error','ok');
  END IF;
  RAISE NOTICE 's82 (b) PASS — the owner is refused too: a patch is not a handover';

  -- (c) the guard is a gate, not a wall: an unrelated patch still lands.
  r := ckp.update_typed(jsonb_build_object('id','s82-proj',
        'patch', jsonb_build_object('http://www.w3.org/2000/01/rdf-schema#label','s82-relabelled')));
  IF (r->>'ok')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 's82 (c) FAIL — an unrelated patch was refused (%): the guard over-blocks', r->>'error';
  END IF;
  RAISE NOTICE 's82 (c) PASS — an unrelated patch by the owner lands: a gate, not a wall';

  -- (d) + (e) the kind of an older project says who has to agree: nobody patches it, its
  -- owner neither. That changes as the rule of the kernel.
  FOREACH v_who IN ARRAY ARRAY['s82-attacker','s82-owner'] LOOP
    PERFORM set_config('ckp.requester',v_who,true);
    r := ckp.update_typed(jsonb_build_object('id','s82-proj',
          'patch', jsonb_build_object(C||'projectKind','personal')));
    SELECT body->>(C||'projectKind') INTO v_after FROM ckp.instances WHERE id='s82-proj';
    IF v_after <> 'shared' OR (v_who = 's82-attacker' AND r->>'error' IS DISTINCT FROM 'not_your_record')
       OR (v_who = 's82-owner' AND (r->>'error' IS DISTINCT FROM 'kind_not_patchable' OR r->>'hint' NOT LIKE '%set_kernel_policy%')) THEN
      RAISE EXCEPTION 's82 (d) FAIL — % loosened the rule with a plain patch, or was refused for another reason: %', v_who, r;
    END IF;
  END LOOP;
  RAISE NOTICE 's82 (d)(e) PASS — neither a stranger nor the owner patches projectKind: the rule changes through set_kernel_policy';

  -- (f) E-5: the stamped @id form patches identically to the bare form. The
  -- fixture is a full KernelShape-satisfying Kernel — an admitted type — so the
  -- re-seal gate is not what this control measures (the first draft used an
  -- unadmitted type and failed on admission: the E-3 fixture trap, again).
  INSERT INTO ckp.instances(id, body) VALUES
    ('s82-plain', jsonb_build_object('@id','urn:ckp:s82plain/kernel','type',C||'Kernel',
       'http://www.w3.org/2000/01/rdf-schema#label','s82-plain',
       C||'epoch',0, C||'inProject','urn:ckp:project:s82plain', C||'transportSegment','s82plain',
       C||'hasOrgan', jsonb_build_array('urn:ckp:s82plain/organ/ck','urn:ckp:s82plain/organ/tool','urn:ckp:s82plain/organ/data')));
  r := ckp.update_typed(jsonb_build_object('id','urn:ckp:s82plain/kernel',
        'patch', jsonb_build_object('http://www.w3.org/2000/01/rdf-schema#label','s82-atid')));
  SELECT body->>'http://www.w3.org/2000/01/rdf-schema#label' INTO v_after FROM ckp.instances WHERE id='s82-plain';
  IF (r->>'ok')::boolean IS NOT TRUE OR v_after <> 's82-atid' THEN
    RAISE EXCEPTION 's82 (f) FAIL — the @id form does not patch (%): read and write disagree about the id vocabulary', COALESCE(r->>'error','?');
  END IF;
  RAISE NOTICE 's82 (f) PASS — the stamped @id form patches identically to the bare form';

  -- (g) an unknown id still refuses, naming the accepted forms.
  r := ckp.update_typed(jsonb_build_object('id','ckp://Kernel#s82-never-existed',
        'patch', jsonb_build_object('urn:ckp:s82/type/note','x')));
  IF r->>'error' IS DISTINCT FROM 'unknown_instance' OR r->>'hint' IS NULL THEN
    RAISE EXCEPTION 's82 (g) FAIL — unknown id must refuse unknown_instance WITH the accepted forms named: %', r;
  END IF;
  RAISE NOTICE 's82 (g) PASS — an unknown id refuses unknown_instance and names the accepted forms';

  DELETE FROM ckp.instances WHERE id IN ('s82-proj','s82-plain');
END $$;

-- (h) APPLYING DECIDES NOTHING. A stranger proposes a change of an owned kernel, votes for it
-- and applies it: one voice, never the owner's. Nothing takes effect until the owner agrees, and
-- then it does so in that call.
DO $$
DECLARE
  C text := 'https://conceptkernel.org/ontology/v3.11/core#';
  r_p jsonb; r_v jsonb; r jsonb; r2 jsonb;
BEGIN
  PERFORM set_config('ckp.requester','s82-owner',true);
  r := ckp.germinate_kernel('s82-owned');
  IF (r->>'ok')::boolean IS NOT TRUE THEN RAISE EXCEPTION 's82 (h) FIXTURE FAIL — no kernel: %', r; END IF;

  PERFORM set_config('ckp.requester','s82-stranger',true);
  r_p := ckp.propose_change('s82-owned', jsonb_build_object('op','add_class',
           'detail', jsonb_build_object('class','urn:ckp:s82-owned/type/S82Exercise')));
  IF r_p->>'state' IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 's82 (h) FAIL — a stranger''s proposal: %', r_p; END IF;
  r_v := ckp.vote(jsonb_build_object('about', r_p->>'proposal_iri', 'value','approve'));
  r := ckp.apply(jsonb_build_object('about', r_p->>'proposal_iri'));
  IF r_v->>'state' IS DISTINCT FROM 'pending' OR r->>'error' IS DISTINCT FROM 'quorum_not_met' THEN
    RAISE EXCEPTION 's82 (h) FAIL — a STRANGER put a change of an owned kernel in force: vote %, apply %', r_v, r; END IF;

  PERFORM set_config('ckp.requester','s82-owner',true);
  r2 := ckp.vote(jsonb_build_object('about', r_p->>'proposal_iri', 'value','approve'));
  IF r2->>'state' IS DISTINCT FROM 'applied' THEN
    RAISE EXCEPTION 's82 (h) FAIL — the OWNER''s own yes did not settle it: %', r2; END IF;
  RAISE NOTICE 's82 (h) PASS — a stranger''s vote and apply move nothing; the owner''s yes puts it in force (epoch %)', r2->>'epoch';
END $$;

\echo 's82 PASS — ownedBy unpatchable by anyone, projectKind unpatchable by anyone, one id vocabulary, and applying decides nothing'
