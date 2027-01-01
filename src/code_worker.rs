//! Graphs of the code, in a database beside the door (`pgck.code_database`).
//!
//! A graph of a repository has tens of thousands of statements. In the door's own store they would
//! be read by every question that names no graph, and a long question about them would hold up
//! everybody. So they are in a database of their own, and a worker of its own serves it:
//!
//!   the door's worker     checks who asks (`ckp._code_call`) and hands the call on, as it came
//!   `pgck.code`           the subject between the two. No client may publish on it: a login is
//!                         granted the input subjects of its kernel and nothing else
//!   this worker           knows only `code`. It answers the caller directly
//!
//! Ten seconds after a call has come in there is an answer, whatever it is. The waiting for others
//! counts, because a client gives up after 15.

use pgrx::bgworkers::BackgroundWorker;
use pgrx::pg_sys;
use pgrx::spi::Spi;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::ffi::c_int;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::code_question::{self, Refusal};
use crate::inbound_dispatch::InboundAction;

/// Between the door's worker and this one.
pub const SUBJECT: &str = "pgck.code";

/// From a call's arrival at the door to its answer.
const TIME: Duration = Duration::from_secs(10);

/// What is left of it has to be enough to begin.
const LEAST: Duration = Duration::from_millis(50);

/// A message holds 1 MB, with what is added to the call.
const LARGEST: usize = 1_000_000;

/// How many may wait. Each has to be answered in ten seconds.
const MAX_QUEUE: usize = 200;

/// A call as it came from the door's worker.
#[derive(Debug, PartialEq)]
pub struct CodeCall {
    verb: String,
    workspace: String,
    by: String,
    result_subject: String,
    /// To go back with the answer.
    headers: Vec<(String, String)>,
    payload: Vec<u8>,
    until: Instant,
}

// ── at the door ──────────────────────────────────────────────────────────────

/// Pass a call on when the door says so. `false`: `reply` is the answer, for instance a refusal.
pub fn hand_on(action: &InboundAction, reply: &str) -> bool {
    let Some((workspace, by)) = handed_to(reply) else {
        return false;
    };
    let left = TIME.saturating_sub(action.at.elapsed());
    let refused = if left < LEAST {
        Some(busy())
    } else if action.payload.len() > LARGEST {
        Some(refusal(
            "invalid_param",
            "22023",
            "the call is too large for one message. Send the text in smaller parts",
            json!({"param": "text"}),
        ))
    } else {
        None
    };
    let sent = match refused {
        Some(r) => crate::nats_client::publish_answer(
            &action.result_subject,
            &with_req(r, &action.payload),
            &action.headers,
        ),
        None => crate::nats_client::publish(
            SUBJECT,
            &action.payload,
            &to_headers(action, &workspace, &by, left),
        ),
    };
    if let Err(e) = sent {
        pgrx::log!("pgck: a call about code could not be passed on: {e}");
    }
    true
}

fn handed_to(reply: &str) -> Option<(String, String)> {
    let reply: Value = serde_json::from_str(reply).ok()?;
    let on = reply.get("handOn")?;
    Some((
        on["workspace"].as_str()?.to_string(),
        on["by"].as_str()?.to_string(),
    ))
}

/// The call goes on unchanged. What the door found out about it stands beside it. Two workers have
/// no clock in common that never steps, so it is the time that is left.
fn to_headers(
    action: &InboundAction,
    workspace: &str,
    by: &str,
    left: Duration,
) -> Vec<(String, String)> {
    let mut headers = action.headers.clone();
    for (name, value) in [
        ("Code-Verb", action.verb.clone()),
        ("Code-Workspace", workspace.to_string()),
        ("Code-By", by.to_string()),
        ("Code-Result", action.result_subject.clone()),
        ("Code-Left", left.as_millis().to_string()),
    ] {
        headers.push((name.to_string(), value));
    }
    headers
}

// ── beside the door ──────────────────────────────────────────────────────────

/// The same read again. `header` gives one by its name, `echo` those that go back to the caller.
pub fn from_headers(
    header: impl Fn(&str) -> Option<String>,
    echo: Vec<(String, String)>,
    payload: Vec<u8>,
) -> Option<CodeCall> {
    let left = header("Code-Left")?.parse().ok()?;
    Some(CodeCall {
        verb: header("Code-Verb")?,
        workspace: header("Code-Workspace")?,
        by: header("Code-By")?,
        result_subject: header("Code-Result")?,
        headers: echo,
        payload,
        until: Instant::now() + Duration::from_millis(left).min(TIME),
    })
}

fn queue() -> &'static Mutex<VecDeque<CodeCall>> {
    static Q: OnceLock<Mutex<VecDeque<CodeCall>>> = OnceLock::new();
    Q.get_or_init(Mutex::default)
}

