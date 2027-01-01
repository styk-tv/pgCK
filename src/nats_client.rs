//! pgCK NATS client (S4 canonical path).
//!
//! Lives only under `nats-client` feature. Spins up a tokio runtime on
//! a dedicated thread, owns an `async_nats::Client` connected to the
//! bundled / cluster `nats-server` (per `pgck.nats_url` GUC), and
//! exposes a synchronous publish API the LISTEN/NOTIFY drain calls into.
//!
//! Architecture:
//!
//!   pgrx side (any PG backend thread)
//!     │
//!     │ nats_client::publish(subject, payload, headers)
//!     ▼
//!   mpsc::Sender<Cmd>  ──►  tokio thread (single-thread runtime)
//!                                  │
//!                                  │ rx.recv().await → match cmd
//!                                  ▼
//!                          async_nats::Client::publish_with_headers
//!                                  │
//!                                  ▼
//!                          bundled nats-server (127.0.0.1:4222 default)
//!
//! Publish is fire-and-forget for the caller. NATS Core publish failures
//! log via stderr and continue (lossy at the publish edge by design —
//! see rc-09-nats §4.2). JetStream publish requires `pgck.nats_js_stream`
//! GUC to be non-empty; failures there log but do not panic.

use std::sync::OnceLock;
use tokio::sync::mpsc;

#[derive(Debug)]
enum Cmd {
    Publish {
        subject: String,
        payload: Vec<u8>,
        headers: Vec<(String, String)>,
        /// Somebody waits for this one, so it says so when it is too large to be sent.
        answer: bool,
    },
    PublishJs {
        subject: String,
        payload: Vec<u8>,
        headers: Vec<(String, String)>,
    },
}

struct ClientHandle {
    tx: mpsc::Sender<Cmd>,
}

static CLIENT: OnceLock<ClientHandle> = OnceLock::new();
static RELAY_STARTED: OnceLock<()> = OnceLock::new();

/// Inbound subject the relay subscribes to, and the prefix it strips to
/// derive the fan-out event subject. A browser publishes
/// `input.kernel.pgCK.action.<verb>`; the relay re-emits
/// `event.kernel.pgCK.<verb>` so every subscribed browser receives it.
///
/// This is a GOVERNANCE-FREE transport relay (G2 minimal: basic Bob<->Alice
/// communication + presence). It does NOT seal, validate, or resolve
/// affordances. When the governed dispatcher lands (CKA-4), this handler
/// becomes the seam: input -> resolve affordance -> validate -> seal -> event.
// The kernel segment is a WILDCARD, not a literal. Hardcoding `pgCK` here made the
// relay a second policy point: the callout mints grants per `pgck.kernels`, but a
// kernel it granted was never subscribed, so every non-pgCK kernel was silently
// unreachable: it held a grant and had no listener. Subscription is TRANSPORT; the callout grant
// is POLICY. `*` matches exactly one token, and the grant filter already forbids
// NATS metacharacters in a kernel name, so a dotted name can never widen this.
const RELAY_IN_SUBJECT: &str = "input.kernel.*.action.>";
const RELAY_IN_PREFIX: &str = "input.kernel.pgCK.action.";
const RELAY_OUT_PREFIX: &str = "event.kernel.pgCK.";

/// Identity-scoped inbound (hop 4, subject-scoping): the auth-callout grants a
/// verified connection publish ONLY on `input.kernel.pgCK.id.<its-own-sub>.action.>`,
/// so the `<sub>` segment the relay reads here is broker-enforced, never claimed.
const RELAY_ID_SUBJECT: &str = "input.kernel.*.id.*.action.>";

/// The NATS auth-callout request subject pgCK answers on when it owns admittance
/// (`pgck.nats_account_seed` set).
const CALLOUT_SUBJECT: &str = "$SYS.REQ.USER.AUTH";

