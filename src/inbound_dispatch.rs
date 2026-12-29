//! F1-inbound — the WSS governed-write bridge (SPEC.PGCK.NATS.LLD §7, the CKA-4 seam).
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

/// One inbound governed action awaiting dispatch on the bgworker thread.
pub struct InboundAction {
    /// The kernel segment the caller addressed, from `input.kernel.<K>.…`. Set as
    /// `ckp.project` for the dispatch transaction so the seal is gated by the
    /// caller's own composed surface. Without it every write fell to the
    /// `DEFAULT 'demo'` in `ckp.dispatch` and sealed ungated (PASS-27).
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
}

/// A verified connection the login responder just admitted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Arrival {
    /// The identity as it appears in this connection's subjects.
    pub sub: String,
    pub holder: crate::jwt_verify::Holder,
}

/// Bound the queue so a stalled tick can't grow it without limit — the client
/// re-dispatches on its Trace-Id timeout, so dropping the tail is safe.
const MAX_QUEUE: usize = 1000;

fn queue() -> &'static Mutex<VecDeque<InboundAction>> {
    static Q: OnceLock<Mutex<VecDeque<InboundAction>>> = OnceLock::new();
    Q.get_or_init(|| Mutex::new(VecDeque::new()))
}

/// Enqueue an inbound action (called from the relay thread).
pub fn enqueue(action: InboundAction) {
    if let Ok(mut q) = queue().lock() {
        if q.len() < MAX_QUEUE {
            q.push_back(action);
        }
    }
}

fn arrivals() -> &'static Mutex<VecDeque<Arrival>> {
    static Q: OnceLock<Mutex<VecDeque<Arrival>>> = OnceLock::new();
    Q.get_or_init(|| Mutex::new(VecDeque::new()))
}

/// Queue an admitted connection (called from the relay thread).
pub fn enqueue_arrival(arrival: Arrival) {
    if let Ok(mut q) = arrivals().lock() {
        if q.len() < MAX_QUEUE {
            q.push_back(arrival);
        }
    }
}

fn next_arrival() -> Option<Arrival> {
    arrivals().lock().ok()?.pop_front()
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

/// Drain queued inbound actions and dispatch each through the governed door.
/// Called from the bgworker `tick()` (which owns SPI). Each action runs in its own
/// transaction; the typed result (or a structured `ok:false` on error, so the
/// client's Trace-Id correlation still resolves) is queued for publish.
///
/// One arrival is handled at a time, and everyone who is not still waiting for their own is
/// answered in between: creating a kernel takes a moment, and five new workspaces at once
/// must not make each other wait. The messages are taken first and the waiting arrivals read
/// second. An arrival is queued before its connection can send, so a new workspace's first
/// call always finds its kernel.
///
/// `kernels_changed` runs after a kernel was created and before anyone is told, so whoever
/// hears of the new kernel can log in to it at once.
pub fn drain_and_dispatch(kernels_changed: impl Fn()) {
    let mut held = Vec::new();
    // Bounded, so a steady stream of arrivals cannot keep the rest of the tick from running.
    // Whoever is still waiting at the end goes first next time.
    let rounds = arriving().len();
    for round in 0..=rounds {
        held.extend(take_all());
        let (ready, rest) = split_ready(held, &arriving());
        held = rest;
        for action in ready {
            answer(&action, &kernels_changed);
        }
        if round < rounds {
            if let Some(arrival) = next_arrival() {
                if arrive(&arrival) {
                    kernels_changed();
                }
            }
        }
    }
    put_back(held);
}

/// The messages that can be answered now, and the ones whose sender's own arrival is still
/// queued. Both keep their order.
fn split_ready(
    actions: Vec<InboundAction>,
    arriving: &HashSet<String>,
) -> (Vec<InboundAction>, Vec<InboundAction>) {
    actions.into_iter().partition(|a| {
        !a.identity
            .as_ref()
            .is_some_and(|sub| arriving.contains(sub))
    })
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
    let _ = crate::nats_client::publish(&action.result_subject, result.as_bytes(), &action.headers);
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
        }
    }

    #[test]
    fn only_those_still_arriving_wait_and_order_is_kept() {
        let arriving = HashSet::from(["new".to_string()]);
        let (ready, rest) = split_ready(
            vec![
                action(Some("new"), "a"),
                action(Some("known"), "b"),
                action(None, "c"),
                action(Some("new"), "d"),
                action(Some("known"), "e"),
            ],
            &arriving,
        );
        let verbs = |v: &[InboundAction]| v.iter().map(|a| a.verb.clone()).collect::<Vec<_>>();
        assert_eq!(verbs(&ready), ["b", "c", "e"]);
        assert_eq!(verbs(&rest), ["a", "d"]);
    }
}
