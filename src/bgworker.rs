//! pgCK background worker — bridges the governed seal path to the NATS bus.
//!
//! Two feature-gated modes (mutually exclusive; src/lib.rs enforces):
//!
//!   * `embedded-nats` (S3, dev / unit-tests) — hosts the hand-rolled
//!     NATS Core server from `src/nats/` on a dedicated tokio thread.
//!     The server is started once on the first tick and runs until the
//!     bgworker exits. Per docs/specs/2026-05-16-pgck-core-design.md §4.
//!
//!   * `nats-client` (S4, canonical bundle / cluster) — bgworker is a
//!     NATS client of the bundled `nats-server` (`pgck.nats_url` GUC,
//!     default `nats://127.0.0.1:4222`). First tick spawns the async-nats
//!     thread (`nats_client::init`); every tick drains up to 100 rows
//!     from `ckp.outbox` via SPI (`publish_drain::drain_once`) and
//!     enqueues publishes onto the async-nats thread. The contract: the
//!     outbox is the only publish source, the drain is at-least-once, and
//!     the bgworker never blocks the postmaster on a broker outage.
//!
//!   * (no NATS feature) — tick is a no-op; the bgworker still runs so
//!     wait_latch has something to call. Useful for minimal builds that
//!     exercise only the governed SQL path.

use pgrx::bgworkers::BackgroundWorker;
use pgrx::spi::Spi;
use std::sync::OnceLock;

/// Set once the worker runs, so that [`wake`] signals nothing but the worker.
#[cfg(feature = "nats-client")]
static RUNNING: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// From now on [`wake`] may signal this process.
#[cfg(feature = "nats-client")]
pub(crate) fn can_be_woken() {
    RUNNING.store(true, std::sync::atomic::Ordering::Relaxed);
}

/// End the worker's pause, from any thread. Without it a message waits for the next tick, which
/// is most of the time that a read takes. PostgreSQL sets the latch of a process that gets
/// SIGUSR1. Setting it from here directly is a server call, and those belong to the main thread.
#[cfg(feature = "nats-client")]
pub(crate) fn wake() {
    if RUNNING.load(std::sync::atomic::Ordering::Relaxed) {
        // SAFETY: both calls are async-signal-safe and touch no memory of this process.
        unsafe { libc::kill(libc::getpid(), libc::SIGUSR1) };
    }
}

#[cfg(feature = "embedded-nats")]
static EMBEDDED_SERVER_STARTED: OnceLock<()> = OnceLock::new();

/// Latches true once `ckp.outbox` exists in the worker's database. The bridge
/// worker starts at postmaster — possibly before `CREATE EXTENSION pgck` has run
/// in its target database (`pgck.worker_database`), or attached to a database
/// that never gets the extension. The SPI drains below reference `ckp.*`; a
/// "relation does not exist" ereport aborts the tick's transaction and kills the
/// worker (exit code 1), so it never returned after the extension was created.
static PGCK_READY: OnceLock<()> = OnceLock::new();

/// Cheap per-tick probe that WAITS for the extension instead of dying on it.
/// `to_regclass` returns NULL (never an error) when the relation is absent, so
/// this is safe to run before the extension exists. Latches on first success so
/// steady-state ticks skip the probe.
fn pgck_ready() -> bool {
    if PGCK_READY.get().is_some() {
        return true;
    }
    let present = BackgroundWorker::transaction(|| {
        matches!(
            Spi::get_one::<bool>("SELECT to_regclass('ckp.outbox') IS NOT NULL"),
            Ok(Some(true))
        )
    });
    if present {
        let _ = PGCK_READY.set(());
    }
    present
}

#[cfg(feature = "nats-client")]
static CLIENT_INITIALISED: OnceLock<()> = OnceLock::new();

#[cfg(feature = "embedded-nats")]
fn start_server_once(state: &OnceLock<()>, starter: impl FnOnce()) {
    state.get_or_init(|| {
        starter();
    });
}

