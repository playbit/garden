-- This one-shot filesystem boot role has exclusive access to the mount.
-- Only the selected, confirmed account can found a filesystem here.
fn status s std.vault.Status -> std.fs.Status = {
  use std.vault std.fs
  match s {
    vault.Ok => fs.Ok
    vault.Absent => fs.Denied
    vault.Locked => fs.Denied
    vault.Closed => fs.Unavailable
    vault.Exists => fs.Conflict
    vault.Full => fs.Full
    vault.Damaged => fs.Damaged
    vault.Invalid => fs.Denied
  }
}

-- Before the owner pin commits, a different explicit creation request may
-- use the same empty archive. Its draft policy and keys have separate names.
fn identity archive arr 16 byte, account std.vault.FsAccount, first int, last int -> arr 16 byte = {
  var bytes = buffer byte
  membership.append bytes "garden.fs.create.v1\0"
  membership.append bytes archive
  membership.append bytes (encode account)
  membership.append bytes (encode first)
  membership.append bytes (encode last)
  let digest = sha256 bytes
  try decode arr 16 byte digest[0..16]
}

type Founder = rec
  account std.vault.FsAccount,
  owner std.fs.Digest,
  writer std.fs.Digest,
  recipient std.fs.Digest,
  epochkey std.fs.Digest,
  stamp std.vault.FsStamp

fn prepare keeper ref std.vault.Link, f ref Founder -> std.fs.Status = {
  use membership.journal std.vault
  f.owner = journal.keyname filesystem f.account.id vault.OwnerKey
  f.writer = journal.keyname filesystem f.account.id vault.WriterKey
  f.recipient = journal.keyname filesystem f.account.id vault.RecipientKey
  f.epochkey = journal.keyname filesystem f.account.id vault.EpochKey
  var roles = arr 4 vault.FsRole
  roles[0] = vault.OwnerKey
  roles[1] = vault.WriterKey
  roles[2] = vault.RecipientKey
  roles[3] = vault.EpochKey
  for role in roles {
    let name = journal.keyname filesystem f.account.id role
    let made = vault.fsgenerate keeper name role
    if made != vault.Ok && made != vault.Exists then return status made
  }
  let checked, stamp = vault.fsstamp keeper f.account.id f.writer f.recipient
  f.stamp = stamp
  status checked
}

-- The pin is the only publication point. A regular mount can now replay
-- this signed policy and open its addressed roster without another boot here.
fn found keeper ref std.vault.Link, f ref Founder, first int, last int -> std.fs.Status = {
  use membership.journal std.vault std.fs membership.box
  var e = membership.Enrollment { role = membership.Writer, scope = 1, first = first, last = last }
  let enrolled = membership.enrolllocal filesystem keeper f.writer f.recipient e
  if enrolled != vault.Ok then return status enrolled
  if !blobs.same e.account f.account.id then return fs.Denied
  var roster = buffer byte
  membership.append roster "GRDNROS1"
  membership.append roster (encode (u32 1))
  membership.append roster (encode (u32 0))
  membership.append roster (encode e)
  let got, commitment = vault.fspublic keeper f.epochkey vault.EpochKey
  if got != vault.Ok then return status got
  if commitment.len != 32 then return fs.Damaged
  let record = membership.Record { load u64 "GRDNPOL1" 0, filesystem, 1, arr 32 byte, sha256 "", sha256 roster, try decode fs.Digest commitment }
  let head = sha256 (encode record)
  var invite = buffer byte
  let invited = membership.invitelocal filesystem head keeper f.owner invite
  if invited != vault.Ok then return status invited
  let pinned = membership.pin journal.current f.account invite
  if pinned != fs.Ok then return pinned
  var signed = buffer byte
  let signedby = membership.signedpolicy record keeper f.owner signed
  if signedby != vault.Ok then return status signedby
  var next = membership.Policy { }
  var event = buffer byte
  let verified = membership.policy journal.current signed "" next event
  if verified != fs.Ok then return verified
  let staged = membership.install journal.current next
  if staged != fs.Ok then return staged
  let id = membership.credential filesystem f.account.id e.writer e.recipient
  var ctx = std.fswrap.Context { filesystem, head, id, std.fswrap.EPOCH_SECRET }
  let wrapped, bytes = vault.fsenvelope keeper f.epochkey e.recipient ctx
  if wrapped != vault.Ok then return status wrapped
  if bytes.len != journal.WRAP then return fs.Damaged
  let wrap = try decode arr 1169 byte bytes
  var cipher = buffer byte
  let sealed = box.seal keeper f.epochkey filesystem head box.Roster roster cipher
  if sealed != vault.Ok then return status sealed
  var directory = buffer vault.FsAccount
  push directory f.account
  let retained = journal.retainroster keeper head wrap cipher directory
  if retained != fs.Ok then return retained
  let saved = journal.putpolicy signed "" false
  if saved != fs.Ok then return saved
  let checked, live = vault.fsstamp keeper f.account.id f.writer f.recipient
  if checked != vault.Ok || !blobs.same live.revision f.stamp.revision then return fs.Denied
  journal.bind f.account invite
}

