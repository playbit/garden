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
  var mount = sys.fs.Mount { root = root, filesystem = physical, first = 2, last = 100 }
  mount.epoch[0] = 37
  assert sys.fs.restore mount std.fs.Ok == std.fs.Ok
}

-- The simulated power cut happens after the signed rotation reaches storage.
global rotation arr sys.fs.membership.journal.SIGNED byte

-- A public download can keep its private edit across network waits.
-- Closing a local file must leave both its bytes and lease intact.
fn savereceipt session ref std.fs.Session = {
  use std.fs sys.fs.transfer sys.fs.blobs
  let id = fs.RequestId { 7, 1 }
  let opened = fs.open session "draft" fs.WRITE (fs.any ())
  assert opened.status == fs.Ok
  let wrote, count = fs.write session opened.file 0 "draft"
  assert wrote == fs.Ok && count == 5
  assert transfer.acquire ()
  assert recordedit transfer.FETCH_SLOT 0 "fetch" == 0
  var revision = fs.Token { }
  for attempt in 0..3 {
    sys.fs.membership.journal.pending = attempt == 0
    let saved = fs.close session opened.file fs.SYNC_SAVE id
    if attempt == 0 then assert saved.status == fs.Denied else {
      assert saved.status == fs.Ok && saved.info.file == 2
      if attempt == 1 then revision = saved.info.revision else assert fs.same saved.info.revision revision
    }
  }
  var ingress = arr 5 byte
  assert recordeditread transfer.FETCH_SLOT 0 ingress == 0 && blobs.same ingress "fetch"
  assert recordadopt transfer.FETCH_SLOT 0 == 0
  transfer.release ()
  let openedagain = fs.open session "draft" fs.READ (fs.any ())
  assert openedagain.status == fs.Ok
  let bytes = fs.call session fs.Request { op = fs.GET, file = openedagain.file, count = 5 }
  assert bytes.status == fs.Ok && bytes.count == 5 && blobs.same bytes.data[0..5] "draft"
  assert (fs.close session openedagain.file 0 fs.RequestId { }).status == fs.Ok
}

type Step = rec
  op int,
  mode int,
  number u64,
  path str,
  body str,
  expected std.fs.Status

-- Run the two boundary cases over the same mounted file channel. A local
-- receipt replays the old revision; an oversized publication leaves none.
fn closebounds session ref std.fs.Session = {
  use std.fs
  var path = buffer fs.PATH_MAX byte
  for i in 0..65 {
    if i > 0 then push path 47
    push path 97
  }
  var steps = buffer Step
  push steps Step { fs.OPEN, fs.EDIT_INFO, 0, "draft", "", fs.Ok }
  push steps Step { fs.CLOSE, fs.SYNC, 2, "", "", fs.Ok }
  push steps Step { fs.CLOSE, fs.SYNC, 2, "", "", fs.Ok }
  push steps Step { fs.OPEN, fs.WRITE, 0, path, "", fs.Ok }
  push steps Step { fs.PUT, 0, 0, "", "unpublished", fs.Ok }
  push steps Step { fs.CLOSE, 0, 3, "", "", fs.Full }
  push steps Step { fs.RECOVER, 0, 3, "", "", fs.Missing }
  var file = fs.Token { }
  var prior = fs.Token { }
  for s in steps {
    var q = fs.Request { op = s.op, mode = s.mode, file = (if s.op == fs.OPEN || s.op == fs.RECOVER then fs.Token { } else file), request = fs.RequestId { 7, s.number }, path = s.path, count = s.body.len }
    for i in 0..s.body.len { q.data[i] = s.body[i] }
    let r = fs.call session q
    if r.status != s.expected then print "closebounds: operation " s.op " expected " (int (u32 s.expected)) " received " (int (u32 r.status)) "\n"
    assert r.status == s.expected
    if s.op == fs.OPEN then {
      file = r.file
      prior = r.info.revision
    }
    if s.op == fs.CLOSE && s.expected == fs.Ok then assert fs.same r.info.revision prior
    if s.op == fs.PUT then assert r.count == s.body.len
  }
  assert sys.fs.epocharchive.saves.len == 1 && sys.fs.epocharchive.receipts == 1
}

