-- s108_one_check_for_the_proofs.sql — THE LEDGER ENTRY AND ITS PROOFS ARE JUDGED TOGETHER (0.6.0).
--
-- Each record is judged by its kernel's rules, and then its ledger entry and every proof by the
-- law. A check of the law costs the same for one of them as for all, so there is one. When it
-- says no, they are judged one by one, and the refusal names the one that failed.
-- 0.6.4: and with the record itself, where neither can change what is said about the other.
-- 0.6.5: a record that is refused, or taken with a warning, is not checked again either.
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

-- 1. One check for a record, and the rows it always had.
DO $$
DECLARE v_was bigint; v jsonb; v_id text;
BEGIN
  PERFORM pg_temp.as_s108();
  v_was := pg_temp.checks(); v := pg_temp.record('plain');
  IF v->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 's108 FAIL (1): %', v; END IF;
  IF pg_temp.checks() - v_was <> 1 THEN RAISE EXCEPTION 's108 FAIL (1): a claim takes % checks instead of 1', pg_temp.checks() - v_was; END IF;
  RAISE NOTICE 's108 PASS (a claim takes one check: the record, its entry and the proof)';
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

-- 4. What stands beside a record says nothing about it. Each of these is refused or taken as if it were alone.
BEGIN;
SELECT ckp._composed_shapes('s108') \g /dev/null
SELECT pgrdf.add_graph('urn:ckp:s108/kernel/ck') \g /dev/null
DO $$
DECLARE
  P text := '@prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> . @prefix sh: <http://www.w3.org/ns/shacl#> . @prefix owl: <http://www.w3.org/2002/07/owl#> . @prefix snx: <http://www.w3.org/ns/shacl-node-expr#> . @prefix : <urn:s108/> . :Cup a owl:Class . ';
  v record; v_text text; v_was bigint; v_n bigint; v_id text; i int := 0;
