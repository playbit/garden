-- tests/vault-membership.py boots one disposable store six times.
-- Init uses label "fs" for the dedicated filesystem grant. Give an ordinary
-- program the same label, using the real grant dispatcher.
fn compartment kind int, notices opt wchan std.vault.FsNotice -> std.vault.Link = {
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  var g = sys.vault.Grant { kind = kind, slot = 1, tx = Some replies, rx = Some requests, fsnotice = notices }
  let label = if kind == sys.vault.GRANT_ACCOUNT then "gardenap" else "fs"
  for i in 0..label.len { g.label[i] = label[i] }
  let gate, opened = channel bool
  drop gate
  sys.vault.admit g opened
  std.vault.link tx rx
}

fn hidden link ref std.vault.Link, name str = {
  let status, data = std.vault.get link name
  assert status == std.vault.Absent && data.len == 0
  let derived, dataout = std.vault.derive link name "ordinary derive"
  assert !derived && sys.vault.same dataout (arr 32 byte)
  let signed, sig = std.vault.sign link name "ordinary sign"
  assert !signed && sys.vault.same sig (arr 64 byte)
}

fn first owner ref std.vault.Link, reader ref std.vault.Link = {
  use std.vault
  assert vault.fsgenerate owner "owner" vault.OwnerKey == vault.Ok
  assert vault.fsgenerate owner "owner" vault.OwnerKey == vault.Exists
  assert vault.fsgenerate owner "epoch" vault.EpochKey == vault.Ok
  assert vault.fsgenerate reader "recipient" vault.RecipientKey == vault.Ok
  let status, pub = vault.fspublic owner "owner" vault.OwnerKey
  assert status == vault.Ok && pub.len == 1952
  let digest = sha256 "the canonical policy statement"
  let signed, signature = vault.fssign owner "owner" vault.OwnerKey digest
  assert signed == vault.Ok && std.mldsa.verify pub (vault.fsdomain vault.OwnerKey) digest signature
  assert !std.mldsa.verify pub (vault.fsdomain vault.WriterKey) digest signature
  let wrong, _ = vault.fssign owner "owner" vault.WriterKey digest
  assert wrong == vault.Absent
  let enrolled, recipient = vault.fspublic reader "recipient" vault.RecipientKey
  let committed, commitment = vault.fspublic owner "epoch" vault.EpochKey
  assert enrolled == vault.Ok && committed == vault.Ok
  var context = std.fs_wrap.Context { usage = 1, epoch = digest, recipient = sha256 recipient }
  context.filesystem[0] = 1
  let sealed, wrapped = vault.fsenvelope owner "epoch" recipient context
  assert sealed == vault.Ok
  assert vault.fsimport reader "recipient" "epoch" context wrapped (arr 32 byte) == vault.Invalid
  let missing, _ = vault.fspublic reader "epoch" vault.EpochKey
  assert missing == vault.Absent
  context.filesystem[0] = 2
  assert vault.fsimport reader "recipient" "epoch" context wrapped commitment == vault.Invalid
  context.filesystem[0] = 1
  assert vault.fsimport reader "recipient" "epoch" context wrapped commitment == vault.Ok
  assert vault.fsimport reader "recipient" "epoch" context wrapped commitment == vault.Ok
  let a, payload = vault.fsworking owner "epoch" vault.PayloadKey
  let b, policy = vault.fsworking owner "epoch" vault.PolicyKey
  assert a == vault.Ok && b == vault.Ok && !sys.vault.same payload policy
  assert vault.fsgenerate owner "next" vault.EpochKey == vault.Ok
  let next, c = vault.fspublic owner "next" vault.EpochKey
  let rotated, newwrap = vault.fsenvelope owner "next" recipient context
  assert next == vault.Ok && rotated == vault.Ok
  assert vault.fsimport reader "recipient" "epoch" context newwrap c == vault.Exists
  let isolated, data = vault.fspublic reader "owner" vault.OwnerKey
  assert isolated == vault.Absent && data.len == 0
  assert vault.fsgenerate owner "writer" vault.WriterKey == vault.Ok
  let written, writerkey = vault.fspublic owner "writer" vault.WriterKey
  assert written == vault.Ok
  assert vault.put owner "owner public hash" (sha256 pub) == vault.Ok
  assert vault.put owner "writer public hash" (sha256 writerkey) == vault.Ok
  assert vault.put reader "recipient public hash" (sha256 recipient) == vault.Ok
}