/// Material the relay thread needs to serve the pgCK-owned auth-callout responder.
/// Built on the bgworker thread (which owns GUC access) and moved into the relay
/// thread — the async side never touches pg.
pub struct CalloutContext {
    /// Latched realm verifier config (`pgck.oidc_*`); `None` ⇒ every admission is
    /// anonymous (fail-open-to-anonymous, never-to-admitted).
    pub auth: Option<&'static crate::jwt_verify::AuthConfig>,
    /// The callout account signing key (`pgck.nats_account_seed`).
    pub account: nkeys::KeyPair,
}

/// Initialise the NATS client thread. Idempotent — subsequent calls are
/// no-ops. Called once from the bgworker's tick loop (S4 step 5).
///
/// `url` is the NATS endpoint to dial (e.g. `nats://127.0.0.1:4222`).
/// `js_stream` is the JetStream stream name; `None` skips the JS arm.
pub fn init(url: String, js_stream: Option<String>) {
    if CLIENT.get().is_some() {
        return;
    }
    let (tx, rx) = mpsc::channel::<Cmd>(1024);
    if CLIENT.set(ClientHandle { tx }).is_err() {
        return;
    }
    std::thread::spawn(move || run_client_thread(url, js_stream, rx));
}

/// Publish to NATS Core (the bundled `nats-server`'s live-subscriber path).
/// Fire-and-forget — returns once the command is queued, not when it lands.
///
/// `headers` is a slice of `(name, value)` pairs that get serialised
/// into a NATS header block (`HPUB` wire form on async-nats's side).
/// pgCK always stamps at least `Ck-Seq: <ledger.seq>` for the browser client
/// client-side dedup.
pub fn publish(subject: &str, payload: &[u8], headers: &[(String, String)]) -> Result<(), String> {
    send(subject, payload, headers, false)
}

/// The same for a reply. One the broker would not take is replaced by a short one that says so.
pub fn publish_answer(
    subject: &str,
    reply: &str,
    headers: &[(String, String)],
) -> Result<(), String> {
    send(subject, reply.as_bytes(), headers, true)
}

fn send(
    subject: &str,
    payload: &[u8],
    headers: &[(String, String)],
    answer: bool,
) -> Result<(), String> {
    let handle = CLIENT.get().ok_or("nats client not initialised")?;
    handle
        .tx
        .blocking_send(Cmd::Publish {
            subject: subject.to_string(),
            payload: payload.to_vec(),
            headers: headers.to_vec(),
            answer,
        })
        .map_err(|e| format!("nats publish enqueue failed: {e}"))
}

/// Publish to a JetStream stream (the bundled / cluster `nats-server`'s
/// durable path). No-op (returns error) if the runtime was initialised
/// without a stream name.
///
/// pgCK stamps `Nats-Msg-Id: <ledger.seq>` here so the JS stream's
/// dedup window deduplicates retries of the same governed write.
pub fn publish_js(
    subject: &str,
    payload: &[u8],
    headers: &[(String, String)],
) -> Result<(), String> {
    let handle = CLIENT.get().ok_or("nats client not initialised")?;
    handle
        .tx
        .blocking_send(Cmd::PublishJs {
            subject: subject.to_string(),
            payload: payload.to_vec(),
            headers: headers.to_vec(),
        })
        .map_err(|e| format!("js publish enqueue failed: {e}"))
}

/// Start the inbound relay thread. Idempotent. Subscribes the governed-write
/// subjects (`input.kernel.pgCK.action.>` + the identity-scoped
/// `input.kernel.pgCK.id.*.action.>`) on its own async-nats connection and
/// enqueues each action for the bgworker's SPI dispatch (F1-inbound), replying
/// on `result.kernel.pgCK.<verb>`. Independent of the publish thread (`init`).
///
/// When `callout` is provided, the same connection also serves the pgCK-owned
/// auth-callout responder on `$SYS.REQ.USER.AUTH` — verify
/// the CONNECT token, mint the scoped user-JWT, sign with the account key.
pub fn init_relay(url: String, callout: Option<CalloutContext>) {
    if RELAY_STARTED.get().is_some() {
        return;
    }
    if RELAY_STARTED.set(()).is_err() {
        return;
    }
    std::thread::spawn(move || run_relay_thread(url, callout));
}

