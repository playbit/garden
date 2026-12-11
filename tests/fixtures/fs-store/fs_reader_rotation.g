-- Model the owner's GRDNROT1 message independently of the production encoder.
-- Only the addressed hybrid wrap can install the receiver's successor slot.
fn advance keeper ref std.vault.Link, reader sys.fs.membership.Enrollment, founder std.fs.Digest, removed arr 16 byte = {
  use sys.fs sys.fs.membership sys.fs.membership.journal sys.fs.invite.change sys.fs.invite.removal std.vault
  let fsid = journal.current.fs
  let previous = journal.current.history[2].head
  let id = membership.credential fsid reader.account reader.writer reader.recipient
  var roster = buffer byte
  assert change.roster founder 2 removed None 900 999 roster
  assert vault.fsgenerate keeper "notice epoch" vault.EpochKey == vault.Ok
  let ready, commitment = vault.fspublic keeper "notice epoch" vault.EpochKey
  assert ready == vault.Ok
  let record = membership.Record { load u64 "GRDNPOL1" 0, fsid, 4, previous, sha256 "", sha256 roster, try decode std.fs.Digest commitment }
  let head = sha256 (encode record)
  var signed = buffer byte
  assert membership.signedpolicy record keeper "owner" signed == vault.Ok
  var cipher = buffer byte
  assert membership.box.seal keeper "notice epoch" fsid head membership.box.Roster roster cipher == vault.Ok
  var ctx = std.fs_wrap.Context { fsid, head, id, std.fs_wrap.EPOCH_SECRET }
  let made, wrap = vault.fsenvelope keeper "notice epoch" reader.recipient ctx
  assert made == vault.Ok
  var contents = buffer byte
  membership.append contents (encode (u32 signed.len))
  membership.append contents (sha256 cipher)
  membership.append contents removed
  membership.append contents founder
  membership.append contents (encode (int 900))
  membership.append contents (encode (int 999))
  membership.append contents signed
  membership.append contents id
  membership.append contents wrap
  let notice = message keeper fsid previous contents cipher
  let omitted = message keeper fsid previous contents[0..contents.len - 32 - journal.WRAP] cipher
  var rejected = arr 32 byte
  assert !removal.apply keeper journal.current.origin previous omitted rejected && journal.current.count == 3
  let text = "continuing reader after rotation"
  var pin = sys.fs.transfer.carrier (sha256 text) text.len
  assert fs.transfer.retain text pin true == fs.blobs.Ok
  let opened, sender = fs.private_blob.keys keeper "notice epoch" fsid head
  assert opened == vault.Ok
  var domain = sender
  let sealed, object = fs.private_blob.seal domain pin
  assert sealed == fs.blobs.Ok
  assert journal.write (sha256 "fixture: successor ciphertext") object true == std.fs.Ok
  assert vault.forget keeper "notice epoch" == vault.Ok
  let missing, _ = fs.private_blob.keys keeper head fsid head
  assert missing != vault.Ok
  for _ in 0..2 {
    var accepted = arr 32 byte
    assert removal.apply keeper journal.current.origin previous notice accepted
    assert fs.blobs.same accepted head && journal.current.count == 4
  }
  reopen keeper
}

fn message keeper ref std.vault.Link, fsid arr 16 byte, previous std.fs.Digest, contents str, cipher str -> buffer byte = {
  use sys.fs.membership std.vault
  var boxed = buffer byte
  assert membership.box.seal keeper previous fsid previous membership.box.Transition contents boxed == vault.Ok
  var notice = buffer byte
  membership.append notice "GRDNROT1"
  membership.append notice (encode (u32 boxed.len))
  membership.append notice boxed
  membership.append notice cipher
  notice
}

fn reopen keeper ref std.vault.Link = {
  use sys.fs sys.fs.membership.journal
  var c = journal.Custody { link = Some (std.vault.share keeper) }
  assert journal.permits c 1 false false == std.fs.Ok && journal.permits c 1 false true == std.fs.Denied
  let head = journal.current.history[3].head
  let ready, fresh = fs.private_blob.keys keeper head journal.current.fs head
  assert ready == std.vault.Ok
  var domain = fresh
  var object = arr 32 byte
  assert recordread (sha256 "fixture: successor ciphertext") 0 object == object.len
  let text = "continuing reader after rotation"
  var expected = sys.fs.transfer.carrier (sha256 text) text.len
  var offline = fs.shared.Provider { }
  var file = fs.private_blob.open domain object expected.descriptor offline
  assert file.status == fs.blobs.Ok
  var read = arr 32 byte
  assert fs.blobs.read (ref file.pin) 0 read[0..text.len] == fs.blobs.Ok && fs.blobs.same read[0..text.len] text
}

fn main = {
  use sys.fs sys.fs.membership sys.fs.membership.journal
  let _, inbox = endpoint fs_mount_member.Setup
  var setup = try recv inbox
  fs_mount_member.restore ()
  assert journal.current.count == 3
  var self = journal.Subject { }
  assert journal.grant (ref setup.keeper) self 1 false == std.fs.Ok
  var prior = journal.current.history[2]
  let entry = prior.devices[membership.device prior self.id].entry
  var founder = arr 32 byte
  for device in prior.devices { if device.entry.role == membership.Writer then founder = device.id }
  let removed = fs_membership.accountkeys ()
  advance (ref setup.keeper) entry founder removed.id
  try send setup.ready true
  let _ = try recv setup.resume
  try send setup.ready true
}
