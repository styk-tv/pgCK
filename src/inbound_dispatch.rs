//! F1-inbound — the WSS governed-write bridge.
//!
//! The old external Go relay did two jobs: drain `ckp.outbox` → NATS (pgCK's
//! `-nats` build now owns that) AND run `ckp.dispatch` for a WSS-published action
//! and reply on `result.kernel.<K>.<verb>`. This module is the in-kernel
//! replacement for that inbound half, so the Go relay can be dropped entirely.
//!
//! The relay thread (`nats_client`) can't touch SPI, so it [`enqueue`]s each
//! inbound `input.kernel.pgCK.action.<verb>` action here; the bgworker `tick()`
//! calls [`drain_and_dispatch`], which runs the governed `ckp.dispatch` in its own
//! transaction with `ckp.requester` set from the connection's identity (server-set,
//! never payload-asserted — TR-02), and hands the typed jsonb result back to the
//! publish thread for `result.kernel.pgCK.<verb>`, echoing the inbound `Trace-Id`.
#![allow(dead_code)]

use pgrx::bgworkers::BackgroundWorker;
use pgrx::spi::Spi;
use std::collections::{HashSet, VecDeque};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

/// One inbound governed action awaiting dispatch on the bgworker thread.
pub struct InboundAction {
    /// The kernel segment the caller addressed, from `input.kernel.<K>.…`. Set as
    /// `ckp.project` for the dispatch transaction so the seal is gated by the
    /// caller's own composed surface. Without it every write fell to the
    /// `DEFAULT 'demo'` in `ckp.dispatch` and sealed ungated.
    pub kernel: String,
    /// The governed verb, parsed from `input.kernel.<K>.action.<verb>`.
    pub verb: String,
    /// The message body — the `ckp.dispatch` payload (a JSON object).
    pub payload: Vec<u8>,
    /// Where the typed result goes: `result.kernel.pgCK.<verb>`.
    pub result_subject: String,
    /// Inbound headers to echo on the reply (Trace-Id correlation).
    pub headers: Vec<(String, String)>,
    /// The verified participant (`sub`) when the connection was admitted with a
    /// verified identity; `None` ⇒ anonymous (the SQL mints `anon:<nonce>`).
    pub identity: Option<String>,
    /// What the app calls this connection among others of the same login (`Ck-Client`). It decides
    /// about the order only, never about who acts.
    pub client: Option<String>,
    /// When it came in.
    pub at: Instant,
}

/// A verified connection the login responder just admitted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Arrival {
    /// The identity as it appears in this connection's subjects.
    pub sub: String,
    pub holder: crate::jwt_verify::Holder,
}

/// Bound the queue so a stalled tick can't grow it without limit. Whoever comes after that is told.
const MAX_QUEUE: usize = 1000;

/// The verbs that only look. They overtake what other chats have waiting to be written.
///
/// Any other verb keeps its place, so a new one never overtakes by accident. A chat's own order
/// holds either way: an entry that does not belong here could make others wait, but not give
/// anybody a wrong answer.
/// `authority.mine` notes when the chat was last seen and is here all the same, because every
/// chat begins with it. The database has the same list in `ckp._only_looks`.
/// `instance.validate` and `integrity.check` are not here: the first loads the record into the
/// store to have it checked, the second may join the rules of a kernel anew.
const READS: &[&str] = &[
    "adoption.check",
    "affordances",
    "authority.mine",
    "chat.recall",
    "code.graphs",
    "code.query",
    "concept.match",
    "decision.in_force",
    "decision.recall",
    "fleet.adoptions",
    "instance.explain",
    "instance.get",
    "instance.provenance",
    "instance.query",
    "instance.reach",
    "instance.snapshot",
    "instance.verify",
    "instances.count",
    "instances.last",
    "instances.list",
    "kernel.copy",
    "kernels.list",
    "project.resolve",
    "proposal.recall",
    "provenance",
    "snapshot.board",
    "surface.check",
    "surface.declared",
    "surface.explain",
    "surface.grounding",
    "surface.refusals",
    "surface.typecheck",
    "surface.unshaped",
    "wave.signals",
    "wave.status",
];

