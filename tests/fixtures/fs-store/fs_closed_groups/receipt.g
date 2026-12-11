-- A disconnected writer produced a parent and child. Wire order puts
-- sequence 256 before sequence 1. The signed close keeps both groups.
fn group keeper ref std.vault.Link, who sys.fs.membership.journal.Subject, head std.fs.Digest, deps slice sys.fs.epochs.Key -> sys.fs.epochs.Key = {
  use sys.fs sys.fs.membership.journal sys.fs.resolver sys.fs.membership.box
  let child = deps.len == 1
  var mount = arr 2 u64
  mount[0] = 111
  let author = fs.membership.author fs.filesystem who.id mount
  let stamp = resolver.Stamp { (if child then 2 else 1), author, (if child then 256 else 1) }
  var ctx = buffer resolver.Stamp
  if child then push ctx resolver.Stamp { 1, author, 1 }
  let edit = resolver.Edit { stamp = stamp, fs = 1, author = author[0], context = ctx }
  var facts = buffer resolver.Fact
  push facts resolver.Fact { op = resolver.Birth, id = (if child then 51 else 50), parent = (if child then 50 else 1), name = "late", origin = stamp, rank = 1 }
  var key = fs.epochs.Key { publication = fs.publication.token stamp }
  let save = fs.epochs.Save { epoch = head, key = key, deps = deps, edit = edit, count = 1 }
  var signed = buffer byte
  assert journal.signedgroup who head mount 1 0 (fs.epoch_wire.statement save facts) (buffer std.fs.Digest) keeper signed == std.fs.Ok
  key.digest = sha256 signed[0..fs.membership.STATEMENT]
  var sealed = buffer byte
  assert box.seal keeper head fs.filesystem head box.Group signed sealed == std.vault.Ok
  let slot = if child then journal.groupkey fs.filesystem key.digest else sha256 "fixture delayed parent"
  assert journal.write slot sealed true == std.fs.Ok
  key
}

fn members keeper ref std.vault.Link, who sys.fs.membership.journal.Subject, head std.fs.Digest -> buffer byte = {
  var deps = buffer sys.fs.epochs.Key
  let parent = group keeper who head deps
  push deps parent
  let child = group keeper who head deps
  var close = buffer byte
  sys.fs.membership.append close (encode child)
  sys.fs.membership.append close (encode parent)
  close
}

fn recover keeper ref std.vault.Link = {
  use sys.fs.membership.journal sys.fs
  assert fs.epoch_archive.fence == std.fs.Unavailable
  let prior = fs.epoch_archive.records.len
  var who = journal.Subject { }
  assert journal.recovery.recover keeper who == std.fs.Unavailable && fs.epoch_archive.records.len == prior
  assert fs.tree.byid 50 < 0 && fs.tree.byid 51 < 0
  let parent = journal.current.history[1].closed[1]
  let key = journal.groupkey fs.filesystem parent.digest
  var wire = arr 8192 byte
  let n = recordread (sha256 "fixture delayed parent") 0 wire[0..0]
  assert n > 0 && n <= wire.len && fs.archive.readexact (sha256 "fixture delayed parent") 0 wire[0..n] n == std.fs.Ok
  assert journal.write key wire[0..n] true == std.fs.Ok
  assert journal.recovery.recover keeper who == std.fs.Ok
  assert fs.epoch_archive.fence == std.fs.Ok && fs.epoch_archive.records.len == prior + 2
  assert fs.tree.byid 50 >= 0 && fs.tree.byid 51 >= 0
  assert journal.recovery.recover keeper who == std.fs.Ok
  assert fs.epoch_archive.records.len == prior + 2
  assert journal.grant keeper who 1 false == std.fs.Denied
}

fn stage link std.vault.Link -> int = {
  use sys.fs.membership.journal sys.fs.membership std.fs
  var keeper = link
  var who = journal.Subject { }
  assert journal.grant keeper who 1 true == fs.Ok
  let close = members keeper who journal.current.history[0].head
  var policy = try decode membership.Record fs_mount_member.rotation[0..membership.RECORD]
  policy.close = sha256 close
  var signed = buffer byte
  assert membership.signedpolicy policy keeper "owner" signed == std.vault.Ok
  assert journal.putpolicy signed close false == fs.Ok
  0
}

fn cold link std.vault.Link -> int = {
  var keeper = link
  fs_mount_member.restore ()
  recover keeper
  0
}

fn main = {
  let _, input = endpoint fs_mount_member.Setup
  var boot = try recv input
  if boot.phase == 0 then {
    let initial = spawn coro fs_mount_member.mounted 0 (std.vault.share (ref boot.keeper))
    assert try await initial == 0
    let staged = spawn coro stage (std.vault.share (ref boot.keeper))
    assert try await staged == 0
    print "fs_closed_groups: retained dependent groups and the signed close\n"
  } else {
    assert boot.phase == 1
    let restored = spawn coro cold (std.vault.share (ref boot.keeper))
    assert try await restored == 0
    print "fs_closed_groups: recovered both signed groups in dependency order\n"
  }
  try send boot.ready true
  let _ = try recv boot.resume
  try send boot.ready true
}
