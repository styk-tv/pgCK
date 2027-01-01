//! What a question about code may be.
//!
//! pgRDF answers more than it says: it takes `FROM` and does not look at it, and a pattern outside
//! `GRAPH` runs over every graph there is. With two graphs of one workspace, from before and after
//! a wave, each function would then be counted twice, and nothing in the answer would show it. So
//! the question is read here first, and one whose answer could be wrong is refused.

use spargebra::algebra::{
    AggregateExpression, Expression, GraphPattern, OrderExpression, PropertyPathExpression,
};
use spargebra::{Query, SparqlParser};

/// A question that may be asked.
#[derive(Debug, PartialEq)]
pub struct Question {
    /// `SELECT` or `ASK`.
    pub kind: &'static str,
    /// The text, with an end to its rows.
    pub text: String,
}

/// Why it may not.
#[derive(Debug, PartialEq)]
pub enum Refusal {
    /// It is not SPARQL that can be read, or it is something else than a question.
    NotAQuestion(String),
    /// It is one, and its answer would be wrong or come from elsewhere.
    Unsupported(&'static str),
}

/// How many levels a question may have. The parser calls itself for each bracket, and pgRDF for
/// each level of what was read. A text of nothing but brackets, or a sum of thousands, would use
/// up the stack, and with it all of PostgreSQL.
const DEEPEST: usize = 100;

/// The most rows an answer has.
pub const MOST: usize = 1000;

const TOO_DEEP: &str = "too many levels";
const OUTSIDE: &str = "a pattern outside GRAPH";

/// Read a question. At most one row more than `limit` is computed, so that it can be said whether
/// there were more.
pub fn read(text: &str, limit: usize) -> Result<Question, Refusal> {
    if too_deep(text) {
        return Err(Refusal::Unsupported(TOO_DEEP));
    }
    let parse = |t: &str| SparqlParser::new().parse_query(t);
    let (kind, dataset, pattern) = match parse(text) {
        Ok(Query::Select {
            dataset, pattern, ..
        }) => ("SELECT", dataset, pattern),
        Ok(Query::Ask {
            dataset, pattern, ..
        }) => ("ASK", dataset, pattern),
        Ok(Query::Construct { .. }) => return Err(other("CONSTRUCT")),
        Ok(Query::Describe { .. }) => return Err(other("DESCRIBE")),
        Err(e) => {
            return Err(match SparqlParser::new().parse_update(text) {
                Ok(u) if !u.operations.is_empty() => other("a change"),
                _ => Refusal::NotAQuestion(format!("this is not SPARQL that can be read: {e}")),
            })
        }
    };
    if dataset.is_some() {
        return Err(Refusal::Unsupported("FROM"));
    }
    if let Some(found) = in_pattern(&pattern, false, 0) {
        return Err(Refusal::Unsupported(found));
    }
    let text = match (kind, &pattern) {
        ("ASK", _) => text.to_string(),
        // all rows are made before the first is looked at
        (
            _,
            GraphPattern::Slice {
                length: Some(n), ..
            },
        ) if *n > MOST => return Err(Refusal::Unsupported("LIMIT")),
        (
            _,
            GraphPattern::Slice {
                length: Some(_), ..
            },
        ) => text.to_string(),
        _ => {
            let ended = format!("{text}\nLIMIT {}", limit + 1);
            if parse(&ended).is_err() {
                return Err(Refusal::Unsupported("VALUES at the end"));
            }
            ended
        }
    };
    Ok(Question { kind, text })
}

fn other(form: &str) -> Refusal {
    Refusal::NotAQuestion(format!("a question is a SELECT or an ASK, this is {form}"))
}

/// Before it is read. Brackets in texts and addresses count as well, which refuses a few that
/// could be read.
fn too_deep(text: &str) -> bool {
    let (mut depth, mut row, mut steps, mut address) = (0usize, 0usize, 0usize, false);
    for c in text.chars() {
        // each step of a path is a call of its own. An address has its slashes for itself
        match c {
            '<' => address = true,
            '/' if !address => steps += 1,
            c if c == '>' || c.is_whitespace() => address = false,
            _ => {}
        }
        match c {
            '(' | '{' | '[' => depth += 1,
            ')' | '}' | ']' => depth = depth.saturating_sub(1),
            _ => {}
        }
        // `!!!x` is read like brackets, one in the other
        row = match c {
            '!' | '-' | '+' | '^' => row + 1,
            c if c.is_whitespace() => row,
            _ => 0,
        };
        if depth > DEEPEST || row > DEEPEST || steps > 5 * DEEPEST {
            return true;
        }
    }
    false
}

/// What is in the way, if anything. `named`: inside `GRAPH`.
fn in_pattern(p: &GraphPattern, named: bool, level: usize) -> Option<&'static str> {
    use GraphPattern::*;
    if level > DEEPEST {
        return Some(TOO_DEEP);
    }
    let any = |parts: &[&GraphPattern]| parts.iter().find_map(|p| in_pattern(p, named, level + 1));
    let expr = |e: &Expression| in_expression(e, named, level + 1);
    match p {
        Bgp { patterns } => (!named && !patterns.is_empty()).then_some(OUTSIDE),
        Path { path, .. } => match named {
            true => path_too_deep(path, level + 1).then_some(TOO_DEEP),
            false => Some(OUTSIDE),
        },
        Graph { inner, .. } => in_pattern(inner, true, level + 1),
        Service { .. } => Some("SERVICE"),
        Join { left, right } | Union { left, right } | Minus { left, right } => any(&[left, right]),
        LeftJoin {
            left,
            right,
            expression,
        } => any(&[left, right]).or_else(|| expr(expression.as_ref()?)),
        Filter { expr: e, inner } => any(&[inner]).or_else(|| expr(e)),
        Extend {
            inner, expression, ..
        } => any(&[inner]).or_else(|| expr(expression)),
        OrderBy { inner, expression } => any(&[inner]).or_else(|| {
            expression.iter().find_map(|e| match e {
                OrderExpression::Asc(e) | OrderExpression::Desc(e) => expr(e),
            })
        }),
        Group {
            inner, aggregates, ..
        } => any(&[inner]).or_else(|| {
            aggregates.iter().find_map(|(_, a)| match a {
                AggregateExpression::CountSolutions { .. } => None,
                AggregateExpression::FunctionCall { expr: e, .. } => expr(e),
            })
        }),
        Project { inner, .. } | Distinct { inner } | Reduced { inner } | Slice { inner, .. } => {
            any(&[inner])
        }
        Values { .. } => None,
    }
}

