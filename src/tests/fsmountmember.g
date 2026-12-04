type Setup = rec
  phase int,
  keeper std.vault.Link,
  ready wchan bool,
  resume rchan bool,
  notices opt rchan std.vault.FsNotice,
  root opt rchan std.fs.Attach

-- Simulate receipt of the owner-issued wrap and encrypted roster. Only the
-- verified directory keys and the opaque network objects survive locally.
fn retain owner ref std.vault.Link, epoch str, fsid arr 16 byte, head std.fs.Digest, entry ref sys.fs.membership.Enrollment, roster str, anchors slice std.vault.FsAccount = {
  use sys.fs.membership.journal sys.fs.membership std.vault std.fs
  let id = membership.credential fsid entry.account entry.writer entry.recipient
  var ctx = std.fswrap.Context { fsid, head, id, std.fswrap.EPOCH_SECRET }
  let sealed, wrap = vault.fsenvelope owner epoch entry.recipient ctx
  assert sealed == vault.Ok
  let wrapped = try decode arr 1169 byte wrap
  var ciphertext = buffer byte
  assert membership.box.seal owner epoch fsid head membership.box.Roster roster ciphertext == vault.Ok
  var changed = wrapped
  changed[1168] = changed[1168] ^ 1
  assert journal.retainroster owner head changed ciphertext anchors == fs.Denied
  var wrong = buffer vault.FsAccount
  for a in anchors {
    var signer = a
    signer.verifier[0] = signer.verifier[0] ^ 1
    push wrong signer
  }
  assert journal.retainroster owner head wrapped ciphertext wrong == fs.Denied
  let i = membership.slot journal.current head
  if !journal.current.history[i].complete then {
    assert recordstage 8 == 0
    assert journal.retainroster owner head wrapped ciphertext anchors == fs.Full
    assert !journal.current.history[i].complete
    assert recordfinish "" == 0
  }
  assert journal.retainroster owner head wrapped ciphertext anchors == fs.Ok
}

fn restore = {
  var physical = arr 16 byte
  physical[0] = 97
  let _, root = channel std.fs.Attach 1
  var mount = sys.fs.Mount { root = root, filesystem = physical }
  assert sys.fs.restore mount std.fs.Ok == std.fs.Ok
}

-- Supply the originating device's verified writer evidence and retained
-- body. The signed rotation withdraws this birth and keeps its local receipt.
fn birth head std.fs.Digest, subject sys.fs.membership.journal.Subject, mount std.fs.Epoch -> buffer byte = {
  use sys.fs sys.fs.blobs
  assert blobs.begin 5 == blobs.Ok && blobs.append "draft" == blobs.Ok
  let pinned = blobs.seal 1 2
  assert pinned.status == blobs.Ok
  let token = std.fs.Token { fs.membership.author subject.fsid subject.id mount, 1 }
  let edit = fs.publication.event token (buffer fs.resolver.Stamp)
  var facts = buffer fs.resolver.Fact
  push facts fs.resolver.Fact { op = fs.resolver.Birth, id = 2, parent = 1, name = "draft", rank = 1, origin = edit.stamp }
  facts[0].fields.body = fs.resolver.Value { edit.stamp, pinned.pin.descriptor }
  let save = fs.epochs.Save { epoch = head, key = fs.epochs.Key { publication = token }, edit = edit }
  fs.epochwire.statement save facts
}

fn savereceipt head std.fs.Digest, subject sys.fs.membership.journal.Subject, owner ref std.vault.Link = {
  use sys.fs.membership.journal sys.fs
  var mount = arr 2 u64
  mount[0] = 37
  var signed = buffer byte
  let proposed = birth head subject mount
  for attempt in 0..2 {
    journal.pending = attempt == 0
    let result = journal.signedgroup subject head mount 1 0 proposed owner signed
    if attempt == 0 then {
      assert result == std.fs.Denied && signed.len == 0
    } else assert result == std.fs.Ok
  }
  var verified = buffer byte
  assert fs.membership.statement journal.current signed verified == std.fs.Ok
  var local = fs.Saved { grant = 1, request = std.fs.RequestId { 7, 1 }, info = std.fs.FileInfo { file = 2 }, savepin = true }
  assert fs.epocharchive.receive verified local true == std.fs.Ok
}

