// Enroll or unlock the AP cell in a named VM. Credentials travel only on
// the profile's local Unix socket. The guest stores the encrypted record.
import { createCipheriv, createHmac, randomBytes, X509Certificate } from 'node:crypto';
import { constants, closeSync, fstatSync, lstatSync, openSync, readFileSync, writeFileSync } from 'node:fs';
import { resolve4 } from 'node:dns/promises';
import { createConnection, isIPv4 } from 'node:net';
import { dirname } from 'node:path';

const args = process.argv.slice(2);
const [socket, ...profile] = args;
const publicName = 'ap.garden.playbit.app';
// The short form uses public DNS and a CA root that survives leaf renewal.
// The explicit form also serves local relays with an independent TLS name.
const [host, portPair, name, cert, keyPath, account, seedFile, email] =
  [2, 4, 5].includes(args.length)
    ? [publicName, '4433', publicName, new URL('./amazon-root-ca-3.pem', import.meta.url), ...profile]
    : profile;
const [portText, blobPort] = (portPair ?? '').split(',');
const portNumber = s => /^[0-9]+$/.test(s) && +s > 0 && +s <= 65535;
if ((portPair ?? '').split(',').length > 2 || (blobPort !== undefined && !portNumber(blobPort)) ||
    ![2, 4, 5, 6, 8, 9].includes(args.length) ||
    !/^[a-z0-9.-]{1,253}$/.test(name ?? '') ||
    !portNumber(portText)) {
  throw Error('usage: node profile.mjs SOCKET [HOST RELAY-PORT[,PUBLIC-BLOB-PORT] TLS-NAME CA-PEM] HOST-UNLOCK-FILE [ACCOUNT-HEX SEED-FILE [EMAIL]]');
}
if (!socket.endsWith('.account')) {
  throw Error('expected the named Garden account socket (<name>.account)');
}
const directory = lstatSync(dirname(socket));
if (!directory.isDirectory() || directory.uid !== process.getuid() || (directory.mode & 0o022)) {
  throw Error('expected a socket directory writable only by its owner');
}
const endpoint = lstatSync(socket);
if (!endpoint.isSocket() || endpoint.uid !== process.getuid()) {
  throw Error('expected your local Garden profile socket');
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
const provider = Buffer.alloc(blobPort ? 2 : 0);
if (blobPort) provider.writeUInt16BE(+blobPort);
const selector = email === undefined ? undefined : Buffer.from(email.replace(/[A-Z]/g, c => c.toLowerCase()));
if (selector && (selector.length > 254 || !email.includes('@') || /[\s\p{Cc}]/u.test(email))) {
    throw Error('invalid email');
}
const length = provider.length + 12 + name.length + ca.length + 32 + (account ? 80 : 0) + (selector ? 1 + selector.length : 0);
if (length > 3980) throw Error('profile exceeds the guest limit');
let identity;
if (account) {
  if (!/^[0-9a-f]{32}$/.test(account)) throw Error('expected a 16-byte account ID in hex');
  const seed = readPrivate(seedFile).toString().trim();
  if (!/^[0-9a-f]{32}$/.test(seed)) throw Error('expected a 16-byte Playbit account seed in hex');
  identity = Buffer.from(account + seed, 'hex');
  if (selector) identity = Buffer.concat([identity, Buffer.from([0]), selector]);
  try {
    writeFileSync(keyPath, randomBytes(32), {flag: 'wx', mode: 0o600});
  } catch (e) {
    if (e.code !== 'EEXIST') throw e;
  }
}
const key = readPrivate(keyPath);
if (key.length !== 32) throw Error('expected a 32-byte profile unlock key');
let sealed = Buffer.alloc(0);
if (identity) {
  // Each random salt derives a new encryption key for this one record.
  const salt = randomBytes(32);
  const nonce = Buffer.alloc(12);
  nonce[11] = 1;
  const secret = createHmac('sha256', key).update(salt).digest();
  const cipher = createCipheriv('aes-256-gcm', secret, nonce);
  cipher.setAAD(Buffer.from('garden.ap.profile.v1'));
  sealed = Buffer.concat([salt, cipher.update(identity), cipher.final(), cipher.getAuthTag()]);
}

const header = Buffer.alloc(12);
header.writeUInt16BE(length - 2);
header[2] = blobPort ? 3 : 1;
Buffer.from(ip.split('.').map(Number)).copy(header, 3);
header.writeUInt16BE(+portText, 7);
header[9] = name.length;
header.writeUInt16BE(ca.length, 10);
const port = createConnection(socket);
port.setTimeout(10000, () => port.destroy(Error('profile socket timed out')));
port.once('error', e => { console.error(e.message); process.exitCode = 1; });
port.once('connect', () => port.end(Buffer.concat([header, Buffer.from(name), ca, key, sealed, provider])));