/// Derive the fan-out event subject from an inbound action subject.
/// `input.kernel.pgCK.action.session.join` -> `event.kernel.pgCK.session.join`.
/// Returns `None` if the subject is not under the relay prefix. (Retained for the
/// verb-parse contract test; the live path now dispatches via inbound_dispatch.)
#[allow(dead_code)]
fn relay_subject(inbound: &str) -> Option<String> {
    inbound
        .strip_prefix(RELAY_IN_PREFIX)
        .map(|verb| format!("{RELAY_OUT_PREFIX}{verb}"))
}

/// Extract `user:pass` credentials from a NATS URL's userinfo. async-nats 0.48
/// builds CONNECT auth ONLY from `ConnectOptions` — it never reads the URL's
/// userinfo — so `pgck.nats_url = nats://pgck_worker:<pw>@host:4222` (the worker
/// as an `auth_users` member behind the callout) must be extracted by us.
/// `Some` only when both user and password are present and the user is non-empty.
fn url_credentials(url: &str) -> Option<(String, String)> {
    let addr: async_nats::ServerAddr = url.parse().ok()?;
    match (addr.username(), addr.password()) {
        (Some(user), Some(pass)) if !user.is_empty() => Some((user.to_string(), pass.to_string())),
        _ => None,
    }
}

/// The address as it may appear in a log.
fn without_password(url: &str) -> String {
    match (url.split_once("://"), url.rsplit_once('@')) {
        (Some((scheme, _)), Some((_, host))) => format!("{scheme}://{host}"),
        (None, Some((_, host))) => host.to_string(),
        _ => url.to_string(),
    }
}

/// Connect to NATS honoring URL userinfo, retrying until the broker answers.
/// Container starts race pg against nats-server — a one-shot connect failure
/// would kill the calling thread (and with it the relay or the drain) for the
/// whole process lifetime, so keep dialing with capped backoff instead.
async fn connect_with_retry(who: &str, url: &str) -> async_nats::Client {
    let opts = match url_credentials(url) {
        Some((user, pass)) => async_nats::ConnectOptions::new().user_and_password(user, pass),
        None => async_nats::ConnectOptions::new(),
    };
    let mut delay = std::time::Duration::from_secs(1);
    loop {
        match opts.clone().connect(url).await {
            Ok(c) => return c,
            Err(e) => {
                eprintln!(
                    "pgck {who}: connect to {} failed: {e} — retrying in {}s",
                    without_password(url),
                    delay.as_secs()
                );
                tokio::time::sleep(delay).await;
                delay = (delay * 2).min(std::time::Duration::from_secs(15));
            }
        }
    }
}

/// A routed inbound action: the verb, where the typed reply goes, and the
/// broker-enforced identity (if the subject carried the id scope).
#[derive(Debug, PartialEq)]
struct RoutedInbound {
    /// The kernel segment the caller addressed. Carried through to `ckp.project`
    /// so the seal is gated by the caller's own surface. Dropping it is what made
    /// every door-sealed fact resolve to project `demo` and pass ungated.
    kernel: String,
    /// `Some(sub)` when routed from `input.kernel.<K>.id.<sub>.action.<verb>` —
    /// the callout granted publish ONLY on the connection's own `<sub>` segment,
    /// so the value is broker-enforced (subject-scoping).
    identity: Option<String>,
    verb: String,
    result_subject: String,
}