-- A predecessor vault receives an unknown request and replies Invalid with
-- serial zero. A rendezvous lets both wire records exceed a one-slot byte
-- queue. The second request checks that collect returned the link's token.
fn predecessor requests rchan arr byte, replies wchan arr byte -> int = {
  for _ in 0..2 {
    let bytes = try recv requests
    let request = try decode std.vault.FsRequest bytes
    assert request.op == std.vault.PublicFs && request.serial != 0
    try send replies (encode std.vault.Reply { status = std.vault.Invalid })
  }
  let abandoned = try decode std.vault.FsRequest (try recv requests)
  assert abandoned.op == std.vault.PublicFs
  let put = try decode std.vault.Request (try recv requests)
  assert put.op == std.vault.Put && put.serial != abandoned.serial
  try send replies (encode std.vault.Reply { status = std.vault.Invalid })
  try send replies (encode std.vault.Reply { serial = put.serial, status = std.vault.Ok })
  let signing = try decode std.vault.Request (try recv requests)
  assert signing.op == std.vault.SignAccount
  try send replies (encode std.vault.Reply { status = std.vault.Invalid })
  0
}

fn legacy = {
  let tx, incoming = channel arr byte
  let replies, rx = channel arr byte
  let old = spawn coro predecessor incoming replies
  var link = std.vault.link tx rx
  for _ in 0..2 {
    let answer, data = std.vault.fspublic link "key" std.vault.EpochKey
    assert answer == std.vault.Invalid && data.len == 0
  }
  var ctx = std.fs_wrap.Context { }
  assert std.vault.fssubmit link std.vault.PublicFs std.vault.EpochKey "key" "" ctx "" "" != 0
  -- Release the abandoned caller's token before its reply reaches the link.
  try send link.give true
  assert std.vault.put link "note" "saved" == std.vault.Ok
  var proof = std.ap.AccountProof { }
  assert !std.vault.accountproof link 1 "garden.test" "reader@example.invalid" (arr 32 byte) proof
  assert try await old == 0
}

-- An idempotent import of a fresh wrap exercises both persisted private
-- keys, the stored imported epoch, and the original signed commitment.
fn persisted owner ref std.vault.Link, reader ref std.vault.Link = {
  use std.vault std.mldsa
  let digest = sha256 "sign after offline unlock"
  let os, pk = vault.fspublic owner "owner" vault.OwnerKey
  let ws, writer = vault.fspublic owner "writer" vault.WriterKey
  let rs, recipient = vault.fspublic reader "recipient" vault.RecipientKey
  assert os == vault.Ok && ws == vault.Ok && rs == vault.Ok
  let oh, oldowner = vault.get owner "owner public hash"
  let wh, oldwriter = vault.get owner "writer public hash"
  let rh, oldrecipient = vault.get reader "recipient public hash"
  assert oh == vault.Ok && sys.vault.same oldowner (sha256 pk)
  assert wh == vault.Ok && sys.vault.same oldwriter (sha256 writer)
  assert rh == vault.Ok && sys.vault.same oldrecipient (sha256 recipient)
  let signed, proof = vault.fssign owner "owner" vault.OwnerKey digest
  let wrote, claim = vault.fssign owner "writer" vault.WriterKey digest
  assert signed == vault.Ok && mldsa.verify pk (vault.fsdomain vault.OwnerKey) digest proof
  assert wrote == vault.Ok && mldsa.verify writer (vault.fsdomain vault.WriterKey) digest claim
  assert !mldsa.verify writer (vault.fsdomain vault.OwnerKey) digest claim
  let osother, other = vault.fspublic reader "owner" vault.OwnerKey
  let rsother, second = vault.fspublic owner "recipient" vault.RecipientKey
  assert osother == vault.Absent && other.len == 0 && rsother == vault.Absent && second.len == 0
  let denied, deniedproof = vault.fssign reader "owner" vault.OwnerKey digest
  assert denied == vault.Absent && deniedproof.len == 0
  hidden owner "owner"
  hidden owner "writer"
  hidden owner "epoch"
  hidden reader "recipient"
  hidden reader "epoch"
  let a, left = vault.fsworking owner "epoch" vault.PayloadKey
  let b, right = vault.fsworking reader "epoch" vault.PayloadKey
  assert a == vault.Ok && b == vault.Ok && sys.vault.same left right
  let c, commitment = vault.fspublic owner "epoch" vault.EpochKey
  var context = std.fs_wrap.Context { usage = 1, epoch = digest, recipient = sha256 recipient }
  context.filesystem[0] = 1
  let sealed, wrapped = vault.fsenvelope owner "epoch" recipient context
  assert c == vault.Ok && sealed == vault.Ok
  assert vault.fsimport reader "recipient" "epoch" context wrapped commitment == vault.Ok
}

