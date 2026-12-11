-- Deterministic disposable keys only. Peer receipts and the durable record
-- space are covered by fs_epoch_mount; these tests go through its signature
-- and privilege admission boundary before handing it an event.
global state sys.fs.membership.State

global entry sys.fs.membership.Enrollment = sys.fs.membership.Enrollment { role = sys.fs.membership.Reader }
global account std.vault.FsAccount
global subject std.fs.Digest
global before std.fs.Digest

fn seed role str -> std.fs.Digest = sha256 role

fn accountkeys -> std.vault.FsAccount = {
  use std.quic.sha512
  var ctx = sha512.start ()
  sha512.update ctx (seed "account")
  var expanded = sha512.finish ctx
  expanded[0] = expanded[0] & 248
  expanded[31] = expanded[31] & 63 | 64
  var result = std.vault.FsAccount { verifier = sys.vault.sign.basepoint expanded[0..32] }
  result.id[0] = 11
  result
}

fn rosters e sys.fs.membership.Enrollment -> buffer byte = {
  use sys.fs.membership
  var bytes = buffer byte
  membership.append bytes "GRDNROS1"
  membership.append bytes (encode (u32 1))
  membership.append bytes (encode (u32 0))
  membership.append bytes (encode e)
  bytes
}

fn signature name str, role std.vault.FsRole, digest std.fs.Digest -> arr 3309 byte = {
  var sig = arr 3309 byte
  assert std.mldsa.sign (seed name) (std.vault.fsdomain role) digest (seed "hedge") sig
  sig
}

fn signed record sys.fs.membership.Record, role std.vault.FsRole -> buffer byte = {
  var bytes = buffer byte
  let h = encode record
  sys.fs.membership.append bytes h
  sys.fs.membership.append bytes (signature "owner" role (sha256 h))
  bytes
}

fn found -> sys.fs.membership.Record = {
  use sys.fs.membership sys.fs std.vault sys.vault.sign
  account = accountkeys ()
  var fsid = arr 16 byte
  fsid[0] = 5
  let _, root = channel std.fs.Attach 1
  var mounted = fs.Mount { filesystem = fsid, root = root }
  fs.initialize mounted
  var ownerkey = arr 1952 byte
  assert std.mldsa.publickey (seed "owner") ownerkey
  entry = membership.Enrollment { account = account.id, role = membership.Writer, scope = 1, first = 10, last = 24 }
  assert std.mldsa.publickey (seed "writer") entry.writer && std.fs_wrap.publickey (seed "recipient") entry.recipient
  subject = membership.credential fs.filesystem account.id entry.writer entry.recipient
  entry.certificate = sign.signature (seed "account") (vault.fsproof vault.Device account.id subject)
  let nonce = seed "one use enrollment challenge"
  let challenge = membership.challenge fs.filesystem account.id entry.writer entry.recipient ownerkey nonce
  let ack = sign.signature (seed "account") (vault.fsproof vault.Possession account.id challenge)
  let proof = signature "writer" vault.WriterKey challenge
  assert membership.possession fs.filesystem account entry.writer entry.recipient ownerkey nonce ack proof
  assert !membership.possession fs.filesystem account entry.writer entry.recipient ownerkey (seed "other") ack proof
  let body = rosters entry
  assert body.len == 16 + membership.ENTRY
  let record = membership.Record { load u64 "GRDNPOL1" 0, fs.filesystem, 1, arr 32 byte, sha256 "", sha256 body, seed "first commitment" }
  before = sha256 (encode record)
  var invite = membership.invitation fs.filesystem account.id ownerkey before
  let accountsig = sign.signature (seed "account") (vault.fsproof vault.Invitation account.id (sha256 invite))
  membership.append invite accountsig
  consentfixture invite
  var wrong = account
  wrong.verifier[0] = wrong.verifier[0] ^ 1
  assert membership.pin state wrong invite == std.fs.Denied
  assert membership.pin state account invite == std.fs.Ok
  var next = membership.Policy { }
  var event = buffer byte
  assert membership.policy state (signed record vault.WriterKey) "" next event == std.fs.Denied && state.count == 0
  assert membership.policy state (signed record vault.OwnerKey) "" next event == std.fs.Ok
  assert membership.install state next == std.fs.Ok && event.len == 96
  var remote = fs.Saved { }
  assert fs.epoch_archive.receive event remote false == std.fs.Ok
  if let _ = membership.access state subject then assert false
  var anchors = buffer vault.FsAccount
  push anchors wrong
  assert membership.roster state before body anchors == std.fs.Denied
  anchors[0] = account
  assert membership.roster state before body anchors == std.fs.Ok
  let granted = try membership.access state subject
  assert granted.role == membership.Writer && granted.first == 10
  record
}

