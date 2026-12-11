-- Replace both device keys, discard its imported epoch slots, and issue
-- new addressed wraps. The original signed rosters keep their old entries.
-- The previous device verified both historical rosters before replacement.
-- Deliver this device's newest wrap first and check every missing prefix.
fn replace keeper ref std.vault.Link, custody ref sys.fs.membership.journal.Custody = {
  use sys.fs.membership.journal std.vault sys.fs.membership std.fs
  let fsid = journal.current.fs
  let active, account = vault.fsaccount keeper
  assert active == vault.Ok
  let writer = journal.keyname fsid account.id vault.WriterKey
  let recipient = journal.keyname fsid account.id vault.RecipientKey
  let first = journal.current.history[0]
  let second = journal.current.history[1]
  let initial = fs_membership.rosters first.devices[0].entry
  let previous = fs_membership.rosters second.devices[0].entry
  let old = second.devices[0]
  var oldctx = std.fs_wrap.Context { fsid, first.head, old.id, std.fs_wrap.EPOCH_SECRET }
  let sealed, wrap = vault.fsenvelope keeper "epoch" old.entry.recipient oldctx
  assert sealed == vault.Ok
  let original = try decode arr 1169 byte wrap
  assert vault.forget keeper writer == vault.Ok && vault.forget keeper recipient == vault.Ok
  assert vault.forget keeper first.head == vault.Ok && vault.forget keeper second.head == vault.Ok
  assert vault.fsgenerate keeper writer vault.WriterKey == vault.Ok && vault.fsgenerate keeper recipient vault.RecipientKey == vault.Ok
  var fresh = membership.Enrollment { role = membership.Reader, scope = 1 }
  assert membership.enrolllocal fsid keeper writer recipient fresh == vault.Ok
  assert vault.fsimport keeper recipient first.head oldctx original first.record.commitment == vault.Invalid
  assert journal.permits custody 1 false false == fs.Denied
  successor keeper fresh account second.head
  var anchors = buffer vault.FsAccount
  push anchors account
  assert journal.permits custody 1 false false == fs.Denied
  fs_mount_member.retain keeper "epoch" fsid first.head fresh initial anchors
  assert journal.permits custody 1 false false == fs.Denied
  fs_mount_member.retain keeper "next" fsid second.head fresh previous anchors
  assert journal.permits custody 1 false false == fs.Ok
}

-- Install the fresh grant containing certificates from both account keys.
fn successor keeper ref std.vault.Link, fresh ref sys.fs.membership.Enrollment, account std.vault.FsAccount, previous std.fs.Digest = {
  use sys.fs.membership.journal sys.fs.membership std.vault std.fs
  assert vault.fsgenerate keeper "replacement epoch" vault.EpochKey == vault.Ok
  let ready, commitment = vault.fspublic keeper "replacement epoch" vault.EpochKey
  assert ready == vault.Ok
  var founder = membership.Enrollment { role = membership.Writer, scope = 1, first = 800, last = 899 }
  assert std.mldsa.publickey (fs_membership.seed "continuing founder") founder.writer
  assert std.fs_wrap.publickey (fs_membership.seed "continuing recipient") founder.recipient
  founder.account = account.id
  let founderid = membership.credential journal.current.fs account.id founder.writer founder.recipient
  -- The continuing writer still uses a certificate from before the account
  -- rotated its verifier. The replacement reader uses the current key.
  let secret = fs_membership.seed "previous account verifier"
  let expanded = sys.vault.sign.expandseed secret
  let previouskey = vault.FsAccount { account.id, sys.vault.sign.basepoint expanded[0..32] }
  founder.certificate = sys.vault.sign.signature secret (vault.fsproof vault.Device account.id founderid)
  let removed = fs_membership.accountkeys ()
  var gone = membership.Enrollment { account = removed.id, role = membership.Reader, scope = 1 }
  assert std.mldsa.publickey (fs_membership.seed "removed writer") gone.writer
  assert std.fs_wrap.publickey (fs_membership.seed "removed recipient") gone.recipient
  let goneid = membership.credential journal.current.fs removed.id gone.writer gone.recipient
  gone.certificate = sys.vault.sign.signature (fs_membership.seed "account") (vault.fsproof vault.Device removed.id goneid)
  let roster = rotationroster journal.current.fs founder (copy fresh) gone
  let record = membership.Record { load u64 "GRDNPOL1" 0, journal.current.fs, 3, previous, sha256 "", sha256 roster, try decode arr 32 byte commitment }
  var signed = buffer byte
  assert membership.signedpolicy record keeper "owner" signed == vault.Ok
  assert journal.acceptpolicy signed "" false == fs.Ok
  var anchors = buffer vault.FsAccount
  push anchors account
  push anchors removed
  push anchors previouskey
  fs_mount_member.retain keeper "replacement epoch" journal.current.fs (sha256 (encode record)) fresh roster anchors
}

-- Canonical order for the reader, founder, and the account to be removed.
fn rotationroster fsid arr 16 byte, founder sys.fs.membership.Enrollment, reader sys.fs.membership.Enrollment, gone sys.fs.membership.Enrollment -> buffer byte = {
  use sys.fs.membership
  var entries = buffer membership.Enrollment
  push entries founder
  push entries reader
  push entries gone
  var ids = buffer std.fs.Digest
  for e in entries { push ids (membership.credential fsid e.account e.writer e.recipient) }
  var bytes = buffer byte
  membership.append bytes "GRDNROS1"
  membership.append bytes (encode (u32 3))
  membership.append bytes (encode (u32 0))
  for rank in 0..3 {
    for i in 0..3 {
      var lower = 0
      for id in ids { if sys.fs.resolver.names.compare id ids[i] < 0 then lower = lower + 1 }
      if lower == rank then membership.append bytes (encode entries[i])
    }
  }
  bytes
}

-- Relay exactly one request to the real vault. A second request would see
-- a closed channel. This exercises the normal read gate on a warm cache.
fn checkonce requests rchan arr byte, replies wchan arr byte, keeper std.vault.Link -> int = {
  var live = keeper
  let packet = try recv requests
  let q = try decode std.vault.FsRequest packet
  assert q.op == std.vault.StampFs && q.data.len == 16
  let status, stamp = std.vault.fsstamp live (try decode arr 16 byte q.data) q.name q.to
  var answer = std.vault.FsReply { serial = q.serial, status = status }
  for b in encode stamp { push answer.data b }
  try send replies (encode answer)
  0
}

fn warm keeper ref std.vault.Link, identity sys.fs.membership.journal.Subject = {
  use sys.fs.membership.journal
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  let proxy = spawn coro checkonce requests replies (std.vault.share keeper)
  var c = journal.Custody { link = Some (std.vault.link tx rx), subject = identity }
  assert journal.permits c 1 false false == std.fs.Ok
  assert try await proxy == 0
}

fn main = {
  use sys.fs.membership.journal
  let _, incoming = endpoint fs_mount_member.Setup
  var setup = try recv incoming
  assert setup.phase == 2
  fs_mount_member.restore ()
  assert journal.current.count == 2
  var custody = journal.Custody { link = Some (std.vault.share (ref setup.keeper)) }
  assert journal.permits custody 1 false false == std.fs.Ok
  warm (ref setup.keeper) custody.subject
  replace (ref setup.keeper) custody
  try send setup.ready true
  let _ = try recv setup.resume
  try send setup.ready true
}
