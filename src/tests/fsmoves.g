-- Compare pinned and current views through the cell's public endpoints.
fn reader s ref std.fs.Session, path str -> std.fs.Result = {
  let r = std.fs.open s path std.fs.READ (std.fs.any ())
  assert r.status == std.fs.Ok
  r
}

fn samebody a std.fs.FileInfo, b std.fs.FileInfo -> bool = a.file == b.file && sys.fs.blobs.same a.filesystem b.filesystem && sys.fs.blobs.same a.blob b.blob && sys.fs.blobs.same a.descriptor b.descriptor

fn check s ref std.fs.Session, path str, info std.fs.FileInfo, bytes str = {
  let r = reader s path
  let byid = std.fs.lookup s info.file
  assert byid.status == std.fs.Ok && samebody byid.info info && samebody r.info info
  assert std.fs.same r.info.revision info.revision && std.fs.same byid.info.revision info.revision
  fsclient.reads s r.file bytes
  fsnamespace.release s byid.file
  fsnamespace.release s r.file
}

fn missing s ref std.fs.Session, path str = {
  assert (std.fs.open s path std.fs.READ (std.fs.any ())).status == std.fs.Missing
}

fn listing s ref std.fs.Session, parent std.fs.Token -> std.fs.Token = {
  let r = std.fs.list s parent
  assert r.status == std.fs.Ok
  r.file
}

fn listed s ref std.fs.Session, iter std.fs.Token, name str, want std.fs.FileInfo = {
  let r = fsnamespace.entry s iter name
  assert samebody r.info want && std.fs.same r.info.revision want.revision
  fsnamespace.release s r.file
}

fn end s ref std.fs.Session, iter std.fs.Token = {
  let last = std.fs.next s iter
  assert last.status == std.fs.End
  fsnamespace.release s iter
}

fn drafts service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  let initial = fsclient.save s "Drafts" "first" 1
  let old = reader s "Drafts"
  var mapping = std.fs.mapping s old.file
  let pinnedmemory = mapping.memory
  let memory = try pinnedmemory
  let bytes = try map memory
  let report = fsclient.save s "Drafts/report" "report" 2
  let notes = fsclient.save s "Drafts/old-notes" "notes" 3
  let log = fsclient.save s "Drafts/old-notes/log" "log" 30
  let replaced = fsclient.save s "Drafts" "folder" 4
  assert initial.file == replaced.file && !sys.fs.blobs.same initial.blob replaced.blob
  let archive = fsclient.save s "Archive" "archive" 5
  let children = listing s old.file
  listed s children "old-notes" notes
  let before = listing s root.file
  listed s before "Archive" archive
  let later = fsclient.save s "Z" "later" 31
  let moved = std.fs.move s old root "Archive/Filed" 0 (fsclient.id 6)
  assert moved.status == std.fs.Ok && samebody moved.info replaced
  missing s "Drafts"
  check s "Archive/Filed" moved.info "folder"
  check s "Archive/Filed/report" report "report"
  check s "Archive/Filed/old-notes" notes "notes"
  var archivegrant = fsnamespace.delegated service archive.file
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
  fsclient.reads s old.file "first"
  assert sys.fs.blobs.same bytes[0..5] "first"
  let reporthandle = reader s "Archive/Filed/report"
  let saved = std.fs.move s reporthandle root "report" 0 (fsclient.id 7)
  assert saved.status == std.fs.Ok && samebody saved.info report
  let pinned = reader s "Archive/Filed/old-notes"
  let earlier = listing s old.file
  let writer = fsclient.opened s "Archive/Filed/old-notes" std.fs.WRITE (std.fs.any ())
  let create = std.fs.openat s old.file "new" std.fs.WRITE (std.fs.any ())
  assert create.status == std.fs.Ok
  assert (std.fs.delete s old.file (fsclient.id 8)).status == std.fs.Ok
  let failed = fsclient.id 32
  assert (std.fs.delete s old.file failed).status == std.fs.Missing
  assert (std.fs.delete s pinned.file failed).status == std.fs.Missing
  assert (std.fs.move s old root "gone" 0 failed).status == std.fs.Missing
  assert (std.fs.move s reporthandle old "gone" 0 failed).status == std.fs.Missing
  assert (std.fs.openat s pinned.file "log" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  assert (std.fs.list s old.file).status == std.fs.Missing
  let status, count = std.fs.write s writer 0 "x"
  assert status == std.fs.Missing && count == 0
  assert (std.fs.close s writer std.fs.SYNC failed).status == std.fs.Conflict
  assert (std.fs.close s create.file std.fs.SYNC failed).status == std.fs.Conflict
  assert (std.fs.recover s failed).status == std.fs.Missing
  let admission, grant = std.fs.subtree service notes.file
  assert admission == std.fs.Missing
  if let unexpected = grant then panic "admitted a deleted subtree"
  missing s "Archive/Filed"
  missing s "Archive/Filed/old-notes"
  assert (std.fs.lookup s notes.file).status == std.fs.Missing && (std.fs.lookup s initial.file).status == std.fs.Missing
  assert (std.fs.lookup s log.file).status == std.fs.Missing
  missing s "Archive/Filed/old-notes/log"
  let parent = reader s "Archive"
  let empty = listing s parent.file
  end s empty
  listed s earlier "old-notes" notes
  end s earlier
  fsclient.reads s pinned.file "notes"
  check s "report" saved.info "report"
  let reborn = fsclient.save s "Drafts" "fresh" 9
  assert reborn.file != initial.file
  fsnamespace.release s pinned.file
  fsnamespace.release s parent.file
  fsnamespace.release s old.file
  fsnamespace.release s reporthandle.file
}