/// How long one call of [`drain_and_dispatch`] goes on while messages keep coming. After that
/// the worker looks after everything else once.
const TURN: Duration = Duration::from_millis(500);

fn queue() -> &'static Mutex<VecDeque<InboundAction>> {
    static Q: OnceLock<Mutex<VecDeque<InboundAction>>> = OnceLock::new();
    Q.get_or_init(|| Mutex::new(VecDeque::new()))
}

/// Enqueue an inbound action (called from the relay thread). When too many are waiting it comes
/// back, and whoever sent it has to be told that nothing was done.
pub fn enqueue(action: InboundAction) -> Option<InboundAction> {
    let too_many = match queue().lock() {
        Ok(mut q) => take_in(&mut q, action),
        Err(_) => Some(action),
    };
    crate::bgworker::wake();
    too_many
}

fn take_in(q: &mut VecDeque<InboundAction>, action: InboundAction) -> Option<InboundAction> {
    if q.len() >= MAX_QUEUE {
        return Some(action);
    }
    q.push_back(action);
    None
}

fn arrivals() -> &'static Mutex<VecDeque<Arrival>> {
    static Q: OnceLock<Mutex<VecDeque<Arrival>>> = OnceLock::new();
    Q.get_or_init(|| Mutex::new(VecDeque::new()))
}

/// The kernels of workspaces that have signed in and are not made yet. What a login may reach is
/// fixed when it connects, so whoever signs in while one is being made is given it as well.
/// Without this they could not reach it until they connected again.
#[derive(Clone, Default)]
pub struct Announced(Vec<String>);

impl Announced {
    fn add(&mut self, arrival: &Arrival) {
        self.0.extend(arrival.holder.kernel.clone());
    }

    /// One arrival has been looked after. Another one of the same workspace may still wait.
    fn done(&mut self, arrival: &Arrival) {
        let kernel = arrival.holder.kernel.as_ref();
        if let Some(at) = self.0.iter().position(|k| Some(k) == kernel) {
            self.0.swap_remove(at);
        }
    }

    /// The kernels that are there, and these.
    pub fn and(self, mut kernels: Vec<String>) -> Vec<String> {
        for k in self.0 {
            if !kernels.contains(&k) {
                kernels.push(k);
            }
        }
        kernels
    }
}

fn announcements() -> &'static Mutex<Announced> {
    static A: OnceLock<Mutex<Announced>> = OnceLock::new();
    A.get_or_init(Mutex::default)
}

/// Read this before the kernels that are there. The other way round, one that is made in between
/// is in neither.
pub fn announced() -> Announced {
    announcements()
        .lock()
        .map(|a| a.clone())
        .unwrap_or_default()
}

/// Queue an admitted connection (called from the relay thread).
pub fn enqueue_arrival(arrival: Arrival) {
    if let Ok(mut q) = arrivals().lock() {
        if q.len() < MAX_QUEUE {
            if let Ok(mut a) = announcements().lock() {
                a.add(&arrival);
            }
            q.push_back(arrival);
        }
    }
    crate::bgworker::wake();
}

fn next_arrival() -> Option<Arrival> {
    arrivals().lock().ok()?.pop_front()
}

/// Whoever only has to be noted comes before those whose kernel is still to be made, and waits for
/// none of them. Among themselves everyone keeps their place.
fn noted_first(waiting: &mut VecDeque<Arrival>, there: &HashSet<String>) {
    let to_make = |a: &Arrival| matches!(&a.holder.kernel, Some(k) if !there.contains(k));
    waiting.make_contiguous().sort_by_key(to_make);
}