-- The delete receipt names the observed parent after both physical entries
-- have disappeared. The original body write stays available for rotation.
fn deletesubtree session ref std.fs.Session = {
  use std.fs
  let child = fsclient.save session "scratch/child" "data" 90
  let parent = fs.open session "scratch" fs.READ (fs.any ())
  assert parent.status == fs.Ok && parent.info.file != child.file
  let id = fs.RequestId { 7, 91 }
  let removed = fs.delete session parent.file id
  assert removed.status == fs.Ok && removed.info.file == parent.info.file && fs.same removed.info.revision parent.info.revision
  assert (fs.open session "scratch" fs.READ (fs.any ())).status == fs.Missing
  let retry = fs.delete session (fs.any ()) id
  assert retry.status == fs.Ok && fs.same retry.info.revision removed.info.revision
  let k = sys.fs.key (sys.fs.epocharchive.records.len + sys.fs.epocharchive.receipts)
  var bytes = arr 40 byte
  let size = recordread k 0 bytes
  assert size >= 144 && sys.fs.blobs.same bytes[0..16] "GRDNDEL1GRDNEPC1" && load u64 bytes 32 == 2
  assert recordread k (size - 40) bytes == size && load int bytes 8 == parent.info.file && load u64 bytes 32 == 0
}

-- Exclusion changes the projected namespace. The original encrypted writer
-- evidence remains readable under its original epoch after a cold restart.
fn retainedgroup owner ref std.vault.Link, head std.fs.Digest = {
  use sys.fs sys.fs.membership
  assert fs.epocharchive.saves.len == 3
  let digest = fs.epocharchive.saves[0].key.digest
  let key = membership.journal.groupkey fs.filesystem digest
  var ciphertext = arr 8192 byte
  let n = recordread key 0 ciphertext[0..0]
  assert n > membership.STATEMENT + membership.SIG && n <= ciphertext.len
  assert fs.archive.readexact key 0 ciphertext[0..n] n == std.fs.Ok
  var signed = buffer byte
  assert membership.box.open owner head fs.filesystem head membership.box.Group ciphertext[0..n] signed == std.vault.Ok
  assert fs.blobs.same (sha256 signed[0..membership.STATEMENT]) digest
  assert fs.blobs.same (sha256 signed[membership.STATEMENT + membership.SIG..signed.len]) signed[membership.STATEMENT - 32..membership.STATEMENT]
  let body = signed[membership.STATEMENT + membership.SIG..signed.len]
  assert load int body 0 == 1
  let id = try decode std.fs.Digest body[8..40]
  let index = fs.receipt 1 std.fs.RequestId { 7, 1 }
  assert index > 0
  retainedbody owner head id fs.history[index - 1].info
}

fn retainedbody owner ref std.vault.Link, head std.fs.Digest, id std.fs.Digest, info std.fs.FileInfo = {
  use sys.fs sys.fs.blobs
  let keycode, keys = fs.privateblob.keys owner head fs.filesystem head
  assert keycode == std.vault.Ok
  var domain = keys
  var offline = fs.shared.Provider { }
  var plain = fs.privateblob.open domain id info.descriptor offline
  assert plain.status == blobs.Ok && blobs.same plain.pin.id info.blob
  var text = arr 5 byte
  assert blobs.read (ref plain.pin) 0 text == blobs.Ok && blobs.same text "draft"
}

-- Use the normal filesystem restore path on the local immutable record
-- store. Stop after the second owner policy's intent is durable. The next
-- boot must finish its archive publication before admitting a session.
fn checkpaired = {
  use sys.fs.peer std.fs
  let _, root = channel fs.Attach 1
  let input, rx = channel peer.Frame 1
  let tx, output = channel peer.Frame 1
  var boot = peer.Boot { mount = sys.fs.Mount { root = root }, rx = Some rx, tx = Some tx }
  if let worker = peer.start boot fs.Ok then {
    drop worker
    panic "paired worker admitted an owner-pinned archive"
  }
  drop input
  drop output
}

