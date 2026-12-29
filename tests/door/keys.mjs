// Make every key of one test door and write them to a folder: `door.env` for compose, and
// the two signing keys the check uses. New keys on every start; none is used anywhere else.
//
//   node keys.mjs <folder> [more public key files (JWKS) to trust as local keys…]
import crypto from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [dir, ...trusted] = process.argv.slice(2);
mkdirSync(dir, { recursive: true });

// NATS account key: base32( prefix bytes + key + crc16 ), https://docs.nats.io nkeys
function nkey(prefix, key) {
  const raw = Buffer.concat([Buffer.from(prefix), key]);
  let crc = 0;
  for (const b of raw) {
    crc ^= b << 8;
    for (let i = 0; i < 8; i++) crc = (crc & 0x8000 ? (crc << 1) ^ 0x1021 : crc << 1) & 0xffff;
  }
  const bytes = Buffer.concat([raw, Buffer.from([crc & 0xff, crc >> 8])]);
  let bits = '';
  for (const b of bytes) bits += b.toString(2).padStart(8, '0');
  return bits.match(/.{1,5}/g).map((g) => 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'[parseInt(g.padEnd(5, '0'), 2)]).join('');
}

function signer(file) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const { kty, crv, x } = publicKey.export({ format: 'jwk' });
  // the key id is the start of the key's RFC 7638 fingerprint
  const kid = crypto.createHash('sha256').update(JSON.stringify({ crv, kty, x })).digest('hex').slice(0, 16);
  writeFileSync(join(dir, file), JSON.stringify({ kid, ...privateKey.export({ format: 'jwk' }) }), { mode: 0o600 });
  return { kty, crv, x, kid, alg: 'EdDSA', use: 'sig' };
}

const account = crypto.generateKeyPairSync('ed25519').privateKey.export({ format: 'jwk' });
const S = 18 << 3, A = 0;
const local = [signer('local.json'), signer('local2.json'), ...trusted.flatMap((f) => JSON.parse(readFileSync(f, 'utf8')).keys)];
if (local.some((k) => k.d)) throw new Error('a trusted key file holds a private key: hand over the public part only');

const env = {
  DOOR_ACCOUNT: nkey([A], Buffer.from(account.x, 'base64url')),
  DOOR_ACCOUNT_SEED: nkey([S | (A >> 5), (A & 31) << 3], Buffer.from(account.d, 'base64url')),
  DOOR_WORKER_PASSWORD: crypto.randomBytes(16).toString('hex'),
  DOOR_LOCAL_JWKS: JSON.stringify({ keys: local }),
  DOOR_REALM_JWKS: JSON.stringify({ keys: [signer('realm.json')] }),
};
writeFileSync(join(dir, 'door.env'), Object.entries(env).map(([k, v]) => `${k}='${v}'\n`).join(''), { mode: 0o600 });
console.log(`keys: ${dir} (${local.length} local keys trusted)`);
