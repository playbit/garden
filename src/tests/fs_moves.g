-- Compare pinned and current views through the cell's public endpoints.
fn reader s ref std.fs.Session, path str -> std.fs.Result = {
  use std.fs
  let r = fs.open s path fs.READ (fs.any ())
  assert r.status == fs.Ok
  r
}

fn samebody a std.fs.FileInfo, b std.fs.FileInfo -> bool = a.file == b.file && sys.fs.blobs.same a.filesystem b.filesystem && sys.fs.blobs.same a.blob b.blob && sys.fs.blobs.same a.descriptor b.descriptor

fn check s ref std.fs.Session, path str, info std.fs.FileInfo, bytes str = {
  use std.fs
  let r = reader s path
  let byid = fs.lookup s info.file
  assert byid.status == fs.Ok && samebody byid.info info && samebody r.info info
  assert fs.same r.info.revision info.revision && fs.same byid.info.revision info.revision
  fs_client.reads s r.file bytes
  fs_namespace.release s byid.file
  fs_namespace.release s r.file
}

fn missing s ref std.fs.Session, path str = {
  use std.fs
  assert (fs.open s path fs.READ (fs.any ())).status == fs.Missing
}

fn listing s ref std.fs.Session, parent std.fs.Token -> std.fs.Token = {
  let r = std.fs.list s parent
  assert r.status == std.fs.Ok
  r.file
}

fn listed s ref std.fs.Session, iter std.fs.Token, name str, want std.fs.FileInfo = {
  let r = fs_namespace.entry s iter name
  assert samebody r.info want && std.fs.same r.info.revision want.revision
  fs_namespace.release s r.file
}

fn end s ref std.fs.Session, iter std.fs.Token = {
  let last = std.fs.next s iter
  assert last.status == std.fs.End
  fs_namespace.release s iter
}