/// Put the waiting arrivals in that order. One alone needs none.
fn sort_arrivals() {
    let names: Vec<String> = match arrivals().lock() {
        Ok(q) if q.len() > 1 => q.iter().filter_map(|a| a.holder.kernel.clone()).collect(),
        _ => return,
    };
    let there: Result<HashSet<String>, pgrx::spi::Error> = BackgroundWorker::transaction(|| {
        Spi::connect(|client| {
            let known = client
                .select(
                    "SELECT to_regprocedure('ckp._has_kernel(text)') IS NOT NULL",
                    Some(1),
                    &[],
                )?
                .first()
                .get_one::<bool>()?;
            if known != Some(true) {
                return Ok(HashSet::new());
            }
            let rows = client.select(
                "SELECT DISTINCT k FROM unnest($1::text[]) k WHERE ckp._has_kernel(k)",
                None,
                &[names.into()],
            )?;
            rows.into_iter()
                .filter_map(|row| row.get::<String>(1).transpose())
                .collect()
        })
    });
    match there {
        Ok(there) => {
            if let Ok(mut q) = arrivals().lock() {
                noted_first(&mut q, &there);
            }
        }
        Err(e) => pgrx::log!("pgck: arrivals stay in their order: {e}"),
    }
}

/// Everyone whose arrival is still queued.
fn arriving() -> HashSet<String> {
    arrivals()
        .lock()
        .map(|q| q.iter().map(|a| a.sub.clone()).collect())
        .unwrap_or_default()
}

/// Record one arrival and create the workspace's kernel if it is new. `ckp.arrive` never
/// raises for a refusal; it stores the reason and returns it. Returns whether a kernel was
/// created. A catalog from before 0.5.2 has no such function, and nothing happens.
fn arrive(a: &Arrival) -> bool {
    let a = a.clone();
    let kind = if a.holder.human { "human" } else { "bot" };
    let result: Result<Option<String>, pgrx::spi::Error> = BackgroundWorker::transaction(|| {
        Spi::connect_mut(|client| {
            let known = client
                .select(
                    "SELECT to_regprocedure('ckp.arrive(text,text,text,text,text)') IS NOT NULL",
                    Some(1),
                    &[],
                )?
                .first()
                .get_one::<bool>()?;
            if known != Some(true) {
                return Ok(None);
            }
            client
                .update(
                    "SELECT ckp.arrive($1, $2, $3, $4, $5)::text",
                    Some(1),
                    &[
                        a.sub.clone().into(),
                        kind.into(),
                        a.holder.person.clone().into(),
                        a.holder.kernel.clone().into(),
                        a.holder.repository.clone().into(),
                    ],
                )?
                .first()
                .get_one::<String>()
        })
    });
    match result {
        Ok(Some(report)) => {
            pgrx::log!("pgck: arrival {} {}", a.sub, report);
            report.contains("\"created\": true")
        }
        Ok(None) => false,
        Err(e) => {
            pgrx::log!("pgck: arrival {} could not be recorded: {e}", a.sub);
            false
        }
    }
}

fn take_all() -> Vec<InboundAction> {
    match queue().lock() {
        Ok(mut q) => q.drain(..).collect(),
        Err(_) => Vec::new(),
    }
}

/// Answer what is waiting, through the governed door. Called from the bgworker `tick()` (which
/// owns SPI). Each action runs in its own transaction; the typed result (or a structured
/// `ok:false` on error, so the client's Trace-Id correlation still resolves) is queued for
/// publish.
///
/// It goes in rounds: whoever has arrived, then everything that only looks, then ONE message
/// that may write, and then the queue is looked at again. A read therefore waits for one write
/// at most, not for all that others have sent before it, and a stream of reads holds up no
/// writer for longer than one round. Creating a kernel takes a moment, so a round does that
/// once at most, after it has noted everybody whose kernel is there.
///
/// The messages are taken first and the waiting arrivals read second. An arrival is queued
/// before its connection can send, so a new workspace's first call always finds its kernel.
///
/// `kernels_changed` runs after a kernel was created and before anyone is told, so whoever
/// hears of the new kernel can log in to it at once. `committed` runs at the end of each round
/// and sends the notices of what was written in it.
pub fn drain_and_dispatch(kernels_changed: impl Fn(), committed: impl Fn()) {
    let end = Instant::now() + TURN;
    let mut waiting = Vec::new();
    loop {
        let mut worked = false;
        sort_arrivals();
        while let Some(arrival) = next_arrival() {
            worked = true;
            let made = arrive(&arrival);
            if made {
                kernels_changed();
            }
            // after that, or a login in between would find it in neither place
            if let Ok(mut a) = announcements().lock() {
                a.done(&arrival);
            }
            if made {
                break;
            }
        }
        waiting.extend(take_all());
        let (now, later) = next_round(waiting, &arriving());
        waiting = later;
        worked |= !now.is_empty();
        for action in now {
            answer(&action, &kernels_changed);
        }
        if !worked {
            break;
        }
        committed();
        if Instant::now() >= end {
            // There may be more. The worker comes back at once instead of pausing.
            crate::bgworker::wake();
            break;
        }
    }
    put_back(waiting);
}