type Attempt = rec
  source std.fs.Result,
  parent std.fs.Result,
  path str,
  mode int,
  status std.fs.Status

fn rules s ref std.fs.Session, root std.fs.Result = {
  let a = fsclient.save s "a" "source" 10
  let b = fsclient.save s "b" "target" 11
  let deep = fsclient.save s "a/child" "kid" 12
  let source = reader s "a"
  let target = reader s "b"
  let same = std.fs.move s source root "a" 0 (fsclient.id 13)
  assert same.status == std.fs.Ok && std.fs.same same.info.revision a.revision
  assert (std.fs.delete s source.file (fsclient.id 13)).status == std.fs.Conflict
  let writer = std.fs.open s "a" std.fs.WRITE (std.fs.any ())
  assert writer.status == std.fs.Ok
  let newfile = std.fs.open s "new" std.fs.WRITE (std.fs.any ())
  let iterator = std.fs.list s root.file
  assert newfile.status == std.fs.Ok && iterator.status == std.fs.Ok
  let q = fsclient.id 14
  assert (std.fs.delete s root.file q).status == std.fs.Denied
  var attempts = buffer Attempt
  push attempts Attempt { writer, root, "b", 0, std.fs.Invalid }
  push attempts Attempt { newfile, root, "b", 0, std.fs.Invalid }
  push attempts Attempt { iterator, root, "b", 0, std.fs.Invalid }
  push attempts Attempt { source, newfile, "b", 0, std.fs.Invalid }
  push attempts Attempt { source, iterator, "b", 0, std.fs.Invalid }
  push attempts Attempt { source, root, "b", std.fs.EXCLUSIVE, std.fs.Occupied }
  push attempts Attempt { source, root, "a", std.fs.EXCLUSIVE, std.fs.Occupied }
  push attempts Attempt { target, root, "a", 0, std.fs.Occupied }
  push attempts Attempt { source, root, "absent/b", 0, std.fs.Missing }
  push attempts Attempt { source, root, "b", std.fs.WRITE, std.fs.Invalid }
  push attempts Attempt { source, same, "b", 0, std.fs.Invalid }
  push attempts Attempt { root, root, "b", 0, std.fs.Denied }
  push attempts Attempt { source, source, "below", 0, std.fs.Cycle }
  push attempts Attempt { source, root, "a/child/below", 0, std.fs.Cycle }
  for attempt in attempts {
    let r = std.fs.move s attempt.source attempt.parent attempt.path attempt.mode q
    assert r.status == attempt.status && (std.fs.recover s q).status == std.fs.Missing
    check s "a" a "source"
    check s "b" b "target"
    check s "a/child" deep "kid"
    missing s "absent"
    missing s "a/below"
    missing s "a/child/below"
  }
  fsnamespace.release s iterator.file
  assert (std.fs.close s newfile.file std.fs.DISCARD std.fs.RequestId { }).status == std.fs.Ok
  assert (std.fs.close s writer.file std.fs.DISCARD std.fs.RequestId { }).status == std.fs.Ok
  let won = std.fs.move s source root "b" 0 (fsclient.id 16)
  assert won.status == std.fs.Ok && samebody won.info a
  check s "b" won.info "source"
  check s "b/child" deep "kid"
  missing s "a"
  assert (std.fs.lookup s b.file).status == std.fs.Missing
  fsclient.reads s target.file "target"
  fsnamespace.release s source.file
  fsnamespace.release s target.file
}

fn main = {
  let endpointroot, unused = endpoint std.fs.Attach
  var service = std.fs.Root { endpointroot }
  var s = fsclient.connected (ref service)
  let root = std.fs.lookup s 1
  drafts (ref service) (ref s) root
  rules (ref s) root
  print "fs: move rules, observed delete and pinned entries verified\n"
}