fn claim head std.fs.Digest, mount std.fs.Epoch, file int, scope int, sequence u64, parent int, deps slice sys.fs.epochs.Key -> buffer byte = {
  use sys.fs.resolver sys.fs
  let prefix = fs.membership.author state.fs subject mount
  var ctx = buffer resolver.Stamp
  for k in deps { push ctx resolver.Stamp { 1, k.publication.epoch, k.publication.serial } }
  let edit = resolver.Edit { stamp = resolver.Stamp { 1 + u64 deps.len, prefix, sequence }, fs = 1, author = prefix[0], context = ctx }
  var facts = buffer resolver.Fact
  push facts resolver.Fact { op = resolver.Birth, id = file, parent = parent, name = "draft", rank = 1, origin = edit.stamp }
  let save = fs.epochs.Save { epoch = head, key = fs.epochs.Key { publication = fs.publication.token edit.stamp }, deps = deps, edit = edit, count = 1 }
  signfacts mount scope save facts 0 ""
}

fn signfacts mount std.fs.Epoch, scope int, save sys.fs.epochs.Save, facts view sys.fs.resolver.Fact, source int, objects str -> buffer byte = {
  use sys.fs.membership
  let event = sys.fs.epoch_wire.statement save facts
  var body = buffer byte
  if source > 0 then membership.append body (encode source)
  membership.append body (encode (objects.len / 32))
  membership.append body objects
  membership.append body event[96..event.len]
  let magic = if source == membership.IMPORT then load u64 "GRDNIMP1" 0 else if source > 0 then load u64 "GRDNCOP1" 0 else load u64 "GRDNSTM1" 0
  let h = membership.Statement { magic, state.fs, save.epoch, account.id, subject, mount, scope, save.edit.stamp.seq, sha256 body }
  var bytes = buffer byte
  membership.append bytes (encode h)
  membership.append bytes (signature "writer" std.vault.WriterKey (sha256 (encode h)))
  membership.append bytes body
  bytes
}

fn group head std.fs.Digest, mount std.fs.Epoch, file int, scope int, sequence u64 -> buffer byte = claim head mount file scope sequence 1 (buffer sys.fs.epochs.Key)

