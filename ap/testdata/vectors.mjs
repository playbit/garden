// Independent Node implementation of the public AP v1 examples.
// Run from ap: node testdata/vectors.mjs > testdata/v1.json
import { createHash, createPrivateKey, createPublicKey, hkdfSync, sign, createCipheriv } from "node:crypto";
const hex = bytes => Buffer.from(bytes).toString("hex");
const buf = (...parts) => Buffer.concat(parts.map(p => Buffer.from(p)));
const bytes = (n, first) => Buffer.from(Array.from({length:n}, (_,i) => first+i));
const key = (seed,salt,info) => Buffer.from(hkdfSync("sha256",seed,salt,info,32));
const frame = (op,...parts) => {
  const body = buf([op],...parts), length = Buffer.alloc(4);
  length.writeUInt32BE(body.length);
  return hex(buf(length,body));
};
const a=bytes(16,16), b=bytes(16,32), alice=bytes(16,64), bob=bytes(16,80);
const seed=bytes(16,0), nonce=bytes(32,96), root=bytes(32,128);
function accountKey(seed) {
  const raw=key(seed,"app.playbit.account-key.v1","app.playbit.account.signing.v1");
  return createPrivateKey({key:buf(Buffer.from("302e020100300506032b657004220420","hex"),raw),type:"pkcs8",format:"der"});
}
const publicKey = seed => hex(createPublicKey(accountKey(seed)).export({type:"spki",format:"der"}).subarray(-32));
const login=buf("garden.ap.login.v1\0localhost\0",a,nonce);
const topic=createHash("sha256").update(buf("garden.ap.source.topic.v1\0",root)).digest();
const msgKey=key(root,"garden.ap.source.key.v1",alice);
function message(destination,n,plain) {
  const seq=Buffer.alloc(8); seq.writeBigUInt64BE(BigInt(n));
  const ad=buf("garden.ap.envelope.v1\0",topic,alice,destination,seq);
  const cipher=createCipheriv("aes-256-gcm",msgKey,buf(Buffer.alloc(4),seq));
  cipher.setAAD(ad);
  const sealed=buf(cipher.update(plain),cipher.final(),cipher.getAuthTag());
  return {plaintext:plain,ad:hex(ad),send:frame(0x20,destination,seq,sealed),
    delivery:frame(0x21,alice,destination,seq,sealed),accepted:frame(0x22,seq)};
}
console.log(JSON.stringify({account:hex(a),other_account:hex(b),seed:hex(seed),other_seed:hex(bytes(16,32)),public_key:publicKey(seed),
  other_public_key:publicKey(bytes(16,32)),root:hex(root),topic:hex(topic),message_key:hex(msgKey),
  sender:hex(alice),recipient:hex(bob),login:hex(login),
  identify:frame(1,a),challenge:frame(2,nonce),proof:frame(3,sign(null,login,accountKey(seed))),
  welcome:frame(4,alice),join:frame(0x10,topic),snapshot:frame(0x11,bob,b),
  present:frame(0x12,alice,a),gone:frame(0x13,alice),leave:frame(0x14),left:frame(0x15),
  broadcast:message(Buffer.alloc(16),1,"any holder?"),direct:message(bob,2,"sample pack")},null,2));