/// Route an inbound subject to its dispatch shape (F1-inbound, hop 4).
///
/// - `input.kernel.pgCK.action.<verb>`            → anonymous dispatch
/// - `input.kernel.pgCK.id.<sub>.action.<verb>`   → dispatch as `<sub>` (verified)
///
/// `<sub>` is a single NATS token; the verb is non-empty. Anything else is `None`.
fn route_inbound(subject: &str) -> Option<RoutedInbound> {
    const IN_PREFIX: &str = "input.kernel.";
    let rest = subject.strip_prefix(IN_PREFIX)?;
    // `<K>` is exactly one token, split at the FIRST dot — same discipline the
    // `<sub>` segment has always had. The callout's grant filter rejects a kernel
    // name carrying `.` `*` `>` or whitespace, so a name can never span tokens and
    // widen its own grant here.
    let (kernel, after) = rest.split_once('.')?;
    if kernel.is_empty() {
        return None;
    }
    let (identity, verb) = if let Some(scoped) = after.strip_prefix("id.") {
        let (sub, tail) = scoped.split_once('.')?;
        if sub.is_empty() {
            return None;
        }
        (Some(sub.to_string()), tail.strip_prefix("action.")?)
    } else {
        (None, after.strip_prefix("action.")?)
    };
    if verb.is_empty() {
        return None;
    }
    Some(RoutedInbound {
        kernel: kernel.to_string(),
        identity,
        verb: verb.to_string(),
        result_subject: format!("result.kernel.{kernel}.{verb}"),
    })
}

/// Extract the correlation headers to echo on a `result.*` reply. Only the
/// client's `Trace-Id` (request/reply correlation, LLD §7) and `Ck-Seq` are
/// carried — a stable subset that avoids depending on HeaderMap iteration order.
fn trace_headers(h: &async_nats::HeaderMap) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for key in ["Trace-Id", "Ck-Seq"] {
        if let Some(v) = h.get(key) {
            out.push((key.to_string(), v.to_string()));
        }
    }
    out
}

/// The name an app gave its connection, see [`crate::inbound_dispatch::InboundAction::client`].
/// It comes from outside and is kept while its calls wait, so one that is too long counts as none.
fn client_name(h: &async_nats::HeaderMap) -> Option<String> {
    let name = h.get("Ck-Client")?.to_string();
    (1..=128).contains(&name.len()).then_some(name)
}

/// The reply, or a short one when the broker would not take it: then nothing arrived at all, and
/// the caller waited its full time. By now the act is done, so this has no `sqlstate`: it must not
/// read as a refusal, or the act would be sent again.
fn that_fits(reply: Vec<u8>, headers: &[(String, String)], limit: usize) -> Vec<u8> {
    // The broker counts the headers as well: a first line, one line for each, and an empty one.
    let lines: usize = headers.iter().map(|(k, v)| k.len() + v.len() + 4).sum();
    let bytes = "NATS/1.0\r\n\r\n".len() + lines + reply.len();
    if bytes <= limit {
        return reply;
    }
    serde_json::json!({
        "ok": false, "error": "reply_too_large", "code": "reply_too_large", "bytes": bytes, "limit": limit,
        "hint": "the door did what was asked, and its answer is larger than one message may be. \
                 After a write look whether it landed, do not send it again. Ask a question for less at once",
    })
    .to_string()
    .into_bytes()
}

/// For a call that was not taken, because too many are waiting.
const BUSY: &str = r#"{"ok":false,"refused":true,"error":"door_busy","sqlstate":"53300","hint":"too many calls are waiting, so nothing was done with this one. Send it again in a moment"}"#;