/// `EXISTS` holds a pattern of its own.
fn in_expression(e: &Expression, named: bool, level: usize) -> Option<&'static str> {
    use Expression::*;
    if level > DEEPEST {
        return Some(TOO_DEEP);
    }
    let any = |parts: &[&Expression]| {
        parts
            .iter()
            .find_map(|e| in_expression(e, named, level + 1))
    };
    let all = |parts: &[Expression]| {
        parts
            .iter()
            .find_map(|e| in_expression(e, named, level + 1))
    };
    match e {
        NamedNode(_) | Literal(_) | Variable(_) | Bound(_) => None,
        Or(a, b)
        | And(a, b)
        | Equal(a, b)
        | SameTerm(a, b)
        | Greater(a, b)
        | GreaterOrEqual(a, b)
        | Less(a, b)
        | LessOrEqual(a, b)
        | Add(a, b)
        | Subtract(a, b)
        | Multiply(a, b)
        | Divide(a, b) => any(&[a, b]),
        UnaryPlus(a) | UnaryMinus(a) | Not(a) => any(&[a]),
        If(a, b, c) => any(&[a, b, c]),
        In(a, list) => any(&[a]).or_else(|| all(list)),
        Coalesce(list) | FunctionCall(_, list) => all(list),
        Exists(pattern) => in_pattern(pattern, named, level + 1),
    }
}

