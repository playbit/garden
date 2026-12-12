// The Go fixture logs opaque Send frames. Recover the two keys from the
// disposable account independently and check both sides of the reconnect.
import assert from "node:assert/strict";
import { createDecipheriv, createHash, createHmac, hkdfSync } from "node:crypto";
import { readFileSync } from "node:fs";

const lines = file => readFileSync(process.argv[2] + "/" + file, "utf8").trim().split("\n");
const bytes = s => Buffer.from(s, "hex");
const members = lines("routes").map(row => {
  const [account, , id] = row.split(" ");
  return { account, id: bytes(id), sequence: 0n };
});
const hash = data => createHash("sha256").update(data).digest();
const hmac = (key, data) => createHmac("sha256", key).update(data).digest();
const secret = hmac(bytes(lines("alice.seed")[0]), Buffer.concat([
  Buffer.from("garden.link.transport.v1\0"), bytes(lines("alice.id")[0]), hash("garden.fixture.ping.v1")
]));
const room = hash(Buffer.concat([Buffer.from("garden.link.topic.v1\0"), secret]));
const names = [];
const confirmed = new Set();
let pair, outside = 0, large = 0;
for (const line of lines("capture")) {
  const f = bytes(line);
  if (f[0] !== 32) continue;
  assert(f.subarray(1, 33).equals(room));
  const dest = f.subarray(33, 49), seq = f.subarray(49, 57);
  assert(members.some(m => m.account === "alice" && m.id.equals(dest)));
  const size = f.length - 73;
  const length = Buffer.alloc(4);
  length.writeUInt32BE(size);
  const sender = members.find(m => {
    if (m.id.equals(dest) || seq.readBigUInt64BE() <= m.sequence) return false;
    const key = hkdfSync("sha256", size === 17 ? secret : pair, "garden.link.envelope.v1", m.id, 32);
    const cipher = createDecipheriv("aes-256-gcm", key, Buffer.concat([Buffer.alloc(4), seq]));
    cipher.setAAD(Buffer.concat([Buffer.from("garden.ap.envelope.v2\0"), room, m.id, dest, seq, length]));
    cipher.setAuthTag(f.subarray(-16));
    let data;
    try { data = Buffer.concat([cipher.update(f.subarray(57, -16)), cipher.final()]); }
    catch { return false; }
    if (m.account === "bob") {
      assert.equal(size, 17);
      outside++;
    } else if (size === 17) {
      const role = data[0], nonce = data.subarray(1);
      assert(role <= 1);
      if (names[role]) assert(names[role].equals(nonce));
      names[role] = nonce;
      if (names[0] && names[1]) pair = hmac(secret, Buffer.concat([names[1], names[0]]));
    } else if (size === 1) {
      assert.equal(data.toString(), "!");
      confirmed.add(m);
    } else {
      assert(confirmed.has(m));
      if (size > 3900) large++;
    }
    return true;
  });
  assert(sender, "unknown sender, repeated sequence or incorrect tag");
  sender.sequence = seq.readBigUInt64BE();
}
assert(confirmed.size >= 4 && outside >= 2 && large >= 64);