-- Run the AP's confirmation request with the disposable interop account.
-- Before confirmation only the deposited seed and derived signing key exist.
fn accountfixture ap ref std.vault.Link, owner ref std.vault.Link = {
  let missing, _ = std.vault.fsaccount owner
  assert missing == std.vault.Absent
  putaccount ap
  let unconfirmed, _ = std.vault.fsaccount owner
  assert unconfirmed == std.vault.Absent
  confirmaccount ap
}

fn putaccount ap ref std.vault.Link = {
  assert sys.vault.deposit "account-key.1" (vault.accountkey ()) == std.vault.Ok
  assert std.vault.expand ap "account-key.1" "app.playbit.account-key.v1" "app.playbit.account.signing.v1" "signing-key.1" std.vault.Signs == std.vault.Ok
}

fn confirmaccount ap ref std.vault.Link = {
  use std.vault
  var identity = arr 20 byte
  identity[0] = 1
  identity[1] = 1
  for i in 0..16 { identity[2 + i] = byte (16 + i) }
  assert vault.outcome ap (vault.submit ap vault.Confirm vault.Plain "account-key.1" "" identity "") == vault.Ok
}

fn proofs owner ref std.vault.Link, ordinary ref std.vault.Link = {
  use sys.fs.membership std.quic.ed25519
  let denied, _ = std.vault.fsaccount ordinary
  assert denied == std.vault.Invalid
  let status, account = std.vault.fsaccount owner
  assert status == std.vault.Ok && vault.hexsame account.verifier "136b4d60c558365bf1cf3a61e98780d75841cb74613ed93238e109b4b19ba9c5"
  for i in 0..16 { assert account.id[i] == byte (16 + i) }
  var fsid = arr 16 byte
  fsid[0] = 7
  let floor = sha256 "floor"
  var wire = arr 81 byte
  store wire 0 account
  wire[48] = 5
  store wire 49 floor
  var context = std.fs_wrap.Context { }
  let refused, result = std.vault.fsreply (std.vault.fscall owner std.vault.AttestFs std.vault.OwnerKey "" "" context wire "")
  assert refused == std.vault.Invalid && result.len == 0
  var other = account
  other.id[0] = other.id[0] ^ 1
  let stale, _ = std.vault.fsattest owner other std.vault.Device floor
  let untrusted, _ = std.vault.fsattest ordinary account std.vault.Device floor
  assert stale == std.vault.Invalid && untrusted == std.vault.Invalid
  var state = membership.State { }
  var invite = buffer byte
  assert membership.invitelocal fsid floor owner "owner" invite == std.vault.Ok
  assert membership.pin state account invite == std.fs.Ok
  var entry = membership.Enrollment { role = membership.Reader, scope = 1 }
  assert membership.enrolllocal fsid owner "writer" "personal recipient" entry == std.vault.Ok
  let subject = membership.credential fsid account.id entry.writer entry.recipient
  assert ed25519.verify account.verifier (std.vault.fsproof std.vault.Device account.id subject) entry.certificate
  assert !ed25519.verify account.verifier (std.vault.fsproof std.vault.Invitation account.id subject) entry.certificate
  var pending = membership.Pending { }
  var wrapped = arr 1169 byte
  assert membership.sealchallenge fsid state.owner account entry pending wrapped
  assert !membership.sealchallenge fsid state.owner account entry pending wrapped
  var answer = membership.Answer { }
  assert !membership.consume pending entry answer
  assert membership.answerchallenge state owner "writer" "personal recipient" entry wrapped answer == std.vault.Ok
  assert membership.consume pending entry answer && !membership.consume pending entry answer
  assert membership.sealchallenge fsid state.owner account entry pending wrapped
  assert !membership.consume pending entry answer
  wrapped[1168] = wrapped[1168] ^ 1
  assert membership.answerchallenge state owner "writer" "personal recipient" entry wrapped answer == std.vault.Invalid
  sys.vault.retirement.pending = true
  let retiring, _ = std.vault.fsattest owner account std.vault.Possession floor
  assert retiring == std.vault.Absent
  sys.vault.retirement.pending = false
}

