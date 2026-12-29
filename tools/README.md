# `tools/` — support files only

## The rule (binding)

**No file in `tools/` may participate in the live runtime communication path.**

The published pgCK system ships as **Python-free OCI bundles** (s6 + busybox httpd, scratch base — see `oci-germination` `ck-allinone`). Anything that mediates the browser ↔ kernel conversation at runtime therefore **cannot be Python** — it would simply be absent in production and the feature would break.

| Class | Allowed here? | Test |
|---|---|---|
| **devops** | ✅ yes (any language) | Runs during build / test / setup / one-shot migration / CI, then **exits**. Provisions or checks; never in the request path. |
| **ops** | ❌ **no** | Stays running to serve live messages, sits in a request/response loop, or mediates browser ↔ kernel. **Belongs in the Rust extension (`src/`), not here.** |

Quick discriminator: *does it exit after doing its job, or does it stay up handling traffic?* Exits → devops, fine. Stays up in the message loop → ops, forbidden in `tools/`.

Ops logic lives in **`src/`** (the Rust `pgck` extension / bgworker) and runs **inside** the database — `ckp.seal`, `ckp.verify`, NATS publish, affordance dispatch. That is what ships, Python-free.

## Current files

| File | What it does |
|---|---|
| `smoke-s34-fresh-install.sh` | Clean-install test in a throwaway container (`just smoke-s34`) |
| `dev-callout-e2e.sh` | Login test against a real NATS broker |
| `generate-dev-certs.sh` | Local TLS certificates (`just nats-wss-certs`) |
| `gen-upgrade-from-baseline.sh` | Builds an upgrade SQL file from the baseline |
| `gh-watch.sh` | Watches a release in CI, then exits |
| `render-latest-md.py` | Rewrites `LATEST.md`. Run by CI only |
| `gen_protocol_json.py` | Rewrites `web/static/protocol.json` |
| `export_ck_ttls.py`, `import_ttls_into_pgck.py` | One-time copy and import of Turtle files |
| `pgck-root-redirect.sh` | Points a local all-in-one's `/` at the web app |
| `ck-pass-probe.v1.json` | Probe definition used in wave reviews |
| `requirements.txt` | Python packages for the tools, the tests and the local web app |
| `fixtures/` | Local sample ontologies. Never tracked |

Python runs in the `pgck` pyenv virtualenv:

```bash
pyenv virtualenv 3.12.12 pgck
pyenv local pgck
pyenv exec python -m pip install -r tools/requirements.txt
```

## Do not

- Do not add a Python (or any non-`src/`) component that handles live NATS traffic, HTTP requests, or the browser ↔ kernel loop.
- Do not build a feature whose runtime correctness depends on a `tools/` process being up. If it must run to serve users, it belongs in `src/`.
