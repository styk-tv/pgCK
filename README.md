# pgCK — the Concept Kernel runtime

> **Sovereign, semantic, multi-participant state — governed, provable, and reachable only through one typed door over NATS.** No REST. No query surface. The engine stays invisible; the meaning stays sovereign; the proof chain stays whole.

**pgCK** makes a database the living home of **concept kernels** — units of meaning whose *types are ontology*, whose every change is **shape-gated, sealed, and proof-chained**, and whose only interface to the world is a single typed verb carried over **NATS-WSS**.

- **Semantic, not tabular.** A kernel's types are RDF classes with SHACL shapes and OWL-RL rules — designed to ground into upper ontologies (the Basic Formal Ontology, BFO) and domain vocabularies, not hand-rolled columns. *Meaning is the schema.*
- **Strongly typed over pure NATS.** Participants — browsers, agents, services — reach a kernel through exactly one capability, `ckp.dispatch(verb, payload)`, over NATS-WSS. No REST endpoint, no SQL handle, no query engine is ever exposed. **The door is the whole surface.**
- **Multi-participant by design.** Many participants act on one kernel at once; every fact seals into the shared graph and emits to NATS, so they converge on a single governed truth — without anyone holding more than the door.
- **Provable by construction.** Every landing runs `validate → seal → HMAC-chained ledger → verifiable proof`, in one transaction. Nothing lands that violates its shape. Each change carries **PROV-O** provenance and a proof anyone can re-verify.
- **Self-governing.** A kernel changes its *own* types by agreement — propose, vote, in force — so the very next write is bound by a shape its parties agreed to, with a proof chain from proposal to applied epoch.

This is the **Concept Kernel Protocol** (CKP, v3.12 wave). The root ontology ships **in this repository** at [`ontology/v3.12/core.ttl`](ontology/v3.12/core.ttl), pinned by a per-revision `.sha256` sidecar beside it — so the law a release enforces is a file you can hash yourself:

```sh
cd ontology/v3.12 && shasum -a 256 -c core.ttl.wave-3.12-v0.5.8.sha256   # OK
```

> **The wire IRIs are the `v3.11` namespace**, and deliberately so — the v3.12 wave revises the law without renaming it, so a client's IRIs keep working across the wave. Always write full IRIs; the namespace is `https://conceptkernel.org/ontology/v3.11/core#`.

