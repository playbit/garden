// Open a disposable account's transport capture as an admitted instance would.
// Return one still-sealed row to the harness for a different guest to try.
import assert from "node:assert/strict";
import { createDecipheriv, createHash, createHmac, hkdfSync } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const dir = process.argv[2];
const read = file => readFileSync(join(dir, file), "utf8").trim();
const hex = s => Buffer.from(s, "hex");
const concat = (...parts) => Buffer.concat(parts.map(p => Buffer.from(p)));
const hash = data => createHash("sha256").update(data).digest();
const mac = (key, data) => createHmac("sha256", key).update(data).digest();
const seed = hex(read("alice.seed")), account = hex(read("alice.id"));
const logical = hash(concat("garden.store.v1\0", account, "vault.account.v1")).subarray(0, 16);
const transport = mac(seed, concat("garden.store.transport.v1\0", logical));
const room = hash(concat("garden.store.topic.v1\0", transport));
const peers = [...new Set(read("routes").split("\n").filter(line => line.startsWith("alice ")).map(line => line.split(" ")[2]))];
const tier = hkdfSync("sha256", seed, "garden.vault.account-tier.v1", concat("garden.vault.rows.v1\0", account), 32);
const compartment = mac(tier, "garden.vault.program.v1\0tier-test-client");
const owner = mac(compartment, "garden.vault.owner.v1\0").subarray(0, 16);
const expected = new Map(["marked name", "marked signing key"].map(n => [
  concat(owner, mac(compartment, concat("garden.vault.name.v1\0", n))).toString("hex"), n
]));
const received = new Set();
let witness;
function open(key, nonce, aad, bytes) {
  const d = createDecipheriv("aes-256-gcm", key, nonce);
  d.setAAD(aad);
  d.setAuthTag(bytes.subarray(-16));
  return concat(d.update(bytes.subarray(0, -16)), d.final());
}
for (const line of read("capture").split("\n")) {
  const f = hex(line);
  if (f[0] !== 32 || !f.subarray(1, 33).equals(room)) continue;
  const dest = f.subarray(33, 49), seq = f.subarray(49, 57), length = Buffer.alloc(4);
  length.writeUInt32BE(f.length - 73);
  let frame;
  for (const sender of peers.map(hex)) {
    if (sender.equals(dest)) continue;
    const key = hkdfSync("sha256", transport, "garden.store.envelope.v1", sender, 32);
    try {
      frame = open(key, concat(Buffer.alloc(4), seq), concat("garden.ap.envelope.v2\0", room, sender, dest, seq, length), f.subarray(57));
      break;
    } catch { /* Another sender's key. */ }
  }
  assert(frame && frame.readUInt32LE() === frame.length, "unverified store frame");
  for (const sentinel of ["marked name", "marked signing key", "synced plaintext sentinel", "local name", "local plaintext sentinel", Buffer.from(Array.from({length:32}, (_, i) => i + 1))]) {
    assert(!frame.includes(sentinel));
  }
  if (![4, 5].includes(frame.readUInt16LE(4)) || frame[8] !== 0) continue;
  let pos = 12;
  for (let i = 0; i < frame.readUInt16LE(10); i++) {
    const kn = frame.readUInt16LE(pos), en = frame.readUInt32LE(pos + 2);
    const index = frame.subarray(pos + 6, pos + 6 + kn);
    const row = frame.subarray(pos + 6 + kn + 41, pos + 6 + kn + en);
    const name = expected.get(index.toString("hex"));
    assert(name && kn === 48 && en >= 91);
    const key = mac(compartment, concat("garden.vault.item.v1\0", row.subarray(2, 34)));
    const aad = concat("garden.vault.item.v1\0", index.subarray(16), row.subarray(0, 2));
    const value = open(key, hex("000000000000000000000001"), aad, row.subarray(34));
    if (name === "marked name") {
      assert.equal(value.toString(), "synced plaintext sentinel");
      witness = concat(index, row);
    } else assert(value.equals(Buffer.from(Array.from({length:32}, (_, i) => i + 1))));
    received.add(name);
    pos += 6 + kn + en;
  }
  assert.equal(pos, frame.length);
}
assert.equal(received.size, 2);
process.stdout.write(witness.toString("hex"));