fn mounted phase int, link std.vault.Link -> int = {
  use sys.fs.membership.journal sys.fs.membership sys.fs std.vault
  var owner = link
  assert phase == 0 || phase == 1
  var fsid = arr 16 byte
  fsid[0] = 53
  restore ()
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
  if phase == 0 then checkpaired ()
  var signed = buffer byte
  assert membership.signedpolicy policy owner "owner" signed == vault.Ok
  assert journal.acceptpolicy signed "" false == std.fs.Ok
  var custody = journal.Custody { link = Some (vault.share owner) }
  var anchors = buffer 1 vault.FsAccount
  push anchors account
  if phase == 0 then {
    retain owner "epoch" fsid head entry initial anchors
    assert journal.permits custody 1 false true == std.fs.Ok
    assert journal.permits custody 1 true false == std.fs.Denied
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
    rotation = try decode arr journal.SIGNED byte signed
    assert journal.current.count == 1
  } else {
    assert fs.blobs.same fs.epocharchive.selected.head successor
    assert journal.permits custody 1 false false == std.fs.Denied
    retain owner "next" fsid successor entry roster anchors
    assert journal.permits custody 1 false false == std.fs.Ok
    assert journal.permits custody 1 false true == std.fs.Denied
    assert journal.permits custody 2 false false != std.fs.Ok
  }
  0
}

fn recovery session ref std.fs.Session = {
  use std.fs
  assert (fs.open session "new" fs.WRITE (fs.any ())).status == fs.Denied
  let id = fs.RequestId { 7, 1 }
  var prior = fs.Token { }
  for n in 1..3 {
    let saved = fs.recover session fs.RequestId { 7, u64 n }
    assert saved.status == fs.Ok && saved.info.file == 2
    if n == 1 then prior = saved.info.revision else assert fs.same saved.info.revision prior
  }
  let deleted = fs.recover session fs.RequestId { 7, 91 }
  assert deleted.status == fs.Ok && deleted.info.file == 3
  let pinned = fs.call session fs.Request { op = fs.VERIFY_SAVE, request = id }
  assert pinned.status == fs.Ok && load int pinned.info.descriptor 8 == 5 && sys.fs.blobs.same pinned.info.descriptor[32..64] (sha256 "draft")
  let refused = fs.call session fs.Request { op = fs.RELEASE_SAVE, request = id }
  assert refused.status == fs.Denied
  let root = fs.lookup session 1
  assert root.status == fs.Ok && (fs.info session root.file).info.file == 1
  assert (fs.close session root.file 0 fs.RequestId { }).status == fs.Ok
}

-- A file client keeps its request sequence across calls to the verifier
-- and file worker. Give it a session and its own coroutine data stacks.
fn fileclient phase int, tx wchan std.fs.Request, rx rchan std.fs.Reply, ready wchan bool, resume rchan bool -> int = {
  use std.fs
  let attached = try recv rx
  assert attached.status == fs.Ok
  var session = fs.Session { Some tx, Some rx, false }
  let info = fs.call session fs.Request { op = fs.GRANT_INFO }
  assert info.status == fs.Ok && info.info.filesystem[0] == 53
  if phase == 0 then {
    savereceipt session
    closebounds session
    deletesubtree session
    assert sys.fs.membership.journal.putpolicy rotation "" false == fs.Ok
  } else recovery session
  try send ready true
  let _ = try recv resume
  0
}

fn main = {
  use sys.fs.membership.journal sys.fs
  let _, incoming = endpoint Setup
  var setup = try recv incoming
  let mount = spawn coro mounted setup.phase (std.vault.share (ref setup.keeper))
  assert try await mount == 0
  if setup.phase == 1 then retainedgroup (ref setup.keeper) journal.current.history[0].head
  let tx, requests = channel std.fs.Request 1
  let answers, rx = channel std.fs.Reply 1
  let done, retired = channel int 1
  let port = std.fs.Attach { rx = requests, tx = answers, scope = 1, acknowledge = true }
  let ask, checks = channel journal.Check
  fs.leases[0] = fs.Lease { owner = 550 }
  let gate = journal.Gate { owner = 550, out = Some ask }
  let worker = spawn coro fs.serve 1 550 port std.fs.Ok fs.shared.Client { } gate false done
  let client = spawn coro fileclient setup.phase tx rx (clone setup.ready) (clone setup.resume)
  var custody = journal.Custody { link = Some (std.vault.share (ref setup.keeper)) }
  for request in checks { let _ = journal.decide custody request }
  assert try await client == 0 && try recv retired == 1 && try await worker == 0
  try send setup.ready true
}