-- Copy a signed source subtree, including its alias to an out-of-scope
-- file. Ordinary alias creation and a copy with invented metadata both fail.
-- Matching the ID of a copied birth does not import a foreign filesystem.
fn aliasclaims mount std.fs.Epoch, founding sys.fs.epochs.Key = {
  use sys.fs sys.fs.membership sys.fs.resolver sys.fs.publication
  let prefix = membership.author state.fs subject mount
  var ctx = buffer resolver.Stamp
  var deps = buffer fs.epochs.Key
  push ctx resolver.Stamp { 1, prefix, 1 }
  push deps founding
  var stamp = resolver.Stamp { 2, prefix, 4 }
  var edit = resolver.Edit { stamp = stamp, fs = 1, author = prefix[0], context = ctx }
  var save = fs.epochs.Save { epoch = before, key = fs.epochs.Key { publication = publication.token stamp }, deps = deps, edit = edit }
  var originals = buffer resolver.Fact
  push originals resolver.Fact { op = resolver.Birth, id = 14, parent = 1, name = "source", rank = 1, origin = stamp }
  push originals resolver.Fact { op = resolver.Birth, id = 15, parent = 14, name = "kept", rank = 1, origin = stamp }
  originals[1].fields.alias = resolver.Alias { stamp, resolver.File { 1, 1 } }
  var out = buffer byte
  let id = sha256 "encrypted descriptor"
  assert membership.statement state (signfacts mount 1 save originals 0 id) out == std.fs.Damaged
  originals[0].fields.body = resolver.Value { stamp, std.fs.blobinfo 0 1 1 (sha256 "") }
  assert membership.statement state (signfacts mount 1 save originals 0 "") out == std.fs.Damaged
  assert membership.statement state (signfacts mount 1 save originals 0 (arr 32 byte)) out == std.fs.Damaged
  assert membership.statement state (signfacts mount 1 save originals 0 id) out == std.fs.Ok
  originals[0].fields.body = resolver.Value { }
  let signed = signfacts mount 1 save originals 0 ""
  assert membership.statement state signed out == std.fs.Ok
  var remote = fs.Saved { }
  assert fs.epoch_archive.receive out remote false == std.fs.Ok
  push deps fs.epochs.Key { publication.token stamp, sha256 signed[0..membership.STATEMENT] }
  push ctx stamp
  stamp = resolver.Stamp { 3, prefix, 5 }
  edit.stamp = stamp
  edit.context = ctx
  save.edit = edit
  save.key.publication = publication.token stamp
  save.deps = deps
  var facts = buffer resolver.Fact
  push facts resolver.Fact { op = resolver.Birth, id = 20, parent = 11, name = "copy", rank = 1, origin = stamp }
  facts[0].fields.alias = resolver.Alias { stamp, resolver.File { 1, 11 } }
  assert membership.statement state (signfacts mount 11 save facts 0 "") out == std.fs.Ok
  facts[0].fields.alias.target.id = 1
  assert membership.statement state (signfacts mount 11 save facts 0 "") out == std.fs.Denied
  assert membership.statement state (signfacts mount 11 save facts 14 "") out == std.fs.Denied
  let shallow = signfacts mount 11 save facts 15 ""
  assert membership.statement state shallow out == std.fs.Ok
  var changed = shallow
  store changed (membership.STATEMENT + membership.SIG) (int 14)
  assert membership.statement state changed out == std.fs.Damaged
  var foreign = arr 16 byte
  foreign[0] = 17
  let domains = publication.domains
  push publication.domains foreign
  facts[0].fields.alias.target = resolver.File { publication.domains.len, 999 }
  assert membership.statement state (signfacts mount 11 save facts 15 "") out == std.fs.Denied
  publication.domains = domains
  facts[0].fields = resolver.Fields { }
  push facts resolver.Fact { op = resolver.Birth, id = 21, parent = 20, name = "kept", rank = 1, origin = stamp }
  facts[1].fields.alias = resolver.Alias { stamp, resolver.File { 1, 1 } }
  assert membership.statement state (signfacts mount 11 save facts 14 "") out == std.fs.Ok
  facts[1].parent = 11
  assert membership.statement state (signfacts mount 11 save facts 14 "") out == std.fs.Denied
  facts[1].parent = 20
  assert membership.statement state (signfacts mount 11 save facts membership.IMPORT "") out == std.fs.Denied
  facts[1].fields.alias.target.id = 20
  assert membership.statement state (signfacts mount 11 save facts membership.IMPORT "") out == std.fs.Ok
  push publication.domains foreign
  facts[1].fields.alias.target.fs = publication.domains.len
  assert membership.statement state (signfacts mount 11 save facts membership.IMPORT "") out == std.fs.Denied
  facts[1].fields.alias.target.fs = 1
  publication.domains = domains
  assert membership.statement state (signfacts mount 11 save facts 0 "") out == std.fs.Denied
  facts[1].parent = 11
  assert membership.statement state (signfacts mount 11 save facts membership.IMPORT "") out == std.fs.Denied
}

