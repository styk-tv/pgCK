-- s97_arrival_and_agreement.sql — A NEW WORKSPACE NEEDS NOBODY, AND ONE RULE DECIDES (0.5.2).
--
-- Part A: a verified bot arrives and its kernel exists afterwards, once, owned by the
-- person it acts for. A person's arrival creates nothing.
-- Part B: each of the four rules settles exactly when the right voices have agreed.
-- Part C: nothing goes round the rule: not a second tool of the same workspace, not
-- another repo with the same folder name, not a plain write.
-- Part D: the workspace acts and its chats are one actor, each named only by a label (0.5.3).
--
-- Every act goes through ckp._dispatch_safe, the function the bridge calls, with the two
-- settings the bridge sets. Each act is its own statement, as each message is its own
-- transaction, and what it left behind is read by a later statement: a check inside the
-- same statement would read the state from before the act.
\set ON_ERROR_STOP 1
\set QUIET 1

CREATE TEMP TABLE s97 (k text PRIMARY KEY, r jsonb);

CREATE FUNCTION pg_temp.act(p_k text, p_who text, p_kernel text, p_verb text, p_payload jsonb) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('ckp.requester', p_who, true), set_config('ckp.project', p_kernel, true),
          set_config('ckp.on_behalf_of', '', true);
  INSERT INTO s97 VALUES (p_k, ckp._dispatch_safe(p_verb, p_payload));
END $$;

CREATE FUNCTION pg_temp.klass(p_kernel text, p_name text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', 'urn:ckp:'||p_kernel||'/kernel/ck', 'op', 'add_class',
    'detail', jsonb_build_object('class', 'https://example.org/'||p_kernel||'#'||p_name)) $$;