-- Start the traversal only after the move, recursive delete and path reuse.
fn drafts service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs sys.fs.blobs
  let initial = fs_client.save s "Drafts" "first" 1
  let old = reader s "Drafts"
  let mapped, _, bytes = fs.mapping s old.file
  assert mapped == fs.Ok
  let report = fs_client.save s "Drafts/report" "report" 2
  let notes = fs_client.save s "Drafts/old-notes" "notes" 3
  let log = fs_client.save s "Drafts/old-notes/log" "log" 30
  let replaced = fs_client.save s "Drafts" "folder" 4
  assert initial.file == replaced.file && !blobs.same initial.blob replaced.blob
  let archive = fs_client.save s "Archive" "archive" 5
  let admitted, snapshot = fs.snapshot service initial.file
  assert admitted == fs.Ok
  let children = listing s old.file
  listed s children "old-notes" notes
  let before = listing s root.file
  listed s before "Archive" archive
  let later = fs_client.save s "Z" "later" 31
  let moved = fs.move s old root "Archive/Filed" 0 (fs_client.id 6)
  assert moved.status == fs.Ok && samebody moved.info replaced
  missing s "Drafts"
  check s "Archive/Filed" moved.info "folder"
  check s "Archive/Filed/report" report "report"
  check s "Archive/Filed/old-notes" notes "notes"
  var archivegrant = fs_namespace.delegated service archive.file
  check (ref archivegrant) "Filed" moved.info "folder"
  check (ref archivegrant) "Filed/old-notes/log" log "log"
  drop archivegrant
  listed s before "Drafts" replaced
  end s before
  let fresh = listing s root.file
  listed s fresh "Archive" archive
  listed s fresh "Z" later
  end s fresh
  listed s children "report" report
  end s children
  let newchildren = listing s old.file
  listed s newchildren "old-notes" notes
  listed s newchildren "report" report
  end s newchildren
  fs_client.reads s old.file "first"
  assert blobs.same bytes "first"
  let reporthandle = reader s "Archive/Filed/report"
  let saved = fs.move s reporthandle root "report" 0 (fs_client.id 7)
  assert saved.status == fs.Ok && samebody saved.info report
  let pinned = reader s "Archive/Filed/old-notes"
  let earlier = listing s old.file
  let writer = fs_client.opened s "Archive/Filed/old-notes" fs.WRITE (fs.any ())
  let create = fs.openat s old.file "new" fs.WRITE (fs.any ())
  assert create.status == fs.Ok
  assert (fs.delete s old.file (fs_client.id 8)).status == fs.Ok
  let failed = fs_client.id 32
  assert (fs.delete s old.file failed).status == fs.Missing
  assert (fs.delete s pinned.file failed).status == fs.Missing
  assert (fs.move s old root "gone" 0 failed).status == fs.Missing
  assert (fs.move s reporthandle old "gone" 0 failed).status == fs.Missing
  assert (fs.openat s pinned.file "log" fs.READ (fs.any ())).status == fs.Missing
  assert (fs.list s old.file).status == fs.Missing
  let status, count = fs.write s writer 0 "x"
  assert status == fs.Missing && count == 0
  assert (fs.close s writer fs.SYNC failed).status == fs.Conflict
  assert (fs.close s create.file fs.SYNC failed).status == fs.Conflict
  assert (fs.recover s failed).status == fs.Missing
  let admission, grant = fs.subtree service notes.file
  assert admission == fs.Missing
  if let _ = grant then panic "admitted a deleted subtree"
  missing s "Archive/Filed"
  missing s "Archive/Filed/old-notes"
  assert (fs.lookup s notes.file).status == fs.Missing && (fs.lookup s initial.file).status == fs.Missing
  assert (fs.lookup s log.file).status == fs.Missing
  missing s "Archive/Filed/old-notes/log"
  let parent = reader s "Archive"
  let empty = listing s parent.file
  end s empty
  listed s earlier "old-notes" notes
  end s earlier
  fs_client.reads s pinned.file "notes"
  check s "report" saved.info "report"
  let reborn = fs_client.save s "Drafts" "fresh" 9
  assert reborn.file != initial.file
  var frozen = try snapshot
  assert (fs.lookup frozen reborn.file).status == fs.Missing
  check (ref frozen) "report" report "report"
  let names = listing (ref frozen) (fs.any ())
  let folder = fs_namespace.entry (ref frozen) names "old-notes"
  let nested = listing (ref frozen) folder.file
  listed (ref frozen) nested "log" log
  end (ref frozen) nested
  let found = fs.openat frozen folder.file "log" fs.READ log.revision
  assert found.status == fs.Ok && found.info.file == log.file
  fs_client.reads (ref frozen) found.file "log"
  fs_namespace.release (ref frozen) found.file
  fs_namespace.release (ref frozen) folder.file
  listed (ref frozen) names "report" report
  end (ref frozen) names
  fs_namespace.release s pinned.file
  fs_namespace.release s parent.file
  fs_namespace.release s old.file
  fs_namespace.release s reporthandle.file
}

type Attempt = rec
  source std.fs.Result,
  parent std.fs.Result,
  path str,
  mode int,
  status std.fs.Status

