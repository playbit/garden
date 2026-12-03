-- Replace both device keys, discard its imported epoch slots, and issue
-- new addressed wraps. The original signed rosters keep their old entries.
fn replace keeper ref std.vault.Link = {
  use sys.fs.membership.journal std.vault sys.fs.membership std.fs
  let fsid = journal.current.fs
  let active, account = vault.fsaccount keeper
  assert active == vault.Ok
  let writer = journal.keyname fsid account.id vault.WriterKey
  let recipient = journal.keyname fsid account.id vault.RecipientKey
  let first = journal.current.history[0]
  let second = journal.current.history[1]
  let initial = fsmembership.rosters first.devices[0].entry
  let previous = fsmembership.rosters second.devices[0].entry
  let old = second.devices[0]
  var oldctx = std.fswrap.Context { fsid, first.head, old.id, std.fswrap.EPOCH_SECRET }
  let sealed, wrap = vault.fsenvelope keeper "epoch" old.entry.recipient oldctx
  assert sealed == vault.Ok
  let original = try decode arr 1169 byte wrap
  assert vault.forget keeper writer == vault.Ok && vault.forget keeper recipient == vault.Ok
  assert vault.forget keeper first.head == vault.Ok && vault.forget keeper second.head == vault.Ok
  assert vault.fsgenerate keeper writer vault.WriterKey == vault.Ok && vault.fsgenerate keeper recipient vault.RecipientKey == vault.Ok
  var fresh = membership.Enrollment { role = membership.Reader, scope = 1 }
  assert membership.enrolllocal fsid keeper writer recipient fresh == vault.Ok
  assert vault.fsimport keeper recipient first.head oldctx original first.record.commitment == vault.Invalid
  var custody = journal.Custody { Some (vault.share keeper) }
  assert journal.permits custody 1 false false == fs.Denied
  assert vault.fsgenerate keeper "replacement epoch" vault.EpochKey == vault.Ok
  let ready, commitment = vault.fspublic keeper "replacement epoch" vault.EpochKey
  assert ready == vault.Ok
  let roster = fsmembership.rosters fresh
  let record = membership.Record { load u64 "GRDNPOL1" 0, fsid, 3, second.head, sha256 "", sha256 roster, try decode arr 32 byte commitment }
  var signed = buffer byte
  assert membership.signedpolicy record keeper "owner" signed == vault.Ok
  assert journal.acceptpolicy signed "" false == fs.Ok
  var anchors = buffer vault.FsAccount
  push anchors account
  fsmountmember.retain keeper "epoch" fsid first.head fresh initial anchors
  fsmountmember.retain keeper "next" fsid second.head fresh previous anchors
  assert journal.permits custody 1 false false == fs.Denied
  fsmountmember.retain keeper "replacement epoch" fsid (sha256 (encode record)) fresh roster anchors
  assert journal.permits custody 1 false false == fs.Ok
}

fn main = {
  use sys.fs.membership.journal
  let _, incoming = endpoint fsmountmember.Setup
  var setup = try recv incoming
  assert setup.phase == 2
  fsmountmember.restore ()
  assert journal.current.count == 2
  var custody = journal.Custody { Some (std.vault.share (ref setup.keeper)) }
  assert journal.permits custody 1 false false == std.fs.Ok
  replace (ref setup.keeper)
  try send setup.ready true
  let _ = try recv setup.resume
  try send setup.ready true
}
