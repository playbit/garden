-- The first reader joins an owner-only filesystem. The operator reserves a
-- fresh birth interval for the continuing writer before this one-shot boot.
fn eligible self membership.journal.Subject, first int, last int -> bool = {
  use membership.journal
  if !blobs.same self.account.id journal.current.origin || journal.current.count != 1 || first < 2 || last < first || last == 9223372036854775807 then return false
  let prior = ref journal.current.history[0]
  if !prior.complete || prior.devices.len != 1 || !blobs.same prior.openedfor self.id || !blobs.same prior.devices[0].id self.id then return false
  let founder = prior.devices[0].entry
  founder.role == membership.Writer && founder.scope == 1 && (last < founder.first || first > founder.last)
}

fn roster keeper ref std.vault.Link, self membership.journal.Subject, entry ref membership.Enrollment, first int, last int, out ref buffer byte -> bool = {
  if !eligible self first last then return false
  var founder = membership.journal.current.history[0].devices[0].entry
  if entry.role != membership.Reader || entry.scope != 1 || entry.first != 0 || entry.last != 0 || entry.reserved != 0 then return false
  let signed, certificate = std.vault.fsattest keeper self.account std.vault.Device self.id
  if signed != std.vault.Ok then return false
  founder.certificate = certificate
  founder.first = first
  founder.last = last
  let id = membership.credential membership.journal.current.fs entry.account entry.writer entry.recipient
  membership.append out "GRDNROS1"
  membership.append out (encode (u32 2))
  membership.append out (encode (u32 0))
  if resolver.names.compare self.id id < 0 then {
    membership.append out (encode founder)
    membership.append out (encode (copy entry))
  } else {
    membership.append out (encode (copy entry))
    membership.append out (encode founder)
  }
  true
}

-- A membership change never decides between conflicting writes or omits an
-- unresolved publication. Preserve every group in the open epoch.
fn closebytes head std.fs.Digest, out ref buffer byte -> bool = {
  if epoch_archive.fence != std.fs.Ok || !blobs.same epoch_archive.selected.head head then return false
  var sorted = buffer epoch_wire.STATEMENTS epochs.Key
  for saved in epoch_archive.saves {
    if !blobs.same saved.epoch head then {
      if membership.slot membership.journal.current saved.epoch < 0 then return false
      continue
    }
    if !epochs.contains epoch_archive.selected.admitted saved.key then return false
    push sorted saved.key
    var i = sorted.len - 1
    let id = encode saved.key.publication
    while i > 0 && resolver.names.compare (encode sorted[i - 1].publication) id > 0 {
      sorted[i] = sorted[i - 1]
      i = i - 1
    }
    sorted[i] = saved.key
  }
  for member in sorted { membership.append out (encode member) }
  true
}

-- One candidate slot for this predecessor, including after interrupted attempts.
-- Verify the staged successor without changing the live mount or consuming
-- a vault slot for an uncommitted head.
fn publish keeper ref std.vault.Link, self membership.journal.Subject, accepted std.vault.FsAccount, entry ref membership.Enrollment, first int, last int, committed ref arr 32 byte -> std.fs.Status = {
  if !blobs.same self.account.id membership.journal.current.origin || !blobs.same accepted.id entry.account then return std.fs.Denied
  var plain = buffer byte
  if !roster keeper self entry first last plain then return std.fs.Conflict
  var directory = buffer std.vault.FsAccount
  push directory self.account
  push directory accepted
  transition keeper self plain directory committed
}

fn transition keeper ref std.vault.Link, self membership.journal.Subject, plain str, directory slice std.vault.FsAccount, committed ref arr 32 byte -> std.fs.Status = {
  use membership.journal std.fs
  let number = journal.current.count + 1
  if number < 2 || number > epoch_wire.CLOSES + 1 then return fs.Full
  let previous = journal.current.history[number - 2].head
  var transaction = buffer byte
  let prepared = candidate keeper self plain directory transaction
  if prepared != fs.Ok then return prepared
  let fresh = journal.writerstamp self previous 1 keeper
  if fresh != fs.Ok then return fresh
  let saved = journal.write (journal.reader.key number) transaction true
  if saved != fs.Ok then return saved
  let applied = journal.reader.materialize number transaction
  if applied != fs.Ok then return applied
  let start = journal.reader.HEADER
  let end = start + int (load u32 transaction 8)
  let replayed = journal.acceptpolicy transaction[start..start + journal.SIGNED] transaction[start + journal.SIGNED..end] true
  if replayed != fs.Ok then return replayed
  var mounted = self
  let allowed = journal.grant keeper mounted 1 true
  if allowed == fs.Ok then committed = try decode fs.Digest transaction[48..80]
  allowed
}