/// Roster-union ledger refresh cadence — time-based so it lands ~5s apart on
/// both tick intervals (100ms embedded / 5s plain), and the per-tick cost of
/// the union stays a lock read, not an SPI query.
#[cfg(feature = "nats-client")]
const LEDGER_REFRESH_EVERY: std::time::Duration = std::time::Duration::from_secs(5);
#[cfg(feature = "nats-client")]
static LEDGER_LAST: std::sync::Mutex<Option<std::time::Instant>> = std::sync::Mutex::new(None);

/// Refresh the ledger half of the roster union (2026-08-29): every sealed,
/// unretired `ckp:Kernel` instance's transport segment, read via SPI on the
/// bgworker thread (the only thread that may). Gated behind `pgck_ready()` by
/// the caller; a NULL/absent result keeps the previous set — the union can
/// only add to the GUC, never break it. The segment comes from the sealed
/// `@id` (`urn:ckp:<segment>/kernel`), canonical-lowercase by the pattern, so
/// a non-canonical historical spelling simply never enters the grant set.
#[cfg(feature = "nats-client")]
fn refresh_ledger_kernels() {
    let due = match LEDGER_LAST.lock() {
        Ok(mut g) => match *g {
            Some(t) if t.elapsed() < LEDGER_REFRESH_EVERY => false,
            _ => {
                *g = Some(std::time::Instant::now());
                true
            }
        },
        Err(_) => false,
    };
    if !due {
        return;
    }
    // 0.4.90: call ckp._ledger_kernels() rather than carrying a second copy of
    // the query. surface.check reports the same roster through ckp.roster(), and
    // two copies of a rule is how routed and declared halves drift apart —
    // §2: a probe that re-implements the gate tests the probe. One query, two
    // callers. Guarded: an older extension without the function returns None and
    // the previous set is kept, exactly as an SPI miss already did.
    let csv = BackgroundWorker::transaction(|| {
        Spi::get_one::<String>("SELECT array_to_string(ckp._ledger_kernels(), ',')")
            .ok()
            .flatten()
    });
    if let Some(csv) = csv {
        crate::set_ledger_kernels(csv.split(',').map(str::to_string).collect());
    }
}

/// Whether the pause between two rounds of upkeep is over.
fn upkeep_due() -> bool {
    static LAST: std::sync::Mutex<Option<std::time::Instant>> = std::sync::Mutex::new(None);
    let Ok(mut last) = LAST.lock() else {
        return true;
    };
    // A little early counts: the latch may time out just before the interval is full.
    let pause = crate::TICK_INTERVAL.mul_f32(0.9);
    if last.is_some_and(|at| at.elapsed() < pause) {
        return false;
    }
    *last = Some(std::time::Instant::now());
    true
}

