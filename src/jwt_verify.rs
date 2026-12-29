//! In-memory EdDSA (Ed25519) JWT verifier for the pgCK auth-callout.
//!
//! Pure, offline, no network, no NATS, no pg: given an in-memory Ed25519 public key — loaded once
//! from the configured realm's JWKS at startup — and a compact JWT, verify the signature *and* the
//! `iss`/`aud`/`exp`/`nbf` claims, and return the participant identity (`sub`).
//!
//! This is the "un-forgeable unless it comes from the configured realm" heart: a token signed by any
//! other key fails the local Ed25519 check; a tampered token fails it; a token for another realm or
//! client fails the claim checks. The verified `sub` becomes the `ckp.requester` the seal path
//! persists (F-A substrate half, v0.4.22 / s58).
//!
//! The clock is INJECTED (`Expected.now_unix`) so expiry is deterministic and unit-testable — there
//! is no ambient time here.

#![allow(dead_code)] // wired into the auth-callout responder in a later F1 increment.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use std::collections::HashMap;
use std::fmt;
use std::io::Read as _;
use std::path::{Path, PathBuf};

/// A verified participant identity, derived from a JWT that passed BOTH signature and claim checks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VerifiedIdentity {
    pub sub: String,
    pub preferred_username: Option<String>,
    /// The token's `exp` (unix seconds). Mandatory at verification (an absent exp is
    /// refused), carried so admission can be bounded by it: the minted NATS
    /// user-JWT inherits this expiry, and the broker terminates the connection when it
    /// passes. Without it, admission outlives the credential (IDENTITY-PATH §5.3).
    pub exp: i64,
    /// What the token says about its holder. Read only after the signature and the
    /// claims passed, so every field is as trustworthy as the signer.
    pub holder: Holder,
}

/// Who holds a verified token: a bot speaking for one kernel, or a person.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Holder {
    /// `true` for a person, `false` for a bot.
    pub human: bool,
    /// The kernel this bot speaks for. One lowercase transport segment, or nothing.
    pub kernel: Option<String>,
    /// The person a bot acts for, when the signer knows it.
    pub person: Option<String>,
    /// The repo behind the workspace, as `owner/name`, when the signer knows it.
    pub repository: Option<String>,
}

/// The issuer of tokens signed by a key on the user's own machine.
pub const LOCAL_ISSUER: &str = "urn:ckp:local";
/// Every local identity starts with this, and no realm identity may.
const LOCAL_SUB_PREFIX: &str = "local-";
/// A local token lives at most this long.
const LOCAL_MAX_LIFETIME_SECS: i64 = 3600;
/// Clock difference allowed for local tokens: a container's clock drifts after sleep.
const LOCAL_LEEWAY_SECS: i64 = 60;

/// A kernel name: lowercase, dashes optional, one transport segment.
pub fn is_kernel_name(s: &str) -> bool {
    !s.is_empty()
        && s.split('-').all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        })
}

/// A session label: 1 to 80 letters, digits and dashes.
fn is_session(s: &str) -> bool {
    (1..=80).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

fn text(claims: &serde_json::Value, key: &str) -> Option<String> {
    claims
        .get(key)
        .and_then(|v| v.as_str())
        .filter(|v| !v.is_empty())
        .map(str::to_string)
}

/// The holder of a realm token. Keycloak names a client's own account
/// `service-account-<client>`, and a kernel's client is `bot-<kernel>.<door>`.
fn realm_holder(claims: &serde_json::Value) -> Holder {
    let bot =
        text(claims, "preferred_username").is_some_and(|name| name.starts_with("service-account-"));
    if !bot {
        return Holder {
            human: true,
            ..Holder::default()
        };
    }
    let kernel = text(claims, "azp")
        .and_then(|azp| azp.strip_prefix("bot-").map(str::to_string))
        .and_then(|rest| rest.split('.').next().map(str::to_string))
        .filter(|name| is_kernel_name(name));
    Holder {
        kernel,
        ..Holder::default()
    }
}

/// The holder of a local token signed by key `kid`. The identity is tied to the key: a key
/// signs for its own person and that person's workspaces, and for nobody else. A bot's name is
/// `local-<kid>-<workspace>_<session>`: the workspace acts, the session only says which chat it
/// was. Anything unclear is refused, never guessed.
fn local_holder(claims: &serde_json::Value, sub: &str, kid: &str) -> Result<Holder, VerifyError> {
    // With a dash in it, one key's workspace could read as another key's person.
    if !is_kernel_name(kid) || kid.contains('-') {
        return Err(VerifyError::BadHolder);
    }
    let me = format!("{LOCAL_SUB_PREFIX}{kid}");
    match text(claims, "kind").as_deref() {
        Some("human") if sub == me => Ok(Holder {
            human: true,
            ..Holder::default()
        }),
        Some("bot") => {
            let person = text(claims, "person").filter(|p| *p == me);
            let kernel = text(claims, "workspace").filter(|k| is_kernel_name(k));
            let (Some(person), Some(kernel)) = (person, kernel) else {
                return Err(VerifyError::BadHolder);
            };
            if !sub
                .strip_prefix(&format!("{me}-{kernel}_"))
                .is_some_and(is_session)
            {
                return Err(VerifyError::BadHolder);
            }
            Ok(Holder {
                human: false,
                kernel: Some(kernel),
                person: Some(person),
                repository: text(claims, "repository").map(|r| r.to_ascii_lowercase()),
            })
        }
        _ => Err(VerifyError::BadHolder),
    }
}

/// Why a token was rejected. Every variant means: do NOT admit this identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VerifyError {
    Malformed,        // not three base64url segments / undecodable / bad JSON
    UnsupportedAlg,   // header `alg` is not EdDSA
    UnknownKey,       // `kid` names a key this door does not have
    BadSignature,     // Ed25519 verification failed (wrong key / tampered content)
    Expired(i64),     // `exp` <= now, by so many seconds
    NoExpiry,         // no `exp` at all — never accept an unbounded token
    NotYetValid(i64), // `nbf` or `iat` > now, by so many seconds
    WrongIssuer,      // `iss` != expected realm issuer
    WrongAudience,    // `aud` does not include the expected client
    MissingSub,       // no `sub` claim
    BadHolder,        // the token does not say clearly who holds it
    TooLong,          // a local token that outlives its limit
}