fn run_relay_thread(url: String, callout: Option<CalloutContext>) {
    use futures_util::StreamExt;

    leave_signals_to_postgres();
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("pgck nats-relay: failed to build tokio runtime: {e}");
            return;
        }
    };

    runtime.block_on(async move {
        let client = connect_with_retry("nats-relay", &url).await;

        // Admittance first: if pgCK owns the callout, serve it before any inbound
        // action can arrive on the identity-scoped subjects it grants.
        if let Some(ctx) = callout {
            let c = client.clone();
            tokio::spawn(async move { run_callout(c, ctx).await });
        }

        let legacy = match client.subscribe(RELAY_IN_SUBJECT).await {
            Ok(s) => s,
            Err(e) => {
                eprintln!("pgck nats-relay: subscribe {RELAY_IN_SUBJECT} failed: {e}");
                return;
            }
        };
        let scoped = match client.subscribe(RELAY_ID_SUBJECT).await {
            Ok(s) => s,
            Err(e) => {
                eprintln!("pgck nats-relay: subscribe {RELAY_ID_SUBJECT} failed: {e}");
                return;
            }
        };
        let mut sub = futures_util::stream::select(legacy, scoped);
        eprintln!(
            "pgck nats-relay: relaying {RELAY_IN_SUBJECT} + {RELAY_ID_SUBJECT} -> ckp.dispatch"
        );

        while let Some(msg) = sub.next().await {
            // F1-inbound (CKA-4): the SPI-bound governed dispatch can't run on this
            // async thread — enqueue for the bgworker tick to run ckp.dispatch and
            // reply on result.kernel.pgCK.<verb>. The identity (if any) comes from
            // the broker-enforced subject segment, never a payload/header claim.
            let Some(routed) = route_inbound(msg.subject.as_str()) else {
                continue;
            };
            let headers = msg.headers.as_ref().map(trace_headers).unwrap_or_default();
            let too_many =
                crate::inbound_dispatch::enqueue(crate::inbound_dispatch::InboundAction {
                    kernel: routed.kernel,
                    verb: routed.verb,
                    payload: msg.payload.to_vec(),
                    result_subject: routed.result_subject,
                    headers,
                    identity: routed.identity,
                    client: msg.headers.as_ref().and_then(client_name),
                    at: std::time::Instant::now(),
                });
            if let Some(call) = too_many {
                let headers = build_headers(&call.headers);
                let said = client.publish_with_headers(call.result_subject, headers, BUSY.into());
                if let Err(e) = said.await {
                    eprintln!("pgck nats-relay: a call too many could not be answered: {e}");
                }
            }
        }
        eprintln!("pgck nats-relay: inbound subscription ended");
    });
}

/// Listen for what the door's worker hands on about graphs of the code. Called once, by the worker
/// of that database.
pub fn init_code(url: String) {
    std::thread::spawn(move || run_code_thread(url));
}

fn run_code_thread(url: String) {
    use futures_util::StreamExt;

    leave_signals_to_postgres();
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("pgck code: failed to build tokio runtime: {e}");
            return;
        }
    };
    runtime.block_on(async move {
        let client = connect_with_retry("code", &url).await;
        let mut sub = match client.subscribe(crate::code_worker::SUBJECT).await {
            Ok(s) => s,
            Err(e) => {
                eprintln!("pgck code: subscribe failed: {e}");
                return;
            }
        };
        // Once the broker has the subscription, the door may hand calls on.
        if let Err(e) = client.flush().await {
            eprintln!("pgck code: flush failed: {e}");
        }
        crate::code_worker::listens();
        while let Some(msg) = sub.next().await {
            let Some(headers) = msg.headers.as_ref() else {
                continue;
            };
            let header = |name: &str| headers.get(name).map(|v| v.to_string());
            let payload = msg.payload.to_vec();
            if let Some(call) =
                crate::code_worker::from_headers(header, trace_headers(headers), payload)
            {
                crate::code_worker::enqueue(call);
            }
        }
        eprintln!("pgck code: subscription ended");
    });
}

/// PostgreSQL's signal handlers belong to the thread it runs on. Any other thread of this process
/// refuses them, so they go there.
fn leave_signals_to_postgres() {
    // SAFETY: changes the mask of the calling thread only.
    unsafe {
        let mut all: libc::sigset_t = std::mem::zeroed();
        libc::sigfillset(&mut all);
        libc::pthread_sigmask(libc::SIG_BLOCK, &all, std::ptr::null_mut());
    }
}