-- Fill the ordinary rows left by the fixture, respecting each program's
-- own quota. The filesystem must still be able to use every reserved row.
fn capacity owner ref std.vault.Link = {
  use sys.vault
  for label in 0..4 {
    var c = vault.Compartment { }
    push c.label (byte (65 + label))
    vault.enter c
    for n in 0..vault.ITEMS {
      let added = vault.stagerow c (encode n) vault.DATA 0 "x" false
      if added == std.vault.Full then break
      assert added == std.vault.Ok
    }
  }
  for row in vault.kept.rows { assert row.used }
  var overflow = vault.Compartment { }
  push overflow.label 90
  vault.enter overflow
  assert vault.stagerow overflow "extra" vault.DATA 0 "x" false == std.vault.Full
  var used = 0
  for row in vault.kept.filesystem { if row.used then used = used + 1 }
  assert used < vault.FS_ITEMS
  for n in used..vault.FS_ITEMS {
    let name = encode n
    assert std.vault.fsgenerate owner name std.vault.EpochKey == std.vault.Ok
    let status, commitment = std.vault.fspublic owner name std.vault.EpochKey
    assert status == std.vault.Ok && commitment.len == 32
  }
  assert std.vault.fsgenerate owner "extra" std.vault.EpochKey == std.vault.Full
  for row in vault.kept.filesystem { assert row.used }
}

fn waiting grant std.fs.Session, info std.fs.FileInfo -> std.fs.Status = {
  var s = grant
  std.fs.wait s std.fs.FileRef { info.filesystem, info.file } info.revision
}

fn listening grant std.fs.Session, l std.fs.Token -> std.fs.Status = {
  var s = grant
  std.fs.waitlist s l
}

-- No service request wakes the old sessions after sign-out. Those asleep in
-- a wait are refused and the idle ones close. Then reacquire every file
-- handle from the new selection.
fn lifecycle root ref std.fs.Root, ap ref std.vault.Link = {
  use std.fs
  var sessions = arr sys.fs.SESSIONS opt fs.Session
  var waits = arr sys.fs.SESSIONS opt task fs.Status
  for i in 0..sys.fs.SESSIONS {
    let status, fresh = fs.readonly root 1
    assert status == fs.Ok
    var session = try fresh
    let file = fs.lookup session 1
    assert file.status == fs.Ok && (fs.info session file.file).info.file == 1
    if i % 2 == 0 then sessions[i] = Some session else if i % 4 == 1 then {
      let l = fs.list session file.file
      assert l.status == fs.Ok
      waits[i] = Some (spawn coro listening session l.file)
    } else waits[i] = Some (spawn coro waiting session file.info)
  }
  yield ()
  let full, _ = fs.session root
  assert full == fs.Full
  assert std.vault.forget ap "identity" == std.vault.Ok
  for i in 0..sys.fs.SESSIONS {
    if let wait = waits[i] then assert try await wait == fs.Denied else if let existing = sessions[i] then {
      var old = existing
      if let rx = old.rx then {
        if let _ = recv rx then panic "idle session returned an unsolicited reply"
      } else panic "missing reply channel"
    } else panic "missing old session"
  }
  let denied, _ = fs.readonly root 1
  assert denied == fs.Denied
  putaccount ap
  confirmaccount ap
  let status, fresh = fs.session root
  assert status == fs.Ok
  var session = try fresh
  assert (fs.open session "new" fs.WRITE (fs.any ())).status == fs.Denied
  for _ in 0..sys.fs.HANDLES {
    let file = fs.lookup session 1
    assert file.status == fs.Ok && (fs.info session file.file).info.file == 1
  }
}