/// For the log. It never repeats what the token says: nothing of it can be trusted.
impl fmt::Display for VerifyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            VerifyError::NotYetValid(ahead) => {
                return write!(
                    f,
                    "the token is {ahead} s ahead of the clock of this door, so one of the two \
                     clocks is wrong"
                )
            }
            VerifyError::Malformed => "the token cannot be read",
            VerifyError::UnsupportedAlg => "the token is not signed with EdDSA",
            VerifyError::UnknownKey => "the token is signed with a key this door does not know",
            VerifyError::BadSignature => "the signature does not fit the key",
            VerifyError::Expired(ago) => return write!(f, "the token expired {ago} s ago"),
            VerifyError::NoExpiry => "the token does not say when it expires",
            VerifyError::WrongIssuer => "the token is from an issuer this door does not trust",
            VerifyError::WrongAudience => "the token is made for another door",
            VerifyError::MissingSub => "the token names nobody",
            VerifyError::BadHolder => "the token does not say clearly who holds it",
            VerifyError::TooLong => "the token is valid for longer than a local one may be",
        })
    }
}

/// What the verifier requires the token to assert. `now_unix` is injected (no ambient clock).
#[derive(Clone, Copy)]
pub struct Expected<'a> {
    pub issuer: &'a str,
    pub audience: &'a str,
    pub now_unix: i64,
    pub leeway_secs: i64,
    /// Set when the signer is a local key: the id of that key.
    pub local_key: Option<&'a str>,
}

/// Verify a compact EdDSA JWT against an in-memory Ed25519 public key + the expected claims.
/// Returns the identity only if the signature is authentic AND every claim check passes.
pub fn verify_eddsa(
    token: &str,
    pubkey: &VerifyingKey,
    expected: &Expected,
) -> Result<VerifiedIdentity, VerifyError> {
    // 1. Split the compact JWS into exactly three base64url segments.
    let mut parts = token.split('.');
    let h_b64 = parts.next().ok_or(VerifyError::Malformed)?;
    let p_b64 = parts.next().ok_or(VerifyError::Malformed)?;
    let s_b64 = parts.next().ok_or(VerifyError::Malformed)?;
    if parts.next().is_some() {
        return Err(VerifyError::Malformed);
    }

    // 2. Header: the algorithm MUST be EdDSA (never trust a caller-chosen alg / "none").
    let header: serde_json::Value =
        serde_json::from_slice(&b64(h_b64)?).map_err(|_| VerifyError::Malformed)?;
    if header.get("alg").and_then(|v| v.as_str()) != Some("EdDSA") {
        return Err(VerifyError::UnsupportedAlg);
    }

    // 3. Verify the Ed25519 signature over the ASCII "header.payload" — BEFORE trusting any claim.
    //    A wrong key or any tampering of header/payload fails here.
    let sig = Signature::from_slice(&b64(s_b64)?).map_err(|_| VerifyError::BadSignature)?;
    let signing_input = format!("{h_b64}.{p_b64}");
    pubkey
        .verify(signing_input.as_bytes(), &sig)
        .map_err(|_| VerifyError::BadSignature)?;

    // 4. Claims — only now that the payload is proven authentic.
    let claims: serde_json::Value =
        serde_json::from_slice(&b64(p_b64)?).map_err(|_| VerifyError::Malformed)?;

    if claims.get("iss").and_then(|v| v.as_str()) != Some(expected.issuer) {
        return Err(VerifyError::WrongIssuer);
    }
    if !aud_contains(claims.get("aud"), expected.audience) {
        return Err(VerifyError::WrongAudience);
    }
    // `exp` is mandatory — an unbounded token is never admitted.
    let exp = claims
        .get("exp")
        .and_then(|v| v.as_i64())
        .ok_or(VerifyError::NoExpiry)?;
    if exp + expected.leeway_secs <= expected.now_unix {
        return Err(VerifyError::Expired(expected.now_unix - exp));
    }
    if let Some(nbf) = claims.get("nbf").and_then(|v| v.as_i64()) {
        if nbf - expected.leeway_secs > expected.now_unix {
            return Err(VerifyError::NotYetValid(nbf - expected.now_unix));
        }
    }

    let sub = claims
        .get("sub")
        .and_then(|v| v.as_str())
        .ok_or(VerifyError::MissingSub)?
        .to_string();
    let preferred_username = text(&claims, "preferred_username");

    let holder = match expected.local_key {
        Some(kid) => {
            let latest = expected.now_unix + expected.leeway_secs;
            if let Some(iat) = claims.get("iat").and_then(|v| v.as_i64()) {
                if iat > latest {
                    return Err(VerifyError::NotYetValid(iat - expected.now_unix));
                }
            }
            if exp > latest + LOCAL_MAX_LIFETIME_SECS {
                return Err(VerifyError::TooLong);
            }
            local_holder(&claims, &sub, kid)?
        }
        None if sub.starts_with(LOCAL_SUB_PREFIX) => return Err(VerifyError::BadHolder),
        None => realm_holder(&claims),
    };

    Ok(VerifiedIdentity {
        sub,
        preferred_username,
        exp,
        holder,
    })
}