/// Take a call in, from the thread that listens. One too many gets its answer there.
pub fn enqueue(call: CodeCall) {
    let too_many = match queue().lock() {
        Ok(mut q) if q.len() < MAX_QUEUE => {
            q.push_back(call);
            None
        }
        _ => Some(call),
    };
    if let Some(call) = too_many {
        // this thread serves the connection, so it must not wait for the one that sends
        std::thread::spawn(move || send(&call, busy()));
    }
    crate::bgworker::wake();
}

/// Set when the subject is listened to. Before that, a call handed on would be lost.
static LISTENS: AtomicBool = AtomicBool::new(false);

pub fn listens() {
    LISTENS.store(true, Ordering::Relaxed);
    crate::bgworker::wake();
}

/// Bring the database to this version. An error ends the worker, and it is started again.
pub fn prepare() {
    BackgroundWorker::transaction(|| {
        if let Err(e) = Spi::run(include_str!("sql/code.sql")) {
            pgrx::error!("pgck: the database for code graphs could not be prepared: {e}");
        }
    });
}

/// One round: answer everything that waits, one call after the other.
pub fn tick() {
    static OPEN: OnceLock<()> = OnceLock::new();
    if LISTENS.load(Ordering::Relaxed) && OPEN.get().is_none() {
        // The door looks for this lock. It goes when the worker goes.
        let held = BackgroundWorker::transaction(|| {
            Spi::run("SELECT pg_advisory_lock_shared(1668244581)").is_ok()
        });
        if held {
            let _ = OPEN.set(());
            pgrx::log!("pgck: code graphs are served");
        }
    }
    while let Some(call) = queue().lock().ok().and_then(|mut q| q.pop_front()) {
        let result = answer(&call);
        send(&call, result);
    }
}

fn send(call: &CodeCall, result: Value) {
    let result = with_req(result, &call.payload);
    if let Err(e) = crate::nats_client::publish_answer(&call.result_subject, &result, &call.headers)
    {
        pgrx::log!("pgck: an answer about code could not be sent: {e}");
    }
}

fn answer(call: &CodeCall) -> Value {
    let left = call.until.saturating_duration_since(Instant::now());
    if left < LEAST {
        return busy();
    }
    let Ok(mut payload) = serde_json::from_slice::<Value>(&call.payload) else {
        return refusal("invalid_param", "22023", "the call is not JSON", json!({}));
    };
    let mut kind = None;
    if call.verb == "code.query" {
        let limit = payload["limit"]
            .as_u64()
            .map_or(code_question::MOST, |n| n as usize);
        match code_question::read(payload["query"].as_str().unwrap_or_default(), limit) {
            Ok(q) => {
                payload["query"] = q.text.into();
                kind = Some(q.kind.to_string());
            }
            Err(why) => return not_asked(why),
        }
    }
    let args = [
        call.verb.clone().into(),
        payload.to_string().into(),
        call.workspace.clone().into(),
        call.by.clone().into(),
        kind.into(),
    ];
    let said = BackgroundWorker::transaction(|| {
        let _limit = Limit::start(left);
        Spi::connect_mut(|client| {
            client
                .update(
                    "SELECT code.answer($1, $2::jsonb, $3, $4, $5)::text",
                    Some(1),
                    &args,
                )?
                .first()
                .get_one::<String>()
        })
    });
    match said {
        Ok(Some(json)) => serde_json::from_str(&json).unwrap_or_else(|e| failed(&e.to_string())),
        Ok(None) => failed("no answer"),
        Err(e) => failed(&e.to_string()),
    }
}

fn not_asked(why: Refusal) -> Value {
    match why {
        Refusal::NotAQuestion(told) => refusal("not_a_question", "22023", &told, json!({})),
        Refusal::Unsupported(found) => {
            let hint = match found {
                "FROM" => "pgRDF does not look at FROM, so the answer would be about every graph. Write GRAPH <address> { … } around the patterns instead",
                "SERVICE" => "a question is answered from the graphs in this database and asks nobody else",
                "too many levels" => "brackets in brackets, or a chain of operators, may have 100 levels. Ask in several questions, or write a list with IN or VALUES",
                "LIMIT" => "an answer has at most 1000 rows. Leave LIMIT out, and the reply says with `more` whether there are more; OFFSET then gives the next ones",
                "VALUES at the end" => "write VALUES inside the braces. Behind them it leaves no place for an end to the rows",
                _ => "a pattern outside GRAPH would run over every graph, so what is in two of them would count twice. Write GRAPH <address> { … } around each pattern, or GRAPH ?g { … } and ask for ?g too. code.graphs lists the addresses",
            };
            refusal(
                "unsupported_question",
                "22023",
                hint,
                json!({ "found": found }),
            )
        }
    }
}

fn refusal(error: &str, sqlstate: &str, hint: &str, more: Value) -> Value {
    let mut r = json!({"ok": false, "refused": true, "error": error, "code": error, "sqlstate": sqlstate, "hint": hint});
    if let (Some(r), Value::Object(more)) = (r.as_object_mut(), more) {
        r.extend(more);
    }
    r
}

