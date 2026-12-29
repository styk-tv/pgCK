// Make the keys of one test door and write them to a folder: the three signing keys the check
// uses, the key file the door reads, and the settings of its realm. New keys on every start;
// none is used anywhere else.
//
//   node keys.mjs <folder> [more public key files (JWKS) to trust as local keys…]
import crypto from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [dir, ...trusted] = process.argv.slice(2);
for (const d of ['public', 'conf.d']) mkdirSync(join(dir, d), { recursive: true });

function signer(file) {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const { kty, crv, x } = publicKey.export({ format: 'jwk' });
  // the key id is the start of the key's RFC 7638 fingerprint
  const kid = crypto.createHash('sha256').update(JSON.stringify({ crv, kty, x })).digest('hex').slice(0, 16);
  writeFileSync(join(dir, file), JSON.stringify({ kid, ...privateKey.export({ format: 'jwk' }) }), { mode: 0o600 });
  return { kty, crv, x, kid, alg: 'EdDSA', use: 'sig' };
}

const keys = [signer('local.json'), signer('local2.json'), ...trusted.flatMap((f) => JSON.parse(readFileSync(f, 'utf8')).keys)];
writeFileSync(join(dir, 'public', 'local-jwks.json'), JSON.stringify({ keys }));
writeFileSync(join(dir, 'conf.d', 'door.conf'), `pgck.oidc_jwks = '${JSON.stringify({ keys: [signer('realm.json')] })}'
pgck.oidc_issuer = 'https://realm.test'
pgck.oidc_audience = 'pgck'
`);
console.log(`keys: ${dir} (${keys.length} local keys trusted)`);