/// The issuer a token names, unverified. Only used to choose which key set to check it
/// against; that check then requires the same issuer.
fn unverified_issuer(token: &str) -> Option<String> {
    let claims: serde_json::Value =
        serde_json::from_slice(&b64(token.split('.').nth(1)?).ok()?).ok()?;
    text(&claims, "iss")
}

fn b64(s: &str) -> Result<Vec<u8>, VerifyError> {
    URL_SAFE_NO_PAD
        .decode(s)
        .map_err(|_| VerifyError::Malformed)
}

/// JWT `aud` may be a single string or an array of strings; accept either form.
fn aud_contains(aud: Option<&serde_json::Value>, want: &str) -> bool {
    match aud {
        Some(serde_json::Value::String(s)) => s == want,
        Some(serde_json::Value::Array(a)) => a.iter().any(|v| v.as_str() == Some(want)),
        _ => false,
    }
}

/// The realm's signing keys, loaded once from the JWKS and held in memory, indexed by `kid`.
/// Only Ed25519 (`kty:OKP, crv:Ed25519`) keys are kept — the auth-callout only accepts EdDSA.
pub struct Jwks {
    keys: HashMap<String, VerifyingKey>,
}

impl Jwks {
    /// Parse a JWKS document (`{"keys":[…]}`) into the in-memory Ed25519 key set.
    /// Non-Ed25519 entries (RSA/EC) and malformed keys are skipped, not fatal — a realm may
    /// publish multiple key types. Errors only if no usable Ed25519 key is present.
    pub fn parse(jwks_json: &str) -> Result<Jwks, VerifyError> {
        let doc: serde_json::Value =
            serde_json::from_str(jwks_json).map_err(|_| VerifyError::Malformed)?;
        let arr = doc
            .get("keys")
            .and_then(|v| v.as_array())
            .ok_or(VerifyError::Malformed)?;
        let mut keys = HashMap::new();
        for jwk in arr {
            if jwk.get("kty").and_then(|v| v.as_str()) != Some("OKP") {
                continue;
            }
            if jwk.get("crv").and_then(|v| v.as_str()) != Some("Ed25519") {
                continue;
            }
            let (Some(kid), Some(x)) = (
                jwk.get("kid").and_then(|v| v.as_str()),
                jwk.get("x").and_then(|v| v.as_str()),
            ) else {
                continue;
            };
            let Ok(bytes) = b64(x) else { continue };
            let Ok(arr32) = <[u8; 32]>::try_from(bytes) else {
                continue;
            };
            if let Ok(vk) = VerifyingKey::from_bytes(&arr32) {
                keys.insert(kid.to_string(), vk);
            }
        }
        if keys.is_empty() {
            return Err(VerifyError::Malformed);
        }
        Ok(Jwks { keys })
    }

    /// The keys in a file on the user's machine, or why it is not used. A key takes about 150
    /// bytes, so a file over 64 KB is not a key file. One that holds a private key is not used
    /// at all: whoever wrote it should notice.
    fn from_file(path: &Path) -> Result<Jwks, String> {
        const MAX: u64 = 64 * 1024;
        if !std::fs::metadata(path)
            .map_err(|e| e.to_string())?
            .is_file()
        {
            return Err("it is not a file".into());
        }
        let mut json = String::new();
        std::fs::File::open(path)
            .and_then(|f| f.take(MAX + 1).read_to_string(&mut json))
            .map_err(|e| e.to_string())?;
        if json.len() as u64 > MAX {
            return Err("it is larger than 64 KB".into());
        }
        let private = serde_json::from_str::<serde_json::Value>(&json)
            .ok()
            .and_then(|doc| doc["keys"].as_array().cloned())
            .is_some_and(|keys| keys.iter().any(|k| k.get("d").is_some()));
        if private {
            return Err("it holds a private key, and only public keys belong here".into());
        }
        Jwks::parse(&json).map_err(|_| "it holds no Ed25519 public key".into())
    }

    pub fn get(&self, kid: &str) -> Option<&VerifyingKey> {
        self.keys.get(kid)
    }

    pub fn len(&self) -> usize {
        self.keys.len()
    }

    pub fn is_empty(&self) -> bool {
        self.keys.is_empty()
    }
}

/// Verify a JWT by selecting the signing key from the loaded JWKS via the token header's `kid`,
/// then running the full [`verify_eddsa`] signature + claim checks. An unknown `kid` cannot be
/// verified → rejected.
pub fn verify_jwt(
    token: &str,
    jwks: &Jwks,
    expected: &Expected,
) -> Result<VerifiedIdentity, VerifyError> {
    let kid = &key_id(token)?;
    // Unknown kid: no key to verify against → reject.
    let key = jwks.get(kid).ok_or(VerifyError::UnknownKey)?;
    let expected = Expected {
        local_key: (expected.issuer == LOCAL_ISSUER).then_some(kid),
        ..*expected
    };
    verify_eddsa(token, key, &expected)
}

/// The id of the key a token says it is signed with. Nothing is verified yet.
fn key_id(token: &str) -> Result<String, VerifyError> {
    let head = token.split('.').next().ok_or(VerifyError::Malformed)?;
    let head: serde_json::Value =
        serde_json::from_slice(&b64(head)?).map_err(|_| VerifyError::Malformed)?;
    text(&head, "kid").ok_or(VerifyError::Malformed)
}