-- Only the finished admission record stays live during durable publication.
fn candidate keeper ref std.vault.Link, self membership.journal.Subject, plain str, directory slice std.vault.FsAccount, transaction ref buffer byte -> std.fs.Status = {
  use membership.journal std.vault std.fs membership.box
  let number = journal.current.count + 1
  let index = membership.device (ref journal.current.history[number - 2]) self.id
  if index < 0 || !blobs.same self.account.id journal.current.origin then return fs.Denied
  let founder = journal.current.history[number - 2].devices[index].entry
  let previous = journal.current.history[number - 2].head
  var close = buffer byte
  if !closebytes previous close then return fs.Conflict
  let fsid = journal.current.fs
  let owner = journal.keyname fsid self.account.id vault.OwnerKey
  var slot = buffer byte
  membership.append slot "garden.fs.successor.secret.v1"
  membership.append slot fsid
  membership.append slot previous
  let candidate = sha256 slot
  let made = vault.fsgenerate keeper candidate vault.EpochKey
  if made != vault.Ok && made != vault.Exists then return create.status made
  let got, commitment = vault.fspublic keeper candidate vault.EpochKey
  if got != vault.Ok then return create.status got
  let record = membership.Record { load u64 "GRDNPOL1" 0, fsid, u64 number, previous, sha256 close, sha256 plain, try decode fs.Digest commitment }
  var signed = buffer byte
  let signing = membership.signedpolicy record keeper owner signed
  if signing != vault.Ok then return create.status signing
  let head = sha256 (encode record)
  let checked = checkpolicy signed close head plain directory
  if checked != fs.Ok then return checked
  var ctx = std.fs_wrap.Context { fsid, head, self.id, std.fs_wrap.EPOCH_SECRET }
  let wrapped, bytes = vault.fsenvelope keeper candidate founder.recipient ctx
  if wrapped != vault.Ok then return create.status wrapped
  var cipher = buffer byte
  let sealed = box.seal keeper candidate fsid head box.Roster plain cipher
  if sealed != vault.Ok then return create.status sealed
  if bytes.len != journal.WRAP then return fs.Damaged
  var header = arr journal.reader.HEADER byte
  store header 0 (load u64 "GRDNRDR1" 0)
  store header 8 (u32 (signed.len + close.len))
  store header 12 (u32 (16 + 48 * directory.len + bytes.len + cipher.len))
  store header 16 self.id
  store header 48 head
  membership.append transaction header
  membership.append transaction signed
  membership.append transaction close
  membership.append transaction "GRDNRST1"
  membership.append transaction (encode (u32 directory.len))
  membership.append transaction (encode (u32 cipher.len))
  for account in directory { membership.append transaction (encode account) }
  membership.append transaction bytes
  membership.append transaction cipher
  trim cipher
  trim signed
  trim close
  fs.Ok
}

-- The signed number has to be the next slot. Policy can record a fork
-- only for an already occupied slot, which preflight must never mutate.
fn checkpolicy signed str, close str, head std.fs.Digest, plain str, directory slice std.vault.FsAccount -> std.fs.Status = {
  let state = ref membership.journal.current
  if signed.len != membership.journal.SIGNED || load u64 signed 24 != u64 (state.count + 1) then return std.fs.Stale
  var next = membership.Policy { }
  var event = buffer byte
  let checked = membership.policy state signed close next event
  if checked != std.fs.Ok then return checked
  if !blobs.same next.head head then return std.fs.Damaged
  var devices = buffer membership.DEVICES membership.Device
  membership.readroster state state.count next.record.roster plain directory devices
}

fn replace keeper ref std.vault.Link, self membership.journal.Subject, accepted std.vault.FsAccount, entry ref membership.Enrollment, lost std.fs.Digest, first int, last int, published ref arr 32 byte -> bool = {
  if !evidence.available membership.consent.Accounts { self.account, accepted } then return false
  let target = accepted.id
  let index = membership.journal.current.count - 1
  let replacing = Some change.Replacement { lost, copy entry }
  var plain = buffer byte
  if !change.roster self.id index target replacing first last plain then return false
  var directory = buffer std.vault.FsAccount
  change.directory (ref membership.journal.current.history[index]) target (Some lost) directory
  change.add directory accepted
  transition keeper self plain directory published == std.fs.Ok
}