/// The auth-callout responder loop. Pure per-request:
/// decode → verify (in-memory JWK, no egress) → mint scoped user-JWT → signed
/// AuthorizationResponse to the request's reply inbox. Fail-open-to-anonymous,
/// never-to-admitted.
async fn run_callout(client: async_nats::Client, ctx: CalloutContext) {
    use futures_util::StreamExt;

    let mut sub = match client.subscribe(CALLOUT_SUBJECT).await {
        Ok(s) => s,
        Err(e) => {
            eprintln!("pgck auth-callout: subscribe {CALLOUT_SUBJECT} failed: {e}");
            return;
        }
    };
    eprintln!(
        "pgck auth-callout: responder live on {CALLOUT_SUBJECT} (token verify: {})",
        ctx.auth.map_or("off -> anonymous", |auth| auth.trusts())
    );

    while let Some(msg) = sub.next().await {
        let Some(reply) = msg.reply else {
            continue; // not a request — nothing to admit
        };
        let Ok(request_jwt) = std::str::from_utf8(&msg.payload) else {
            continue;
        };
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        // Policy from the bgworker-refreshed cache — NEVER the GUCs directly:
        // GucSetting::get() is postgres FFI, and pgrx 0.19 panics on it from a
        // non-postgres thread (guc.rs:194). The first live request did exactly
        // that and killed this task silently (measured on the bench, 0.4.34).
        let announced = crate::inbound_dispatch::announced();
        let (admit_anonymous, kernels) = crate::callout_policy();
        let kernels = announced.and(kernels);
        let (response, arrival) = crate::auth_callout::handle_request(
            request_jwt,
            ctx.auth,
            &ctx.account,
            now,
            admit_anonymous,
            &kernels,
        );
        // Queued before the answer goes out, so it is always ahead of the
        // connection's first message.
        if let Some(arrival) = arrival {
            crate::inbound_dispatch::enqueue_arrival(arrival);
        }
        if let Err(e) = client.publish(reply, response.into_bytes().into()).await {
            eprintln!("pgck auth-callout: response publish failed: {e}");
        }
        // The connect handshake blocks on this response — flush, don't buffer.
        if let Err(e) = client.flush().await {
            eprintln!("pgck auth-callout: flush failed: {e}");
        }
    }
    eprintln!("pgck auth-callout: subscription ended");
}

/// The connection is served by this thread's runtime, so nothing here may block it. Waiting on
/// a blocking channel left the broker's pings unanswered, the broker dropped the connection
/// after a few quiet minutes, and the next answer went into a dead socket.
fn run_client_thread(url: String, js_stream: Option<String>, mut rx: mpsc::Receiver<Cmd>) {
    leave_signals_to_postgres();
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => {
            eprintln!("pgck nats-client: failed to build tokio runtime: {e}");
            return;
        }
    };

    runtime.block_on(async move {
        let client = connect_with_retry("nats-client", &url).await;
        eprintln!("pgck nats-client: connected to {}", without_password(&url));

        let jetstream = js_stream
            .as_ref()
            .map(|_| async_nats::jetstream::new(client.clone()));

        while let Some(cmd) = rx.recv().await {
            match cmd {
                Cmd::Publish {
                    subject,
                    payload,
                    headers,
                    answer,
                } => {
                    let payload = match answer {
                        true => that_fits(payload, &headers, client.max_payload()),
                        false => payload,
                    };
                    let hm = build_headers(&headers);
                    if let Err(e) = client
                        .publish_with_headers(subject.clone(), hm, payload.into())
                        .await
                    {
                        eprintln!(
                            "pgck nats-client: core publish failed: subject={subject} err={e}"
                        );
                    }
                    // Someone is waiting for this answer: send it now, not with the next batch.
                    if let Err(e) = client.flush().await {
                        eprintln!("pgck nats-client: flush failed: subject={subject} err={e}");
                    }
                }
                Cmd::PublishJs {
                    subject,
                    payload,
                    headers,
                } => {
                    let Some(ref js) = jetstream else {
                        eprintln!(
                            "pgck nats-client: js publish called but no js_stream configured \
                             — payload dropped: subject={subject}"
                        );
                        continue;
                    };
                    let hm = build_headers(&headers);
                    match js
                        .publish_with_headers(subject.clone(), hm, payload.into())
                        .await
                    {
                        Ok(ack) => {
                            if let Err(e) = ack.await {
                                eprintln!(
                                    "pgck nats-client: js publish ack failed: \
                                     subject={subject} err={e}"
                                );
                            }
                        }
                        Err(e) => {
                            eprintln!(
                                "pgck nats-client: js publish failed: subject={subject} err={e}"
                            );
                        }
                    }
                }
            }
        }
    });
}