fn create keeper ref std.vault.Link, archive arr 16 byte, first int, last int -> std.fs.Status = {
  use membership.journal std.fs
  if first < 2 || last < first || last == 9223372036854775807 || blobs.same archive (arr 16 byte) then return fs.Invalid
  let ready, account = std.vault.fsaccount keeper
  if ready != std.vault.Ok then return status ready
  let fsid = identity archive account first last
  if journal.current.pinned then {
    if !blobs.same journal.current.fs fsid || !blobs.same journal.current.origin account.id then return fs.Conflict
  } else {
    if history.len != 0 || epocharchive.active () then return fs.Conflict
    filesystem = fsid
    publication.domains[0] = fsid
    var founder = Founder { account = account }
    let prepared = prepare keeper founder
    if prepared != fs.Ok then return prepared
    let published = found keeper founder first last
    if published != fs.Ok then return published
    let replayed = journal.replay ()
    if replayed != fs.Ok then return replayed
  }
  var subject = journal.Subject { }
  let granted = journal.grant keeper subject 1 true
  if granted == fs.Ok && !blobs.same (encode subject.account) (encode account) then return fs.Denied
  granted
}

fn provision m ref Mount -> std.fs.Status = {
  if m.error != 0 then return fs.status (blobs.failure m.error)
  if let storage = m.archive then {
    let opened = recordmount storage
    if opened != 0 then return fs.status (blobs.failure opened)
  } else return std.fs.Unavailable
  let restored = restore m std.fs.Ok
  if restored != std.fs.Ok then return restored
  if let notices = m.notices then if let first = recv notices then {
    var grant = first
    if let tx = grant.out then if let rx = grant.inbox then {
      var keeper = std.vault.link tx rx
      return create keeper m.filesystem m.first m.last
    }
  }
  std.fs.Denied
}

-- This boot's fsids grants the writer's whole interval. It issues no
-- births. Subsequent regular boots receive slices from the host ledger.
fn main = {
  use std.fs
  let _, boot = endpoint Mount
  var m = try recv boot
  let result = provision m
  if result == fs.Ok then {
    print "fs: private filesystem ready\n"
  } else if result == fs.Denied then {
    print "fs: private filesystem creation needs the confirmed owner's unlocked vault\n"
  } else if result == fs.Invalid then {
    print "fs: private filesystem creation needs a valid founding File ID interval\n"
  } else if result == fs.Conflict then {
    print "fs: private filesystem creation conflicts with the existing archive\n"
  } else print "fs: private filesystem creation refused, status " (int (u32 result)) "\n"
  let _, idle = channel fs.Attach
  var source = idle
  if let root = m.source then source = root
  loop {
    let a = select {
      recv m.root request => request
      recv source request => request
    }
    if a.acknowledge then {
      select {
        send a.tx fs.Reply { status = fs.Denied } => { }
        default => { }
      }
    }
  }
}
