-- A second reader follows one file through a read-only grant, in a cell of
-- its own. It rereads by identity after each wake. A wake that shows the
-- revision it already had would be a false one, so it ends the test.
type Seen = rec status std.fs.Status, revision std.fs.Token, body buffer 64 byte

type Following = rec grant std.fs.Session, target std.fs.FileRef, first std.fs.Token

fn follow start Following, out wchan Seen = {
  let target = start.target
  var seen = start.first
  var own = start
  loop {
    use std.fs
    let status = fs.wait (ref own.grant) target seen
    if status != fs.Ok then {
      let _ = send out Seen { status = status }
      return
    }
    let r = fs.lookup (ref own.grant) target.file
    if r.status == fs.Missing then continue
    assert r.status == fs.Ok && r.info.file == target.file
    assert !fs.same r.info.revision seen
    seen = r.info.revision
    var bytes = arr 64 byte
    let read, n = fs.read (ref own.grant) r.file 0 bytes
    assert read == fs.Ok && (fs.close (ref own.grant) r.file 0 (fs_client.noid ())).status == fs.Ok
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
  assert fs.wait s target (fs.any ()) == fs.Ok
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
  let reader = try spawn cell follow Following { reading root start.file, target, start.revision } out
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

fn telling grant std.fs.Session, target std.fs.FileRef, woke wchan std.fs.Status = {
  var s = grant
  try send woke (std.fs.wait s target (std.fs.any ()))
}

-- A file outside the granted folder looks like one that has yet to arrive:
-- its edits wake nobody. Moving it into the folder is its arrival.
fn arriving root ref std.fs.Root, s ref std.fs.Session, folder std.fs.FileInfo = {
  use std.fs
  let file = fs_client.save s "arriving" "outside" 76
  let woke, wakes = channel fs.Status 1
  let task = spawn coro telling (reading root folder.file) (fs_aliases.reference file) woke
  yield ()
  fs_client.save s "arriving" "edited" 77
  let dest = fs.lookup s folder.file
  let source = fs_moves.reader s "arriving"
  select {
    recv wakes _ => panic "woke for a file outside the grant"
    default => { }
  }
  assert (fs.move s source dest "arrived" 0 (fs_client.id 78)).status == fs.Ok
  assert try recv wakes == fs.Ok
  try await task
  fs_namespace.release s dest.file
  fs_namespace.release s source.file
  print "fs: a wait for a file slept until it came into the grant\n"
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
    let reader = try spawn cell follow Following { reading root info.file, target, older } (clone out)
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

fn listening grant std.fs.Session, l std.fs.Token, woke wchan std.fs.Status = {
  var s = grant
  try send woke (std.fs.waitlist (ref s) l)
}

fn listed s ref std.fs.Session, folder int -> std.fs.Token = {
  use std.fs
  let there = fs.lookup s folder
  assert there.status == fs.Ok
  let l = fs.list s there.file
  assert l.status == fs.Ok
  fs_namespace.release s there.file
  l.file
}

fn renamed s ref std.fs.Session, old str, new str, n u64 = {
  let top = std.fs.lookup s 1
  let f = fs_moves.reader s old
  assert (std.fs.move s f top new 0 (fs_client.id n)).status == std.fs.Ok
  fs_namespace.release s top.file
  fs_namespace.release s f.file
}

fn removed s ref std.fs.Session, name str, n u64 = {
  let f = fs_moves.reader s name
  assert (std.fs.delete s f.file (fs_client.id n)).status == std.fs.Ok
  fs_namespace.release s f.file
}

-- A folder's wait ends when a file comes, leaves or has another name, in the
-- folder itself. Edits, and what happens in or beside its files, end none.
fn entries root ref std.fs.Root, s ref std.fs.Session = {
  let folder = fs_client.save s "box" "folder" 300
  fs_client.save s "box/a" "a" 301
  fs_client.save s "box/b" "b" 302
  for step in 0..5 {
    let n = u64 (310 + 10 * step)
    let woke, wakes = channel std.fs.Status 1
    var reader = reading root folder.file
    let l = listed (ref reader) folder.file
    let task = spawn coro listening reader l woke
    yield ()
    fs_client.save s "box/a" "edited" n
    fs_client.save s "box/b/deep" "deep" (n + 1)
    fs_client.save s "beside" "beside" (n + 2)
    removed s "box/b/deep" (n + 3)
    select {
      recv wakes _ => panic "woke without a change to the entries"
      default => { }
    }
    if step == 0 then fs_client.save s "box/c" "c" (n + 4) else if step == 1 then removed s "box/c" (n + 4) else if step == 2 then renamed s "box/b" "bee" (n + 4) else if step == 3 then renamed s "box/b" "box/bee" (n + 4) else removed s "box" (n + 4)
    assert try recv wakes == (if step == 4 then std.fs.Missing else std.fs.Ok)
    try await task
    if step == 3 then renamed s "box/bee" "box/b" (n + 5)
    if step == 2 then renamed s "bee" "box/b" (n + 5)
  }
  print "fs: a folder's wait ended when a file came, left or moved out\n"
  names root s
}

-- The wait compares the listing with what is there now, not with what
-- happened in between.
fn names root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let one = fs_client.save s "one" "1" 250
  fs_client.save s "two" "2" 251
  var l = listed s 1
  renamed s "one" "three" 252
  renamed s "two" "one" 253
  renamed s "three" "two" 254
  assert fs.waitlist s l == fs.Ok
  fs_namespace.release s l
  l = listed s 1
  removed s "one" 255
  fs_client.save s "one" "another file" 256
  assert fs.waitlist s l == fs.Ok
  let entry = fs_moves.reader s "two"
  assert entry.info.file == one.file
  assert fs.waitlist s entry.file == fs.Invalid && fs.waitlist s (fs.any ()) == fs.Invalid
  fs_namespace.release s entry.file
  fs_namespace.release s l
  assert fs.waitlist s l == fs.Invalid
  l = listed s 1
  let both = fs.call s { op = fs.WAIT, file = l, offset = one.file, filesystem = one.filesystem }
  assert both.status == fs.Invalid
  fs_namespace.release s l
  shared = reading root 1
  l = listed (ref shared) 1
  assert fs.waitlist s l == fs.Invalid
  renamed s "two" "gone" 257
  renamed s "gone" "two" 258
  let woke, wakes = channel fs.Status 1
  let task = spawn coro sharinglist l woke
  yield ()
  fs_client.save s "beside" "again" 259
  select {
    recv wakes _ => panic "woke for a name that came back"
    default => { }
  }
  removed s "two" 260
  assert try recv wakes == fs.Ok
  try await task
  shared = fs.Session { }
  print "fs: a folder's wait compared files and names\n"
  leading root s
}

-- The folder was listed through an alias, which then leads to another. Last,
-- an empty folder turns into an alias itself.
fn leading root ref std.fs.Root, s ref std.fs.Session = {
  let day = fs_client.save s "day" "" 270
  fs_client.save s "day/noon" "noon" 271
  let night = fs_client.save s "night" "" 272
  let sky = fs_client.save s "sky" "" 273
  for step in 0..3 {
    use std.fs
    fs_aliases.metadata s "sky" fs.EDIT_INFO (fs_aliases.target day) (u64 (274 + 10 * step))
    let folder = if step == 2 then night else sky
    let woke, wakes = channel fs.Status 1
    var reader = reading root 1
    let l = listed (ref reader) folder.file
    let task = spawn coro listening reader l woke
    yield ()
    fs_client.save s "day/noon" "later" (u64 (275 + 10 * step))
    select {
      recv wakes _ => panic "woke while the alias led to the same folder"
      default => { }
    }
    if step == 0 then fs_aliases.metadata s "sky" fs.EDIT_INFO (fs_aliases.target night) 276 else if step == 1 then removed s "sky" 286 else fs_aliases.metadata s "night" fs.EDIT_INFO (fs_aliases.target day) 296
    assert try recv wakes == fs.Ok
    try await task
    if step == 1 then fs_client.save s "sky" "" 287
  }
  print "fs: a folder's wait ended when an alias led elsewhere\n"
}

fn sharinglist l std.fs.Token, woke wchan std.fs.Status = {
  try send woke (std.fs.waitlist (ref shared) l)
}

const OTHERS int = sys.fs.SESSIONS - 1

-- Fill every other session with a wait. One save wakes all of them.
fn full root ref std.fs.Root, s ref std.fs.Session, info std.fs.FileInfo = {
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
  fs_client.save s "waited" "changed" 91
  for i in 0..tasks.len { if let task = tasks[i] then { assert try await task == fs.Ok } }
  print "fs: one save woke " tasks.len " waiting sessions\n"
}

fn main tx wchan std.fs.Attach = {
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  let folder = fs_client.save (ref s) "settings" "folder" 1
  let clock = fs_client.save (ref s) "settings/clock" "+0" 2
  let current = arming (ref root) (ref s) clock
  following (ref root) (ref s) current
  leaving (ref root) (ref s) folder
  arriving (ref root) (ref s) folder
  aliased (ref root) (ref s)
  entries (ref root) (ref s)
  let info = fs_client.save (ref s) "waited" "waited" 90
  abandoned (ref root) (ref s) info clock.revision
  full (ref root) (ref s) info
}