CREATE FUNCTION pg_temp.rule(p_kernel text, p_rule text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('about', 'urn:ckp:'||p_kernel||'/kernel/ck', 'op', 'set_kernel_policy',
    'detail', jsonb_build_object('field', 'agreement', 'value', p_rule)) $$;

-- a ballot on the proposal that act <p_k> made
CREATE FUNCTION pg_temp.on_(p_k text, p_value text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object('about', r->>'proposal_iri', 'value', p_value)) FROM s97 WHERE k = p_k $$;

CREATE FUNCTION pg_temp.has_class(p_kernel text, p_name text) RETURNS boolean LANGUAGE sql AS $$
  SELECT EXISTS (SELECT 1 FROM pgrdf.sparql(format(
    'SELECT ?c WHERE { GRAPH <urn:ckp:%s/kernel/ck> { <https://example.org/%s#%s> a ?c } }', p_kernel, p_kernel, p_name))) $$;

-- check <p_cond>, an expression over r, against the reply of act <p_k>
CREATE FUNCTION pg_temp.want(p_step text, p_k text, p_cond text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE v_ok boolean; v_r jsonb;
BEGIN
  SELECT r INTO v_r FROM s97 WHERE k = p_k;
  EXECUTE 'SELECT '||p_cond||' FROM (SELECT $1 AS r) x' INTO v_ok USING v_r;
  IF v_ok IS NOT TRUE THEN RAISE EXCEPTION 's97 FAIL (%): wanted % — got %', p_step, p_cond, v_r; END IF;
  RAISE NOTICE 's97 PASS (%)', p_step;
END $$;

-- ── A. arriving ───────────────────────────────────────────────────────────────
INSERT INTO s97 SELECT 'a1', ckp.arrive('local-ann-s97-one_claude', 'bot', 'local-ann', 's97-one', 'x/one');
SELECT pg_temp.want('A1 a bot''s first arrival creates its kernel', 'a1', $$r->>'created' = 'true'$$);
INSERT INTO s97 SELECT 'a2', ckp.arrive('local-ann-s97-one_codex', 'bot', 'local-ann', 's97-one', 'x/one');
SELECT pg_temp.want('A2 its second tool finds it there', 'a2', $$r->>'created' = 'false' AND NOT r ? 'error'$$);
INSERT INTO s97 SELECT 'a3', ckp.arrive('local-ann', 'human', NULL, NULL, NULL);
SELECT pg_temp.want('A3 a person creates nothing', 'a3', $$r->>'created' = 'false' AND NOT r ? 'kernel'
  AND EXISTS (SELECT 1 FROM ckp.arrivals WHERE participant = 'urn:ckp:participant:local-ann')$$);
INSERT INTO s97 SELECT 'a-two', ckp.arrive('local-ann-s97-two_claude', 'bot', 'local-ann', 's97-two', 'x/two');
INSERT INTO s97 SELECT 'a-bob', ckp.arrive('local-bob', 'human', NULL, NULL, NULL);
INSERT INTO s97 SELECT 'a-bobbot', ckp.arrive('local-bob-s97-bob_claude', 'bot', 'local-bob', 's97-bob', 'y/bob');

SELECT pg_temp.act('a4', 'local-ann-s97-one_codex', 's97-one', 'authority.mine', '{}');
SELECT pg_temp.want('A4 authority.mine says who, for whom and by which rule', 'a4',
  $$r->'you' = '{"kind":"bot","voice":"kernel:s97-one","person":"urn:ckp:participant:local-ann",
                  "identity":"urn:ckp:participant:local-ann-s97-one","session":"codex"}'
    AND r->'kernel' @> '{"exists":true,"created":"now","agreement":"bot","owner":"urn:ckp:participant:local-ann"}'$$);
SELECT pg_temp.act('a5', 'local-ann-s97-one_claude', 's97-one', 'authority.mine', '{}');
SELECT pg_temp.want('A5 every chat of a new workspace is told that it is new', 'a5', $$r->'kernel'->>'created' = 'now'$$);

INSERT INTO s97 SELECT 'a6', ckp.arrive('local-ann-s97-one_claude-z', 'bot', 'local-ann', 's97-one', 'z/one');
SELECT pg_temp.want('A6 another repo with the same folder name is told a free one', 'a6',
  $$r->'conflict'->>'use' = 'z-one' AND r->>'created' = 'false'$$);
SELECT pg_temp.act('a7', 'local-ann-s97-one_claude-z', 's97-one', 'kernel.propose_change', pg_temp.klass('s97-one', 'Taken'));
SELECT pg_temp.want('A7 and may do nothing under the taken one', 'a7',
  $$r->>'error' = 'workspace_name_taken' AND r->>'use' = 'z-one' AND r->>'sqlstate' = '55000'$$);
SELECT pg_temp.act('a8', 'local-ann-s97-one_claude-z', 's97-one', 'authority.mine', '{}');
SELECT pg_temp.want('A8 except ask why', 'a8', $$r->'kernel'->'conflict'->>'use' = 'z-one'
  AND r->'you' @> '{"identity":null,"session":"claude-z"}' AND r->'you'->>'voice' <> 'kernel:s97-one'$$);
INSERT INTO s97 SELECT 'a9', ckp.arrive('local-ann-s97-one_bare', 'bot', 'local-ann', 's97-one', NULL);
INSERT INTO s97 SELECT 'a9b', ckp.arrive('local-ann-s97-one_claude-z', 'bot', 'local-ann', 's97-one', 'z/one');
SELECT pg_temp.want('A9 a chat that cannot tell its repo does not free the name', 'a9b', $$r->'conflict'->>'use' = 'z-one'$$);

-- ── B. the four rules ─────────────────────────────────────────────────────────
-- 'bot': its own bot, alone, in one call
SELECT pg_temp.act('bot', 'local-ann-s97-one_claude', 's97-one', 'kernel.propose_change', pg_temp.klass('s97-one', 'Note'));
SELECT pg_temp.want('B1 bot: proposing is enough', 'bot',
  $$r->>'state' = 'applied' AND (r->>'epoch')::int >= 1 AND r->'agreement'->>'state' = 'settled'$$);
SELECT pg_temp.want('B2 and the class is in the kernel''s graph', 'bot', $$pg_temp.has_class('s97-one', 'Note')$$);
SELECT pg_temp.act('b3', 'local-ann-s97-one_codex', 's97-one', 'kernel.apply', pg_temp.on_('bot'));
SELECT pg_temp.want('B3 applying it again is not an error', 'b3', $$r->>'ok' = 'true' AND r->>'already' = 'true'$$);
SELECT pg_temp.act('b3b', 'local-ann-s97-one_codex', 's97-one', 'kernel.vote', pg_temp.on_('bot', 'approve'));
SELECT pg_temp.want('B3b nor is agreeing with it, as older clients do', 'b3b', $$r->>'ok' = 'true' AND r->>'already' = 'true' AND r->'vote' = 'null'$$);
SELECT pg_temp.act('foreign', 'local-ann-s97-two_claude', 's97-one', 'kernel.propose_change', pg_temp.klass('s97-one', 'Foreign'));
SELECT pg_temp.want('B4 bot: another kernel''s bot waits for the own bot', 'foreign',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["own-bot"]'$$);
SELECT pg_temp.act('b5', 'local-ann-s97-one_codex', 's97-one', 'kernel.vote', pg_temp.on_('foreign', 'approve'));
SELECT pg_temp.want('B5 whose vote lands it', 'b5', $$r->>'state' = 'applied' AND pg_temp.has_class('s97-one', 'Foreign')$$);

-- the rule changes by the rule in force, and then binds: 'bot+bot'
SELECT pg_temp.act('b6', 'local-ann-s97-one_claude', 's97-one', 'kernel.propose_change', pg_temp.rule('s97-one', 'bot+bot'));
SELECT pg_temp.want('B6 bot to bot+bot, by its own bot', 'b6',
  $$r->>'state' = 'applied' AND ckp._agreement_rule('s97-one') = 'bot+bot'$$);
SELECT pg_temp.act('two', 'local-ann-s97-one_claude', 's97-one', 'kernel.propose_change', pg_temp.klass('s97-one', 'Two'));
SELECT pg_temp.want('B7 bot+bot: waits for another kernel''s bot', 'two',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["other-bot"]'$$);
SELECT pg_temp.act('b8', 'local-ann-s97-one_codex', 's97-one', 'kernel.vote', pg_temp.on_('two', 'approve'));
SELECT pg_temp.want('B8 a second tool of the same workspace is the same voice', 'b8',
  $$r->>'state' = 'pending' AND jsonb_array_length(r->'agreement'->'approvedBy') = 1$$);
SELECT pg_temp.act('b9', 'local-ann-s97-one_claude', 's97-one', 'kernel.apply', pg_temp.on_('two'));
SELECT pg_temp.want('B9 apply before that says what is missing', 'b9',
  $$r->>'error' = 'quorum_not_met' AND r->'agreement'->'waitingFor' = '["other-bot"]'$$);
SELECT pg_temp.act('b10', 'local-bob-s97-bob_claude', 's97-one', 'kernel.vote', pg_temp.on_('two', 'reject'));
SELECT pg_temp.want('B10 another bot rejects: contested, and it waits for that bot or the person', 'b10',
  $$r->>'state' = 'pending' AND r->'agreement'->>'state' = 'contested' AND r->'agreement'->'waitingFor' ? 'person'$$);
SELECT pg_temp.act('b11', 'local-bob', 's97-one', 'kernel.vote', pg_temp.on_('two', 'approve'));
SELECT pg_temp.want('B11 someone else''s person does not end it', 'b11', $$r->'agreement'->>'state' = 'contested'$$);
SELECT pg_temp.act('b12', 'local-ann', 's97-one', 'kernel.vote', pg_temp.on_('two', 'approve'));
SELECT pg_temp.want('B12 the kernel''s own person does', 'b12', $$r->>'state' = 'applied' AND pg_temp.has_class('s97-one', 'Two')$$);
SELECT pg_temp.act('moved', 'local-ann-s97-one_claude', 's97-one', 'kernel.propose_change', pg_temp.klass('s97-one', 'Moved'));
SELECT pg_temp.act('b13', 'local-bob-s97-bob_claude', 's97-bob', 'kernel.vote', pg_temp.on_('moved', 'approve'));
SELECT pg_temp.want('B13 a voice may speak from its own kernel; the change lands where it belongs', 'b13',
  $$r->>'state' = 'applied' AND pg_temp.has_class('s97-one', 'Moved')$$);

-- 'human': someone asked for it when creating the kernel
SELECT pg_temp.act('b14', 'local-ann', 's97-hum', 'kernel.germinate', '{"project":"s97-hum","agreement":"human"}');
SELECT pg_temp.want('B14 a person creates a human-only kernel', 'b14', $$r->>'ok' = 'true' AND r->>'agreement' = 'human'$$);
SELECT pg_temp.act('hum', 'local-ann-s97-one_claude', 's97-hum', 'kernel.propose_change', pg_temp.klass('s97-hum', 'H'));
SELECT pg_temp.want('B15 human: a bot''s proposal waits for the person', 'hum',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["person"]'$$);
SELECT pg_temp.act('b16', 'local-bob-s97-bob_claude', 's97-hum', 'kernel.vote', pg_temp.on_('hum', 'approve'));
SELECT pg_temp.want('B16 any number of bots change nothing', 'b16', $$r->>'state' = 'pending'$$);
SELECT pg_temp.act('b17', 'local-ann', 's97-hum', 'kernel.vote', pg_temp.on_('hum', 'reject'));
SELECT pg_temp.want('B17 the person rejects: closed', 'b17', $$r->>'state' = 'rejected' AND NOT pg_temp.has_class('s97-hum', 'H')$$);
SELECT pg_temp.act('b18', 'local-ann', 's97-hum', 'kernel.vote', pg_temp.on_('hum', 'approve'));
SELECT pg_temp.want('B18 and stays closed', 'b18', $$r->>'ok' = 'false' AND NOT pg_temp.has_class('s97-hum', 'H')$$);

SELECT pg_temp.act('b18b', 'local-ann-s97-one_claude', 's97-hum', 'kernel.propose_change', pg_temp.rule('s97-hum', 'bot'));
SELECT pg_temp.want('B18b a bot cannot loosen a human kernel', 'b18b',
  $$r->>'state' = 'pending' AND ckp._agreement_rule('s97-hum') = 'human'$$);

-- 'bot+human': both, in either order
SELECT pg_temp.act('b19', 'local-ann-s97-two_claude', 's97-two', 'kernel.propose_change', pg_temp.rule('s97-two', 'bot+human'));
SELECT pg_temp.want('B19 bot to bot+human', 'b19', $$r->>'state' = 'applied'$$);
SELECT pg_temp.act('both', 'local-ann', 's97-two', 'kernel.propose_change', pg_temp.klass('s97-two', 'Both'));
SELECT pg_temp.want('B20 bot+human: the person alone still needs the bot', 'both',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["own-bot"]'$$);
SELECT pg_temp.act('b21', 'local-ann-s97-two_claude', 's97-two', 'kernel.vote', pg_temp.on_('both', 'approve'));
SELECT pg_temp.want('B21 and the bot completes it', 'b21', $$r->>'state' = 'applied'$$);

SELECT pg_temp.act('bh2', 'local-ann-s97-two_claude', 's97-two', 'kernel.propose_change', pg_temp.klass('s97-two', 'BotFirst'));
SELECT pg_temp.act('b21b', 'local-ann', 's97-two', 'kernel.vote', pg_temp.on_('bh2', 'approve'));
SELECT pg_temp.want('B21b approving a proposal does not make the approver its author', 'bh2',
  $$(SELECT body->>'https://conceptkernel.org/ontology/v3.11/core#proposalState' = 'applied'
        AND body->>'https://conceptkernel.org/ontology/v3.11/core#createdBy' = 'urn:ckp:participant:local-ann-s97-two'
        AND body->>'https://conceptkernel.org/ontology/v3.11/core#session' = 'claude'
        AND body->>'https://conceptkernel.org/ontology/v3.11/core#participant' = 'urn:ckp:participant:local-ann-s97-two'
        AND body->>'https://conceptkernel.org/ontology/v3.11/core#onBehalfOf' = 'urn:ckp:participant:local-ann'
       FROM ckp.instances WHERE id = r->>'proposal')$$);

-- a proposal may ask for more voices than the rule, never for fewer
SELECT pg_temp.act('more', 'local-bob-s97-bob_claude', 's97-bob', 'kernel.propose_change',
                   pg_temp.klass('s97-bob', 'More') || '{"requires_quorum":2}');
SELECT pg_temp.want('B22 one more voice was asked for', 'more',
  $$r->>'state' = 'pending' AND (r->'agreement'->>'moreVoices')::int = 1 AND r->'agreement'->'waitingFor' = '[]'$$);
SELECT pg_temp.act('b23', 'local-ann-s97-one_claude', 's97-bob', 'kernel.vote', pg_temp.on_('more', 'approve'));
SELECT pg_temp.want('B23 any other voice will do', 'b23', $$r->>'state' = 'applied'$$);

-- a change that cannot take effect leaves nothing behind
SELECT pg_temp.act('b24', 'local-bob-s97-bob_claude', 's97-bob', 'kernel.propose_change', pg_temp.rule('s97-bob', 'nobody'));
SELECT pg_temp.want('B24 the law refuses an impossible value', 'b24',
  $$r->>'ok' = 'false' AND ckp._agreement_rule('s97-bob') = 'bot'$$);
SELECT pg_temp.want('B25 and no proposal is left behind', 'b24',
  $$NOT EXISTS (SELECT 1 FROM ckp.instances
      WHERE body->>'https://conceptkernel.org/ontology/v3.11/core#about' = 'urn:ckp:s97-bob/kernel/ck'
        AND body->>'https://conceptkernel.org/ontology/v3.11/core#proposalState' = 'pending')$$);
SELECT pg_temp.act('b26', 'local-bob-s97-bob_claude', 's97-bob', 'kernel.propose_change', pg_temp.klass('s97-bob', 'After'));
SELECT pg_temp.want('B26 and the kernel still works afterwards', 'b26', $$r->>'state' = 'applied'$$);

-- ── C. nothing goes round it ──────────────────────────────────────────────────
SELECT pg_temp.act('c1', 'local-ann-s97-one_claude', 's97-one', 'kernel.germinate', '{"project":"s97-one","agreement":"bot"}');
SELECT pg_temp.want('C1 germinating again keeps the graph and the rule', 'c1',
  $$r->>'already' = 'true' AND ckp._agreement_rule('s97-one') = 'bot+bot' AND pg_temp.has_class('s97-one', 'Note')$$);
SELECT pg_temp.act('c2', 'local-bob-s97-bob_claude', 's97-one', 'kernel.germinate', '{"project":"s97-one","agreement":"bot"}');
SELECT pg_temp.want('C2 a stranger is refused, and told whose it is', 'c2', $$r->>'ok' = 'false' AND r->>'error' ILIKE '%owned by%'$$);
SELECT pg_temp.act('c3', 'local-ann', 's97-x', 'kernel.germinate', '{"project":"s97-x","agreement":"nobody"}');
SELECT pg_temp.want('C3 an unknown rule is refused', 'c3', $$r->>'error' = 'invalid_agreement'$$);

-- the workspace in a local token is its signer's claim: another person in the same repo is
-- not the kernel's own bot, and cannot pass for it on a third kernel either
INSERT INTO s97 SELECT 'a-ann3', ckp.arrive('local-ann-s97-three_claude', 'bot', 'local-ann', 's97-three', 'x/three');
INSERT INTO s97 SELECT 'a-bob3', ckp.arrive('local-bob-s97-three_claude', 'bot', 'local-bob', 's97-three', 'x/three');
SELECT pg_temp.act('c3a', 'local-bob-s97-three_claude', 's97-three', 'kernel.propose_change', pg_temp.klass('s97-three', 'Bobs'));
SELECT pg_temp.want('C3a someone else in the same repo waits for the kernel''s own bot', 'c3a',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["own-bot"]'
    AND r->'agreement'->'approvedBy'->0->>'voice' = 'kernel:s97-three@local-bob'$$);
SELECT pg_temp.act('c3b', 'local-bob-s97-three_claude', 's97-three', 'instance.retire',
                   '{"id":"urn:ckp:s97-three/kernel","reason":"mine now"}');
SELECT pg_temp.want('C3b and cannot retire the kernel', 'c3b', $$r->>'ok' = 'false' AND r->>'error' = 'governed_record'$$);
SELECT pg_temp.act('c3c', 'local-ann-s97-two_claude', 's97-three', 'instance.retire',
                   (SELECT jsonb_build_object('id', r->>'proposal', 'reason', 'no') FROM s97 WHERE k = 'c3a'));
SELECT pg_temp.want('C3c a proposal is not withdrawn by a third party', 'c3c', $$r->>'ok' = 'false' AND r->>'error' = 'governed_record'$$);
SELECT pg_temp.act('c3d', 'local-bob-s97-three_claude', 's97-three', 'instance.retire',
                   (SELECT jsonb_build_object('id', r->>'proposal', 'reason', 'changed my mind') FROM s97 WHERE k = 'c3a'));
SELECT pg_temp.want('C3d but by whoever made it', 'c3d', $$r->>'ok' = 'true'$$);
SELECT pg_temp.act('c3e', 'local-ann-s97-three_claude', 's97-three', 'kernel.vote', pg_temp.on_('c3a', 'approve'));
SELECT pg_temp.want('C3e and then stays withdrawn', 'c3e', $$r->>'ok' = 'false' AND NOT pg_temp.has_class('s97-three', 'Bobs')$$);

-- a name cannot be taken before its workspace arrives
SELECT pg_temp.act('c3f', 'local-bob-s97-bob_claude', 's97-bob', 'instance.create', jsonb_build_object(
  'type', 'https://conceptkernel.org/ontology/v3.11/core#Project', 'id', 'urn:ckp:project:s97-later', '@id', 'urn:ckp:project:s97-later',
  'label', 'later', 'projectKind', 'personal', 'ownedBy', 'urn:ckp:participant:local-bob'));
SELECT pg_temp.want('C3f a project is not created by a plain create', 'c3f', $$r->>'ok' = 'false' AND r::text LIKE '%governed_record%'$$);

CREATE TEMP TABLE rows97 AS
  WITH c AS (SELECT 'https://conceptkernel.org/ontology/v3.11/core#'::text AS n)
  SELECT 'kernel' AS k, i.id, c.n||'agreement' AS field, 'bot' AS val FROM ckp.instances i, c
   WHERE i.body->>'@id' = 'urn:ckp:s97-one/kernel' AND i.body->>'type' = c.n||'Kernel'
  UNION ALL
  SELECT 'project', i.id, c.n||'ownedBy', 'urn:ckp:participant:local-bob' FROM ckp.instances i, c
   WHERE i.body->>'@id' = 'urn:ckp:project:s97-one' AND i.body->>'type' = c.n||'Project'
  UNION ALL
  SELECT 'vote', i.id, c.n||'voteValue', 'approve' FROM ckp.instances i, c
   WHERE i.id = (SELECT r->>'vote' FROM s97 WHERE s97.k = 'b10')
  UNION ALL
  SELECT 'proposal', i.id, c.n||'proposalState', 'pending' FROM ckp.instances i, c
   WHERE i.id = (SELECT r->>'proposal' FROM s97 WHERE s97.k = 'hum');
INSERT INTO s97 SELECT 'rows', jsonb_agg(k ORDER BY k) FROM rows97;
SELECT pg_temp.want('C4 the four kinds of governed row are there to test', 'rows', $$r = '["kernel","project","proposal","vote"]'$$);
SELECT pg_temp.act('up-'||k, 'local-ann-s97-one_claude', 's97-one', 'instance.update',
                   jsonb_build_object('id', id, 'patch', jsonb_build_object(field, val))) FROM rows97;
SELECT pg_temp.want('C5 instance.update may not change what a '||k||' decides', 'up-'||k,
                    $$r->>'ok' = 'false' AND r->>'sqlstate' = '42501'$$) FROM rows97;
-- the same rows at the seal itself, which overwrites by id: changed, and replaced
DO $$
DECLARE t record;
BEGIN
  PERFORM set_config('ckp.requester', 'local-ann-s97-one', true), set_config('ckp.project', 's97-one', true);
  FOR t IN SELECT x.k, x.id, w.how, CASE w.how WHEN 'changed' THEN i.body || jsonb_build_object(x.field, x.val)
             ELSE jsonb_build_object('type', 'https://conceptkernel.org/ontology/v3.11/core#Participant',
                    '@id', 'urn:ckp:participant:s97-fake', 'http://www.w3.org/2000/01/rdf-schema#label', 'fake') END AS body
             FROM rows97 x JOIN ckp.instances i ON i.id = x.id CROSS JOIN (VALUES ('changed'), ('replaced')) w(how) LOOP
    BEGIN
      PERFORM ckp.seal(t.id, t.body);
    EXCEPTION WHEN insufficient_privilege THEN
      IF SQLERRM NOT LIKE '%governed_record%' THEN RAISE; END IF;
      RAISE NOTICE 's97 PASS (C6 a % cannot be % by a plain seal)', t.k, t.how;
      CONTINUE;
    END;
    RAISE EXCEPTION 's97 FAIL (C6): the % % was % by a plain seal', t.k, t.id, t.how;
  END LOOP;
END $$;

-- a graph somebody loaded from inside the database is not cleared by a connection
SELECT pgrdf.parse_turtle('<https://example.org/s97-own#Kept> a <http://www.w3.org/2002/07/owl#Class> .',
                          pgrdf.add_graph('urn:ckp:s97-own/kernel/ck')) IS NOT NULL AS loaded;
INSERT INTO s97 SELECT 'c7', ckp.arrive('local-ann-s97-own_claude', 'bot', 'local-ann', 's97-own', NULL);
SELECT pg_temp.want('C7 arriving never clears a loaded graph', 'c7',
  $$r->>'created' = 'false' AND r->>'error' LIKE '%loaded directly%' AND pg_temp.has_class('s97-own', 'Kept')$$);

-- a kernel from before the rules has the one that the kind of its project stood for
INSERT INTO s97 SELECT 'a-old', ckp.arrive('local-bob-s97-old_claude', 'bot', 'local-bob', 's97-old', NULL);
CREATE FUNCTION pg_temp.as_before(p_kernel text, p_kind text) RETURNS void LANGUAGE sql AS $$
  UPDATE ckp.instances SET body = CASE WHEN body->>'@id' LIKE '%/kernel' THEN body - 'https://conceptkernel.org/ontology/v3.11/core#agreement'
                                       ELSE body || jsonb_build_object('https://conceptkernel.org/ontology/v3.11/core#projectKind', p_kind) END
   WHERE body->>'@id' IN ('urn:ckp:'||p_kernel||'/kernel', 'urn:ckp:project:'||p_kernel) $$;
SELECT pg_temp.as_before('s97-old', 'personal');
SELECT pg_temp.act('old', 'local-bob-s97-old_claude', 's97-old', 'kernel.propose_change', pg_temp.klass('s97-old', 'Old'));
SELECT pg_temp.want('C8 personal: its own agent is enough', 'old',
  $$r->>'state' = 'applied' AND r->'agreement'->>'rule' = 'bot' AND pg_temp.has_class('s97-old', 'Old')$$);
SELECT pg_temp.act('c9', 'local-ann-s97-two_claude', 's97-old', 'kernel.propose_change', pg_temp.klass('s97-old', 'Old2'));
SELECT pg_temp.want('C9 personal: a stranger is not', 'c9', $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["own-bot"]'$$);

SELECT pg_temp.as_before('s97-old', 'shared');
SELECT pg_temp.act('old3', 'local-bob-s97-old_claude', 's97-old', 'kernel.propose_change', pg_temp.klass('s97-old', 'Old3'));
SELECT pg_temp.want('C10 shared: it needs a second workspace', 'old3',
  $$r->>'state' = 'pending' AND r->'agreement' @> '{"rule":"bot+bot","waitingFor":["other-bot"]}'$$);
SELECT pg_temp.act('c11a', 'local-bob-s97-old_claude', 's97-old', 'kernel.apply', pg_temp.on_('old3'));
SELECT pg_temp.want('C11 and kernel.apply says so', 'c11a', $$r->>'error' = 'quorum_not_met' AND r->'agreement'->'waitingFor' = '["other-bot"]'$$);
SELECT pg_temp.act('c11', 'local-ann-s97-two_claude', 's97-old', 'kernel.vote', pg_temp.on_('old3', 'approve'));
SELECT pg_temp.want('C12 with its yes it is in effect', 'c11', $$r->>'state' = 'applied' AND pg_temp.has_class('s97-old', 'Old3')$$);
SELECT pg_temp.act('c12p', 'local-bob-s97-old_claude', 's97-old', 'instance.update',
  '{"id":"urn:ckp:project:s97-old","patch":{"projectKind":"personal"}}');
SELECT pg_temp.want('C12a the kind cannot be rewritten to loosen the rule', 'c12p',
  $$r->>'error' = 'kind_not_patchable' AND ckp._agreement_rule('s97-old') = 'bot+bot'$$);
SELECT pg_temp.act('c12r', 'local-bob-s97-old_claude', 's97-old', 'kernel.propose_change',
  '{"op":"set_kernel_policy","detail":{"field":"agreement","value":"bot"}}');
SELECT pg_temp.act('c12s', 'local-ann-s97-two_claude', 's97-old', 'kernel.vote', pg_temp.on_('c12r', 'approve'));
SELECT pg_temp.want('C12b its owner changes it like any rule', 'c12s', $$r->>'state' = 'applied' AND ckp._agreement_rule('s97-old') = 'bot'$$);

-- what a new kernel gets
SELECT pg_temp.act('g'||n, 'local-bob', 's97-new'||n, 'kernel.germinate', jsonb_build_object('project', 's97-new'||n) || p)
  FROM (VALUES (1, '{}'::jsonb), (2, '{"projectKind":"personal"}'), (3, '{"projectKind":"shared"}'), (4, '{"agreement":"human"}'), (5, '{"projectKind":"private"}')) v(n, p);
SELECT pg_temp.want('C12c a new kernel starts with its own agent, and the older field still says the rule', 'g1',
  $$(SELECT string_agg(x.r->>'agreement', ' ' ORDER BY k) FROM s97 x WHERE k ~ '^g[1-4]$') = 'bot bot bot+bot human'
    AND NOT EXISTS (SELECT 1 FROM ckp.instances WHERE body->>'@id' LIKE 'urn:ckp:project:s97-new%' AND body::text LIKE '%projectKind%')$$);
SELECT pg_temp.want('C12d a rule nobody knows is refused', 'g5', $$r->>'error' = 'invalid_agreement' AND r->'allowed' ? 'bot+human'$$);

-- a change that can never take effect is refused before anybody is asked to agree to it
CREATE TEMP TABLE s97_impossible (n serial, op text, detail jsonb, says text);
INSERT INTO s97_impossible (op, detail, says) VALUES
  ('add_class',            '{"iri":"https://example.org/x#Y"}',                          'detail.class'),
  ('add_property',         '{"class":"https://example.org/x#Y"}',                        'targetClass'),
  ('set_transition_map',   '{"targetClass":"https://example.org/x#Y","map":"open"}',     'map must be an object'),
  ('set_kernel_policy',    '{"value":"bot"}',                                            '{field, value}'),
  ('set_kernel_policy',    '{"field":"agreement","value":"whoever"}',                    'agreement'),
  ('set_kernel_policy',    '{"field":"noSuchField","value":1}',                          'undeclared_patch_key'),
  ('add_affordance',       '{"verb":"Not A Verb","query":"SELECT * WHERE {?s ?p ?o}"}',  'safe dotted name'),
  ('add_affordance',       '{"verb":"tool.x","delegate":true,"inTopic":"a.>"}',          'literal NATS subject'),
  ('add_proof_obligation', '{"obligation":"x","targetType":"urn:x","check":"no-such"}',  'fixed registry');
CREATE TEMP TABLE s97_before AS
  SELECT (SELECT count(*) FROM ckp.instances) AS i, (SELECT count(*) FROM ckp.ledger) AS l, (SELECT count(*) FROM ckp.outbox) AS o,
         (SELECT count(*) FROM ckp.affordance_registry) AS a, (SELECT count(*) FROM ckp.proof_obligations) AS p, (SELECT count(*) FROM ckp.plans) AS q;
SELECT pg_temp.act('no-'||k||'-'||n, 'local-ann-'||k||'_claude', k, 'kernel.propose_change',
         jsonb_build_object('about', 'urn:ckp:'||k||'/kernel/ck', 'op', op, 'detail', detail))
  FROM s97_impossible, (VALUES ('s97-two'), ('s97-hum')) w(k);
SELECT pg_temp.act('no-s97-old-'||n, 'local-bob-s97-old_claude', 's97-old', 'kernel.propose_change',
         jsonb_build_object('about', 'urn:ckp:s97-old/kernel/ck', 'op', op, 'detail', detail))
  FROM s97_impossible;
SELECT pg_temp.want('C13 refused under every rule that needs somebody else, and without a rule', 'no-'||k||'-'||n,
         format($$r->>'ok' = 'false' AND r->>'note' LIKE '%%nothing was recorded%%' AND NOT r ? 'proposal' AND r::text LIKE %L$$, '%'||says||'%'))
  FROM s97_impossible, (VALUES ('s97-two'), ('s97-hum'), ('s97-old')) w(k);
SELECT pg_temp.want('C14 and none of them left a trace', 'no-s97-old-1', $$(SELECT (i, l, o, a, p, q) = (
    (SELECT count(*) FROM ckp.instances), (SELECT count(*) FROM ckp.ledger), (SELECT count(*) FROM ckp.outbox),
    (SELECT count(*) FROM ckp.affordance_registry), (SELECT count(*) FROM ckp.proof_obligations), (SELECT count(*) FROM ckp.plans)) FROM s97_before)$$);
-- while a possible one of the same kind is still only proposed: trying it out changes nothing
SELECT pg_temp.act('verb', 'local-ann-s97-two_claude', 's97-two', 'kernel.propose_change', jsonb_build_object(
  'about', 'urn:ckp:s97-two/kernel/ck', 'op', 'add_affordance', 'detail', '{"verb":"s97.names","query":"SELECT ?s WHERE { ?s a ?t }"}'::jsonb));
SELECT pg_temp.want('C15 a possible change waits as before, and nothing of it is there yet', 'verb',
  $$r->>'state' = 'pending' AND r->'agreement'->'waitingFor' = '["person"]'
    AND NOT EXISTS (SELECT 1 FROM ckp.affordance_registry WHERE kernel = 's97-two' AND verb = 's97.names')$$);
SELECT pg_temp.act('verb2', 'local-ann', 's97-two', 'kernel.vote', pg_temp.on_('verb', 'approve'));
SELECT pg_temp.want('C16 and takes effect once agreed', 'verb2',
  $$r->>'state' = 'applied' AND EXISTS (SELECT 1 FROM ckp.affordance_registry WHERE kernel = 's97-two' AND verb = 's97.names')$$);
SELECT pg_temp.act('rule2', 'local-ann-s97-two_claude', 's97-two', 'kernel.propose_change', pg_temp.rule('s97-two', 'bot'));
SELECT pg_temp.want('C17 a proposed rule is not in force while it waits', 'rule2',
  $$r->>'state' = 'pending' AND ckp._agreement_rule('s97-two') = 'bot+human'$$);

-- ── D. the workspace acts, the session is a label ─────────────────────────────
CREATE FUNCTION pg_temp.sealed(p_id text, p_field text) RETURNS text LANGUAGE sql AS $$
  SELECT body->>('https://conceptkernel.org/ontology/v3.11/core#'||p_field) FROM ckp.instances WHERE id = p_id $$;

INSERT INTO s97 SELECT 'd', ckp.arrive('local-ann-s97-new_claude-1', 'bot', 'local-ann', 's97-new', 'x/new');
INSERT INTO s97 SELECT 'd0', ckp.arrive('local-ann-s97-new_codex-2', 'bot', 'local-ann', 's97-new', 'x/new');
SELECT pg_temp.act('d1', 'local-ann-s97-new_claude-1', 's97-new', 'kernel.propose_change', pg_temp.klass('s97-new', 'One'));
SELECT pg_temp.act('d2', 'local-ann-s97-new_codex-2', 's97-new', 'kernel.propose_change', pg_temp.klass('s97-new', 'Two'));
SELECT pg_temp.want('D1 two chats of a workspace are one author', 'd2',
  $$pg_temp.sealed(r->>'proposal', 'createdBy') = 'urn:ckp:participant:local-ann-s97-new'
    AND pg_temp.sealed((SELECT r->>'proposal' FROM s97 WHERE k = 'd1'), 'createdBy') = 'urn:ckp:participant:local-ann-s97-new'$$);
SELECT pg_temp.want('D2 and each record says which chat it was', 'd2',
  $$pg_temp.sealed(r->>'proposal', 'session') = 'codex-2'
    AND pg_temp.sealed((SELECT r->>'proposal' FROM s97 WHERE k = 'd1'), 'session') = 'claude-1'$$);
SELECT pg_temp.want('D3 an event names the chat too, exactly as it signed in', 'd2',
  $$EXISTS (SELECT 1 FROM ckp.outbox o JOIN ckp.ledger l ON l.seq = o.ledger_seq
             WHERE l.instance_id = r->>'proposal' AND o.headers->>'by' = 'urn:ckp:participant:local-ann-s97-new_codex-2')$$);
SELECT pg_temp.want('D4 the workspace is recorded once, however many chats it has', 'd2',
  $$(SELECT count(*) = 1 AND bool_and(participant = 'urn:ckp:participant:local-ann-s97-new') FROM ckp.arrivals WHERE kernel = 's97-new')$$);
INSERT INTO s97 SELECT 'd5', ckp.arrive('local-ann-s97-one_claude-z', 'bot', 'local-ann', 's97-one', 'x/one');
SELECT pg_temp.want('D5 a chat refused for a taken name is accepted from the right repo', 'd5',
  $$NOT r ? 'conflict' AND NOT EXISTS (SELECT 1 FROM ckp.arrivals WHERE kernel = 's97-one' AND conflict IS NOT NULL)$$);

-- whoever speaks next in the same transaction does not inherit the label
DO $$
DECLARE v text[];
BEGIN
  PERFORM set_config('ckp.project', 's97-new', true), set_config('ckp.requester', 'local-ann-s97-new_codex-2', true);
  PERFORM ckp.dispatch('authority.mine', '{}');
  v := ARRAY[ckp._session()];
  PERFORM set_config('ckp.requester', 'local-ann', true);
  v := v || ckp._session();
  PERFORM set_config('ckp.requester', 'realm_user_with_dashes', true);
  PERFORM ckp.dispatch('authority.mine', '{}');
  v := v || ckp._session() || current_setting('ckp.requester', true);
  IF v IS DISTINCT FROM ARRAY['codex-2', NULL, NULL, 'realm_user_with_dashes'] THEN
    RAISE EXCEPTION 's97 FAIL (D6): %', v; END IF;
  RAISE NOTICE 's97 PASS (D6 a session belongs to one identity, and a realm name is never split)';
END $$;

SELECT 's97_arrival_and_agreement: PASS' AS result;