/// What is answered in this round, and what stays. All reads that no earlier message of the same
/// chat holds back come first, then the first message that is not a read. Nothing of a chat is
/// taken while its own arrival is still queued. What stays keeps its order.
///
/// A chat is its login, not its connection: after a reload it asks on a new connection, and
/// must not be answered before the write whose reply it lost. Only an app that names its
/// connections itself splits a login: each name is a chat of its own, and so is no name.
/// Connections without a login count as one.
fn next_round(
    waiting: Vec<InboundAction>,
    arriving: &HashSet<String>,
) -> (Vec<InboundAction>, Vec<InboundAction>) {
    let mut held = HashSet::new();
    let mut now = Vec::new();
    let mut write = None;
    let mut later = Vec::new();
    for action in waiting {
        let arrives = matches!(&action.identity, Some(who) if arriving.contains(who));
        let chat = (action.identity.clone(), action.client.clone());
        if arrives || held.contains(&chat) {
            later.push(action);
        } else if READS.contains(&action.verb.as_str()) {
            now.push(action);
        } else {
            held.insert(chat);
            if write.is_none() {
                write = Some(action);
            } else {
                later.push(action);
            }
        }
    }
    now.extend(write);
    (now, later)
}

fn put_back(actions: Vec<InboundAction>) {
    if let Ok(mut q) = queue().lock() {
        for action in actions.into_iter().rev() {
            q.push_front(action);
        }
    }
}

fn answer(action: &InboundAction, kernels_changed: &impl Fn()) {
    let result = dispatch_one(action);
    if action.verb == "kernel.germinate" {
        kernels_changed();
    }
    // what concerns graphs of the code is answered by the worker of the other database
    if action.verb.starts_with("code.") && crate::code_worker::hand_on(action, &result) {
        return;
    }
    let _ = crate::nats_client::publish_answer(&action.result_subject, &result, &action.headers);
}