/// One scheduler tick. Called by the bgworker loop on the latch interval, and as soon as a
/// message is there.
pub fn tick() {
    #[cfg(feature = "embedded-nats")]
    start_server_once(&EMBEDDED_SERVER_STARTED, || {
        std::thread::spawn(|| {
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .expect("tokio runtime");

            runtime.block_on(async {
                if let Err(error) = crate::nats::server::run("0.0.0.0:4222").await {
                    eprintln!("pgck: nats server exited: {error}");
                }
            });
        });
    });

    #[cfg(feature = "nats-client")]
    {
        // Callout policy (admit_anonymous + kernels) is FFI-read HERE, every tick,
        // into the cache the responder's async thread reads — pgrx 0.19 panics on
        // GUC reads from a non-postgres thread, and the per-tick refresh is what
        // keeps #32's Sighup semantics without cross-thread FFI. Runs BEFORE the
        // relay first spawns so the cache is never empty when a request arrives.
        crate::refresh_callout_policy();

        CLIENT_INITIALISED.get_or_init(|| {
            let url = crate::nats_url();
            let js_stream = crate::nats_js_stream();
            // F1: load the OIDC auth-config once from the pgck.oidc_* GUCs (in-memory verify, no
            // network) BEFORE the relay starts — the callout responder latches it. Logs whether
            // tokens will be verified or admissions stay anonymous.
            let auth = crate::oidc_auth_config();
            // F1 piece 3: pgCK-owned admittance. Seed present + valid ACCOUNT key ⇒ the relay
            // connection also answers $SYS.REQ.USER.AUTH. GUCs are read HERE (bgworker owns pg);
            // the async side only receives the built context.
            let callout = crate::nats_account_seed()
                .and_then(|seed| {
                    let kp = crate::auth_callout::parse_account_seed(&seed);
                    if kp.is_none() {
                        pgrx::log!(
                            "pgck: pgck.nats_account_seed is set but not a valid ACCOUNT seed \
                             (SA…) — auth-callout responder NOT started"
                        );
                    }
                    kp
                })
                .map(|account| crate::nats_client::CalloutContext { auth, account });
            // Inbound relay (F1-inbound): governed WSS writes via ckp.dispatch, identity from
            // the broker-enforced subject scope.
            can_be_woken();
            crate::nats_client::init_relay(url.clone(), callout);
            // Outbound publish thread + outbox drain (CKA-6).
            crate::nats_client::init(url, js_stream);
        });
    }

    // Resilience gate: the NATS client (above) connects regardless, but every
    // drain below touches ckp.* via SPI. Skip them until the extension exists in
    // this worker's database — WAIT, don't die. Once ready, latch and stop probing.
    if !pgck_ready() {
        return;
    }

    #[cfg(feature = "nats-client")]
    {
        // F1-inbound: run any WSS-published governed actions the relay queued,
        // replying on result.kernel.pgCK.<verb>. SPI-bound, so it runs here (not
        // the relay's async thread).
        // Roster union, ledger half — refreshed here (SPI-bound, extension
        // present), consumed by the next tick's refresh_callout_policy.
        refresh_ledger_kernels();
        crate::inbound_dispatch::drain_and_dispatch(
            || {
                // A kernel was just created: logins grant it now, not in 5 seconds.
                if let Ok(mut last) = LEDGER_LAST.lock() {
                    *last = None;
                }
                refresh_ledger_kernels();
                crate::refresh_callout_policy();
            },
            || {
                let _ = crate::publish_drain::drain_once();
            },
        );
    }

    // The rest keeps its pace, however often a message wakes the worker.
    if !upkeep_due() {
        return;
    }

    // What was written without a message, by a direct SQL session or by the upkeep below.
    #[cfg(feature = "nats-client")]
    let _ = crate::publish_drain::drain_once();

    // ε-materialize over-budget drain (T6): SPI-only, independent of NATS, so it runs every
    // tick regardless of feature set. Normally a cheap no-op (Model A is lazy — the job queue
    // is empty unless a read handed a build off over budget).
    let _ = crate::materialize_drain::drain_once();

    // Orbit queue (C-11, 0.4.109): detect due crossings (enqueue — a crossing
    // never executes at detection) and drain fairly, at most one job per
    // kernel per tick. The work is the DRAFT-only score tick; the
    // constitutional limit — the tick seals no vote, applies nothing, bumps
    // no epoch — lives in SQL where the probes measure it. Guarded inside on
    // to_regprocedure, so a pre-0.4.109 catalog keeps a silent no-op tick.
    let _ = crate::orbit_drain::drain_once();
}

#[cfg(all(test, feature = "embedded-nats"))]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::OnceLock;

    use super::start_server_once;

    #[test]
    fn start_server_once_is_idempotent() {
        let state = OnceLock::new();
        let starts = AtomicUsize::new(0);

        start_server_once(&state, || {
            starts.fetch_add(1, Ordering::SeqCst);
        });
        start_server_once(&state, || {
            starts.fetch_add(1, Ordering::SeqCst);
        });

        assert_eq!(starts.load(Ordering::SeqCst), 1);
    }
}