/// One trusted signer: its public keys and what its tokens must say.
struct Signer {
    jwks: Jwks,
    /// More keys, in a file. It is read when a token names a key that is not in `jwks`, every
    /// time: so a key added to the file works at the next login, a key taken out of it stops
    /// working at the next login, and nothing is restarted.
    file: Option<PathBuf>,
    issuer: String,
    audience: String,
    leeway_secs: i64,
}

/// The auth-callout's in-memory verifier state, built ONCE at startup from **env/GUC-delivered
/// config** — public key documents, issuer and audience. **No egress HTTP, no network in the live
/// path.** Rotation is handled by re-delivering the config on the next cold start.
///
/// A door may trust the realm, a local key, or both. A token is checked against the signer it
/// names and no other, so neither can speak for the other.
pub struct AuthConfig {
    realm: Option<Signer>,
    local: Option<Signer>,
}

impl AuthConfig {
    /// Trust a realm: its JWKS document, issuer and audience.
    pub fn from_parts(
        jwks_json: &str,
        issuer: &str,
        audience: &str,
    ) -> Result<AuthConfig, VerifyError> {
        if issuer == LOCAL_ISSUER {
            return Err(VerifyError::WrongIssuer);
        }
        Ok(AuthConfig {
            realm: Some(Signer {
                jwks: Jwks::parse(jwks_json)?,
                file: None,
                issuer: issuer.to_string(),
                audience: audience.to_string(),
                leeway_secs: 30,
            }),
            local: None,
        })
    }

    /// Trust keys held on the user's own machine. `audience` is this door's host name.
    pub fn local(jwks_json: &str, audience: &str) -> Result<AuthConfig, VerifyError> {
        AuthConfig::local_signer(Jwks::parse(jwks_json)?, None, audience)
    }

    /// Trust the keys in a file, which need not exist yet.
    pub fn local_file(path: PathBuf, audience: &str) -> Result<AuthConfig, VerifyError> {
        let none = Jwks {
            keys: HashMap::new(),
        };
        AuthConfig::local_signer(none, Some(path), audience)
    }

    fn local_signer(
        jwks: Jwks,
        file: Option<PathBuf>,
        audience: &str,
    ) -> Result<AuthConfig, VerifyError> {
        if audience.is_empty() {
            return Err(VerifyError::WrongAudience);
        }
        Ok(AuthConfig {
            realm: None,
            local: Some(Signer {
                jwks,
                file,
                issuer: LOCAL_ISSUER.to_string(),
                audience: audience.to_string(),
                leeway_secs: LOCAL_LEEWAY_SECS,
            }),
        })
    }

    /// Trust everything either side trusts.
    pub fn and(self, other: AuthConfig) -> AuthConfig {
        AuthConfig {
            realm: self.realm.or(other.realm),
            local: match (self.local, other.local) {
                (Some(a), Some(b)) => Some(Signer {
                    file: a.file.or(b.file),
                    ..a
                }),
                (a, b) => a.or(b),
            },
        }
    }

    /// Which signers are trusted, for the startup log.
    pub fn trusts(&self) -> &'static str {
        match (&self.realm, &self.local) {
            (Some(_), Some(_)) => "realm and local keys",
            (Some(_), None) => "realm keys",
            (None, Some(_)) => "local keys",
            (None, None) => "nothing",
        }
    }

    /// Verify a token against the signer it names, at time `now_unix`.
    pub fn verify(&self, token: &str, now_unix: i64) -> Result<VerifiedIdentity, VerifyError> {
        let signer = if unverified_issuer(token).as_deref() == Some(LOCAL_ISSUER) {
            self.local.as_ref()
        } else {
            self.realm.as_ref()
        }
        .ok_or(VerifyError::WrongIssuer)?;
        let more = match &signer.file {
            Some(path) if signer.jwks.get(&key_id(token)?).is_none() => Jwks::from_file(path)
                .map_err(|why| eprintln!("pgck: key file {} not used: {why}", path.display()))
                .ok(),
            _ => None,
        };
        verify_jwt(
            token,
            more.as_ref().unwrap_or(&signer.jwks),
            &Expected {
                issuer: &signer.issuer,
                audience: &signer.audience,
                now_unix,
                leeway_secs: signer.leeway_secs,
                local_key: None,
            },
        )
    }
}

/// The auth-callout's admission decision for a CONNECT.
///
/// **Fail-open-to-anonymous, NEVER fail-open-to-admitted.** An absent/invalid/forged token — or
/// verification not configured — yields `Anonymous` (the caller assigns a server-side nonce). It
/// MUST NEVER admit the *claimed* identity of an unverified token. Only a cryptographically verified
/// token yields `Verified{sub}`, and that `sub` becomes the `ckp.requester` the seal path persists.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Admission {
    /// `exp` = the verified token's expiry, carried so the minted user-JWT can be
    /// bounded by the credential that earned it (IDENTITY-PATH §5.3).
    Verified {
        sub: String,
        exp: i64,
        holder: Holder,
    },
    /// With why the token was not accepted, if there was one and the door could judge it.
    Anonymous(Option<VerifyError>),
}

