-- One part of the story in tests/fs-replicas.py where a full disk gives up the
-- contents of closed branches. The test builds a program from each part.
const PART int = 0

const SIZE int = 4 * std.fs.WINDOW

-- The parts write to the same disks.
fn request n u64 -> std.fs.RequestId = fs_client.id (u64 (1000 * PART) + n)

-- Each page starts with its own number, so no two pages are equal.
fn write s ref std.fs.Session, name str, salt int, n u64 = {
  use std.fs
  let f = fs_client.opened s name fs.WRITE (fs.any ())
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  for w in 0..SIZE / fs.WINDOW {
    for p in 0..fs.WINDOW / 4096 { store data (p * 4096) (salt * SIZE + w * fs.WINDOW + p * 4096) }
    let status, _ = fs.writememory s f (w * fs.WINDOW) (clone mem) fs.WINDOW
    assert status == fs.Ok
  }
  let saved = fs.close s f fs.SYNC (request n)
  assert saved.status == fs.Ok
  fs_peer_left.author saved.info
}

fn whole s ref std.fs.Session, name str, salt int = {
  use std.fs
  let f = fs.open s name fs.READ (fs.any ())
  assert f.status == fs.Ok && load int f.info.descriptor 8 == SIZE
  for p in 0..SIZE / 4096 {
    var word = arr 8 byte
    let status, n = fs.read s f.file (p * 4096) word
    if status != fs.Ok then print "replica: reading " name " gave " (int (u32 status)) "\n"
    assert status == fs.Ok && n == 8 && load int word 0 == salt * SIZE + p * 4096
  }
  assert (fs.close s f.file 0 (fs_client.noid ())).status == fs.Ok
}

-- A branch by the name it has in the catalogue.
fn entered root ref std.fs.Root, s ref std.fs.Session, name str -> std.fs.Session = {
  use std.fs
  let entry = fs.open s name fs.READ (fs.any ())
  assert entry.status == fs.Ok
  let id = entry.info.file
  assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
  replica_weather.branch root id
}

fn shut s ref std.fs.Session, name str, n u64 = {
  use std.fs
  let entry = fs.open s name fs.READ (fs.any ())
  assert entry.status == fs.Ok && (fs.delete s entry.file (request n)).status == fs.Ok
  assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
}

-- Alice starts a branch before Main has anything, and two from Main. Each
-- has a large file of its own. Draft goes on from Notes and adds nothing.
fn begin root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  var trunk = replica_weather.branch root fs.MAIN
  let none, empty = fs.revision trunk
  assert none == fs.Ok
  let early = replica_weather.store s "Early" empty (fs.any ()) fs.SYNC (request 6)
  var first = replica_weather.branch root early.file
  write first "Early" 4 7
  write trunk "Forecast" 1 1
  let status, start = fs.revision trunk
  assert status == fs.Ok
  for i in 0..2 {
    let name = if i == 0 then "Notes" else "Ideas"
    let made = replica_weather.store s name start (fs.any ()) fs.SYNC (request (u64 (2 + i)))
    var files = replica_weather.branch root made.file
    write files name (2 + i) (u64 (4 + i))
    if i == 0 then {
      let _, notes = fs.revision (ref files)
      replica_weather.store s "Draft" notes (fs.any ()) fs.SYNC (request 8)
    }
  }
}

-- While Alice saves twice more on Early, Ben renames it. His rename doesn't
-- know of her saves, and somebody new gets all without the contents. One of
-- hers changes nothing.
fn rename root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  if PART == 11 then {
    var early = entered root s "Early"
    write early "More" 5 1
    let same = fs_aliases.metadata early "Early" fs.EDIT_INFO (fs_aliases.kind "") 11002
    assert load int same.descriptor 8 == SIZE
    return
  }
  let entry = fs_moves.reader s "Early"
  let folder = fs.lookup s 1
  let moved = fs.move s entry folder "Dawn" fs.EXCLUSIVE (request 1)
  assert moved.status == fs.Ok
  fs_peer_left.author moved.info
}

-- What else is on Alice's disk. It is no part of the project and never leaves.
fn ballast s ref std.fs.Session = {
  for i in 0..24 {
    var name = buffer byte
    push name (byte (97 + i))
    write s name (100 + i) (u64 (1 + i))
  }
}

-- She closes them and goes on with one branch after another, until her disk
-- has no room for what the first ones held.
fn fill root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  var trunk = replica_weather.branch root fs.MAIN
  let status, start = fs.revision trunk
  assert status == fs.Ok
  shut s "Notes" 1
  shut s "Ideas" 2
  shut s "Dawn" 3
  shut s "Draft" 4
  for i in 0..8 {
    let n = 10 + 4 * i
    let made = replica_weather.store s "Scratch" start (fs.any ()) fs.SYNC (request (u64 n))
    var scratch = replica_weather.branch root made.file
    write scratch "Try" (10 + i) (u64 (n + 1))
    drop scratch
    shut s "Scratch" (u64 (n + 2))
  }
}