fn dispatch_one(action: &InboundAction) -> String {
    let verb = action.verb.clone();
    let payload = String::from_utf8_lossy(&action.payload).to_string();
    let identity = action.identity.clone();
    let kernel = action.kernel.clone();

    let out: Result<Option<String>, pgrx::spi::Error> = BackgroundWorker::transaction(|| {
        Spi::connect_mut(|client| {
            // Identity is server-set from the verified connection, never the
            // payload (TR-02), and LOCAL to this txn so it can't leak across
            // actions. Anonymous ⇒ leave `ckp.requester` unset so the seal path
            // mints `urn:ckp:participant:anon:<nonce>` (never an empty slug).
            if let Some(sub) = &identity {
                client.update(
                    "SELECT set_config('ckp.requester', $1, true)",
                    None,
                    &[sub.clone().into()],
                )?;
            }
            // The kernel the caller addressed, LOCAL to this txn exactly as the
            // requester is. `ckp.dispatch` reads
            // `COALESCE(current_setting('ckp.project', true), 'demo')` — the SQL
            // side was always parameterised and simply never told, so every seal
            // through the door was gated by demo's surface instead of the
            // caller's. Broker-enforced: the segment survives only because the
            // callout granted publish on it.
            if !kernel.is_empty() {
                client.update(
                    "SELECT set_config('ckp.project', $1, true)",
                    None,
                    &[kernel.clone().into()],
                )?;
            }
            let table = client.update(
                // _dispatch_safe, NOT dispatch: a RAISE inside this SPI call unwinds as a
                // pgrx PANIC, not a Result::Err, so the `match out` below never runs and
                // the WORKER DIES — taking the auth-callout responder with it and closing
                // the door for every client (measured 2026-08-11: pgck-bridge exit code 1
                // on a NodeKind refusal). The wrapper catches in PL/pgSQL, where the
                // EXCEPTION block's subtransaction rolls the refusal back cleanly.
                "SELECT ckp._dispatch_safe($1, $2::jsonb)::text",
                Some(1),
                &[verb.clone().into(), payload.clone().into()],
            )?;
            let mut result = None;
            for row in table {
                result = row.get::<String>(1)?;
            }
            Ok(result)
        })
    });

    match out {
        Ok(Some(json)) => json,
        Ok(None) => r#"{"ok":false,"error":"dispatch returned null"}"#.to_string(),
        Err(e) => format!(
            r#"{{"ok":false,"error":"dispatch failed: {}"}}"#,
            e.to_string().replace('"', "'")
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn action(sub: Option<&str>, verb: &str) -> InboundAction {
        InboundAction {
            kernel: "k".into(),
            verb: verb.into(),
            payload: Vec::new(),
            result_subject: String::new(),
            headers: Vec::new(),
            identity: sub.map(str::to_string),
            client: None,
            at: Instant::now(),
        }
    }

    fn named(sub: &str, client: &str, verb: &str) -> InboundAction {
        InboundAction {
            client: Some(client.into()),
            ..action(Some(sub), verb)
        }
    }

    /// What is answered in each round, until nothing is left to answer.
    fn rounds(mut waiting: Vec<InboundAction>, arriving: &[&str]) -> Vec<Vec<String>> {
        let arriving: HashSet<String> = arriving.iter().map(|s| s.to_string()).collect();
        let mut out = Vec::new();
        loop {
            let (now, later) = next_round(waiting, &arriving);
            if now.is_empty() {
                return out;
            }
            waiting = later;
            out.push(
                now.iter()
                    .map(|a| {
                        let who = a.identity.as_deref().unwrap_or("-");
                        format!("{who} {}", a.verb)
                    })
                    .collect(),
            );
        }
    }

    fn arrival(kernel: Option<&str>) -> Arrival {
        Arrival {
            sub: "local-a".into(),
            holder: crate::jwt_verify::Holder {
                human: kernel.is_none(),
                kernel: kernel.map(str::to_string),
                person: None,
                repository: None,
            },
        }
    }

    #[test]
    fn a_login_counts_the_kernels_that_are_being_made() {
        let there = || vec!["old".to_string()];
        let mut a = Announced::default();
        for k in [Some("new"), None, Some("old"), Some("new")] {
            a.add(&arrival(k));
        }
        assert_eq!(a.clone().and(there()), ["old", "new"]);
        // two chats of one workspace: the first is looked after, the second still waits
        a.done(&arrival(Some("new")));
        assert_eq!(a.clone().and(there()), ["old", "new"]);
        a.done(&arrival(None));
        a.done(&arrival(Some("new")));
        a.done(&arrival(Some("new")));
        assert_eq!(a.and(there()), ["old"]);
    }

    #[test]
    fn who_only_has_to_be_noted_waits_for_no_kernel() {
        let named = |sub: &str, kernel: Option<&str>| Arrival {
            sub: sub.into(),
            ..arrival(kernel)
        };
        let mut q = VecDeque::from([
            named("1", Some("new")),
            named("2", Some("old")),
            named("3", Some("newer")),
            named("4", None),
            named("5", Some("new")),
            named("6", Some("old")),
        ]);
        noted_first(&mut q, &HashSet::from(["old".to_string()]));
        let order: Vec<&str> = q.iter().map(|a| a.sub.as_str()).collect();
        assert_eq!(order, ["2", "4", "6", "1", "3", "5"]);
    }

    const READ: &str = "decision.recall";
    const WRITE: &str = "decision.record";

    #[test]
    fn a_read_overtakes_what_others_write() {
        let got = rounds(
            vec![
                action(Some("a"), WRITE),
                action(Some("b"), WRITE),
                action(Some("c"), READ),
                action(Some("d"), READ),
            ],
            &[],
        );
        assert_eq!(
            got,
            [
                vec![
                    "c decision.recall",
                    "d decision.recall",
                    "a decision.record"
                ],
                vec!["b decision.record"],
            ]
        );
    }

    #[test]
    fn what_one_chat_sends_keeps_its_order() {
        let got = rounds(
            vec![
                action(Some("a"), READ),
                action(Some("a"), WRITE),
                action(Some("a"), READ),
                action(Some("a"), WRITE),
                action(Some("b"), WRITE),
                action(Some("b"), READ),
            ],
            &[],
        );
        assert_eq!(
            got,
            [
                vec!["a decision.recall", "a decision.record"],
                vec!["a decision.recall", "a decision.record"],
                vec!["b decision.record"],
                vec!["b decision.recall"],
            ]
        );
    }

    #[test]
    fn those_still_arriving_wait() {
        let got = rounds(
            vec![
                action(Some("new"), WRITE),
                action(Some("known"), WRITE),
                action(None, READ),
                action(Some("new"), READ),
                action(Some("known"), READ),
            ],
            &["new"],
        );
        assert_eq!(
            got,
            [
                vec!["- decision.recall", "known decision.record"],
                vec!["known decision.recall"],
            ]
        );
    }

    #[test]
    fn only_a_name_splits_a_login() {
        let first = |waiting| next_round(waiting, &HashSet::new()).0.len();
        // two pages of one person: the one that reads does not wait for the one that writes
        assert_eq!(
            first(vec![named("a", "1", WRITE), named("a", "2", READ)]),
            2
        );
        // the same page, also on a new connection
        assert_eq!(
            first(vec![named("a", "1", WRITE), named("a", "1", READ)]),
            1
        );
        // without a name everything of a login keeps its order, as before there were names
        assert_eq!(
            first(vec![action(Some("a"), WRITE), action(Some("a"), READ)]),
            1
        );
        assert_eq!(
            first(vec![action(Some("a"), WRITE), named("a", "2", READ)]),
            2
        );
        // a name means nothing beyond its own login
        assert_eq!(
            first(vec![named("a", "1", WRITE), named("b", "1", READ)]),
            2
        );
    }

    #[test]
    fn no_name_gets_ahead_of_its_own_arrival() {
        let arriving = HashSet::from(["new".to_string()]);
        let (now, later) = next_round(
            vec![named("new", "1", READ), action(Some("new"), READ)],
            &arriving,
        );
        assert_eq!((now.len(), later.len()), (0, 2));
    }

    #[test]
    fn a_full_queue_gives_the_call_back() {
        let mut q = VecDeque::new();
        for _ in 0..MAX_QUEUE {
            assert!(take_in(&mut q, action(None, READ)).is_none());
        }
        assert!(take_in(&mut q, action(None, WRITE)).is_some_and(|a| a.verb == WRITE));
        assert_eq!(q.len(), MAX_QUEUE);
    }

    #[test]
    fn a_verb_nobody_listed_keeps_its_place() {
        let got = rounds(
            vec![
                action(Some("a"), WRITE),
                action(Some("b"), "integrity.check"),
                action(Some("c"), "my.own.verb"),
            ],
            &[],
        );
        assert_eq!(
            got,
            [
                vec!["a decision.record"],
                vec!["b integrity.check"],
                vec!["c my.own.verb"],
            ]
        );
    }

    /// The database has the same list: what is not on it takes the store's lock first.
    #[test]
    fn the_database_knows_the_same_reads() {
        let sql = include_str!("sql/pgck-baseline.sql");
        let from = sql
            .find("FUNCTION ckp._only_looks(")
            .expect("the function is there");
        let list = &sql[from..];
        let list = &list[list.find("ARRAY[").expect("its list") + 6..];
        let list = &list[..list.find("])").expect("its end")];
        let names: Vec<&str> = list
            .split(',')
            .map(|name| name.trim().trim_matches('\''))
            .collect();
        assert_eq!(names, READS);
    }

    /// `s105` runs every one of them in a transaction that cannot write.
    #[test]
    fn every_read_is_checked_against_the_database() {
        let suite = include_str!("sql/test/s105_reads_go_first.sql");
        for verb in READS {
            assert!(
                suite.contains(&format!("('{verb}',")),
                "{verb} is not in s105"
            );
        }
        assert!(READS.is_sorted());
    }
}
