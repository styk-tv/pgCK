-- The database for code graphs, `pgck.code_database`. Nothing of it reaches the store of the door, and it knows
-- nothing of the door: whoever calls was checked there. Its worker runs this file at every start, so it has to do
-- no harm on a database that has it already.

CREATE EXTENSION IF NOT EXISTS pgrdf;
ALTER EXTENSION pgrdf UPDATE;
CREATE SCHEMA IF NOT EXISTS code;

-- What was loaded through the door. `done`: every statement is there, and nothing is added any more.
CREATE TABLE IF NOT EXISTS code.graphs (
  address    text PRIMARY KEY,
  graph_id   bigint      NOT NULL,
  workspace  text        NOT NULL,
  loaded_by  text        NOT NULL,
  first_at   timestamptz NOT NULL DEFAULT now(),
  last_at    timestamptz NOT NULL DEFAULT now(),
  statements bigint      NOT NULL DEFAULT 0,
  done       boolean     NOT NULL DEFAULT false
);

-- A question runs as this role. It may read the graphs and nothing else, whatever the question turns into.
DO $$ BEGIN CREATE ROLE ck_code_reader NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
GRANT USAGE ON SCHEMA pgrdf TO ck_code_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA pgrdf TO ck_code_reader;

CREATE OR REPLACE FUNCTION code.refused(p_error text, p_sqlstate text, p_hint text, p_more jsonb DEFAULT '{}')
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $$ SELECT jsonb_build_object('ok', false, 'refused', true, 'error', p_error, 'code', p_error, 'sqlstate', p_sqlstate, 'hint', p_hint) || p_more $$;