-- A signed close cannot select the same publication in two epochs. The
-- rejected close must leave room for the corrected policy at index three.
fn writes record sys.fs.membership.Record = {
  use sys.fs.membership sys.fs sys.fs.membership.journal std.vault
  var mount = arr 2 u64
  mount[0] = 91
  let good = group before mount 11 1 1
  var out = buffer byte
  assert membership.statement state good out == std.fs.Ok && out.len > 96
  let key = fs.epochs.Key { std.fs.Token { membership.author state.fs subject mount, 1 }, sha256 good[0..membership.STATEMENT] }
  assert fs.blobs.same out[64..96] key.digest
  let founding = out
  var deps = buffer fs.epochs.Key
  push deps key
  let child = claim before mount 12 11 2 11 deps
  assert membership.statement state child out == std.fs.Unavailable
  var remote = fs.Saved { }
  assert fs.epoch_archive.receive founding remote false == std.fs.Ok
  assert membership.statement state child out == std.fs.Ok
  assert fs.epoch_archive.receive out remote false == std.fs.Ok
  assert fs.tree.byid 12 >= 0
  aliasclaims mount key
  assert membership.statement state (claim before mount 13 11 3 1 deps) out == std.fs.Denied
  assert membership.statement state (group before mount 200 1 2) out == std.fs.Denied
  assert membership.statement state (group before mount 12 3 2) out == std.fs.Denied
  var damaged = good
  damaged[membership.STATEMENT] = damaged[membership.STATEMENT] ^ 1
  assert membership.statement state damaged out == std.fs.Denied
  var downgraded = entry
  downgraded.role = membership.Reader
  downgraded.first = 0
  downgraded.last = 0
  let roster = rosters downgraded
  let close = encode key
  var successor = record
  successor.number = 2
  successor.previous = before
  successor.close = sha256 close
  successor.roster = sha256 roster
  successor.commitment = seed "next commitment"
  var next = membership.Policy { }
  assert membership.policy state (signed successor vault.OwnerKey) "" next out == std.fs.Damaged
  assert membership.policy state (signed successor vault.OwnerKey) close next out == std.fs.Ok && out.len == 152
  assert membership.install state next == std.fs.Ok
  assert fs.epoch_archive.receive out remote false == std.fs.Ok
  assert fs.resolver.rowof fs.publication.rows (fs.publication.file 12) < 0
  var anchors = buffer vault.FsAccount
  push anchors account
  assert membership.roster state next.head roster anchors == std.fs.Ok
  assert (try membership.access state subject).role == membership.Reader
  assert membership.statement state good out == std.fs.Ok
  assert membership.statement state (group before mount 12 1 2) out == std.fs.Denied
  assert membership.statement state (group next.head mount 12 1 2) out == std.fs.Denied
  journal.current = state
  var third = successor
  third.previous = next.head
  third.number = 3
  third.commitment = seed "third commitment"
  assert journal.acceptpolicy (signed third vault.OwnerKey) close false == std.fs.Damaged
  var scratch = arr 1 byte
  assert recordread (journal.policykey 3 false) 0 scratch == -66
  assert !journal.pending && journal.current.count == 2
  third.close = sha256 ""
  assert journal.acceptpolicy (signed third vault.OwnerKey) "" false == std.fs.Ok
  assert journal.current.count == 3
  successor.commitment = seed "competitor"
  assert membership.policy state (signed successor vault.WriterKey) close next out == std.fs.Denied
  assert !state.forked
  assert membership.policy state (signed successor vault.OwnerKey) close next out == std.fs.Conflict
  if let _ = membership.access state subject then assert false
  assert membership.statement state good out == std.fs.Conflict
}