BEGIN
  FOR v IN SELECT * FROM (VALUES
      ('all in order',                            ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :size ; sh:minCount 1 ] .',                                        '{"urn:s108/size": "3"}',  1, NULL),
      ('something is missing',                    ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :size ; sh:minCount 1 ] .',                                        '{}',                      1, 'MinCount'),
      ('it has to be spoken about',               ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path [ sh:inversePath ckp:about ] ; sh:minCount 1 ] .',                 '{}',                      1, 'MinCount'),
      ('it must not be spoken about',             ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path [ sh:inversePath ckp:about ] ; sh:maxCount 0 ] .',                 '{}',                      2, NULL),
      ('it names an entry, its own',              ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :in ; sh:class ckp:LedgerEntry ] .',                               '{"urn:s108/in": "urn:ckp:led:@"}', 1, 'Class'),
      ('a proof, its own',                        ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path ( :in ckp:method ) ; sh:minCount 1 ] .',                           '{"urn:s108/in": "urn:ckp:prf:@"}', 1, 'MinCount'),
      ('a question about everything',             ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:sparql [ sh:message "no proof" ; sh:select "SELECT $this WHERE { $this a <urn:s108/Cup> . FILTER NOT EXISTS { ?p a <https://conceptkernel.org/ontology/v3.11/core#Proof> } }" ] .', '{}', 1, 'no proof'),
      ('a rule about what is spoken about',       ':S a sh:NodeShape ; sh:targetObjectsOf ckp:about ; sh:property [ sh:path :never ; sh:minCount 1 ] .',                               '{}',                      2, NULL),
      ('the kernel has a rule about proofs',      ':S a sh:NodeShape ; sh:targetClass ckp:Proof ; sh:property [ sh:path ckp:method ; sh:in ( "none" ) ] .',                           '{}',                      3, NULL),
      ('the engine stops at a rule about proofs',  ':S a sh:NodeShape ; sh:targetClass ckp:Proof ; sh:property [ sh:path ckp:method ; sh:property [ sh:path :p ; sh:lessThan :q ] ] .', '{}',                    2, NULL),
      ('a rule that is off while there is an entry', ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :size ; sh:minCount 1 ] ; sh:deactivated [ snx:exists [ snx:instancesOf ckp:LedgerEntry ] ] .', '{}', 1, 'MinCount'),
      ('only a warning',                          ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :size ; sh:minCount 1 ; sh:severity sh:Warning ] .',                '{}',                      1, NULL),
      ('both, beside a rule about what is spoken about', ':S a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :size ; sh:minCount 1 ] . :O a sh:NodeShape ; sh:targetObjectsOf ckp:about ; sh:property [ sh:path :never ; sh:minCount 1 ; sh:severity sh:Warning ] .', '{}', 2, 'MinCount')
    ) t(what, rule, body, checks, says) LOOP
    i := i + 1; v_id := 's108-cup-'||i; v_n := (SELECT count(*) FROM ckp.ledger);
    BEGIN
      PERFORM pg_temp.as_s108();
      PERFORM pgrdf.parse_turtle(P||v.rule, pgrdf.graph_id('urn:ckp:s108/kernel/ck'));
      v_was := pg_temp.checks(); v_text := NULL;
      BEGIN
        PERFORM ckp.seal(v_id, jsonb_build_object('type', 'urn:s108/Cup', '@id', 'urn:ckp:instance:'||v_id) || replace(v.body, '@', v_id)::jsonb);
      EXCEPTION WHEN OTHERS THEN v_text := SQLERRM; END;
      IF v.says IS NULL AND (v_text IS NOT NULL OR (SELECT count(*) FROM ckp.ledger) <> v_n + 1 OR (SELECT count(*) FROM ckp.proof WHERE about = v_id) <> 1 OR NOT ckp.verify(v_id)
           OR (current_setting('ckp.last_warnings', true) LIKE '%MinCount%') IS DISTINCT FROM (v.what = 'only a warning')) THEN v_text := concat_ws(' ', 'not taken as it should be:', v_text, current_setting('ckp.last_warnings', true));
      ELSIF v.says IS NOT NULL AND (v_text IS NULL OR v_text NOT LIKE '%composed shape gate%'||v.says||'%') THEN v_text := concat_ws(' ', 'not refused as it should be:', v_text);
      ELSIF pg_temp.checks() - v_was <> v.checks THEN v_text := format('%s checks instead of %s', pg_temp.checks() - v_was, v.checks);
      ELSE v_text := 'as it should'; END IF;
      RAISE EXCEPTION '%', v_text;   -- takes the rule and the record back
    EXCEPTION WHEN OTHERS THEN v_text := SQLERRM; END;
    PERFORM pgrdf.shmem_reset();
    IF v_text <> 'as it should' THEN RAISE EXCEPTION 's108 FAIL (4, %): %', v.what, v_text; END IF;
    RAISE NOTICE 's108 PASS (%: %)', v.what, CASE WHEN v.says IS NULL THEN 'taken' ELSE 'refused' END;
  END LOOP;
END $$;
ROLLBACK;
SELECT pgrdf.shmem_reset() \g /dev/null

-- 5. Rules put together at random, each with a record it refuses. What the door writes beside it changes that for none.
CREATE FUNCTION pg_temp.put(p_name text, p_ttl text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE g bigint := pgrdf.add_graph('urn:s108:'||p_name);
BEGIN
  PERFORM pgrdf.clear_graph(g);
  PERFORM pgrdf.parse_turtle('@prefix ckp: <https://conceptkernel.org/ontology/v3.11/core#> . @prefix sh: <http://www.w3.org/ns/shacl#> . @prefix xsd: <http://www.w3.org/2001/XMLSchema#> . @prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix : <urn:s108/> . '||p_ttl, g);
  RETURN g;
END $$;
CREATE TEMP TABLE pieces(n int, rules text, record text);
INSERT INTO pieces VALUES
  (21, ':S1 a sh:NodeShape ; sh:targetObjectsOf ckp:about ; sh:property [ sh:path [ sh:zeroOrMorePath rdf:type ] ; sh:class rdfs:Resource ; sh:node [ sh:nodeKind sh:IRI ] ] .', ':r a :Cup . :r ckp:about ckp:Proof . :r :q ckp:Proof .'),
  (126, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:not [ sh:nodeKind sh:Literal ] ; sh:minLength 12 .', ':r a :Cup . :r :p :Cup . :r ckp:about ckp:LedgerEntry . :r rdfs:subClassOf :Cup .'),
  (210, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:xone ( [ sh:nodeKind sh:IRI ] [ sh:nodeKind sh:Literal ] ) ; sh:nodeKind sh:Literal .', ':r a :Cup . :r :q ckp:Proof . :r :p :Cup . :r ckp:about ckp:Proof .'),
  (252, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:hasValue 3 ; sh:in ( 1 "hmac+sha256" "a" 3 ) .', ':r a :Cup . :r :q 1 .'),
  (329, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:xone ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup . :r ckp:about :r . :r ckp:about ckp:Proof .'),
  (350, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:datatype xsd:string ; sh:xone ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup . :r :p ckp:Proof . :r :p :r . :r :p "a"@en .'),
  (483, ':S1 a sh:NodeShape ; sh:targetObjectsOf ckp:about ; sh:in ( ckp:LedgerEntry :x 1 :r ) .', ':r a :Cup . :r :p ckp:Proof . :r :p ckp:LedgerEntry . :r ckp:about ckp:Proof . :r :q :Cup .'),
  (532, ':S1 a sh:NodeShape ; sh:targetObjectsOf ckp:about ; sh:in ( ckp:Proof "a" :Cup "hmac+sha256" ) ; sh:nodeKind sh:IRI .', ':r a :Cup . :r ckp:about :r .'),
  (679, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:and ( [ sh:nodeKind sh:Literal ] :S2 ) . :S2 a sh:NodeShape ; sh:closed true ; sh:ignoredProperties ( :q ckp:about ) .', ':r a :Cup . :r :p :Cup .'),
  (763, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:node [ sh:nodeKind sh:Literal ] ; sh:closed true ; sh:ignoredProperties ( :p ckp:method ) .', ':r a :Cup . :r ckp:about :r . :r :p "a"@en .'),
  (868, ':S1 a sh:NodeShape ; sh:targetObjectsOf :p ; sh:node [ sh:nodeKind sh:Literal ] .', ':r a :Cup . :r :p :x . :r :p 3 .'),
  (980, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:severity sh:Warning ; sh:or ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup . :r rdfs:subClassOf :r . :r :p "a"@en . :r :q :Cup .'),
  (1134, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:or ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup .'),
  (1267, ':S1 a sh:NodeShape ; sh:targetSubjectsOf ckp:about ; sh:nodeKind sh:BlankNodeOrIRI ; sh:in ( "a"@en ckp:Proof :Cup 1 ) .', ':r a :Cup . :r :p :Cup . :r :q :x . :r ckp:about ckp:Proof . :r :p ckp:Proof . :r :q 1 .'),
  (1414, ':S1 a sh:NodeShape ; sh:targetObjectsOf :p ; sh:hasValue "a" ; sh:datatype xsd:integer .', ':r a :Cup . :r :p ckp:LedgerEntry . :r :p :Cup . :r rdfs:subClassOf ckp:Proof . :r :p 3 .'),
  (1456, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:severity sh:Warning ; sh:in ( :r 3 "hmac+sha256" ckp:LedgerEntry ) .', ':r a :Cup . :r ckp:about ckp:LedgerEntry . :r rdfs:subClassOf :Cup . :r :p ckp:Proof .'),
  (1498, ':S1 a sh:NodeShape ; sh:targetClass :K ; sh:not [ sh:nodeKind sh:Literal ] ; sh:property [ sh:path [ sh:zeroOrMorePath ckp:about ] ; sh:minLength 6 ] . :S2 a sh:NodeShape ; sh:targetClass :Cup ; sh:nodeKind sh:Literal .', ':r a :Cup . :r ckp:about :r . :r :q :x .'),
  (1533, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path :p ; sh:and ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) ; sh:equals rdf:type ] .', ':r a :Cup . :r ckp:about ckp:Proof .'),
  (1589, ':S1 a sh:NodeShape ; sh:targetSubjectsOf :p ; sh:minLength 1 ; sh:in ( "hmac+sha256" "a"@en ckp:LedgerEntry ckp:Proof ) . :S2 a sh:NodeShape ; sh:property [ sh:path [ sh:alternativePath ( :p :q ) ] ; sh:minLength 4 ] .', ':r a :Cup . :r :p :Cup .'),
  (1617, ':S1 a sh:NodeShape ; sh:targetSubjectsOf :p ; sh:node [ sh:nodeKind sh:Literal ] . :S2 a sh:NodeShape ; sh:node [ sh:nodeKind sh:Literal ] ; sh:in ( 3 "a" "hmac+sha256" ckp:LedgerEntry ) .', ':r a :Cup . :r a :x . :r :p :x .'),
  (1652, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:or ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup . :r :q :r . :r :p :Cup .'),
  (1659, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:in ( :x 1 :Cup 3 ) ; sh:property [ sh:path ( :q :q ) ; sh:node [ sh:nodeKind sh:Literal ] ] .', ':r a :Cup . :r :p ckp:LedgerEntry . :r rdfs:subClassOf :x . :r :p "a" .'),
  (1743, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:nodeKind sh:Literal ; sh:and ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup .'),
  (1890, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:severity sh:Warning ; sh:property [ sh:path [ sh:zeroOrMorePath rdf:type ] ; sh:hasValue 1 ] .', ':r a :Cup . :r a ckp:LedgerEntry . :r :p ckp:Proof . :r :p :Cup . :r :q "hmac+sha256" .'),
  (1946, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:property [ sh:path ( ckp:about rdf:type ) ; sh:equals :q ; sh:hasValue ckp:LedgerEntry ] . :S2 a sh:NodeShape ; sh:nodeKind sh:Literal ; sh:hasValue ckp:Proof .', ':r a :Cup .'),
  (1981, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:hasValue "a"@en ; sh:not [ sh:nodeKind sh:Literal ] .', ':r a :Cup . :r :q :r . :r :p ckp:Proof . :r :p "a"@en .'),
  (2030, ':S1 a sh:NodeShape ; sh:targetClass ckp:Proof ; sh:closed true ; sh:ignoredProperties ( rdf:type ckp:method ) .', ':r a :Cup . :r a ckp:Proof . :r a :x . :r :p :x . :r :p ckp:Proof .'),
  (2079, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:class :K .', ':r a :Cup . :r a :r . :r :q :Cup .'),
  (2170, ':S1 a sh:NodeShape ; sh:targetObjectsOf rdf:type ; sh:or ( [ sh:nodeKind sh:Literal ] [ sh:nodeKind sh:Literal ] ) .', ':r a :Cup . :r :p :r . :r :q ckp:LedgerEntry .'),
  (2212, ':S1 a sh:NodeShape ; sh:targetClass :Cup ; sh:not :S3 . :S2 a sh:NodeShape ; sh:targetClass :Cup ; sh:node :S3 . :S3 a sh:NodeShape ; sh:severity sh:Warning ; sh:class :K .', ':r a :Cup . :r a ckp:Proof . :r ckp:about ckp:Proof . :r :p "hmac+sha256" .');
DO $$
DECLARE
  v record; g int; alone jsonb; beside jsonb; e jsonb := ckp._entry('urn:s108/r', '{}', 'k', NULL, now(), NULL); v_n int := 0;
BEGIN
  FOR v IN SELECT * FROM pieces ORDER BY n LOOP
    g := pg_temp.put('rules', v.rules);
    IF NOT ckp._only_forward(g) THEN RAISE EXCEPTION 's108 FAIL (5, %): these rules only look forward: %', v.n, v.rules; END IF;
    alone  := pgrdf.validate(pg_temp.put('data', v.record), g)->'results';
    beside := pgrdf.validate(pg_temp.put('data', concat_ws(' ', v.record, e->'ops'->>0, e->'ops'->>1)), g)->'results';
    IF jsonb_array_length(alone) = 0 OR EXISTS (SELECT x - 'resultMessage' FROM jsonb_array_elements(alone) x EXCEPT SELECT x - 'resultMessage' FROM jsonb_array_elements(beside) x) THEN
      RAISE EXCEPTION 's108 FAIL (5, %): a finding is lost: % / % / %', v.n, v.rules, alone, beside; END IF;
    -- 0.6.5: and none is added about the record, except by a rule for whatever is spoken of
    IF v.rules NOT LIKE '%targetObjectsOf%' AND (SELECT count(*) FROM jsonb_array_elements(beside) x WHERE x->>'focusNode' !~ 'urn:ckp:(led|prf):') <> jsonb_array_length(alone) THEN
      RAISE EXCEPTION 's108 FAIL (5, %): a finding is added: % / % / %', v.n, v.rules, alone, beside; END IF;
    v_n := v_n + 1;
  END LOOP;
  RAISE NOTICE 's108 PASS (% sets of rules find the same in the record with its entry beside it)', v_n;
  PERFORM pgrdf.drop_graph(graph_id, true) FROM pgrdf._pgrdf_graphs WHERE iri LIKE 'urn:s108:%';
END $$;