fn rules s ref std.fs.Session, root std.fs.Result = {
  use std.fs
  let a = fs_client.save s "a" "source" 10
  let b = fs_client.save s "b" "target" 11
  let deep = fs_client.save s "a/child" "kid" 12
  let source = reader s "a"
  let target = reader s "b"
  let same = fs.move s source root "a" 0 (fs_client.id 13)
  assert same.status == fs.Ok && fs.same same.info.revision a.revision
  assert (fs.delete s source.file (fs_client.id 13)).status == fs.Conflict
  let writer = fs.open s "a" fs.WRITE (fs.any ())
  assert writer.status == fs.Ok
  let newfile = fs.open s "new" fs.WRITE (fs.any ())
  let iterator = fs.list s root.file
  assert newfile.status == fs.Ok && iterator.status == fs.Ok
  let q = fs_client.id 14
  assert (fs.delete s root.file q).status == fs.Denied
  var attempts = buffer Attempt
  push attempts Attempt { writer, root, "b", 0, fs.Invalid }
  push attempts Attempt { newfile, root, "b", 0, fs.Invalid }
  push attempts Attempt { iterator, root, "b", 0, fs.Invalid }
  push attempts Attempt { source, newfile, "b", 0, fs.Invalid }
  push attempts Attempt { source, iterator, "b", 0, fs.Invalid }
  push attempts Attempt { source, root, "b", fs.EXCLUSIVE, fs.Occupied }
  push attempts Attempt { source, root, "a", fs.EXCLUSIVE, fs.Occupied }
  push attempts Attempt { target, root, "a", 0, fs.Occupied }
  push attempts Attempt { source, root, "absent/b", 0, fs.Missing }
  push attempts Attempt { source, root, "b", fs.WRITE, fs.Invalid }
  push attempts Attempt { source, same, "b", 0, fs.Invalid }
  push attempts Attempt { root, root, "b", 0, fs.Denied }
  push attempts Attempt { source, source, "below", 0, fs.Cycle }
  push attempts Attempt { source, root, "a/child/below", 0, fs.Cycle }
  for attempt in attempts {
    let r = fs.move s attempt.source attempt.parent attempt.path attempt.mode q
    assert r.status == attempt.status && (fs.recover s q).status == fs.Missing
    check s "a" a "source"
    check s "b" b "target"
    check s "a/child" deep "kid"
    missing s "absent"
    missing s "a/below"
    missing s "a/child/below"
  }
  fs_namespace.release s iterator.file
  assert (fs.close s newfile.file fs.DISCARD ({ })).status == fs.Ok
  assert (fs.close s writer.file fs.DISCARD ({ })).status == fs.Ok
  let won = fs.move s source root "b" 0 (fs_client.id 16)
  assert won.status == fs.Ok && samebody won.info a
  check s "b" won.info "source"
  check s "b/child" deep "kid"
  missing s "a"
  assert (fs.lookup s b.file).status == fs.Missing
  fs_client.reads s target.file "target"
  fs_namespace.release s source.file
  fs_namespace.release s target.file
}

-- A delete of what was read, and of nothing that came since.
fn exact s ref std.fs.Session, root std.fs.Result = {
  use std.fs
  let first = fs_client.save s "e" "first" 60
  let held = reader s "e"
  assert (fs.delete_exact s held.file (fs.any ()) (fs_client.id 61)).status == fs.Invalid
  let saved = fs_client.save s "e" "second" 62
  assert (fs.delete_exact s held.file first.revision (fs_client.id 61)).status == fs.Conflict
  let named = fs.move s held root "f" 0 (fs_client.id 63)
  assert named.status == fs.Ok
  assert (fs.delete_exact s held.file saved.revision (fs_client.id 61)).status == fs.Conflict
  let inner = fs_client.save s "f/inner" "inner" 64
  assert (fs.delete_exact s held.file named.info.revision (fs_client.id 61)).status == fs.Occupied
  check s "f" named.info "second"
  let child = reader s "f/inner"
  assert (fs.delete_exact s child.file inner.revision (fs_client.id 65)).status == fs.Ok
  assert (fs.delete_exact s held.file named.info.revision (fs_client.id 61)).status == fs.Ok
  missing s "f"
  fs_namespace.release s child.file
  fs_namespace.release s held.file
}

fn main endpointroot wchan std.fs.Attach = {
  var service = std.fs.Root { endpointroot }
  var s = fs_client.connected (ref service)
  let root = std.fs.lookup s 1
  drafts (ref service) (ref s) root
  rules (ref s) root
  exact (ref s) root
  print "fs: move rules, observed delete and pinned entries verified\n"
}
