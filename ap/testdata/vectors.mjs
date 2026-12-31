// Independent Node implementation of the public AP v3 examples.
// Run from ap: node testdata/vectors.mjs > testdata/v3.json
import { createHash, createHmac, createPrivateKey, createPublicKey, hkdfSync, sign, createCipheriv } from "node:crypto";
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
const features=Buffer.alloc(4);
const email="alice@example.invalid", token=bytes(32,160);
const login=buf("garden.ap.email.v2\0localhost\0",email,[0],nonce);
const topic=createHash("sha256").update(buf("garden.ap.source.topic.v1\0",root)).digest();
const msgKey=key(root,"garden.ap.source.key.v2",alice);
function message(destination,n,plain,room=topic,encryptionKey=msgKey) {
  const seq=Buffer.alloc(8); seq.writeBigUInt64BE(BigInt(n));
  const size=Buffer.alloc(4); size.writeUInt32BE(Buffer.byteLength(plain));
  const ad=buf("garden.ap.envelope.v2\0",room,alice,destination,seq,size);
  const cipher=createCipheriv("aes-256-gcm",encryptionKey,buf(Buffer.alloc(4),seq));
  cipher.setAAD(ad);
  const sealed=buf(cipher.update(plain),cipher.final(),cipher.getAuthTag());
  return {plaintext:Buffer.isBuffer(plain) ? hex(plain) : plain,ad:hex(ad),send:frame(0x20,room,destination,seq,sealed),
    message:frame(0x21,room,alice,destination,seq,sealed),accepted:frame(0x22,seq)};
}
// Digest a large binary example so the committed vector stays small.
const size = 2*1024*1024+17;
const largePlain = Buffer.alloc(size);
for (let i=0; i<size; i++) largePlain[i]=i%251;
const largeSend = Buffer.from(message(bob,1,largePlain).send,"hex");
const digest = data => createHash("sha256").update(data).digest("hex");
const logicalID=createHash("sha256").update(buf("garden.store.v1\0",a,"vault.account.v1")).digest().subarray(0,16);
const transport=createHmac("sha256",seed).update(buf("garden.store.transport.v1\0",logicalID)).digest();
const storeTopic=createHash("sha256").update(buf("garden.store.topic.v1\0",transport)).digest();
const storeKey=key(transport,"garden.store.envelope.v1",alice);
const service=Buffer.from([0,0,0,1]); // the feature bit for named services
const bye=Buffer.from("0800000006000000","hex");
console.log(JSON.stringify({account:hex(a),other_account:hex(b),seed:hex(seed),other_seed:hex(bytes(16,32)),public_key:publicKey(seed),
  other_public_key:publicKey(bytes(16,32)),root:hex(root),topic:hex(topic),message_key:hex(msgKey),
  sender:hex(alice),recipient:hex(bob),login:hex(login),
  signIn:frame(1,features,email),challenge:frame(2,nonce),proof:frame(3,sign(null,login,accountKey(seed))),
  signedIn:frame(4,features,a,token,email),resume:frame(5,features,token),resumed:frame(6,features),incompatible:frame(9,[0,0,0,1]),denied:frame(7),token:frame(8,token),join:frame(0x10,topic),joined:frame(0x11,topic,alice,bob,b,[1]),
  present:frame(0x12,topic,alice,a,[1]),absent:frame(0x12,topic,alice,a,[0]),leave:frame(0x14,topic),left:frame(0x15,topic),
  store:{logicalID:hex(logicalID),transportSecret:hex(transport),topic:hex(storeTopic),
    messageKey:hex(storeKey),direct:message(bob,2,bye,storeTopic,storeKey)},
  service:{signIn:frame(1,service,email),signedIn:frame(4,service,a,token,email),resume:frame(5,service,token),resumed:frame(6,service),
    open:frame(0x40,"playbit.host/1"),opened:frame(0x41),unavailable:frame(0x42),denied:frame(0x43),busy:frame(0x44),
    provider:hex(buf([1],a))},
  large:{size,send_sha256:digest(largeSend),plaintext_sha256:digest(largePlain)},
  emptyJoined:frame(0x11,topic,alice),unavailable:frame(0x23,[0,0,0,0,0,0,0,3]),
  broadcast:message(Buffer.alloc(16),1,"any holder?"),direct:message(bob,2,"sample pack")},null,2));