fn build_headers(pairs: &[(String, String)]) -> async_nats::HeaderMap {
    let mut hm = async_nats::HeaderMap::new();
    for (name, value) in pairs {
        hm.append(name.as_str(), value.as_str());
    }
    hm
}

#[cfg(test)]
mod tests {
    use super::{
        client_name, relay_subject, route_inbound, that_fits, url_credentials, without_password,
        BUSY,
    };

    #[test]
    fn a_name_that_is_too_long_counts_as_none() {
        let named = |name: &str| {
            let mut h = async_nats::HeaderMap::new();
            h.insert("Ck-Client", name);
            client_name(&h)
        };
        assert_eq!(named("tab-1").as_deref(), Some("tab-1"));
        assert_eq!(named(&"x".repeat(128)).map(|n| n.len()), Some(128));
        assert_eq!(named(&"x".repeat(129)), None);
        assert_eq!(named(""), None);
        assert_eq!(client_name(&async_nats::HeaderMap::new()), None);
    }

    #[test]
    fn a_reply_that_is_too_large_says_so() {
        let headers = [("Trace-Id".to_string(), "t".repeat(36))];
        // first line and empty line 12, the header 8 + 2 + 36 + 2
        let reply = |n: usize| that_fits(vec![b'x'; n], &headers, 1000);
        assert_eq!(reply(1000 - 12 - 48).len(), 940);
        let said: serde_json::Value = serde_json::from_slice(&reply(941)).expect("json");
        assert_eq!(said["code"], "reply_too_large");
        assert_eq!(
            (said["bytes"].as_u64(), said["limit"].as_u64()),
            (Some(1001), Some(1000))
        );
        // by now the act is done, so it must not read as a refusal
        assert!(said.get("sqlstate").is_none() && said.get("refused").is_none());
    }

    #[test]
    fn a_call_too_many_is_refused() {
        let said: serde_json::Value = serde_json::from_str(BUSY).expect("json");
        assert_eq!(
            (said["ok"].as_bool(), said["sqlstate"].as_str()),
            (Some(false), Some("53300"))
        );
    }

    #[test]
    fn a_logged_address_carries_no_password() {
        for (url, shown) in [
            ("nats://worker:p@ss@127.0.0.1:4222", "nats://127.0.0.1:4222"),
            ("worker:secret@broker:4222", "broker:4222"),
            ("nats://broker:4222", "nats://broker:4222"),
        ] {
            assert_eq!(without_password(url), shown);
        }
    }

    #[test]
    fn url_credentials_extracts_userinfo() {
        let creds = url_credentials("nats://pgck_worker:s3cr3t@127.0.0.1:4222");
        assert_eq!(
            creds,
            Some(("pgck_worker".to_string(), "s3cr3t".to_string()))
        );
    }

    #[test]
    fn url_credentials_none_without_userinfo() {
        assert_eq!(url_credentials("nats://127.0.0.1:4222"), None);
        // user without a password is not a usable user/pass pair
        assert_eq!(url_credentials("nats://only-user@127.0.0.1:4222"), None);
        // unparseable URL → no credentials (connect will surface its own error)
        assert_eq!(url_credentials("not a url"), None);
    }

    #[test]
    fn relay_subject_maps_action_to_event() {
        assert_eq!(
            relay_subject("input.kernel.pgCK.action.session.join").as_deref(),
            Some("event.kernel.pgCK.session.join")
        );
        assert_eq!(
            relay_subject("input.kernel.pgCK.action.task.create").as_deref(),
            Some("event.kernel.pgCK.task.create")
        );
    }