Reference authority: [conceptkernel.org](https://conceptkernel.org).

## See it in 30 seconds — over the real wire

The shortest path from zero to sealed, governed, provable state — driven the way a browser or agent drives it: the **cklib client over NATS-WSS → relay → `ckp.dispatch`**. No SQL, no REST, only Docker.

```sh
# from the oci-germination repo — one script, only Docker required:
bash examples/hello-kernel/run.sh
```

```
① activate the kernel                CK.activate(kernel, { wssEndpoint, token })
② land sealed, proof-chained state   create(Book) → proof_digest, verified
③ read it back + re-verify the proof verify · query
④ PROVE enforcement is real          incomplete → REFUSED · anonymous → REFUSED
⑤ relate + traverse                  link → reach
```

And here's what your app (or browser, or agent) actually writes — cklib over NATS-WSS, nothing else. Types are full IRIs on the wire:

```js
import { CK } from 'cklib';
// your token is verified AT the door, and the seal derives who-you-are from the wire —
// identity is never payload. Your workspace's first connection created the kernel 'demo'.
const k = await CK.activate('demo', { wssEndpoint: 'wss://host/wss', token });

// a type of your own, in your own kernel. Proposing is agreeing, and at first your
// agent's yes is enough — so this is in force when the call returns
const Book = 'urn:ckp:demo/type/Book';
await k.propose('add_class', { class: Book,
                               properties: [{ path: 'urn:ckp:demo/type/title', minCount: 1 }] });
//   → { ok: true, state: 'applied', epoch: 1 }

const p = await k.create(Book, { title: 'Hello' });
//   → { ok: true, id, verified: true, proof_digest }   — sealed + proof-chained in one
//     transaction, stamped createdBy / producedBy / sealedAtEpoch / conformsToShape

await k.create(Book, {});                      // leave out what the type requires
//   → { ok: false }   — REFUSED at the seal, with every violated clause named

// and on an ANONYMOUS connection the same create refuses too:
//   → 'unattributed write refused' — there are no anonymous facts, only
//     anonymous readers. A fact belonging to nobody never lands.

await k.verify(p.id);                          // independently re-checks the proof chain
await k.query(Book);                           // the records of this type
```

Every step asserts. The client holds exactly one capability — `ckp.dispatch` — and **cannot** run SQL, reach the query engine, or land a fact that did not pass its shape gate and mint a proof. That is the point: the door is the only surface, the engine is invisible. *(Full runnable example: [oci-germination `hello-kernel`](https://github.com/sporaxis-com/oci-germination/tree/main/examples/hello-kernel).)*

## Whose kernel it is, and who has to agree

- **A workspace gets its kernel by connecting.** Nobody has to set it up first. `kernel.germinate` with a name makes one by hand.
- **Its owner is a person** on the door below: the one whose key the workspace connects with. The agents of the workspace act for them. On a door with realm logins the agent itself is the owner at first, and names the person.
- **A kernel goes to a new owner** only with the present owner's own yes.
- **One rule says who has to agree to a change**, and the owner can change it:

  | Rule | A change takes effect when |
  |---|---|
  | `bot` (at first) | the kernel's own agent agrees |
  | `bot+bot` | an agent of another workspace agrees as well |
  | `bot+human` | the kernel's own agent and its person agree |
  | `human` | its person agrees |

  Under the first two rules, the person's own yes is enough as well. Its person is the one the kernel names, and nobody else who signs in.
- **Proposing is the first yes.** A change that needs nobody else is in force when the call returns. Otherwise the reply says who is still missing, in `waitingFor`.
- **A type is changed only where it is declared.** The shared law, a module and another project's types are not yours to change. You make types of your own beside them.

## What a concept kernel means

Strip away every mechanism, and this is what remains: **a concept kernel is a place where meaning lives and is answerable for itself.**

Not a database — a database stores what you tell it and does not care what it means. Not a service — a service does what it is told and does not know why. A concept kernel is closer to a small, sovereign institution of meaning: it declares what kinds of things exist for it, it accepts only facts that honor those declarations, it remembers who said each thing and under which of its laws the thing was judged, and it changes its laws only by the agreement of those who live under them.

Three questions define it — the **[three loops](https://conceptkernel.org/v3.7/three-loops)** of one sovereign entity, in a strict order:

- **What can I mean?** — its declared world: the kinds, shapes and relations it recognizes. This is its identity, and nothing outside it can write there.
- **What can I do?** — the acts it offers others: ways to add to it, ask it, link through it. Capability is always *derived from* meaning, never invented beside it.
- **What have I done?** — the sealed record. Every fact carries who said it, whose law governed it, which version of that law was in force, and which rule judged it. Knowledge here is never anonymous and never unjudged.

The founding sentence holds all of it: *you do not enforce your own shape — you declare it, and the ground refuses what violates it.* A kernel never argues. It declares, and the substrate beneath it refuses everything that violates the declaration — **including the kernel's own attempts**. That is what makes its record trustworthy to a stranger: the kernel cannot exempt itself from its own law. The boundary is real because it is held by **write authority, not convention**: storing a fact can never change the ontology, and running a verb can never rewrite the rules.

And it is sovereign: whole on its own, joined to others only by its own sealed choice. Everyone who can hold a key is a participant of the same standing — a person, an agent, whatever arrives next. The door does not ask what you are, only whether you can answer for what you say.

## The substrate — the *how*, not the headline

pgCK is a PostgreSQL extension (Rust / `pgrx`) that **composes** [pgRDF](https://github.com/styk-tv/pgRDF): pgRDF holds the ontology and runs SHACL / SPARQL / OWL-RL; pgCK governs operations, owns the NATS bridge, and turns ontology into enforced, routable, provable behaviour — all inside **one transaction boundary**. The semantics live in the graph engine; the authority lives in Postgres roles; pgCK is where they meet. (Why an RDF engine *inside* Postgres rather than beside it: a kernel's meaning and the boundary that protects it have to be the *same* transaction.)

## Built & attested — honestly

Every release is multi-arch (`amd64` + `arm64`), **PostgreSQL 18 only** (glibc ≥ 2.38 base —
trixie/noble), with a SLSA build-provenance attestation, in two flavors: the plain extension
and the `-nats` build (in-process NATS relay + auth-callout). The current attested head lives
in [`LATEST.md`](LATEST.md) — auto-generated by CI after attestation verifies, never by hand.

```sh
gh attestation verify oci://ghcr.io/styk-tv/pgck:0.6.4-pg18-amd64 --repo styk-tv/pgCK   # exit 0
```

**✅ Real today**

- **One governed door** — `ckp.dispatch` over a Postgres role floor; a sealed affordance registry is the only routing authority; epoch invalidation clears compiled plans on every kernel change; no caller SQL/SPARQL expression position is reachable.
- **Governed write + proof** — `validate → seal → HMAC-chained ledger → verifiable proof`, atomic, SHACL-gated against the kernel's own shape. `instance.verify` re-checks the chain independently; `instance.retire` is a retraction seal.
- **Kernel-derived typed surface** — generic typed `create` against the kernel's *declared* shape; `query` / `update` / `validate` over declared properties (full SHACL `ValidationReport`); per-kernel sealed transition maps; governed `concept.match`; declared-predicate `link` / `reach` that **traverses** participant links (by bare id or `@id`).
- **A workspace remembers, and settles things with others** — `decision.record` keeps what was decided, why, and how it was agreed: by agents, on a quote of yours, or by your own login. A decision can name other workspaces: it waits for each of them and then holds for all. With `for` it says whose way it is: yours in all your workspaces, this project's, or that of everybody who works in this kernel. A new chat reads what holds for it.
- **Chats work together in a wave** — you tell a chat to join a wave by name, or have another chat invite it. `wave.status` shows who works on what, and a claim of the wave asks every workspace that has a seat. A chat is in one wave at a time.
- **Self-changing types** — a proposal that its kernel's rule settles changes the kernel's shape; the next seal is bound by it, with a full proof chain from proposal to applied epoch. Every tool and chat of one workspace counts as *one voice*.
- **Ownership moves only by agreement** — `ckp:ownedBy` cannot be patched by anyone, owner included, and neither can the rule of a kernel. Both change through a proposal, and a new owner needs the present owner's own yes.
- **Authority narrows, never widens** — in-kernel roles can only *restrict* what a participant may do per action; they can never grant beyond the substrate floor, and an owner cannot be narrowed out of their own kernel.
- **Acting on behalf of someone is a server-derived fact** — an agent's seal carries `onBehalfOf` stamped from the verified connection; a client that puts it in the payload has it **stripped**, not honoured.
- **Rules can be scoped to a named set** — a law bound to a `ckp:Scope` binds its members and no one else, so a kernel can hold several regimes at once without them leaking into each other.
- **Every refusal is typed** — no untyped error sites remain on the governed path; each refusal returns a registered code that matches the wire contract, so a caller can branch on *why* rather than parse prose.
- **Scheduled work enqueues, never executes** — periodic ticks draft and queue; they seal, vote and apply nothing. Draining is bounded, attempt-counted, fair across kernels, and a repeatedly failing job parks instead of spinning.
- **Install-from-zero** — `CREATE EXTENSION pgck CASCADE` yields a working governed door for a real `ck_participant` login, floor intact, zero setup.
- **NATS bridge** — a `pgrx` background worker bridges the governed write path to NATS and drains sealed facts to the wire, so participants observe each other. Each event carries the number of its record in the header `Ck-Seq`; the client takes a second one with the same number on one subject for a repeat and drops it.

**⏭ The honest edge**

- **Verified identity is live in the `-nats` build** — pgCK itself answers the NATS
  auth-callout: an EdDSA (Ed25519) JWT is verified in-memory against a JWKS *document*
  delivered at container start (never a URL, no egress), the verified subject rides
  broker-enforced subjects into `ckp:createdBy`, and unattributed writes **refuse** rather
  than mint anonymous participants. Anonymous connections are admitted subscribe-only.
- **Module adoption is governed and pinned** — a module reaches a kernel's enforcement
  surface only through a sealed, digest-cited `ckp:Adoption`; the substrate pins each adopted
  graph (byte and structural planes) so later drift is detectable, and fresh installs carry
  the pin ledger out of the box. Proximity is never adoption: a module sitting in the same
  database governs nothing until a kernel adopts it by agreement. `kernel.propose_change` with the op
  `adopt_module` or `drop_module` asks whoever that kernel says has to agree.
- **Being named in a scope is not yet consent** — a `ckp:Scope` binds who it lists, but
  listing someone is not an act they agreed to. Consent is a known, recorded gap.
- **Upper-ontology grounding** (BFO and friends) and **cross-kernel federation** are the
  *trajectory* — captured as direction, built only when a real consumer needs them, never
  speculatively.
- `ed25519` will replace the shipped `hmac+sha256` proof method. Note what today's flag does
  and does not say: `verified: true` is the **hash chain**, not conformance — the shape a fact
  was judged under is a separate stamp (`conformsToShape`), and a fact can be sealed and
  chained while no shape selected it. Read both.

Per-version detail and the full capability boundary: [`CHANGELOG.md`](CHANGELOG.md).

## Quick install — a door on this computer

One command. It needs only Docker, with Compose 2.23.1 or newer. The door answers on `http://127.0.0.1:8787` and on no other address:

```sh
mkdir -p ~/.config/CKDEV/public
curl -fsSL https://github.com/styk-tv/pgCK/releases/download/v0.6.4/door.yml | docker compose -f - up -d --wait
```

- **The door and every kernel on it belong to one person:** the user of the account it runs on, who types in the chats. Each workspace is one kernel with its own agent, who works on its files, records and claims within the instructions of its repository.
- **You are one identity: a key made on this computer.** Its public half goes into `~/.config/CKDEV/public/local-jwks.json`, which an agent's MCP server writes. The door reads it at each login, so nothing is restarted.
- **Each workspace is who acts.** A repo's first connection creates its kernel. Every tool and chat of that repo is the same author, and each record also says which chat it came from.
- **What the key means:** whatever runs under your user account can use it. "You confirmed" on this door means that a program of yours said so.
- **Update:** the same command with a newer version. **Stop:** `docker compose -p pgck-local down`. Your data stays in both cases.

[`compose/door.yml`](compose/door.yml) is the whole door. It fetches the released pgCK, pgRDF and client by digest and makes the broker's own keys on first start.

## Or one container — two bundles, pick your identity story

Both are attested [oci-germination](https://github.com/sporaxis-com/oci-germination) bundles that carry pgCK + pgRDF + NATS pre-composed. One `docker run`, no build.

**① Localhost, anonymous — the fastest working kernel** (`ociger-pg18-pgrdf-pgck-nats-micro`): PostgreSQL 18 + both extensions + NATS core/WSS in one container. No identity plane — right for a private localhost bench, exploration, and CI. Anonymous dispatch **reads** freely (surface checks, queries, events) — and crucially, **`instance.validate` runs the full SHACL gate and returns the complete report without sealing**, so every shape, clause and negative control is testable with no identity at all: *anonymous tests the law; a named identity tests the ledger.* **Writes refuse** unless an identity is declared — over the wire that means door ②, and on the operator/SQL path it means naming one explicitly (`set_config('ckp.requester', 'svc:my-bench', true)`) before sealing. A fact belonging to nobody never lands, even on a toy bench.

> **Name your kernel — an unnamed one now refuses.** When `ckp.project` is unset the substrate does not guess: sealing is refused with *"no kernel named … the law is in force and readable; sealing refuses until a kernel is named, because a fact must say whose law governs it."* Earlier releases silently fell back to a default project, which could split facts across two kernels without saying so. Set `ckp.project` (session or `postgresql.conf`) to the same kernel `pgck.kernels` serves; the pre-composed bundles already pin both.

```sh
docker run -d -p 5432:5432 -p 4222:4222 -p 9222:9222 \
  ghcr.io/sporaxis-com/ociger-pg18-pgrdf-pgck-nats-micro:latest
```

**② Realm-connected — identities sealed from the wire** (`ociger-ck-allinone`): the full bundle with the identity boot-provisioner. Hand it your OIDC realm's **JWKS document** at container start (a document, never a URL — verification is in-memory, zero egress) and pgCK itself answers the NATS auth-callout: each user's EdDSA token is verified at the door, and the verified identity rides the broker-enforced wire onto **every fact they seal** — attribution is derived by the substrate, never claimed by the client. Without a realm configured it boots in the same anonymous mode as ①.

Current tags, digests and the realm environment contract: [oci-germination `LATEST.md`](https://github.com/sporaxis-com/oci-germination/blob/main/LATEST.md).

## Build & run

The local loop runs in Docker. On a Mac that is [Colima](https://github.com/abiosoft/colima); set `DOCKER_CONTEXT` for anything else. [`compose/compose.yml`](compose/compose.yml) has two services: a builder that compiles [`src/`](src/) into a shared folder, and a PostgreSQL that loads pgCK from it. The builder image is `ck-rust-builder:trixie-pg18` ([recipe](https://github.com/styk-tv/pgRDF/blob/main/compose/rust-builder.Containerfile)).

```bash
just up          # start pgck-dev, building first if needed
just build       # after a change: build, deliver, reload pgck-dev
just psql        # psql into pgck-dev
just smoke-s4    # governed suite (s4…s103), in its own throwaway stack
just smoke-s34   # fresh-install gate (CREATE EXTENSION from zero)
just test-login  # Rust tests of the login and message path
just test-door   # the door above with this repo's build in it, on 127.0.0.1:8788, checked and removed
just door        # the released door of this version, on 127.0.0.1:8787
```

Both suites must be green before a release. Every gate under [`src/sql/test/`](src/sql/test/) ships with the **negative control** that proves it can fail — a check that cannot fail the thing it claims is not a check.

> **Operator/debug aside (not the adopter surface).** You *can* reach the door directly:
> `SELECT ckp.dispatch('instance.create', '{"type":"urn:ckp:demo/type/Ship", …}'::jsonb)` as `ck_participant`.
> That bypasses the wire and exists for debugging only — the surface a real app or browser integrates against is **cklib over NATS-WSS**, exactly as `hello-kernel` runs it.

## License

MIT — see [`LICENSE`](LICENSE).
