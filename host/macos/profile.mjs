// Unlock the vault of a named VM and tell its AP cell where the relay is,
// and optionally enroll an account. The device secret and the account key
// travel only on the vault's local Unix socket, to the vault's cell. The
// profile socket carries no key (docs/vault.md).
import { randomBytes, X509Certificate } from 'node:crypto';
import { constants, closeSync, fstatSync, lstatSync, openSync, readFileSync, writeFileSync } from 'node:fs';
import { resolve4 } from 'node:dns/promises';
import { createConnection, isIPv4 } from 'node:net';
import { dirname } from 'node:path';

const args = process.argv.slice(2);
const [socket, ...profile] = args;
const publicName = 'ap.playbit.garden';
// The short form uses public DNS and a CA root that survives leaf renewal.
// The explicit form also serves local relays with an independent TLS name.
const [host, portPair, name, cert, secretPath, account, seedFile, email] =
  [2, 5].includes(args.length)
    ? [publicName, '443,4434', publicName, new URL('./amazon-root-ca-3.pem', import.meta.url), ...profile]
    : profile;
const [portText, blobPort] = (portPair ?? '').split(',');
const portNumber = s => /^[0-9]+$/.test(s) && +s > 0 && +s <= 65535;
if ((portPair ?? '').split(',').length > 2 || (blobPort !== undefined && !portNumber(blobPort)) ||
    ![2, 5, 6, 9].includes(args.length) ||
    !/^[a-z0-9.-]{1,253}$/.test(name ?? '') ||
    !portNumber(portText)) {
  throw Error('usage: node profile.mjs SOCKET [HOST RELAY-PORT[,PUBLIC-BLOB-PORT] TLS-NAME CA-PEM] DEVICE-SECRET-FILE [ACCOUNT-HEX SEED-FILE EMAIL]');
}
if (!socket.endsWith('.account')) {
  throw Error('expected the named Garden account socket (<name>.account)');
}
const vaultSocket = socket.slice(0, -'.account'.length) + '.vault';
const directory = lstatSync(dirname(socket));
if (!directory.isDirectory() || directory.uid !== process.getuid() || (directory.mode & 0o022)) {
  throw Error('expected a socket directory writable only by its owner');
}
for (const path of [socket, vaultSocket]) {
  const endpoint = lstatSync(path);
  if (!endpoint.isSocket() || endpoint.uid !== process.getuid()) {
    throw Error(`expected your local Garden socket at ${path}`);
  }
}
function readPrivate(path) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const st = fstatSync(fd);
    if (!st.isFile() || st.uid !== process.getuid() || (st.mode & 0o077) || st.size > 256) {
      throw Error('expected an owner-only regular credential file');
    }
    return readFileSync(fd);
  } finally {
    closeSync(fd);
  }
}

const ip = isIPv4(host) ? host : (await resolve4(host))[0];
if (!isIPv4(ip)) throw Error('profile endpoint has no IPv4 address');
const ca = new X509Certificate(readFileSync(cert)).raw;
const readCAFile = process.env.GARDEN_BLOB_CA;
if (readCAFile && !blobPort) throw Error('GARDEN_BLOB_CA requires a public blob port');
const readCA = readCAFile ? new X509Certificate(readFileSync(readCAFile)).raw : undefined;
const provider = Buffer.alloc(readCA ? readCA.length + 4 : blobPort ? 2 : 0);
if (readCA) {
    readCA.copy(provider);
    provider.writeUInt16BE(readCA.length, readCA.length);
}
if (blobPort) provider.writeUInt16BE(+blobPort, provider.length - 2);
let enrollment = Buffer.alloc(0);
let accountKey;
if (account) {
  const selector = Buffer.from(email.replace(/[A-Z]/g, c => c.toLowerCase()));
  if (selector.length > 254 || !email.includes('@') || /[\s\p{Cc}]/u.test(email)) throw Error('invalid email');
  if (!/^[0-9a-f]{32}$/.test(account)) throw Error('expected a 16-byte account ID in hex');
  const seed = readPrivate(seedFile).toString().trim();
  if (!/^(?:[0-9a-f]{32}|47414331[0-9a-f]{128})$/.test(seed)) {
    throw Error('expected a 16-byte account seed or a recovered dual credential in hex');
  }
  accountKey = Buffer.from(seed, 'hex');
  if (accountKey.length === 68 && accountKey.subarray(4, 20).toString('hex') !== account) {
    throw Error('credential belongs to a different account');
  }
  // The key slot is filled in once the vault has taken the deposit.
  enrollment = Buffer.concat([Buffer.from([0]), Buffer.from(account, 'hex'), selector]);
  try {
    writeFileSync(secretPath, randomBytes(32), {flag: 'wx', mode: 0o600});
  } catch (e) {
    if (e.code !== 'EEXIST') throw e;
  }
}
const secret = readPrivate(secretPath);
if (secret.length !== 32) throw Error('expected a 32-byte device secret');
const length = provider.length + 12 + name.length + ca.length + enrollment.length;
if (length > 3980) throw Error('profile exceeds the guest limit');