-- Use the normal filesystem restore path on the local immutable record
-- store. Stop after the second owner policy's intent is durable. The next
-- boot must finish its archive publication before admitting a session.
fn mounted phase int, owner ref std.vault.Link = {
  use sys.fs.membership.journal sys.fs.membership sys.fs std.vault
  var fsid = arr 16 byte
  fsid[0] = 53
  restore ()
  if phase >= 2 then {
    assert journal.current.count == phase
    for i in 0..phase { assert !journal.current.history[i].complete }
    var custody = journal.Custody { link = Some (vault.share owner) }
    assert journal.permits custody 1 false false == std.fs.Ok
    for i in 0..phase { assert journal.current.history[i].complete }
    assert journal.permits custody 1 false true == std.fs.Denied
    return
  }
  let status, account = vault.fsaccount owner
  assert status == vault.Ok
  let writer = journal.keyname fsid account.id vault.WriterKey
  let recipient = journal.keyname fsid account.id vault.RecipientKey
  if phase == 0 then {
    assert !journal.current.pinned && fs.filesystem[0] == 97
    assert vault.fsgenerate owner writer vault.WriterKey == vault.Ok
    assert vault.fsgenerate owner recipient vault.RecipientKey == vault.Ok
  } else assert journal.current.pinned && journal.current.count == 2 && fs.blobs.same fs.filesystem fsid
  var entry = membership.Enrollment { role = membership.Writer, scope = 1, first = 2, last = 100 }
  assert membership.enrolllocal fsid owner writer recipient entry == vault.Ok
  let initial = fsmembership.rosters entry
  let epoch, commitment = vault.fspublic owner "epoch" vault.EpochKey
  assert epoch == vault.Ok
  var policy = membership.Record { load u64 "GRDNPOL1" 0, fsid, 1, arr 32 byte, sha256 "", sha256 initial, try decode arr 32 byte commitment }
  let head = sha256 (encode policy)
  var invite = buffer byte
  assert membership.invitelocal fsid head owner "owner" invite == vault.Ok
  assert journal.bind account invite == std.fs.Ok
  var signed = buffer byte
  assert membership.signedpolicy policy owner "owner" signed == vault.Ok
  assert journal.acceptpolicy signed "" false == std.fs.Ok
  var custody = journal.Custody { link = Some (vault.share owner) }
  var anchors = buffer vault.FsAccount
  push anchors account
  if phase == 0 then {
    retain owner "epoch" fsid head entry initial anchors
    assert journal.permits custody 1 false true == std.fs.Ok
    assert journal.permits custody 1 true false == std.fs.Denied
    savereceipt head custody.subject owner
  }
  entry.role = membership.Reader
  entry.first = 0
  entry.last = 0
  let roster = fsmembership.rosters entry
  let rotated, second = vault.fspublic owner "next" vault.EpochKey
  assert rotated == vault.Ok
  policy.number = 2
  policy.previous = head
  policy.commitment = try decode arr 32 byte second
  policy.roster = sha256 roster
  let successor = sha256 (encode policy)
  assert membership.signedpolicy policy owner "owner" signed == vault.Ok
  if phase == 0 then {
    var verified = membership.Policy { }
    var event = buffer byte
    assert membership.policy journal.current signed "" verified event == std.fs.Ok
    assert journal.putpolicy signed "" false == std.fs.Ok
    assert journal.current.count == 1
  } else {
    assert fs.blobs.same fs.epocharchive.selected.head successor
    assert journal.permits custody 1 false false == std.fs.Denied
    retain owner "next" fsid successor entry roster anchors
    assert journal.permits custody 1 false false == std.fs.Ok
    assert journal.permits custody 1 false true == std.fs.Denied
    assert journal.permits custody 2 false false != std.fs.Ok
  }
}

fn authority keeper std.vault.Link, checks rchan sys.fs.membership.journal.Check -> int = {
  use sys.fs.membership.journal
  var custody = journal.Custody { link = Some keeper }
  for request in checks { let _ = journal.decide custody request }
  0
}

fn main = {
  use std.fs sys.fs.membership.journal
  let _, incoming = endpoint Setup
  var setup = try recv incoming
  mounted setup.phase (ref setup.keeper)
  let tx, requests = channel fs.Request 1
  let answers, rx = channel fs.Reply 1
  let done, retired = channel int 1
  let port = fs.Attach { rx = requests, tx = answers, scope = 1, acknowledge = true }
  let ask, checks = channel journal.Check
  let verifier = go authority (std.vault.share (ref setup.keeper)) checks
  let gate = journal.Gate { out = Some (clone ask) }
  let worker = go sys.fs.serve 1 550 port fs.Ok sys.fs.shared.Client { } gate false done
  let attached = try recv rx
  assert attached.status == fs.Ok
  var session = fs.Session { Some tx, Some rx, false }
  let info = fs.call session fs.Request { op = fs.GRANT_INFO }
  assert info.status == fs.Ok && info.info.filesystem[0] == 53
  if setup.phase > 0 then {
    assert (fs.open session "new" fs.WRITE (fs.any ())).status == fs.Denied
    let id = fs.RequestId { 7, 1 }
    let saved = fs.recover session id
    assert saved.status == fs.Ok && saved.info.file == 2
    let pinned = fs.call session fs.Request { op = fs.VERIFY_SAVE, request = id }
    assert pinned.status == fs.Ok && sys.fs.blobs.same pinned.info.descriptor (fs.blobinfo 5 1 2 (sha256 "draft"))
    let refused = fs.call session fs.Request { op = fs.RELEASE_SAVE, request = id }
    assert refused.status == fs.Denied
    let root = fs.lookup session 1
    assert root.status == fs.Ok && (fs.info session root.file).info.file == 1
    assert (fs.close session root.file 0 fs.RequestId { }).status == fs.Ok
  }
  try send setup.ready true
  let _ = try recv setup.resume
  drop ask
  drop session
  assert try recv retired == 1 && try await worker == 0 && try await verifier == 0
  try send setup.ready true
}
