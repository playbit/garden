-- A second reader follows one file through a read-only grant, in a cell of
-- its own. It rereads by identity after each wake. A wake that shows the
-- revision it already had would be a false one, so it ends the test.
type Seen = rec status std.fs.Status, revision std.fs.Token, body buffer 64 byte

fn follow grant std.fs.Session, target std.fs.FileRef, first std.fs.Token, out wchan Seen = {
  var s = grant
  var seen = first
  loop {
    use std.fs
    let status = fs.wait s target seen
    if status != fs.Ok then {
      let _ = send out Seen { status = status }
      return
    }
    let r = fs.lookup s target.file
    if r.status == fs.Missing then continue
    assert r.status == fs.Ok && r.info.file == target.file
    assert !fs.same r.info.revision seen
    seen = r.info.revision
    var bytes = arr 64 byte
    let read, n = fs.read s r.file 0 bytes
    assert read == fs.Ok && (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
    var event = Seen { status = fs.Ok, revision = seen }
    for b in bytes[0..n] { push event.body b }
    if !send out event then return
  }
}

fn reading root ref std.fs.Root, file int -> std.fs.Session = {
  let status, grant = std.fs.readonly root file
  assert status == std.fs.Ok
  try grant
}

fn hears event Seen, info std.fs.FileInfo, body str = {
  assert event.status == std.fs.Ok && std.fs.same event.revision info.revision
  assert sys.fs.blobs.same event.body body
}

fn waiting grant std.fs.Session, target std.fs.FileRef, seen std.fs.Token -> std.fs.Status = {
  var s = grant
  std.fs.wait s target seen
}

global shared std.fs.Session

fn sharing target std.fs.FileRef, seen std.fs.Token, woke wchan std.fs.Status = {
  try send woke (std.fs.wait (ref shared) target seen)
}

-- Both sides of arming, with one session of this cell sending the wait
-- ahead of another's edit. Refused edits and other files wake nobody.
fn arming root ref std.fs.Root, s ref std.fs.Session, clock std.fs.FileInfo -> std.fs.FileInfo = {
  use std.fs
  let target = fs_aliases.reference clock
  assert fs.wait s target (fs.any ()) == fs.Invalid
  assert fs.wait s fs.FileRef { clock.filesystem, 0 } clock.revision == fs.Invalid
  assert fs.wait s fs.FileRef { arr 16 byte, clock.file } clock.revision == fs.CrossFilesystem
  assert fs.wait s fs.FileRef { clock.filesystem, 9223372036854775807 } clock.revision == fs.Missing
  let second = fs_client.save s "settings/clock" "+60" 10
  assert fs.wait s target clock.revision == fs.Ok
  shared = reading root clock.file
  let pinned = fs.lookup (ref shared) clock.file
  assert pinned.status == fs.Ok && fs.same pinned.info.revision second.revision
  let woke, wakes = channel fs.Status 1
  let task = spawn coro sharing target second.revision woke
  yield ()
  assert (fs.info (ref shared) pinned.file).status == fs.Busy
  fs_client.save s "settings/other" "unrelated" 11
  let discarded = fs_client.opened s "settings/clock" fs.WRITE (fs.any ())
  fs_client.put s discarded 0 "discarded"
  assert (fs.close s discarded fs.DISCARD (fs_client.noid ())).status == fs.Ok
  let stale = fs_client.opened s "settings/clock" fs.WRITE second.revision
  select {
    recv wakes _ => panic "woke without a change to the file"
    default => { }
  }
  let third = fs_client.save s "settings/clock" "+120" 12
  assert (fs.close s stale fs.SYNC (fs_client.id 13)).status == fs.Conflict
  assert try recv wakes == fs.Ok
  try await task
  fs_client.reads (ref shared) pinned.file "+60"
  assert fs.wait (ref shared) target pinned.info.revision == fs.Ok
  let fresh = fs.lookup (ref shared) clock.file
  assert fresh.status == fs.Ok && fs.same fresh.info.revision third.revision
  assert (fs.replace (ref shared) target third.revision).status == fs.Denied
  shared = fs.Session { }
  print "fs: wait armed against the published revision and kept its pinned reader\n"
  third
}

-- The follower's event Channel holds one record, so it stalls through most
-- of the burst. It must end at the last save without hearing each one.
fn following root ref std.fs.Root, s ref std.fs.Session, start std.fs.FileInfo = {
  use std.fs
  let target = fs_aliases.reference start
  let out, events = channel Seen 1
  let reader = try spawn cell follow (reading root start.file) target start.revision out
  let edited = fs_client.save s "settings/clock" "+180" 20
  hears (try recv events) edited "+180"
  var last = start
  for i in 0..40 {
    last = fs_client.save s "settings/clock" (if i == 39 then "last" else "burst") (u64 (21 + i))
  }
  var heard = 0
  loop {
    let event = try recv events
    assert event.status == fs.Ok
    heard = heard + 1
    if fs.same event.revision last.revision then {
      assert sys.fs.blobs.same event.body "last"
      break
    }
  }
  assert heard < 40
  let root1 = fs.lookup s 1
  let source = fs_moves.reader s "settings/clock"
  let renamed = fs.move s source root1 "settings/time" 0 (fs_client.id 70)
  assert renamed.status == fs.Ok
  hears (try recv events) renamed.info "last"
  let replaced = fs_client.save s "settings/clock" "other file" 71
  assert replaced.file != start.file
  let kept = fs_client.save s "settings/time" "kept" 72
  assert kept.file == start.file
  hears (try recv events) kept "kept"
  let gone = fs_moves.reader s "settings/time"
  assert (fs.delete s gone.file (fs_client.id 73)).status == fs.Ok
  let again = fs_client.save s "settings/time" "recreated" 74
  assert again.file != start.file
  let ended = try recv events
  assert ended.status == fs.Missing
  try await reader
  fs_namespace.release s root1.file
  fs_namespace.release s source.file
  fs_namespace.release s gone.file
  print "fs: second reader heard " heard " of 40 saves, a rename and the deletion\n"
}

-- Moving a file out of the granted folder ends the wait like a deletion.
fn leaving root ref std.fs.Root, s ref std.fs.Session, folder std.fs.FileInfo = {
  use std.fs
  let file = fs_client.save s "settings/leaving" "inside" 80
  let task = spawn coro waiting (reading root folder.file) (fs_aliases.reference file) file.revision
  yield ()
  let dest = fs.lookup s 1
  let source = fs_moves.reader s "settings/leaving"
  assert (fs.move s source dest "outside" 0 (fs_client.id 81)).status == fs.Ok
  assert try await task == fs.Missing
  fs_namespace.release s dest.file
  fs_namespace.release s source.file
}

-- A wait follows an alias as a lookup does, so turning a followed file into
-- one is a change, and so are its target's edits and a new target.
fn aliased root ref std.fs.Root, s ref std.fs.Session = {
  let entry = fs_client.save s "theme" "plain" 82
  let dark = fs_client.save s "dark" "dark" 83
  let light = fs_client.save s "light" "light" 84
  let watch = fs_aliases.reference entry
  var reader = reading root 1
  var seen = entry.revision
  for step in 0..4 {
    use std.fs
    let grant = reading root 1
    let task = spawn coro waiting grant watch seen
    yield ()
    if step == 0 then fs_aliases.metadata s "theme" fs.EDIT_INFO (fs_aliases.target dark) 85 else if step == 1 then fs_client.save s "dark" "darker" 86 else if step == 2 then fs_aliases.metadata s "theme" fs.EDIT_INFO (fs_aliases.target light) 87 else {
      let gone = fs_moves.reader s "light"
      assert (fs.delete s gone.file (fs_client.id 88)).status == fs.Ok
      fs_namespace.release s gone.file
    }
    let status = try await task
    if step == 3 then {
      assert status == fs.DanglingAlias && fs.wait (ref reader) watch seen == status
      break
    }
    assert status == fs.Ok
    let r = fs.lookup (ref reader) watch.file
    assert r.status == fs.Ok && r.info.file == (if step == 2 then light.file else dark.file) && !fs.same r.info.revision seen
    fs_client.reads (ref reader) r.file (if step == 0 then "dark" else if step == 1 then "darker" else "light")
    fs_namespace.release (ref reader) r.file
    seen = r.info.revision
  }
  print "fs: a wait followed an alias to its target, a new target and its end\n"
}

-- More abandoned waits than there are sessions. A dropped task, a stopped
-- cell and a client that talks over its own wait each give the slot back.
-- A first wait against an older revision returns at once. Its event
-- shows that the cell is running. The next wait is the one to stop.
fn abandoned root ref std.fs.Root, s ref std.fs.Session, info std.fs.FileInfo, older std.fs.Token = {
  let target = fs_aliases.reference info
  for _ in 0..64 {
    let task = spawn coro waiting (reading root info.file) target info.revision
    yield ()
    drop task
  }
  let out, events = channel Seen 1
  for _ in 0..24 {
    let reader = try spawn cell follow (reading root info.file) target older (clone out)
    hears (try recv events) info "waited"
    fs_client.body s "waited" "waited"
    drop reader
  }
  for _ in 0..24 {
    var direct = reading root info.file
    if let tx = direct.tx then if let rx = direct.rx then {
      try send tx std.fs.Request { op = std.fs.WAIT, filesystem = info.filesystem, offset = info.file, expected = info.revision }
      let _ = send tx std.fs.Request { op = std.fs.LOOKUP, offset = info.file }
      if let _ = recv rx then panic "a broken exchange was answered"
    }
  }
  drop out
  if let _ = recv events then panic "an abandoned reader woke"
  print "fs: 112 abandoned waits returned their sessions\n"
}

const OTHERS int = sys.fs.SESSIONS - 1

-- Fill every other session with a wait. One save wakes all of them.
fn full root ref std.fs.Root, s ref std.fs.Session, info std.fs.FileInfo -> std.fs.FileInfo = {
  use std.fs
  let target = fs_aliases.reference info
  var tasks = arr OTHERS opt task fs.Status
  for i in 0..tasks.len {
    tasks[i] = Some (spawn coro waiting (reading root info.file) target info.revision)
  }
  yield ()
  let status, extra = fs.session root
  assert status == fs.Full
  if let _ = extra then panic "excess session"
  let changed = fs_client.save s "waited" "changed" 91
  for i in 0..tasks.len { if let task = tasks[i] then { assert try await task == fs.Ok } }
  print "fs: one save woke " tasks.len " waiting sessions\n"
  changed
}

fn sparing grant std.fs.Session, target std.fs.FileRef, seen std.fs.Token -> std.fs.Status = {
  var s = grant
  std.fs.waitspare s target seen
}

-- With no session left a new one takes the place of a spare wait, never
-- of an ordinary one. The spare wait connects again once there is room.
fn spared root ref std.fs.Root, s ref std.fs.Session, info std.fs.FileInfo = {
  use std.fs
  let target = fs_aliases.reference info
  var tasks = arr OTHERS opt task fs.Status
  for i in 0..tasks.len {
    let grant = reading root info.file
    tasks[i] = Some (if i == 2 || i == 4 then spawn coro sparing grant target info.revision else spawn coro waiting grant target info.revision)
  }
  yield ()
  var kept = arr 2 opt fs.Session
  for i in 0..2 {
    let status, taken = fs.session root
    assert status == fs.Ok
    if let session = taken then {
      var extra = session
      let file = fs.lookup (ref extra) info.file
      assert file.status == fs.Ok
      fs_namespace.release (ref extra) file.file
      kept[i] = Some extra
    }
    let k = if i == 0 then 2 else 4
    if let task = tasks[k] then { assert try await task == fs.Offline }
    tasks[k] = None
  }
  let none, _ = fs.session root
  assert none == fs.Full
  for i in 0..kept.len { kept[i] = None }
  let again = spawn coro sparing (reading root info.file) target info.revision
  yield ()
  fs_client.save s "waited" "spared" 92
  assert try await again == fs.Ok
  for i in 0..tasks.len { if let task = tasks[i] then { assert try await task == fs.Ok } }
  print "fs: two spare waits gave way to new sessions and the others slept on\n"
}

fn main tx wchan std.fs.Attach = {
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  let folder = fs_client.save (ref s) "settings" "folder" 1
  let clock = fs_client.save (ref s) "settings/clock" "+0" 2
  let current = arming (ref root) (ref s) clock
  following (ref root) (ref s) current
  leaving (ref root) (ref s) folder
  aliased (ref root) (ref s)
  let info = fs_client.save (ref s) "waited" "waited" 90
  abandoned (ref root) (ref s) info clock.revision
  let changed = full (ref root) (ref s) info
  spared (ref root) (ref s) changed
}