-- Python hashlib and struct.pack("<I") give the transcript digest below.
-- OpenSSL pkeyutl signed it with ML-DSA-65, SHA-256("owner") as its key
-- seed, context garden.fs.owner.v1 and deterministic:1. The wrap and
-- epoch frames here are opaque inputs to the owner's signature.
fn inventoryvector = {
  use sys.fs.invite.keys sys.fs.invite.history sys.fs.membership
  var fsid = arr 16 byte
  var wrap = arr 1169 byte
  for i in 0..fsid.len { fsid[i] = byte i }
  for i in 0..wrap.len { wrap[i] = byte (i % 256) }
  var ctx = keys.context fsid (seed "accepted policy") (seed "recipient device")
  var frames = buffer byte
  membership.append frames (encode (u32 7))
  membership.append frames "first-a"
  membership.append frames (encode (u32 6))
  membership.append frames "last-b"
  var listed = buffer byte
  membership.append listed (encode (u32 2))
  membership.append listed (encode history.Frame { 95, seed "first group" })
  membership.append listed (encode history.Frame { 300, seed "last group" })
  let digest = keys.inventorydigest ctx wrap frames listed
  assert mldsa.hex digest "1b2da5a9aef7ae891c2fee7d8773d0097facfa9d6fe8c6a24a4b9e14ef2a913b"
  var sig = arr 3309 byte
  assert std.mldsa.sign (seed "owner") (std.vault.fsdomain std.vault.OwnerKey) digest (arr 32 byte) sig
  assert mldsa.hex (sha256 sig) "14326f1f3b0ea874d19881a4cbccfc12cc68ef3cd902931ad84de19605e1e3d3"
}

-- Go crypto/aes, crypto/cipher.NewGCM and crypto/hmac produce this
-- complete ciphertext digest from the named keys, epoch and salt above.
fn boxes = {
  use sys.fs.membership.box sys.fs
  let working = seed "test working key"
  let text = "a signed namespace group"
  let epoch = seed "test epoch"
  var header = arr 44 byte
  store header 0 (load u64 "GRDNBOX1" 0)
  store header 8 (seed "test salt")
  store header 40 (u32 text.len)
  var sealed = buffer byte
  assert box.frame working state.fs epoch box.Group header text false sealed
  assert mldsa.hex (sha256 sealed) "27dccfea5c6a34c29641e06317778ea644591f7bae73b7754ffd7812964ac40a"
  var plain = buffer byte
  assert !box.frame working state.fs epoch box.Roster header sealed[44..sealed.len] true plain
  assert !box.frame working state.fs (seed "another epoch") box.Group header sealed[44..sealed.len] true plain
  let end = sealed.len
  sealed[end - 1] = sealed[end - 1] ^ 1
  assert !box.frame working state.fs epoch box.Group header sealed[44..end] true plain && plain.len == 0
  sealed[end - 1] = sealed[end - 1] ^ 1
  assert box.frame working state.fs epoch box.Group header sealed[44..end] true plain && fs.blobs.same plain text
  var large = buffer byte
  for j in 0..box.CHUNK + 7 { push large (byte (j % 256)) }
  store header 40 (u32 large.len)
  assert box.frame working state.fs epoch box.Group header large false sealed
  plain = buffer byte
  sealed[sealed.len - 1] = sealed[sealed.len - 1] ^ 1
  assert !box.frame working state.fs epoch box.Group header sealed[44..sealed.len] true plain && plain.len == 0
  sealed[sealed.len - 1] = sealed[sealed.len - 1] ^ 1
  assert box.frame working state.fs epoch box.Group header sealed[44..sealed.len] true plain && fs.blobs.same plain large
}

