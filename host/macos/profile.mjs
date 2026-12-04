// Unlock a named VM and optionally provision its AP through the agent.
// The device secret and account key travel on the vault's local socket
// directly to the vault cell (docs/vault.md).
import { randomBytes, X509Certificate } from 'node:crypto';
import { constants, closeSync, fstatSync, lstatSync, openSync, readFileSync, writeFileSync } from 'node:fs';
import { createConnection, isIPv4 } from 'node:net';
import { dirname } from 'node:path';
import { readBase } from '../web/blob.js';

// AGENT_AP_SETUP is one message to the development AP. The gateway
// acknowledges the send with DONE. EXITED records may arrive first.
const AP_SETUP = 33, DONE = 107, ERROR = 108;
async function setup(path, body) {
  const client = createConnection(path);
  client.setTimeout(10000, () => client.destroy(Error('AP setup timed out')));
  const header = Buffer.alloc(8);
  header.writeUInt32LE(AP_SETUP);
  header.writeUInt32LE(body.length, 4);
  client.write(Buffer.concat([header, body]));
  let bytes = Buffer.alloc(0);
  try {
    for await (const chunk of client) {
      bytes = Buffer.concat([bytes, chunk]);
      while (bytes.length >= 8) {
        const type = bytes.readUInt32LE();
        const size = bytes.readUInt32LE(4);
        if (size > 1048576) throw Error('invalid agent response');
        if (bytes.length < 8 + size) break;
        if (type === DONE && size === 16 && bytes.readUInt32LE(8) === AP_SETUP) {
          const result = bytes.readBigInt64LE(16);
          if (result < 0n) throw Error(`AP setup refused (${result})`);
          return;
        }
        if (type === ERROR) throw Error('agent refused AP setup');
        bytes = bytes.subarray(8 + size);
      }
    }
    throw Error('agent closed before acknowledging AP setup');
  } finally {
    client.destroy();
  }
}

const args = process.argv.slice(2);
if (args.length === 2 && args[0] === '--record') {
  await setup(args[1], readFileSync(0));
  process.exit(0);
}
const [socket, ...profile] = args;
const custom = args.length === 6 || args.length === 9;
const [host, portText, name, cert, secretPath, account, seedFile, email] =
  custom ? profile : [null, null, null, null, ...profile];
const portNumber = s => /^[0-9]+$/.test(s) && +s > 0 && +s <= 65535;
if (![2, 5, 6, 9].includes(args.length) ||
    (custom && (!/^[a-z0-9.-]{1,253}$/.test(name) || !portNumber(portText) || (!isIPv4(host) && host !== name)))) {
  throw Error('usage: node profile.mjs VAULT.vault DEVICE-SECRET-FILE or profile.mjs AGENT.sock [IPv4-OR-TLS-NAME PORT TLS-NAME CA-FILE] DEVICE-SECRET-FILE [ACCOUNT-HEX SEED-FILE EMAIL]');
}
const vaultOnly = args.length === 2 && socket.endsWith('.vault');
if (!vaultOnly && !socket.endsWith('.sock')) throw Error('expected the named Garden agent socket (<name>.sock)');
const vaultSocket = vaultOnly ? socket : socket.slice(0, -'.sock'.length) + '.vault';
const directory = lstatSync(dirname(socket));
if (!directory.isDirectory() || directory.uid !== process.getuid() || (directory.mode & 0o022)) {
  throw Error('expected a socket directory writable only by its owner');
}
for (const path of vaultOnly ? [vaultSocket] : [socket, vaultSocket]) {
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

const ca = custom ? new X509Certificate(readFileSync(cert)).raw : Buffer.alloc(0);
let provider = Buffer.alloc(0);
if (custom) {
  const uploadIdPort = process.env.GARDEN_UPLOAD_ID_PORT ??
    (name === 'ap.playbit.garden' && +portText === 443 ? '4434' : portText);
  if (!portNumber(uploadIdPort)) throw Error('expected GARDEN_UPLOAD_ID_PORT in 1..65535');
  const base = process.env.GARDEN_BLOB_READ_BASE;
  const readCAFile = process.env.GARDEN_BLOB_CA;
  if (readCAFile && !base) throw Error('GARDEN_BLOB_CA requires GARDEN_BLOB_READ_BASE');
  const origin = base ? readBase(base) : '';
  const readCA = readCAFile ? new X509Certificate(readFileSync(readCAFile)).raw : Buffer.alloc(0);
  provider = Buffer.alloc(readCA.length + origin.length + 6);
  readCA.copy(provider);
  provider.writeUInt16BE(readCA.length, readCA.length);
  provider.write(origin, readCA.length + 2, 'ascii');
  provider.writeUInt16BE(origin.length, provider.length - 4);
  provider.writeUInt16BE(+uploadIdPort, provider.length - 2);
}
let enrollment = Buffer.alloc(0);
let accountKey;
if (account) {
  const selector = Buffer.from(email.replace(/[A-Z]/g, c => c.toLowerCase()));
  if (selector.length > 254 || !email.includes('@') || /[\s\p{Cc}]/u.test(email)) throw Error('invalid email');
  if (!/^[0-9a-f]{32}$/.test(account)) throw Error('expected a 16-byte account ID in hex');
  const seed = readPrivate(seedFile).toString().trim();
  if (!/^[0-9a-f]{32}$/.test(seed)) throw Error('expected a 16-byte Playbit account seed in hex');
  accountKey = Buffer.from(seed, 'hex');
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
const length = provider.length + 10 + (name?.length ?? 0) + ca.length + enrollment.length;
if (length > 3978) throw Error('profile exceeds the guest limit');

// Verify the route to this AP before committing an enrollment key to a vault slot.
if (accountKey) await setup(socket, Buffer.alloc(0));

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
vault.destroy();
if (opened === LOCKED) {
  console.error('this device secret does not open the vault');
  process.exitCode = 2;
  enrollment = Buffer.alloc(0);
}

if (custom) {
  const header = Buffer.alloc(10);
  header[0] = 6;
  if (isIPv4(host)) Buffer.from(host.split('.').map(Number)).copy(header, 1);
  header.writeUInt16BE(+portText, 5);
  header[7] = name.length;
  header.writeUInt16BE(ca.length, 8);
  await setup(socket, Buffer.concat([header, Buffer.from(name), ca, enrollment, provider]));
} else if (!vaultOnly) {
  await setup(socket, Buffer.concat([Buffer.from([0]), enrollment]));
}
