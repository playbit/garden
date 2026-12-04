// Independently open the fixture Send frames with Node's AES-GCM. The AP
// capture contains destinations; the fixture transcript specifies the senders.
import { createDecipheriv, hkdfSync } from "node:crypto";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
const [path, outsider, a, b, fresh] = process.argv.slice(2);
const vector = JSON.parse(readFileSync(new URL("../../ap/testdata/v3.json", import.meta.url)));
const secret = Buffer.from(vector.store.transportSecret, "hex");
const room = Buffer.from(vector.store.topic, "hex");
const frames = readFileSync(path, "utf8").trim().split("\n").map(line => Buffer.from(line, "hex"))
  .filter(f => f[0] === 32 && f.subarray(1, 33).equals(room));
const expected = [[outsider, a, 8], [a, fresh, 24]];
for (const [sender, target] of [[a, b], [b, a], [a, fresh], [fresh, a]]) {
  expected.push([sender, target, 26], [sender, target, 8193]);
}
for (const f of frames) {
  const dest = f.subarray(33, 49), seq = f.subarray(49, 57);
  const size = f.length - 73;
  const length = Buffer.alloc(4);
  length.writeUInt32BE(size);
  const index = expected.findIndex(([sender, target, n]) => {
    if (target !== dest.toString("hex") || size !== n) return false;
    const id = Buffer.from(sender, "hex");
    const key = hkdfSync("sha256", secret, "garden.store.envelope.v1", id, 32);
    const cipher = createDecipheriv("aes-256-gcm", key, Buffer.concat([Buffer.alloc(4), seq]));
    cipher.setAAD(Buffer.concat([Buffer.from("garden.ap.envelope.v2\0"), room, id, dest, seq, length]));
    cipher.setAuthTag(f.subarray(-16));
    let plain;
    try { plain = Buffer.concat([cipher.update(f.subarray(57, -16)), cipher.final()]); }
    catch { return false; }
    if (size === 26) return plain.readUInt32LE() === 26 && plain.readUInt16LE(4) === 100
      && plain.subarray(8, 24).equals(id) && plain.readUInt16LE(24) === 2;
    if (size === 24) return plain.readUInt32LE() === size && plain.readUInt16LE(4) === 101
      && plain.subarray(8).equals(Buffer.from(vector.store.logicalID, "hex"));
    return size === 8 ? plain.toString("hex") === "0800000006000000"
      : plain.readUInt32LE() === size && plain[size - 1] === 42;
  });
  assert(index >= 0, "unexpected store sender, destination, tag or plaintext");
  expected.splice(index, 1);
}
assert.equal(expected.length, 0, "missing authenticated fixture frames");
console.log("Verified independently tagged C→A and two directed A↔B exchanges. Store frames to C: 0.");