// The vault answers each record with 0, 6, the kind, a status and the
// record's tag. An answer with another tag is one an earlier run left.
const OK = 0, LOCKED = 2, EXISTS = 3;
const vault = createConnection(vaultSocket);
vault.setTimeout(10000, () => vault.destroy(Error('the vault did not answer: is vault= on the line?')));
await new Promise((resolve, reject) => { vault.once('connect', resolve); vault.once('error', reject); });
let pending = Buffer.alloc(0);
let waiting;
vault.on('data', chunk => { pending = Buffer.concat([pending, chunk]); waiting?.(); });
vault.once('error', e => waiting?.(e));
async function ask(kind, body) {
  const tag = randomBytes(4);
  const head = Buffer.alloc(3);
  head.writeUInt16BE(5 + body.length);
  head[2] = kind;
  vault.write(Buffer.concat([head, tag, body]));
  for (;;) {
    while (pending.length >= 8) {
      const answer = pending.subarray(0, 8);
      pending = pending.subarray(8);
      if (answer[0] === 0 && answer[1] === 6 && answer[2] === kind && answer.subarray(4).equals(tag)) return answer[3];
    }
    await new Promise((resolve, reject) => { waiting = e => e ? reject(e) : resolve(); });
  }
}

const opened = await ask(1, secret);
if (opened !== OK && opened !== LOCKED) throw Error(`the vault refused the device secret (status ${opened})`);
if (opened === OK && accountKey) {
  // Two names can hold an account key. An earlier credential holds one.
  let slot = 0;
  for (const candidate of [1, 2]) {
    const keyName = Buffer.from(`account-key.${candidate}`);
    const stored = await ask(2, Buffer.concat([Buffer.from([keyName.length]), keyName, accountKey]));
    if (stored === OK) { slot = candidate; break; }
    if (stored !== EXISTS) throw Error(`the vault refused the account key (status ${stored})`);
  }
  if (!slot) throw Error('both account key slots are in use: restart the instance and run this once without an account, which clears an abandoned attempt');
  enrollment[0] = slot;
}
// Closed whole, as the profile socket is below.
vault.destroy();
if (opened === LOCKED) {
  // The AP cell hears where the relay is. Its profile is locked, or open
  // under the secret that did open the vault.
  console.error('this device secret does not open the vault');
  process.exitCode = 2;
  enrollment = Buffer.alloc(0);
}

const header = Buffer.alloc(12);
header.writeUInt16BE(provider.length + 10 + name.length + ca.length + enrollment.length);
header[2] = readCA ? 4 : blobPort ? 3 : 1;
Buffer.from(ip.split('.').map(Number)).copy(header, 3);
header.writeUInt16BE(+portText, 7);
header[9] = name.length;
header.writeUInt16BE(ca.length, 10);
// The record is the kernel's once the write returns, and the runner reads it
// from there. Close then. A half-close that waits for the runner to close in
// turn hung about one run in a hundred, when the runner saw the bytes and
// never the half-close, until this side's timer ended it ten seconds later.
const port = createConnection(socket);
port.setTimeout(10000, () => port.destroy(Error('profile socket timed out')));
port.once('error', e => { console.error(e.message); process.exitCode = 1; });
port.once('connect', () => port.write(Buffer.concat([header, Buffer.from(name), ca, enrollment, provider]), () => port.destroy()));