-- Remove both devices of an account while preserving another writer's subtree.
fn rotation = {
  use sys.fs sys.fs.membership sys.fs.membership.journal sys.fs.invite.change
  journal.current = membership.State { count = 1 }
  var origin = arr 16 byte
  origin[0] = 7
  journal.current.origin = origin
  var target = arr 16 byte
  target[0] = 9
  var prior = buffer membership.Device
  for i in 0..5 {
    var device = membership.Device { entry = membership.Enrollment { role = membership.Reader } }
    device.id[0] = byte (i + 1)
    device.entry.account = if i < 2 then target else origin
    device.entry.scope = if i == 2 then 12 else 1
    if i == 0 || i == 2 || i == 4 then {
      device.entry.role = membership.Writer
      device.entry.first = 2 + i
      device.entry.last = 2 + i
    } else { device.entry.role = membership.Reader }
    push prior device
  }
  journal.current.history[0] = membership.Policy { complete = true, devices = prior }
  let founder = prior[4].id
  var wire = buffer byte
  assert change.roster founder 0 target None 20 22 wire
  assert load u32 wire 8 == 3 && wire.len == 16 + 3 * membership.ENTRY
  for i in 0..3 {
    let start = 16 + i * membership.ENTRY
    let e = try decode membership.Enrollment wire[start..start + membership.ENTRY]
    var expected = prior[i + 2].entry
    if i == 0 then {
      expected.first = 23
      expected.last = 25
    }
    if i == 2 then {
      expected.first = 20
      expected.last = 22
    }
    assert fs.blobs.same (encode e) (encode expected)
  }
  var refused = buffer byte
  assert !change.roster founder 0 target None 3 5 refused
  assert !change.roster founder 0 target None 9223372036854775805 9223372036854775806 refused
  assert !change.roster founder 0 origin None 20 22 refused
  assert !change.roster founder 0 (arr 16 byte) None 20 22 refused
  var fresh = membership.Enrollment { account = target, role = membership.Reader, scope = 91 }
  fresh.writer[0] = 7
  fresh.recipient[0] = 8
  var replaced = buffer byte
  let lost = prior[0].id
  assert change.roster founder 0 target (Some change.Replacement { lost, fresh }) 30 32 replaced
  assert load u32 replaced 8 == 5
  var otherreader = false
  var newwriter = false
  for i in 0..5 {
    let start = 16 + i * membership.ENTRY
    let e = try decode membership.Enrollment replaced[start..start + membership.ENTRY]
    if !fs.blobs.same e.account target then continue
    if e.writer[0] == 7 then {
      assert e.role == membership.Writer && e.scope == prior[0].entry.scope && e.first >= 33 && e.last == e.first + 2
      newwriter = true
    } else {
      assert fs.blobs.same (encode e) (encode prior[1].entry)
      otherreader = true
    }
  }
  assert otherreader && newwriter
  fresh.recipient = prior[0].entry.recipient
  assert !change.roster founder 0 target (Some change.Replacement { lost, fresh }) 30 32 refused
}

fn main = {
  rotation ()
  let first = found ()
  writes first
  boxes ()
  inventoryvector ()
  print "fs_membership: account, owner chain, writer bounds, revocation, fork and encrypted records passed\n"
}

-- The fixture supplies its own issuer. The boot role pins Playbit.
fn consentfixture invite str = {
  use sys.fs.membership sys.fs.membership.consent sys.fs sys.vault.sign
  let a = account
  var id = a.id
  id[0] = id[0] ^ 1
  let expanded = sign.expandseed (seed "test issuer")
  let issuer = sign.basepoint expanded[0..32]
  let bob = sign.expandseed (seed "recipient account")
  let recipient = sign.basepoint bob[0..32]
  var offer = buffer byte
  membership.append offer "GRDNOFR1"
  membership.append offer a.id
  membership.append offer id
  membership.append offer (sha256 invite)
  membership.append offer (seed "invitation nonce")
  let sig = sign.signature (seed "account") (std.vault.fsproof std.vault.Offer a.id (sha256 offer))
  membership.append offer sig
  var packet = buffer byte
  membership.append packet invite
  membership.append packet offer
  var receipt = buffer byte
  membership.append receipt "GRDNCNS1"
  membership.append receipt (sha256 offer)
  membership.append receipt a.verifier
  membership.append receipt recipient
  let verified = sign.signature (seed "test issuer") receipt
  membership.append receipt verified
  let pair = try consent.accounts issuer a.id id packet receipt
  assert fs.blobs.same pair.recipient.verifier recipient && fs.blobs.same pair.owner.verifier a.verifier
  verifierhistory issuer pair packet receipt
  if let _ = consent.accounts (consent.issuer ()) a.id id packet receipt then panic "foreign issuer"
  if let _ = consent.accounts issuer id a.id packet receipt then panic "wrong target"
  packet[1992] = packet[1992] ^ 1
  if let _ = consent.accounts issuer a.id id packet receipt then panic "wrong floor"
  packet[1992] = packet[1992] ^ 1
  packet[2160] = packet[2160] ^ 1
  if let _ = consent.accounts issuer a.id id packet receipt then panic "wrong offer"
  packet[2160] = packet[2160] ^ 1
  receipt[72] = receipt[72] ^ 1
  if let _ = consent.accounts issuer a.id id packet receipt then panic "changed recipient verifier"
}