    #[test]
    fn relay_subject_rejects_non_action_subjects() {
        assert_eq!(relay_subject("event.kernel.pgCK.x"), None);
        assert_eq!(relay_subject("input.kernel.other.action.x"), None);
    }

    #[test]
    fn route_inbound_legacy_action_subject_is_anonymous() {
        let r = route_inbound("input.kernel.pgCK.action.task.create").expect("routes");
        assert_eq!(r.identity, None);
        assert_eq!(r.verb, "task.create");
        assert_eq!(r.result_subject, "result.kernel.pgCK.task.create");
    }

    #[test]
    fn route_inbound_id_scoped_subject_carries_the_broker_enforced_sub() {
        let sub = "some-verified-sub"; // synthetic — never a captured identity
        let r = route_inbound(&format!("input.kernel.pgCK.id.{sub}.action.task.create"))
            .expect("routes");
        assert_eq!(r.identity.as_deref(), Some(sub));
        assert_eq!(r.verb, "task.create");
        assert_eq!(r.result_subject, "result.kernel.pgCK.task.create");
    }

    /// An older defect, as a test that fails if the kernel segment is ever
    /// hardcoded again: a NON-pgCK kernel must route, and must carry its own
    /// segment through to `ckp.project` and its own reply subject. Before the fix
    /// this returned `None` — every non-pgCK kernel was silently unreachable, and
    /// every pgCK write was gated by project `demo`.
    #[test]
    fn route_inbound_carries_a_non_pgck_kernel_segment() {
        let r = route_inbound("input.kernel.my-app.action.instance.query").expect("routes");
        assert_eq!(r.kernel, "my-app");
        assert_eq!(r.identity, None);
        assert_eq!(r.verb, "instance.query");
        assert_eq!(r.result_subject, "result.kernel.my-app.instance.query");

        let sub = "some-verified-sub"; // synthetic — never a captured identity
        let r = route_inbound(&format!(
            "input.kernel.my-app.id.{sub}.action.instance.create"
        ))
        .expect("routes");
        assert_eq!(r.kernel, "my-app");
        assert_eq!(r.identity.as_deref(), Some(sub));
        assert_eq!(r.result_subject, "result.kernel.my-app.instance.create");
    }

    /// The kernel segment stays ONE token. A name carrying a dot would otherwise
    /// span segments and could widen its own grant; the callout's filter rejects
    /// such names, and this asserts the parser agrees rather than trusting it.
    #[test]
    fn route_inbound_kernel_is_exactly_one_token() {
        // `My.App` — the parser must read kernel `My`, then fail to find
        // `action.`/`id.` after it, rather than silently accepting a dotted name.
        assert_eq!(route_inbound("input.kernel.My.App.action.x"), None);
        // empty kernel token
        assert_eq!(route_inbound("input.kernel..action.x"), None);
    }

    #[test]
    fn route_inbound_rejects_malformed_subjects() {
        // empty sub token
        assert_eq!(route_inbound("input.kernel.pgCK.id..action.x"), None);
        // id scope without the action segment
        assert_eq!(route_inbound("input.kernel.pgCK.id.someone.x"), None);
        // id scope with sub but nothing after action.
        assert_eq!(route_inbound("input.kernel.pgCK.id.someone.action."), None);
        // empty verb on the legacy form
        assert_eq!(route_inbound("input.kernel.pgCK.action."), None);
        // foreign prefixes
        assert_eq!(route_inbound("event.kernel.pgCK.Task.sealed"), None);
    }

    #[test]
    fn route_inbound_sub_is_a_single_token_never_a_wildcard_capture() {
        // A dotted "sub" would mean the publisher escaped its grant — the parse
        // must not let `<sub>` swallow extra tokens to find an `action` later.
        assert_eq!(
            route_inbound("input.kernel.pgCK.id.a.b.action.task.create"),
            None
        );
    }
}