/// Decide the admission identity for a CONNECT token — the security core of the auth-callout
/// (F1 piece 3). The NATS wire (subscribe `$SYS.REQ.USER.AUTH`, mint the scoped user-JWT) is built
/// AROUND this decision. `cfg == None` ⇒ OIDC verification is not configured ⇒ anonymous (the broker
/// stays open exactly as today — no breakage when unconfigured).
pub fn callout_identity(token: Option<&str>, cfg: Option<&AuthConfig>, now_unix: i64) -> Admission {
    match (token, cfg) {
        (Some(t), Some(c)) => match c.verify(t, now_unix) {
            Ok(id) => Admission::Verified {
                sub: id.sub,
                exp: id.exp,
                holder: id.holder,
            },
            // A present-but-invalid/forged token drops to anonymous — it is NEVER admitted as the
            // identity it claims. This is the un-forgeable property at the admission boundary.
            Err(why) => Admission::Anonymous(Some(why)),
        },
        // No token, or verification not configured → anonymous (broker stays open, unchanged).
        _ => Admission::Anonymous(None),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    const ISS: &str = "https://id.example/realms/R";
    const AUD: &str = "ck-browser";

    fn key(seed: u8) -> SigningKey {
        SigningKey::from_bytes(&[seed; 32])
    }

    fn claims(iss: &str, aud: &str, sub: &str, exp: i64) -> serde_json::Value {
        serde_json::json!({
            "iss": iss, "aud": aud, "sub": sub, "exp": exp, "nbf": 0,
            "preferred_username": "tester"
        })
    }

    /// Mint a compact EdDSA JWT for the given claims, signed by `sk` (the realm key).
    fn mint(sk: &SigningKey, claims: &serde_json::Value) -> String {
        let header = serde_json::json!({ "alg": "EdDSA", "typ": "JWT" });
        let h = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&header).unwrap());
        let p = URL_SAFE_NO_PAD.encode(serde_json::to_vec(claims).unwrap());
        let signing_input = format!("{h}.{p}");
        let sig = sk.sign(signing_input.as_bytes());
        let s = URL_SAFE_NO_PAD.encode(sig.to_bytes());
        format!("{h}.{p}.{s}")
    }

    fn expected<'a>(iss: &'a str, aud: &'a str, now: i64) -> Expected<'a> {
        Expected {
            issuer: iss,
            audience: aud,
            now_unix: now,
            leeway_secs: 30,
            local_key: None,
        }
    }

    /// A JWKS public JWK entry for the given signing key.
    fn jwk(sk: &SigningKey, kid: &str) -> serde_json::Value {
        let x = URL_SAFE_NO_PAD.encode(sk.verifying_key().to_bytes());
        serde_json::json!({ "kty":"OKP","crv":"Ed25519","use":"sig","alg":"EdDSA","kid":kid,"x":x })
    }

    fn jwks_doc(keys: Vec<serde_json::Value>) -> String {
        serde_json::json!({ "keys": keys }).to_string()
    }

    /// Mint a token whose header carries `kid` (the JWKS key-selection case).
    fn mint_kid(sk: &SigningKey, kid: &str, claims: &serde_json::Value) -> String {
        let header = serde_json::json!({ "alg":"EdDSA","typ":"JWT","kid":kid });
        let h = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&header).unwrap());
        let p = URL_SAFE_NO_PAD.encode(serde_json::to_vec(claims).unwrap());
        let sig = sk.sign(format!("{h}.{p}").as_bytes());
        let s = URL_SAFE_NO_PAD.encode(sig.to_bytes());
        format!("{h}.{p}.{s}")
    }

    #[test]
    fn parse_jwks_loads_ed25519_keys_by_kid() {
        let sk = key(1);
        let jwks = Jwks::parse(&jwks_doc(vec![jwk(&sk, "k1")])).unwrap();
        assert_eq!(jwks.len(), 1);
        assert!(jwks.get("k1").is_some());
        assert!(jwks.get("nope").is_none());
    }

    #[test]
    fn parse_jwks_skips_non_ed25519_keys() {
        let sk = key(1);
        let rsa = serde_json::json!({ "kty":"RSA","kid":"rsa1","n":"x","e":"AQAB" });
        let jwks = Jwks::parse(&jwks_doc(vec![rsa, jwk(&sk, "ed1")])).unwrap();
        assert_eq!(jwks.len(), 1);
        assert!(jwks.get("ed1").is_some());
        assert!(jwks.get("rsa1").is_none());
    }

    #[test]
    fn verify_jwt_selects_the_key_by_kid() {
        let k1 = key(1);
        let k2 = key(2);
        let jwks = Jwks::parse(&jwks_doc(vec![jwk(&k1, "k1"), jwk(&k2, "k2")])).unwrap();
        let t = mint_kid(&k2, "k2", &claims(ISS, AUD, "alice", 10_000));
        let id = verify_jwt(&t, &jwks, &expected(ISS, AUD, 9_000)).unwrap();
        assert_eq!(id.sub, "alice");
    }

    #[test]
    fn verify_jwt_rejects_a_kid_signed_by_the_wrong_key() {
        // header claims kid=k2 but the token is signed by k1 — verify against k2's key → reject.
        let k1 = key(1);
        let k2 = key(2);
        let jwks = Jwks::parse(&jwks_doc(vec![jwk(&k1, "k1"), jwk(&k2, "k2")])).unwrap();
        let t = mint_kid(&k1, "k2", &claims(ISS, AUD, "mallory", 10_000));
        assert_eq!(
            verify_jwt(&t, &jwks, &expected(ISS, AUD, 9_000)),
            Err(VerifyError::BadSignature)
        );
    }

    #[test]
    fn verify_jwt_rejects_an_unknown_kid() {
        let k1 = key(1);
        let jwks = Jwks::parse(&jwks_doc(vec![jwk(&k1, "k1")])).unwrap();
        let t = mint_kid(&k1, "unknown", &claims(ISS, AUD, "alice", 10_000));
        assert_eq!(
            verify_jwt(&t, &jwks, &expected(ISS, AUD, 9_000)),
            Err(VerifyError::UnknownKey)
        );
    }

    #[test]
    fn auth_config_verifies_from_env_delivered_jwks_without_network() {
        let realm = key(1);
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD).unwrap();
        // a valid realm-signed token is admitted
        let ok = mint_kid(&realm, "k1", &claims(ISS, AUD, "alice", 10_000));
        assert_eq!(cfg.verify(&ok, 9_000).unwrap().sub, "alice");
        // a token claiming the realm's kid but signed by a foreign key is rejected
        let foreign = key(9);
        let bad = mint_kid(&foreign, "k1", &claims(ISS, AUD, "mallory", 10_000));
        assert_eq!(cfg.verify(&bad, 9_000), Err(VerifyError::BadSignature));
    }

    #[test]
    fn callout_admits_anonymous_when_no_token() {
        let realm = key(1);
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD).unwrap();
        assert_eq!(
            callout_identity(None, Some(&cfg), 9_000),
            Admission::Anonymous(None)
        );
    }

    #[test]
    fn callout_admits_anonymous_when_verification_not_configured() {
        // even a real token → anonymous when no AuthConfig (verification off ⇒ broker unchanged).
        let realm = key(1);
        let t = mint_kid(&realm, "k1", &claims(ISS, AUD, "alice", 10_000));
        assert_eq!(
            callout_identity(Some(&t), None, 9_000),
            Admission::Anonymous(None)
        );
    }

    #[test]
    fn callout_verifies_a_valid_token_to_its_sub() {
        let realm = key(1);
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD).unwrap();
        let t = mint_kid(&realm, "k1", &claims(ISS, AUD, "alice", 10_000));
        assert_eq!(
            callout_identity(Some(&t), Some(&cfg), 9_000),
            Admission::Verified {
                sub: "alice".into(),
                exp: 10_000,
                holder: Holder {
                    human: true,
                    ..Holder::default()
                }
            }
        );
    }

    /// Integration proof against a **real Keycloak EdDSA token + JWKS**, delivered by env (no
    /// secrets committed; ignored in CI). Proves the verifier is production-correct, not just
    /// correct on synthetic vectors. Run:
    ///   OIDC_TEST_JWKS="$(cat jwks.json)" OIDC_TEST_TOKEN="$(cat token.jwt)" \
    ///   OIDC_TEST_ISS=… OIDC_TEST_AUD=account OIDC_TEST_NOW=$(date +%s) \
    ///   cargo test --no-default-features --features pg17,embedded-nats real_keycloak -- --ignored --nocapture
    #[test]
    #[ignore = "needs a live realm JWKS + token via env (OIDC_TEST_*)"]
    fn verifies_a_real_keycloak_token_from_env() {
        let jwks = std::env::var("OIDC_TEST_JWKS").expect("OIDC_TEST_JWKS");
        let token = std::env::var("OIDC_TEST_TOKEN").expect("OIDC_TEST_TOKEN");
        let iss = std::env::var("OIDC_TEST_ISS").expect("OIDC_TEST_ISS");
        let aud = std::env::var("OIDC_TEST_AUD").expect("OIDC_TEST_AUD");
        let now: i64 = std::env::var("OIDC_TEST_NOW")
            .expect("OIDC_TEST_NOW")
            .parse()
            .unwrap();

        let cfg = AuthConfig::from_parts(&jwks, &iss, &aud).expect("parse real JWKS");
        let id = cfg.verify(&token, now).expect("real token must verify");
        eprintln!(
            "REAL verify OK: sub={} preferred_username={:?}",
            id.sub, id.preferred_username
        );
        assert!(!id.sub.is_empty());

        // Tamper: flip a content byte in the payload segment → the real signature must reject it.
        let parts: Vec<&str> = token.split('.').collect();
        let mut p = parts[1].as_bytes().to_vec();
        let i = p.len() / 2;
        p[i] = if p[i] == b'a' { b'b' } else { b'a' };
        let tampered = format!(
            "{}.{}.{}",
            parts[0],
            String::from_utf8(p).unwrap(),
            parts[2]
        );
        assert_eq!(cfg.verify(&tampered, now), Err(VerifyError::BadSignature));
    }

    #[test]
    fn callout_drops_a_forged_token_to_anonymous_never_admitting_the_claim() {
        // the crux: a foreign-signed token claiming sub=mallory MUST be Anonymous, never Verified{mallory}.
        let realm = key(1);
        let foreign = key(9);
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD).unwrap();
        let forged = mint_kid(&foreign, "k1", &claims(ISS, AUD, "mallory", 10_000));
        assert_eq!(
            callout_identity(Some(&forged), Some(&cfg), 9_000),
            Admission::Anonymous(Some(VerifyError::BadSignature))
        );
    }

    #[test]
    fn accepts_a_valid_token_signed_by_the_realm_key() {
        let sk = key(1);
        let t = mint(&sk, &claims(ISS, AUD, "alice", 10_000));
        let id = verify_eddsa(&t, &sk.verifying_key(), &expected(ISS, AUD, 9_000)).unwrap();
        assert_eq!(id.sub, "alice");
        assert_eq!(id.preferred_username.as_deref(), Some("tester"));
    }

    #[test]
    fn rejects_a_token_signed_by_a_foreign_realm_key() {
        let realm = key(1);
        let foreign = key(2);
        let t = mint(&foreign, &claims(ISS, AUD, "mallory", 10_000));
        assert_eq!(
            verify_eddsa(&t, &realm.verifying_key(), &expected(ISS, AUD, 9_000)),
            Err(VerifyError::BadSignature)
        );
    }

    #[test]
    fn rejects_a_tampered_payload_keeping_the_original_signature() {
        // classic claim-swap: alice's header+signature, bob's payload. The signature covers
        // alice's payload, so verifying over bob's payload MUST fail.
        let sk = key(1);
        let alice = mint(&sk, &claims(ISS, AUD, "alice", 10_000));
        let bob = mint(&sk, &claims(ISS, AUD, "bob", 10_000));
        let a: Vec<&str> = alice.split('.').collect();
        let b: Vec<&str> = bob.split('.').collect();
        let forged = format!("{}.{}.{}", a[0], b[1], a[2]);
        assert_eq!(
            verify_eddsa(&forged, &sk.verifying_key(), &expected(ISS, AUD, 9_000)),
            Err(VerifyError::BadSignature)
        );
    }

    #[test]
    fn rejects_an_expired_token() {
        let sk = key(1);
        let t = mint(&sk, &claims(ISS, AUD, "alice", 1_000));
        assert_eq!(
            verify_eddsa(&t, &sk.verifying_key(), &expected(ISS, AUD, 9_000)),
            Err(VerifyError::Expired(8_000))
        );
    }

    #[test]
    fn rejects_a_wrong_issuer() {
        let sk = key(1);
        let t = mint(&sk, &claims("https://evil/realms/X", AUD, "alice", 10_000));
        assert_eq!(
            verify_eddsa(&t, &sk.verifying_key(), &expected(ISS, AUD, 9_000)),
            Err(VerifyError::WrongIssuer)
        );
    }

    #[test]
    fn rejects_a_wrong_audience() {
        let sk = key(1);
        let t = mint(&sk, &claims(ISS, "some-other-client", "alice", 10_000));
        assert_eq!(
            verify_eddsa(&t, &sk.verifying_key(), &expected(ISS, AUD, 9_000)),
            Err(VerifyError::WrongAudience)
        );
    }

    // ---- who holds the token ------------------------------------------------------

    const DOOR: &str = "127.0.0.1:8787";

    fn realm_claims(username: &str, azp: &str) -> serde_json::Value {
        serde_json::json!({
            "iss": ISS, "aud": AUD, "sub": "0b6c", "exp": 10_000,
            "preferred_username": username, "azp": azp
        })
    }

    fn local_bot(kid: &str) -> serde_json::Value {
        serde_json::json!({
            "iss": LOCAL_ISSUER, "aud": DOOR, "iat": 9_000, "exp": 9_300,
            "sub": format!("local-{kid}-pgrdf_claude-code-40b30a12"), "kind": "bot",
            "person": format!("local-{kid}"), "workspace": "pgrdf",
            "repository": "Styk-TV/pgRDF"
        })
    }

    fn with(
        mut claims: serde_json::Value,
        key: &str,
        value: serde_json::Value,
    ) -> serde_json::Value {
        claims[key] = value;
        claims
    }

    fn both_signers() -> (SigningKey, SigningKey, AuthConfig) {
        let (realm, local) = (key(1), key(2));
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD)
            .unwrap()
            .and(AuthConfig::local(&jwks_doc(vec![jwk(&local, "aa11")]), DOOR).unwrap());
        (realm, local, cfg)
    }

    #[test]
    fn a_realm_bot_speaks_for_the_kernel_its_client_is_named_after() {
        let (realm, _, cfg) = both_signers();
        let holder = |username: &str, azp: &str| {
            cfg.verify(&mint_kid(&realm, "k1", &realm_claims(username, azp)), 9_000)
                .unwrap()
                .holder
        };
        let bot = holder("service-account-bot-web-app.door", "bot-web-app.door");
        assert!(!bot.human);
        assert_eq!(bot.kernel.as_deref(), Some("web-app"));
        // an unusual client name yields no kernel, never a guess
        assert_eq!(holder("service-account-x", "reporting").kernel, None);
        assert_eq!(holder("service-account-x", "bot-Not_Ok.door").kernel, None);
        // a person speaks for no kernel, whatever client they logged in through
        let person = holder("alice", "bot-web-app.door");
        assert!(person.human);
        assert_eq!(person.kernel, None);
    }

    #[test]
    fn a_local_key_signs_for_its_own_person_and_bots() {
        let (_, local, cfg) = both_signers();
        let bot = cfg
            .verify(&mint_kid(&local, "aa11", &local_bot("aa11")), 9_000)
            .unwrap();
        assert_eq!(
            bot.holder,
            Holder {
                human: false,
                kernel: Some("pgrdf".into()),
                person: Some("local-aa11".into()),
                repository: Some("styk-tv/pgrdf".into()),
            }
        );
        let person = serde_json::json!({
            "iss": LOCAL_ISSUER, "aud": DOOR, "sub": "local-aa11", "kind": "human", "exp": 9_300
        });
        let person = cfg
            .verify(&mint_kid(&local, "aa11", &person), 9_000)
            .unwrap();
        assert!(person.holder.human);
        assert_eq!(person.holder.kernel, None);
    }

    #[test]
    fn a_local_token_is_refused_when_anything_about_it_is_unclear() {
        let (realm, local, cfg) = both_signers();
        let ok = || local_bot("aa11");
        let refused = |claims: serde_json::Value| {
            cfg.verify(&mint_kid(&local, "aa11", &claims), 9_000)
                .unwrap_err()
        };
        use serde_json::json;
        // another key's person, or a realm identity
        assert_eq!(
            refused(with(ok(), "person", json!("local-bb22"))),
            VerifyError::BadHolder
        );
        assert_eq!(
            refused(with(ok(), "sub", json!("local-bb22-pgrdf_claude"))),
            VerifyError::BadHolder
        );
        // another workspace than the token names, no session, or not a session
        for sub in [
            "local-aa11-pgck_claude",
            "local-aa11-pgrdf-more_claude",
            "local-aa11-pgrdf",
            "local-aa11-pgrdf-claude",
            "local-aa11-pgrdf_",
            "local-aa11-pgrdf_a_b",
            "local-aa11-pgrdf_a.b",
            &format!("local-aa11-pgrdf_{}", "x".repeat(81)),
        ] {
            assert_eq!(
                refused(with(ok(), "sub", json!(sub))),
                VerifyError::BadHolder,
                "{sub}"
            );
        }
        assert_eq!(
            refused(with(ok(), "sub", json!("0b6c-uuid"))),
            VerifyError::BadHolder
        );
        // a bot may not pass as the person, nor the person as a bot
        assert_eq!(
            refused(with(ok(), "sub", json!("local-aa11"))),
            VerifyError::BadHolder
        );
        assert_eq!(
            refused(with(ok(), "kind", json!("human"))),
            VerifyError::BadHolder
        );
        assert_eq!(
            refused(with(ok(), "kind", json!("admin"))),
            VerifyError::BadHolder
        );
        // no workspace, or one that is not a kernel name
        assert_eq!(
            refused(with(ok(), "workspace", json!(null))),
            VerifyError::BadHolder
        );
        assert_eq!(
            refused(with(ok(), "workspace", json!("a.>"))),
            VerifyError::BadHolder
        );
        assert_eq!(
            refused(with(ok(), "sub", json!("local-aa11-a.b"))),
            VerifyError::BadHolder
        );
        // another door, too long a life, expired, from the future
        assert_eq!(
            refused(with(ok(), "aud", json!("127.0.0.1:9999"))),
            VerifyError::WrongAudience
        );
        assert_eq!(
            refused(with(ok(), "exp", json!(99_999))),
            VerifyError::TooLong
        );
        assert_eq!(
            refused(with(ok(), "exp", json!(8_000))),
            VerifyError::Expired(1_000)
        );
        assert_eq!(
            refused(with(ok(), "exp", json!(null))),
            VerifyError::NoExpiry
        );
        assert_eq!(
            refused(with(ok(), "iat", json!(9_100))),
            VerifyError::NotYetValid(100)
        );
        // the two signers cannot stand in for each other
        assert_eq!(
            cfg.verify(&mint_kid(&realm, "k1", &ok()), 9_000),
            Err(VerifyError::UnknownKey)
        );
        let as_realm = with(realm_claims("alice", "web"), "sub", json!("local-aa11"));
        assert_eq!(
            cfg.verify(&mint_kid(&realm, "k1", &as_realm), 9_000),
            Err(VerifyError::BadHolder)
        );
    }

    #[test]
    fn a_key_file_is_read_at_every_login_that_needs_it() {
        let dir = std::env::temp_dir().join(format!("pgck-keys-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("local-jwks.json");
        let (fixed, filed) = (key(2), key(3));
        let cfg = AuthConfig::local(&jwks_doc(vec![jwk(&fixed, "aa11")]), DOOR)
            .unwrap()
            .and(AuthConfig::local_file(path.clone(), DOOR).unwrap());
        let login = |k, kid| {
            cfg.verify(&mint_kid(k, kid, &local_bot(kid)), 9_000)
                .is_ok()
        };
        assert!(login(&fixed, "aa11"), "no file yet, and none is needed");
        assert!(!login(&filed, "cc33"), "a key nobody gave to the door");
        std::fs::write(&path, jwks_doc(vec![jwk(&filed, "cc33")])).unwrap();
        assert!(login(&filed, "cc33"), "it works at the next login");
        assert!(login(&fixed, "aa11"), "the other key still works");
        // the file cannot stand in for a key the door was given
        std::fs::write(&path, jwks_doc(vec![jwk(&filed, "aa11")])).unwrap();
        assert!(!login(&filed, "aa11"));
        assert!(!login(&filed, "cc33"), "taken out, it stops working");
        // a private key in it, not JSON, not a file
        let mut private = jwk(&filed, "cc33");
        private["d"] = serde_json::json!("secret");
        std::fs::write(&path, jwks_doc(vec![private])).unwrap();
        assert!(!login(&filed, "cc33"));
        std::fs::write(&path, "{").unwrap();
        assert!(!login(&filed, "cc33"));
        assert_eq!(
            Jwks::from_file(&dir).err().as_deref(),
            Some("it is not a file")
        );
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_key_id_with_a_dash_cannot_pass_as_another_person() {
        let local = key(2);
        for kid in ["aa11-pgrdf", "AA11", "a_b"] {
            let cfg = AuthConfig::local(&jwks_doc(vec![jwk(&local, kid)]), DOOR).unwrap();
            assert_eq!(
                cfg.verify(&mint_kid(&local, kid, &local_bot(kid)), 9_000),
                Err(VerifyError::BadHolder),
                "{kid}"
            );
        }
    }

    #[test]
    fn a_door_without_a_local_key_refuses_local_tokens() {
        let (realm, local) = (key(1), key(2));
        let cfg = AuthConfig::from_parts(&jwks_doc(vec![jwk(&realm, "k1")]), ISS, AUD).unwrap();
        assert_eq!(
            cfg.verify(&mint_kid(&local, "aa11", &local_bot("aa11")), 9_000),
            Err(VerifyError::WrongIssuer)
        );
    }

    #[test]
    fn kernel_names_are_one_lowercase_segment() {
        for ok in ["pgck", "my-app", "a1"] {
            assert!(is_kernel_name(ok), "{ok}");
        }
        for bad in ["", "pgCK", "a.b", "a--b", "-a", "a-", "a b", "a>"] {
            assert!(!is_kernel_name(bad), "{bad}");
        }
    }
}
