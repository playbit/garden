// Independent wire example. Requires Node and OpenSSL 3.5 or later.
import { createHash, createPrivateKey, createPublicKey, hkdfSync, randomBytes, sign } from "node:crypto";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const sequence = (length, first) => Buffer.from(Array.from({ length }, (_, i) => first + i));
const hash = bytes => createHash("sha256").update(bytes).digest();
const domain = "garden.ap.account-proof.v1";
const args = process.argv.slice(2);
const [directoryArg, actor, accountId] = args;
if (args.length && (args.length < 2 || args.length > 3 || !["alice", "bob"].includes(actor)
    || (args.length === 3 && !/^[0-9a-f]{32}$/.test(accountId)))) {
    throw Error("expected no arguments or DIRECTORY alice|bob [ACCOUNT_ID_HEX]");
}
let account = sequence(16, 16);
if (actor) {
    account = accountId ? Buffer.from(accountId, "hex") : randomBytes(16);
    if (account.equals(Buffer.alloc(16))) throw Error("account ID must be nonzero");
}
const seed = actor ? randomBytes(16) : sequence(16, 0);
const pqSeed = actor ? randomBytes(32) : sequence(32, 128);
const nonce = sequence(32, 96);
const derived = hkdfSync("sha256", seed, "app.playbit.account-key.v1", "app.playbit.account.signing.v1", 32);
const ed = createPrivateKey({
    key: Buffer.concat([Buffer.from("302e020100300506032b657004220420", "hex"), Buffer.from(derived)]),
    format: "der", type: "pkcs8"
});
const edPublic = createPublicKey(ed).export({ format: "der", type: "spki" }).subarray(-32);
const directory = mkdtempSync(join(tmpdir(), "garden-account-proof-"));
try {
    const key = join(directory, "fixture.pem");
    const input = join(directory, "message");
    execFileSync(process.env.OPENSSL || "openssl", ["genpkey", "-algorithm", "ML-DSA-65", "-pkeyopt", "hexseed:" + pqSeed.toString("hex"), "-out", key]);
    const pqPublic = execFileSync(process.env.OPENSSL || "openssl", ["pkey", "-in", key, "-pubout", "-outform", "DER"]).subarray(-1952);
    const verifier = Buffer.concat([Buffer.from([1]), edPublic, pqPublic]);
    if (actor) {
        // The test guest receives the recovered secrets. The AP reads only the verifier.
        const put = (suffix, bytes) => writeFileSync(join(directoryArg, actor + suffix), bytes.toString("hex"), { mode: 0o600, flag: "wx" });
        put(".id", account);
        put(".seed", Buffer.concat([Buffer.from("GAC1"), account, seed, pqSeed]));
        put(".verifier", verifier);
    } else {
        const vector = {
            account: account.toString("hex"), ed_seed: seed.toString("hex"), pq_seed: pqSeed.toString("hex"),
            nonce: nonce.toString("hex"), verifier_sha256: hash(verifier).toString("hex")
        };
        const transcript = Buffer.concat([Buffer.from("garden.ap.email.v2\0localhost\0alice@example.invalid\0"), nonce]);
        const digest = hash(Buffer.concat([Buffer.from(domain + "\0"), account, verifier, transcript]));
        writeFileSync(input, digest);
        const pq = execFileSync(process.env.OPENSSL || "openssl", ["pkeyutl", "-sign", "-rawin", "-inkey", key,
            "-pkeyopt", "context-string:" + domain, "-pkeyopt", "deterministic:1", "-in", input]);
        const proof = Buffer.concat([Buffer.from([1]), sign(null, digest, ed), pq]);
        vector.relay = { digest: digest.toString("hex"), proof_sha256: hash(proof).toString("hex") };
        console.log(JSON.stringify(vector, null, 2));
    }
} finally {
    rmSync(directory, { recursive: true, force: true });
}