-- Run the client on its own coroutine data stacks while the in-cell vault
-- serves its channels. Production runs those two endpoints in separate cells.
-- Retain every supported epoch with the device and owner slots already
-- present. Cold unlock recalculates ordinary sync quotas before our grant.
fn exercise initial prog rchan fs_mount_member.Setup -> int = {
  legacy ()
  let existing = sys.vault.kept.version
  sys.vault.unlock (vault.devicesecret 29)
  assert sys.vault.state == sys.vault.Open
  var owner = compartment sys.vault.GRANT_FILESYSTEM None
  var reader = compartment sys.vault.GRANT_PROGRAM None
  assert sys.vault.compartments[sys.vault.PROGRAM_SLOTS].filesystem
  assert !sys.vault.compartments[1].filesystem
  if existing == 0 then {
    assert sys.vault.kept.version == sys.vault.VERSION
    first owner reader
  } else assert existing == sys.vault.MEMBERSHIP_VERSION
  persisted owner reader
  var ap = compartment sys.vault.GRANT_ACCOUNT None
  if existing == 0 then {
    assert std.vault.fsgenerate owner "personal recipient" std.vault.RecipientKey == std.vault.Ok
    accountfixture ap owner
  }
  proofs owner reader
  for n in 0..sys.fs.epoch_wire.CLOSES + 1 {
    let name = sha256 (encode n)
    if existing == 0 then assert std.vault.fsgenerate owner name std.vault.EpochKey == std.vault.Ok
    let status, public = std.vault.fspublic owner name std.vault.EpochKey
    assert status == std.vault.Ok && public.len == 32
  }
  let marker, _ = std.vault.get owner "mounted reader"
  assert marker == std.vault.Ok || marker == std.vault.Absent
  let replacement, progress = std.vault.get owner "replacement mounted"
  assert replacement == std.vault.Ok || replacement == std.vault.Absent
  var phase = if marker == std.vault.Ok then 2 else if existing != 0 then 1 else 0
  if replacement == std.vault.Ok then {
    let joined = sys.vault.same progress "joined"
    let rotated = sys.vault.same progress "rotated"
    assert joined || rotated
    phase = if joined then 3 else 4
  }
  let setup, inbox = channel fs_mount_member.Setup
  let sessions = phase == 4
  let program = if sessions then prog fs_member_sessions.main else if phase == 3 then prog fs_reader_rotation.main else if phase == 2 then prog fs_member_replace.main else initial
  let child = try spawn prog program "filesystem" inbox
  let ready, waiting = channel bool
  let advance, resume = channel bool
  let notify, notices = channel std.vault.FsNotice 2
  if sessions then {
    owner = compartment sys.vault.GRANT_FILESYSTEM (Some (clone notify))
    try send notify std.vault.FsNotice { Some (clone owner.out), Some (clone owner.inbox) }
  }
  let attach, requests = channel std.fs.Attach 1
  try send setup fs_mount_member.Setup { phase, std.vault.share owner, ready, resume, Some notices, Some requests }
  if phase == 4 then {
    var root = std.fs.Root { attach }
    lifecycle root ap
  } else {
    assert try recv waiting
    if phase == 1 then assert std.vault.put owner "mounted reader" "1" == std.vault.Ok
    if phase == 2 then assert std.vault.put owner "replacement mounted" "joined" == std.vault.Ok
    if phase == 3 then assert std.vault.put owner "replacement mounted" "rotated" == std.vault.Ok
    try send advance true
    assert try recv waiting
  }
  drop child
  if sessions then {
    var renewed = compartment sys.vault.GRANT_FILESYSTEM None
    capacity renewed
  }
  if phase == 0 then print "vault_member: writer admitted and signed rotation staged\n"
  if phase == 1 then print "vault_member: recovered rotation and retained the reader roster\n"
  if phase == 2 then print "vault_member: replaced both device keys and received fresh historical wraps\n"
  if phase == 3 then print "vault_member: continuing reader imported and replayed its successor wrap\n"
  if phase == 4 then print "vault_member: reopened encrypted rosters offline and required a fresh session after signing back in\n"
  0
}

fn main = {
  let fixture = spawn coro exercise (prog fs_mount_member.main)
  assert try await fixture == 0
}