-- Meanwhile Ben saves on Notes, and publishes Ideas to Main.
fn away root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  var notes = entered root s "Notes"
  fs_peer_left.author (fs_client.save (ref notes) "Late" "Saved while away" 2001)
  var ideas = entered root s "Ideas"
  let status, revision = fs.revision (ref ideas)
  assert status == fs.Ok
  let main = fs.open s "Main" fs.WRITE (fs.any ())
  assert main.status == fs.Ok
  fs_client.put s main.file 0 revision
  assert (fs.close s main.file fs.SYNC (request 2)).status == fs.Ok
}

-- Alice hears of Ben's late save. She can't go on from it, since her disk no
-- longer has the notes under it. Ben's has.
fn recover root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  assert (fs.open s "Notes" fs.READ (fs.any ())).status == fs.Missing
  let found, _, late = fs.late s 0
  assert found == fs.Ok
  let opened, grant = fs.exact root (sha256 late)
  if PART == 3 then {
    print "replica: opening the late save gave " (int (u32 opened)) "\n"
    assert opened == fs.Missing
    return
  }
  assert opened == fs.Ok
  var view = try grant
  whole (ref view) "Notes" 2
  fs_peer_left.author (replica_weather.store s "Recovered" late (fs.any ()) fs.SYNC (request 3))
}

-- Dora has these branches open and lacks what is on them. Main has to stay
-- readable, so none of that gets there, nor on a new branch. She saves nothing
-- on them, since nobody could open that once she hears of the closes.
fn stay root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  for i in 0..3 {
    let name = if i == 0 then "Dawn" else if i == 1 then "Notes" else "Draft"
    var files = entered root s name
    let f = fs.open (ref files) (if i == 0 then "Early" else "Notes") fs.READ (fs.any ())
    assert f.status == fs.Unavailable
    if i == 0 then assert (fs.open (ref files) "More" fs.READ (fs.any ())).status == fs.Unavailable
    let mine = fs.open (ref files) "Mine" fs.WRITE (fs.any ())
    assert mine.status == fs.Ok
    fs_client.put (ref files) mine.file 0 "Saved too late"
    let saved = fs.close (ref files) mine.file fs.SYNC (request (u64 (10 + i)))
    if saved.status != fs.Missing then print "replica: saving on " name " gave " (int (u32 saved.status)) "\n"
    assert saved.status == fs.Missing
    let status, revision = fs.revision (ref files)
    assert status == fs.Ok
    for main in 0..2 {
      if main == 1 && i == 0 then break
      let next = fs.open s (if main == 1 then "Main" else "Copy") fs.WRITE (fs.any ())
      assert next.status == fs.Ok
      fs_client.put s next.file 0 revision
      let done = fs.close s next.file fs.SYNC (request (u64 (1 + 2 * i + main)))
      if done.status != fs.Missing then print "replica: going on from " name " gave " (int (u32 done.status)) "\n"
      assert done.status == fs.Missing
    }
  }
  var trunk = replica_weather.branch root fs.MAIN
  whole (ref trunk) "Forecast" 1
}

-- Ben, still away, gives the large file on Ideas a type. That says nothing
-- about its contents, which somebody else wrote. It isn't on Draft, or Dora
-- would fetch the contents of Notes for it, and the last step would no longer
-- need them. On Draft he adds an empty file with a type. Then he puts Draft in
-- the place of Notes. He has the files, so Dora can read the new Notes, though
-- she never could read either of the two.
fn replace root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  for i in 0..2 {
    var files = entered root s (if i == 0 then "Draft" else "Ideas")
    let info = fs_aliases.metadata (ref files) (if i == 0 then "Blank" else "Ideas") (if i == 0 then fs.WRITE else fs.EDIT_INFO) (fs_aliases.kind "text/plain") (u64 (9002 + i))
    assert load int info.descriptor 8 == (if i == 0 then 0 else SIZE)
    fs_peer_left.author info
  }
  let draft = fs_moves.reader s "Draft"
  let top = fs.lookup s 1
  let made = fs.copyat s draft top "Notes" 0 (request 1)
  assert made.status == fs.Ok && made.info.file != draft.info.file
  fs_peer_left.author made.info
}

fn check root ref std.fs.Root, s ref std.fs.Session = {
  var trunk = replica_weather.branch root std.fs.MAIN
  whole (ref trunk) "Forecast" 1
  whole (ref trunk) "Ideas" 3
  var recovered = entered root s "Recovered"
  whole (ref recovered) "Forecast" 1
  whole (ref recovered) "Notes" 2
  fs_client.body (ref recovered) "Late" "Saved while away"
  let late, _, _ = std.fs.late s 0
  assert late == std.fs.Missing
  print "replica: everything open can be read\n"
}

fn main tx wchan std.fs.Attach = {
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  if PART == 0 then begin (ref root) (ref s) else if PART == 1 then fill (ref root) (ref s) else if PART == 2 then away (ref root) (ref s) else if PART < 5 then recover (ref root) (ref s) else if PART == 5 then check (ref root) (ref s) else if PART == 6 then ballast (ref s) else if PART == 7 then stay (ref root) (ref s) else if PART == 9 then replace (ref root) (ref s) else if PART == 11 || PART == 12 then rename (ref root) (ref s) else if PART == 10 then {
    var notes = entered (ref root) (ref s) "Notes"
    whole (ref notes) "Notes" 2
  } else {
    var trunk = replica_weather.branch (ref root) std.fs.MAIN
    whole (ref trunk) "Forecast" 1
  }
  print "replica: part " PART " done\n"
}