fn busy() -> Value {
    refusal(
        "door_busy",
        "53300",
        "others were asking about code for the whole time this call had, so nothing was done with it. Send it again",
        json!({}),
    )
}

fn failed(told: &str) -> Value {
    json!({"ok": false, "error": "code_failed", "code": "code_failed", "sqlstate": "XX000", "hint": told})
}

/// Every reply of the door carries what the caller called its request.
fn with_req(mut reply: Value, payload: &[u8]) -> String {
    if let Some(r) = reply.as_object_mut() {
        r.entry("req").or_insert_with(|| {
            serde_json::from_slice::<Value>(payload)
                .ok()
                .and_then(|p| p.get("req").cloned())
                .unwrap_or(Value::Null)
        });
    }
    reply.to_string()
}

// ── the time limit ───────────────────────────────────────────────────────────

extern "C" {
    // utils/timeout.h, which pgrx does not bring along
    fn enable_timeout_after(id: c_int, delay_ms: c_int);
    fn disable_timeout(id: c_int, keep_indicator: bool);
}

/// `STATEMENT_TIMEOUT` of `enum TimeoutId`, the same in every version since 9.3. PostgreSQL has a
/// handler for it in each process with a database, and only its own command loop sets it off. A
/// worker has no such loop, so the setting `statement_timeout` does nothing here.
const STATEMENT_TIMEOUT: c_int = 3;

/// As long as it lives, what runs is cancelled when the time is over.
struct Limit;

impl Limit {
    fn start(left: Duration) -> Self {
        let ms = c_int::try_from(left.as_millis())
            .unwrap_or(c_int::MAX)
            .max(1);
        // SAFETY: called on the worker's own thread, inside a transaction.
        unsafe { enable_timeout_after(STATEMENT_TIMEOUT, ms) };
        Limit
    }
}

impl Drop for Limit {
    fn drop(&mut self) {
        // SAFETY: as above. One that came after the last statement must not hit the next one.
        unsafe {
            disable_timeout(STATEMENT_TIMEOUT, false);
            pg_sys::QueryCancelPending = 0;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn action() -> InboundAction {
        InboundAction {
            kernel: "one".into(),
            verb: "code.load".into(),
            payload: br#"{"graph":"urn:x:1","text":"","req":7}"#.to_vec(),
            result_subject: "result.kernel.one.code.load".into(),
            headers: vec![("Trace-Id".into(), "t-1".into())],
            identity: Some("local-a-one_c".into()),
            client: None,
            at: Instant::now(),
        }
    }

    #[test]
    fn only_what_the_door_hands_on_goes_on() {
        let on = r#"{"ok": true, "req": null, "handOn": {"by": "b", "workspace": "one"}}"#;
        assert_eq!(handed_to(on), Some(("one".into(), "b".into())));
        for no in [
            r#"{"ok": false, "error": "code_away"}"#,
            r#"{"ok": true, "handOn": {"by": "b"}}"#,
            "no json",
        ] {
            assert_eq!(handed_to(no), None, "{no}");
        }
    }

    #[test]
    fn a_call_arrives_as_it_was_handed_on() {
        let a = action();
        let sent = to_headers(&a, "one", "b", Duration::from_millis(9_000));
        let header = |name: &str| {
            sent.iter()
                .find(|(n, _)| n == name)
                .map(|(_, value)| value.clone())
        };
        let echo = vec![("Trace-Id".to_string(), header("Trace-Id").expect("kept"))];
        let call = from_headers(header, echo, a.payload.clone()).expect("a call");
        assert_eq!((call.workspace.as_str(), call.by.as_str()), ("one", "b"));
        assert_eq!((call.verb, call.result_subject), (a.verb, a.result_subject));
        assert_eq!((call.headers, call.payload), (a.headers, a.payload));
        let left = call.until.saturating_duration_since(Instant::now());
        assert!(
            left > Duration::from_secs(8) && left <= Duration::from_secs(9),
            "{left:?}"
        );
        assert_eq!(from_headers(|_| None, Vec::new(), Vec::new()), None);
    }

    #[test]
    fn an_answer_carries_what_the_caller_called_it() {
        let said = |r, p: &[u8]| serde_json::from_str::<Value>(&with_req(r, p)).expect("json");
        assert_eq!(said(busy(), &action().payload)["req"], 7);
        assert_eq!(said(busy(), b"{}")["req"], Value::Null);
        assert_eq!(said(json!({"req": 1}), b"{}")["req"], 1);
    }

    #[test]
    fn a_refused_question_says_what_is_in_the_way() {
        let r = not_asked(Refusal::Unsupported("FROM"));
        assert_eq!(
            (&r["found"], &r["sqlstate"], &r["code"]),
            (&json!("FROM"), &json!("22023"), &r["error"])
        );
        assert!(r["hint"]
            .as_str()
            .is_some_and(|h| h.contains("GRAPH <address>")));
    }
}
