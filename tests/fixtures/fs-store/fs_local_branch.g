-- Five starts on one disposable store. The trunk's five saves and the
-- branch's first two have the records of before projects had Main. The competing assignments both
-- observe the same birth and alias, with different writer epochs.
fn seed s ref std.fs.Session = {
  use sys.fs sys.fs.resolver
  let file = fs_client.save s "Weather/display" "seed" 1
  let rival = fs_client.save s "alternative" "rain" 2
  let alias = fs_client.opened s "alert" (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  let target = std.fs.FileRef { file.filesystem, file.file }
  assert (std.fs.setinfo s alias std.fs.Alias { Some target }).status == std.fs.Ok
  fs_client.closeok s alias std.fs.SYNC 3
  fs_client.save s "Weather/display" "sun" 4
  let ctx = fs.publication.context ()
  assert ctx.len == 4
  var ready = buffer resolver.Admission
  for i in 0..4 { push ready (if i < 3 then resolver.Ready else resolver.Pending) }
  var base = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  assert resolver.snapshot 1 fs.publication.groups fs.publication.facts ready base heads (ref work)
  var info = file
  info.blob = rival.blob
  info.descriptor = rival.descriptor
  info.revision.epoch[0] = 9
  info.revision.serial = 4
  var saved = fs.Saved { info = info, grant = 1, request = fs_client.id 5 }
  var c = fs.publication.closecmd 0 0 "" 0 fs.archive.BODY saved
  var e = fs.publication.event info.revision ctx[0..3]
  assert fs.publication.apply base e c saved true true == std.fs.Ok
  assert fs.history.len == 5
}

fn competing s ref std.fs.Session = {
  use std.fs
  let f = fs.open s "alert" fs.READ (fs.any ())
  assert f.status == fs.Ok && f.info.file == 3
  let a, first = fs.head s f.file 0
  let b, last = fs.head s f.file 1
  let end, _ = fs.head s f.file 2
  assert a == fs.Ok && b == fs.Ok && end == fs.End && !fs.same first.assignment last.assignment
  assert (fs.close s f.file 0 { }).status == fs.Ok
}

fn service supplied sys.fs.Mount -> int = {
  var m = supplied
  sys.fs.sessions m std.fs.Ok
  0
}

fn exists key std.fs.Digest -> bool = {
  var probe = arr 8 byte
  let n = recordread key 0 probe
  assert n == -66 || n > 0
  n > 0
}

-- A different descriptor at a fresh key cannot authorize replay on a
-- changed or missing prefix. A failed check leaves the trunk selected.
fn damaged m ref sys.fs.Mount, id arr 16 byte = {
  use sys.fs.branch sys.fs.membership.journal std.fs
  var bad = id
  bad[0] = bad[0] ^ 1
  branch.id = bad
  branch.mode = branch.FORK
  assert journal.write (branch.key bad 1) "orphan" true == fs.Ok
  assert branch.prepare m == fs.Damaged
  branch.mode = branch.REOPEN
  let d = branch.Descriptor { load u64 "GRDNBRN1" 0, m.filesystem, bad, 5, arr 32 byte }
  assert journal.write (branch.key bad 0) (encode d) true == fs.Ok
  assert branch.prepare m == fs.Damaged
  branch.id = arr 16 byte
  assert branch.selected.magic == 0
}

-- A project as it was mounted before every project had Main, for tests of
-- stored disks. It saves the plain GRDNFIL7 and GRDNFIL8 records that the
-- service still reads. Call it after a mount of a disk that has only those.
fn older = {
  use sys.fs
  var groups = 0
  var facts = 0
  for g in fs.publication.groups {
    if fs.collection.catalogued g.edit.stamp then break
    groups = groups + 1
    facts = facts + g.count
  }
  fs.collection.retract groups facts
  for i in 0..fs.history.len { fs.history[i].branch = 0 }
  fs.collection.active = false
  fs.views.remount ()
}

fn micros start int -> int = (cpuTicks () - start) * 1000000 / cpuHz ()

fn main = {
  use sys.fs.branch sys.fs
  let id = try decode arr 16 byte "weather-fork-001"
  let checked = sha256 "branch suffix checked"
  let stage = if exists checked then 4 else if !exists (fs.physicalkey 1) then 0 else if !exists (branch.key id 0) then 1 else if !exists (fs.physicalkey 6) then 2 else 3
  let tx, rx = channel std.fs.Attach 1
  let first = 2 + stage * 10
  var m = fs.Mount { root = rx, filesystem = try decode arr 16 byte "weather-base-001", error = fs.MOUNT_PROJECT, first = first, last = first + 9 }
  m.epoch[0] = u64 (stage + 1)
  if stage == 1 || stage >= 3 then branch.id = id
  if stage == 1 then branch.mode = branch.FORK
  if stage == 4 then branch.mode = branch.BASE
  let start = cpuTicks ()
  assert fs.restore m std.fs.Ok == std.fs.Ok
  let mounted = micros start
  if stage < 2 then older ()
  if stage == 0 then {
    branch.mode = branch.FORK
    assert branch.prepare m == std.fs.Invalid
    branch.mode = branch.REOPEN
    branch.id = id
    m.error = 0
    assert branch.prepare m == std.fs.Denied
    m.error = fs.MOUNT_PROJECT
    assert branch.prepare m == std.fs.Missing
    branch.mode = branch.BASE
    assert branch.prepare m == std.fs.Missing
    branch.mode = branch.REOPEN
    branch.id = arr 16 byte
  } else if stage == 1 then {
    assert branch.selected.base == 5 && branch.prepare m == std.fs.Occupied
    assert !exists (branch.key id 1)
  } else if stage == 2 then damaged m id
  let worker = spawn coro service m
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  if stage == 0 then seed (ref s)
  let before = cpuTicks ()
  fs_client.body (ref s) "alert" (if stage == 3 then "cloud" else "rain")
  let read = micros before
  if stage != 3 then competing (ref s)
  if stage == 1 || stage == 2 then {
    let data = if stage == 1 then "cloud" else "snow"
    let saved = fs_client.save (ref s) "Weather/display" data 6
    assert saved.file == 3 && saved.revision.serial == 6
    fs_client.body (ref s) "alert" data
    let forecast = fs_client.save (ref s) "forecast" data 7
    assert forecast.file == first
    assert exists (branch.key id 1) && exists (fs.physicalkey 6) == (stage == 2)
  } else if stage == 3 then {
    let saved = std.fs.recover s (fs_client.id 6)
    assert saved.status == std.fs.Ok && saved.info.revision.epoch[0] == 2
    fs_client.body (ref s) "Weather/display" "cloud"
    fs_client.body (ref s) "forecast" "cloud"
    assert (std.fs.lookup s 22).status == std.fs.Missing
    assert fs.membership.journal.write checked "verified" true == std.fs.Ok
  } else if stage == 4 then {
    assert fs.history.len == 5
    assert (std.fs.recover s (fs_client.id 6)).status == std.fs.Missing
    assert (std.fs.open s "forecast" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  }
  print "fs: local branch stage " stage " mount " mounted " us read " read " us\n"
  drop worker
}
