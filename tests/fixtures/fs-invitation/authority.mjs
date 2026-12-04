// Isolated issuer for the two-device test. Only the disposable delivery image
// trusts this key. The release service has its own authenticated acceptance tests.
import assert from 'node:assert/strict';
import {createHash, createPrivateKey, createPublicKey, generateKeyPairSync, hkdfSync, sign, verify} from 'node:crypto';
import {readFileSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';

const [action, directory] = process.argv.slice(2);
const read = name => readFileSync(join(directory, name));
const write = (name, bytes) => writeFileSync(join(directory, name), bytes, {flag:'wx', mode:0o600});
const publicBytes = key => Buffer.from(createPublicKey(key).export({format:'jwk'}).x, 'base64url');
const sha = bytes => createHash('sha256').update(bytes).digest();
const proof = (purpose, account, payload) =>
    sha(Buffer.concat([Buffer.from('garden.fs.account.v1\0'), Buffer.of(purpose), account, sha(payload)]));
function account(name) {
    const id = Buffer.from(read(name + '.id').toString(), 'hex');
    const seed = Buffer.from(read(name + '.seed').toString(), 'hex');
    assert.equal(id.length, 16);
    const secret = seed.length === 68 ? seed.subarray(20, 36) : seed;
    assert.equal(secret.length, 16);
    const raw = hkdfSync('sha256', secret, 'app.playbit.account-key.v1', 'app.playbit.account.signing.v1', 32);
    const key = createPrivateKey({format:'der', type:'pkcs8',
        key:Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), Buffer.from(raw)])});
    return {id, key};
}
if (action === 'create') {
    const {privateKey} = generateKeyPairSync('ed25519');
    write('issuer.pem', privateKey.export({format:'pem', type:'pkcs8'}));
    write('issuer.hex', publicBytes(privateKey).toString('hex'));
} else if (action === 'accept') {
    const owner = account('alice'), recipient = account('bob');
    const packet = read('packet');
    assert.equal(packet.length, 2256);
    const bootstrap = packet.subarray(0, 2088), offer = packet.subarray(2088);
    assert.equal(bootstrap.subarray(0, 8).toString(), 'GRDNINV1');
    assert.equal(offer.subarray(0, 8).toString(), 'GRDNOFR1');
    assert(bootstrap.subarray(24, 40).equals(owner.id) && offer.subarray(8, 24).equals(owner.id));
    assert(offer.subarray(24, 40).equals(recipient.id) && offer.subarray(40, 72).equals(sha(bootstrap)));
    assert(verify(null, proof(1, owner.id, bootstrap.subarray(0, 2024)), owner.key, bootstrap.subarray(2024)));
    assert(verify(null, proof(4, owner.id, offer.subarray(0, 104)), owner.key, offer.subarray(104)));
    const consent = proof(5, recipient.id, offer);
    const acceptance = sign(null, consent, recipient.key);
    assert(verify(null, consent, recipient.key, acceptance));
    const receipt = Buffer.concat([Buffer.from('GRDNCNS1'), sha(offer), publicBytes(owner.key), publicBytes(recipient.key)]);
    write('receipt', Buffer.concat([receipt, sign(null, receipt, read('issuer.pem'))]));
} else {
    throw Error('Expected create or accept');
}