-- A regenerated package must carry each historical certificate's signer
-- even when a different account key is selected at delivery time.
fn verifierhistory issuer std.fs.Digest, pair sys.fs.membership.consent.Accounts, packet str, receipt str = {
  use sys.fs.membership sys.fs.invite.evidence sys.fs
  let before = membership.journal.current
  membership.journal.current.origin = pair.owner.id
  membership.journal.current.fs = try decode arr 16 byte packet[8..24]
  membership.journal.current.owner = try decode arr 1952 byte packet[40..1992]
  var proof = buffer byte
  membership.append proof packet
  membership.append proof receipt
  var devices = buffer membership.Device
  var signers = buffer std.vault.FsAccount
  push signers pair.owner
  push signers pair.recipient
  for a in signers {
    assert membership.journal.write (evidence.key a) proof true == std.fs.Ok
    push devices membership.Device { entry = membership.Enrollment { role = membership.Reader, account = a.id }, verifier = a.verifier }
  }
  var policy = membership.Policy { devices = devices }
  var directory = buffer byte
  assert evidence.directory issuer policy directory
  assert directory.len == 2 * (48 + evidence.SIZE)
  var keys = buffer std.vault.FsAccount
  assert evidence.verified issuer directory keys && keys.len == 2
  assert evidence.same keys[0] pair.owner && evidence.same keys[1] pair.recipient
  var rejected = buffer std.vault.FsAccount
  assert !evidence.verified (membership.consent.issuer ()) directory rejected
  assert !evidence.verified issuer directory[0..48] rejected
  directory[16] = directory[16] ^ 1
  assert !evidence.verified issuer directory rejected && rejected.len == 0
  var founding = buffer byte
  membership.append founding (seed "old founder verifier")
  let device = seed "original founder device"
  membership.append founding (sys.vault.sign.signature (seed "account") (std.vault.fsproof std.vault.Device pair.owner.id device))
  membership.append founding proof
  let head = try decode std.fs.Digest packet[1992..2024]
  var original = buffer std.vault.FsAccount
  let cert = try evidence.foundingproof issuer head founding original
  assert original.len == 1 && fs.blobs.same original[0].verifier (seed "old founder verifier")
  var founder = membership.Device { id = device, entry = membership.Enrollment { account = pair.owner.id, role = membership.Writer, scope = 1 } }
  var enrolled = buffer membership.Device
  push enrolled founder
  var genesis = membership.Policy { record = membership.Record { number = 1 }, devices = enrolled }
  assert membership.journal.certifies genesis cert
  enrolled[0].id[0] = enrolled[0].id[0] ^ 1
  genesis.devices = enrolled
  assert !membership.journal.certifies genesis cert
  enrolled[0] = founder
  enrolled[0].entry.account = pair.recipient.id
  genesis.devices = enrolled
  assert !membership.journal.certifies genesis cert
  enrolled[0] = founder
  genesis.devices = enrolled
  genesis.record.number = 2
  assert !membership.journal.certifies genesis cert
  if let _ = evidence.foundingproof issuer (seed "another genesis") founding original then panic "wrong founding head"
  membership.journal.current = before
}