CREATE OR REPLACE FUNCTION code.shown(g code.graphs)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
AS $$
  SELECT jsonb_build_object('address', g.address, 'workspace', g.workspace, 'statements', g.statements, 'done', g.done, 'by', g.loaded_by,
           'firstAt', to_char(g.first_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'lastAt', to_char(g.last_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))
$$;

-- code.load {graph, text?, done?}: whole lines of N-Triples. A part that is sent again changes nothing, so a client
-- whose reply was lost goes on without guessing. `done` is the number of statements the whole graph has: with any
-- other number there it stays open, because a part is missing or there is one too many.
CREATE OR REPLACE FUNCTION code.load(p_call jsonb, p_workspace text, p_by text)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $$
DECLARE
  IRI    text := '<[^<>"{}|^`\\[:cntrl:] ]+>';
  g      code.graphs;
  v_text text := p_call->>'text';
  v_done bigint := (p_call->>'done')::bigint;
  v_bad  record;
  v_was  bigint;
  v_closed boolean;
BEGIN
  -- Two loads at one moment could give the same new word two numbers, and a question then finds part of what is there.
  PERFORM pg_advisory_xact_lock(1885827684);
  SELECT * INTO g FROM code.graphs x WHERE x.address = p_call->>'graph';
  IF g.workspace <> p_workspace THEN
    RETURN code.refused('not_your_graph', '42501', format('%s loaded a graph under this address. Yours needs another one', g.workspace), jsonb_build_object('graph', code.shown(g)));
  END IF;

  SELECT l.n, left(l.line, 200) AS line INTO v_bad FROM regexp_split_to_table(v_text, E'\n') WITH ORDINALITY l(line, n)
   WHERE l.line <> '' AND l.line !~ ('^'||IRI||' '||IRI||' ('||IRI||'|"([^"\\]|\\.)*"(@[A-Za-z]+(-[A-Za-z0-9]+)*|\^\^'||IRI||')?) \.$') ORDER BY l.n LIMIT 1;
  IF FOUND THEN
    RETURN code.refused('invalid_line', '22023', 'text is N-Triples in whole lines: <subject> <predicate> <object or "text"> and a dot, one space between them. '
      'A node without a name (_:) cannot be loaded in parts, so it is refused too. Nothing of this part was loaded', jsonb_build_object('line', v_bad.n, 'text', v_bad.line));
  END IF;

  IF g.address IS NULL THEN
    INSERT INTO code.graphs (address, graph_id, workspace, loaded_by) VALUES (p_call->>'graph', pgrdf.add_graph(p_call->>'graph'), p_workspace, p_by) RETURNING * INTO g;
  END IF;
  v_was := g.statements; v_closed := g.done;
  IF v_text ~ '\S' THEN PERFORM pgrdf.parse_turtle(v_text, g.graph_id); END IF;
  g.statements := pgrdf.count_quads(g.graph_id);
  IF v_closed AND g.statements > v_was THEN
    RAISE EXCEPTION USING ERRCODE = 'CK067', MESSAGE = code.refused('graph_closed', '55000', 'this graph is complete, so nothing is added to it. Another state of the code is another graph, with an address of its own', jsonb_build_object('graph', code.shown(ROW(g.address, g.graph_id, g.workspace, g.loaded_by, g.first_at, g.last_at, v_was, true)::code.graphs)))::text;
  END IF;
  IF EXISTS (SELECT 1 FROM pgrdf.duplicate_report() d WHERE d.graph_id IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE = 'CK067', MESSAGE = code.refused('word_has_two_numbers', 'XX001', 'this database gave one word two numbers, so a question would find only part of what is there. Nothing was loaded. '
      'Somebody loaded into it beside the door. Make the database anew and load the graphs again')::text;
  END IF;
  g.done := v_closed OR COALESCE(v_done = g.statements, false);
  IF g.statements > v_was OR g.done <> v_closed THEN
    UPDATE code.graphs x SET statements = g.statements, done = g.done, last_at = now(), loaded_by = p_by WHERE x.address = g.address RETURNING * INTO g;
  END IF;
  IF v_done <> g.statements THEN
    RETURN code.refused('not_complete', '55000', CASE WHEN g.done THEN 'this graph is complete with another number of statements' ELSE
      'the number of statements is another one, so the graph stays open. What was sent is kept. Send the parts that are missing, or drop it and begin again' END, jsonb_build_object('expected', v_done, 'graph', code.shown(g)));
  END IF;
  RETURN jsonb_build_object('ok', true, 'added', g.statements - v_was, 'graph', code.shown(g));
END;
$$;

-- As the role that only reads. Rows end at p_limit or at 900 kB, what one message may have, and `more` says so.
-- pgRDF cuts a path after path_max_depth steps and only warns, which nobody would see: it goes as far as it can,
-- and what is longer is an error.
CREATE OR REPLACE FUNCTION code.ask(p_query text, p_limit int)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET pgrdf.path_max_depth TO '1024'
 SET pgrdf.on_path_truncation TO 'error'
AS $$
  WITH r AS MATERIALIZED (SELECT x.j, x.n FROM pgrdf.sparql(p_query) WITH ORDINALITY x(j, n) LIMIT p_limit + 1),
       s AS MATERIALIZED (SELECT r.j, r.n, r.n <= p_limit AND sum(octet_length(r.j::text) + 2) OVER (ORDER BY r.n) <= 900000 AS fits FROM r)
  SELECT jsonb_build_object('ok', true, 'rows', COALESCE((SELECT jsonb_agg(s.j ORDER BY s.n) FROM s WHERE s.fits), '[]'), 'more', EXISTS (SELECT 1 FROM s WHERE NOT s.fits));
$$;
ALTER FUNCTION code.ask(text, int) OWNER TO ck_code_reader;

CREATE OR REPLACE FUNCTION code.drop(p_call jsonb, p_workspace text)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $$
DECLARE g code.graphs;
BEGIN
  PERFORM pg_advisory_xact_lock(1885827684);
  SELECT * INTO g FROM code.graphs x WHERE x.address = p_call->>'graph';
  IF g.address IS NULL THEN RETURN code.refused('no_such_graph', '42704', 'no graph was loaded under this address, or it was dropped. code.graphs lists those that are here'); END IF;
  IF g.workspace <> p_workspace THEN RETURN code.refused('not_your_graph', '42501', format('%s loaded it, so its agents or its person drop it', g.workspace), jsonb_build_object('graph', code.shown(g))); END IF;
  PERFORM pgrdf.drop_graph(g.graph_id);
  DELETE FROM code.graphs x WHERE x.address = g.address;
  RETURN jsonb_build_object('ok', true, 'dropped', code.shown(g));
END;
$$;

-- The one the worker calls. `kind` is SELECT or ASK, which the worker found out when it read the question.
CREATE OR REPLACE FUNCTION code.answer(p_verb text, p_call jsonb, p_workspace text, p_by text, p_kind text DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $$
DECLARE r jsonb;
BEGIN
  IF p_verb IN ('code.query', 'code.graphs') THEN PERFORM set_config('transaction_read_only', 'on', true); END IF;
  CASE p_verb
    WHEN 'code.load'   THEN r := code.load(p_call, p_workspace, p_by);
    WHEN 'code.drop'   THEN r := code.drop(p_call, p_workspace);
    WHEN 'code.graphs' THEN SELECT jsonb_build_object('ok', true, 'graphs', COALESCE(jsonb_agg(code.shown(g) ORDER BY g.last_at DESC, g.address), '[]')) INTO r FROM code.graphs g;
    WHEN 'code.query'  THEN
      PERFORM set_config('temp_file_limit', '1GB', true);
      r := code.ask(p_call->>'query', COALESCE((p_call->>'limit')::int, 1000));
      IF p_kind = 'ASK' THEN r := jsonb_build_object('ok', true, 'answer', r->'rows'->0->>'_ask' = 'true'); END IF;
  END CASE;
  RETURN r || jsonb_build_object('req', p_call->'req');   -- as in every reply of the door
EXCEPTION WHEN query_canceled OR OTHERS THEN
  -- words first seen in a load that was undone stay in the engine's cache, with numbers that no longer exist
  IF p_verb = 'code.load' THEN PERFORM pgrdf.shmem_reset(); END IF;
  RETURN jsonb_build_object('req', p_call->'req') || CASE
    WHEN SQLSTATE = 'CK067' THEN SQLERRM::jsonb
    WHEN SQLSTATE = '54000' AND p_verb = 'code.query' THEN code.refused('question_too_large', '54000', 'this question goes further than the engine follows, and a part of the answer would look like all of it. '
      'A path with + or * has at most 1024 steps and a million pairs: name its graph and where it begins or ends, or ask for fewer steps at a time. With GRAPH ?g it begins everywhere. The engine says: '||SQLERRM)
    -- its own 0A000 means at the door that there is no such command
    WHEN SQLSTATE = '0A000' AND p_verb = 'code.query' THEN code.refused('unsupported_question', '22023', 'the engine cannot answer a question of this form. Ask it in another one, or in two. For what is in one graph and not in another, '
      'write MINUS { GRAPH <the other> { … } }, which it knows, in place of NOT EXISTS. The engine says: '||SQLERRM,
      '{"found": "a form the engine cannot answer"}')
    WHEN SQLSTATE = '57014' THEN code.refused('took_too_long', '57014', CASE p_verb WHEN 'code.query' THEN 'it did not finish in time, with the waiting for others. Ask for less: fewer patterns, or a pattern that names more'
                                                                         ELSE 'it did not finish in time, and nothing was changed. Send it again' END)
    -- a fault and no refusal: what the engine called it stands beside it, because at the door its code may mean something else
    ELSE jsonb_build_object('ok', false, 'error', 'code_failed', 'code', 'code_failed', 'sqlstate', 'XX000', 'hint', SQLERRM, 'engine', SQLSTATE) END;
END;
$$;