fn path_too_deep(p: &PropertyPathExpression, level: usize) -> bool {
    use PropertyPathExpression::*;
    level > DEEPEST
        || match p {
            NamedNode(_) | NegatedPropertySet(_) => false,
            Reverse(a) | ZeroOrMore(a) | OneOrMore(a) | ZeroOrOne(a) => path_too_deep(a, level + 1),
            Sequence(a, b) | Alternative(a, b) => {
                path_too_deep(a, level + 1) || path_too_deep(b, level + 1)
            }
        }
}

#[cfg(test)]
mod tests {
    use super::*;

    const G: &str = "GRAPH <https://x.org/g>";

    fn found(text: &str) -> &'static str {
        match read(text, 10) {
            Err(Refusal::Unsupported(what)) => what,
            other => panic!("{text}: {other:?}"),
        }
    }

    #[test]
    fn a_question_about_named_graphs_is_taken() {
        for text in [
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} }}"),
            format!("SELECT ?g (count(*) AS ?n) WHERE {{ GRAPH ?g {{ ?s a ?t }} }} GROUP BY ?g ORDER BY DESC(?n)"),
            format!("SELECT ?s WHERE {{ {{ {G} {{ ?s <urn:a>/<urn:b>* ?o }} }} UNION {{ {G} {{ ?s <urn:c> 1 }} }} }}"),
            // the pattern in EXISTS is about the same graph, as SPARQL has it
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o FILTER NOT EXISTS {{ ?s <urn:b> ?x }} }} }}"),
            format!("SELECT ?s WHERE {{ VALUES ?s {{ <urn:a> }} {G} {{ ?s ?p ?o }} OPTIONAL {{ {G} {{ ?o ?q ?r }} }} BIND(1 AS ?k) }}"),
            format!("SELECT ?n WHERE {{ {{ SELECT (count(*) AS ?n) WHERE {{ {G} {{ ?s ?p ?o }} }} }} }}"),
            // a word is not what a text or a name says
            format!("SELECT ?from WHERE {{ {G} {{ ?from <urn:service> \"FROM SERVICE x\" }} }} # FROM <urn:x>"),
        ] {
            let q = read(&text, 10).unwrap_or_else(|e| panic!("{text}: {e:?}"));
            assert_eq!(q, Question { kind: "SELECT", text: format!("{text}\nLIMIT 11") });
        }
        let ask = format!("ASK {{ {G} {{ ?s ?p ?o }} }}");
        assert_eq!(
            read(&ask, 10),
            Ok(Question {
                kind: "ASK",
                text: ask
            })
        );
    }

    #[test]
    fn there_is_always_an_end_to_the_rows() {
        let all = format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} }}");
        for own in ["LIMIT 3", "LIMIT 1000", "OFFSET 2 LIMIT 3"] {
            let text = format!("{all} {own}");
            assert_eq!(read(&text, 10).expect("taken").text, text);
        }
        let skips = format!("{all} OFFSET 3");
        assert_eq!(
            read(&skips, 10).expect("taken").text,
            format!("{skips}\nLIMIT 11")
        );
        assert_eq!(found(&format!("{all} LIMIT 1001")), "LIMIT");
        assert_eq!(
            found(&format!("{all} VALUES ?s {{ <urn:a> }}")),
            "VALUES at the end"
        );
    }

    #[test]
    fn one_whose_answer_could_be_wrong_is_refused() {
        assert_eq!(found("SELECT ?s FROM <urn:a> WHERE { ?s ?p ?o }"), "FROM");
        assert_eq!(
            found(&format!("ASK FROM NAMED <urn:a> {{ {G} {{ ?s ?p ?o }} }}")),
            "FROM"
        );
        assert_eq!(
            found("SELECT ?s WHERE { SERVICE <http://x.org/> { ?s ?p ?o } }"),
            "SERVICE"
        );
        assert_eq!(
            found(&format!(
                "SELECT ?s WHERE {{ {G} {{ SERVICE <http://x.org/> {{ ?s ?p ?o }} }} }}"
            )),
            "SERVICE"
        );
        for text in [
            "SELECT ?s WHERE { ?s ?p ?o }".to_string(),
            "ASK { ?s <urn:a>* ?o }".to_string(),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} ?s a ?t }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} OPTIONAL {{ ?s a ?t }} }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} MINUS {{ ?s a ?t }} }}"),
            format!("SELECT ?s WHERE {{ {{ {G} {{ ?s ?p ?o }} }} UNION {{ ?s a ?t }} }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} FILTER EXISTS {{ ?s a ?t }} }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} BIND(IF(!EXISTS {{ ?s a ?t }}, 1, 2) AS ?k) }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} }} ORDER BY (EXISTS {{ ?s a ?t }})"),
            format!("SELECT (sum(IF(EXISTS {{ ?s a ?t }}, 1, 0)) AS ?n) WHERE {{ {G} {{ ?s ?p ?o }} }}"),
            format!("SELECT ?s WHERE {{ {G} {{ ?s ?p ?o }} {{ SELECT ?t WHERE {{ ?s a ?t }} }} }}"),
        ] {
            assert_eq!(found(&text), OUTSIDE, "{text}");
        }
    }

    #[test]
    fn what_is_no_question_is_refused() {
        for (text, says) in [
            (
                "INSERT DATA { GRAPH <urn:a> { <urn:a> <urn:b> <urn:c> } }",
                "a change",
            ),
            ("DROP ALL", "a change"),
            (
                "CONSTRUCT { ?s ?p ?o } WHERE { GRAPH <urn:a> { ?s ?p ?o } }",
                "CONSTRUCT",
            ),
            ("DESCRIBE <urn:a>", "DESCRIBE"),
            ("SELECT ?s WHERE {", "not SPARQL"),
            ("", "not SPARQL"),
        ] {
            match read(text, 10) {
                Err(Refusal::NotAQuestion(told)) => assert!(told.contains(says), "{text}: {told}"),
                other => panic!("{text}: {other:?}"),
            }
        }
    }

    /// 20,000 characters is what the door takes. The test has the worker's stack, and needs more of
    /// it than the worker, because nothing in it is optimised.
    #[test]
    fn nothing_uses_up_the_stack() {
        let all = || {
            for part in [
                "{", "(", "[", "!", "- ", "+", "^", "!(", "[]", "a/", "a|", "1+", "1||", ".", ";",
                "{}", "{}UNION", "1,", "1 IN (",
            ] {
                let many = part.repeat(19_000 / part.len());
                for text in [
                    format!("SELECT * WHERE {many}"),
                    format!("SELECT * WHERE {{ {many} {{}} }}"),
                    format!("SELECT * WHERE {{ {G} {{ ?s ?p ?o FILTER({many}1) }} }}"),
                    format!("SELECT * WHERE {{ {G} {{ ?s {many}<urn:a> ?o }} }}"),
                    format!("SELECT * WHERE {{ {G} {{ ?s ({many}<urn:a>)* ?o }} }}"),
                ] {
                    let _ = read(&text, 10);
                }
            }
            for (part, last) in [("1+", "1"), ("1||", "1")] {
                let sum = |n| {
                    let many = part.repeat(n);
                    format!("SELECT * WHERE {{ {G} {{ ?s ?p ?o FILTER({many}{last}) }} }}")
                };
                assert!(read(&sum(50), 10).is_ok(), "50 x {part}");
                assert_eq!(found(&sum(5_000)), TOO_DEEP, "5000 x {part}");
            }
        };
        let worker = std::thread::Builder::new().stack_size(8 << 20).spawn(all);
        worker.expect("a thread").join().expect("no panic");
    }
}
