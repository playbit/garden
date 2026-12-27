-- One person's side of the replica test, tests/fs-replicas.py: work on the
-- branches of a shared Weather project. Every save adds a file named by its
-- value and then shows that value on the display, so the saves folder of a
-- branch lists exactly the edits its revision follows, whatever else this
-- replica holds. The test builds the program once per PART. A part can run
-- again after a power cut and continues from its own receipts.
const PART int = 0

-- See waits until a branch shows so many unresolved values, one of them the
-- given one, and compares what it follows. Save then adds its own value.
-- Fork starts a branch from Main. Stale tries to put this branch's
-- revision in Main's place. Gone waits until a branch here is closed. Note is
-- an ordinary file beside the branches, too large to travel in its record.
-- Same saves it again without a change. That is a receipt, which only the
-- archives show. Again starts a new branch by the name of a closed one,
-- Rename changes a branch's name, Recover starts a branch from what a closed
-- one got too late, Meet waits until that has arrived, and Old follows a link
-- to a closed branch.
type Op = enum#u32 See#0 | Save#1 | Fork#2 | Stale#3 | Close#4 | Gone#5 | Note#6 | Same#7 | Again#8 | Rename#9 | Recover#10 | Old#11 | Meet#12

type Step = rec
  op Op,
  branch int,
  count int,
  shows str,
  follows str,
  value str

-- Each step has a call site of its own only here: every call of a function
-- that waits costs the program a copy of it.
fn see branch int, count int, shows str, follows str -> Step = Step { op = See, branch = branch, count = count, shows = shows, follows = follows }

fn save branch int, count int, shows str, value str -> Step = Step { op = Save, branch = branch, count = count, shows = shows, value = value }
fn act op Op, branch int -> Step = Step { op = op, branch = branch }

-- The seed births these after the three files of its first save.
const ANNA int = 103

const BEN int = 104
const README int = 105
const TEXT str = "Weather belongs to all three of us. Main is what the station shows, and everyone tries things on a branch of their own."

-- Nothing tells of a new branch, so Ben says so where everyone looks.
const LATE str = "Anna is closed. What I saved there meanwhile is on Recovered. Main is what the station shows, and everyone tries things on a branch of their own."

-- One writer alternates between two branches once Ben is there to see it.
-- Ben starts on an empty disk. Fahrenheit is here and in view when he
-- saves, and still not an ancestor of his save.
-- Apart from each other, Alice closes both other branches while Ben
-- saves on Anna's, and both advance Main.
-- Alice resolves Main. Nothing brings a closed branch back, neither a save
-- nor a new name from someone who didn't know. Ben finds his late save and
-- goes on with it on a branch of its own.
-- Carol's edit is as old as Left and Right and arrives after Merged.
-- A reopened disk, for the test to compare with the others.
fn step n int -> opt Step = {
  use std.fs
  match 10 * PART + n {
    0 => Some (save fs.MAIN 0 "" "Celsius")
    1 => Some (act Fork ANNA)
    2 => Some (act Fork BEN)
    3 | 25 | 104 => Some (act Note README)
    10 => Some (save fs.MAIN 1 "Celsius" "Fahrenheit")
    11 => Some (see BEN 1 "Newton" "Celsius Newton ")
    12 => Some (save ANNA 1 "Celsius" "Kelvin")
    13 => Some (save fs.MAIN 1 "Fahrenheit" "Rankine")
    14 => Some (save ANNA 1 "Kelvin" "Delisle")
    20 => Some (see fs.MAIN 1 "Fahrenheit" "Celsius Fahrenheit ")
    21 => Some (save BEN 1 "Celsius" "Newton")
    22 => Some (act Stale BEN)
    23 => Some (see fs.MAIN 1 "Rankine" "Celsius Fahrenheit Rankine ")
    24 => Some (see ANNA 1 "Delisle" "Celsius Delisle Kelvin ")
    30 => Some (act Close ANNA)
    31 => Some (act Close BEN)
    32 => Some (save fs.MAIN 1 "Rankine" "Left")
    33 => Some (act Again ANNA)
    40 => Some (save fs.MAIN 1 "Rankine" "Right")
    41 => Some (save ANNA 1 "Delisle" "Reaumur")
    42 => Some (act Rename ANNA)
    50 => Some (see fs.MAIN 1 "Merged" "Celsius Fahrenheit Left Merged Rankine Right ")
    51 | 61 | 82 | 112 => Some (act Gone ANNA)
    52 | 62 => Some (act Gone BEN)
    53 => Some (act Recover ANNA)
    60 => Some (save fs.MAIN 2 "Left" "Merged")
    63 | 83 => Some (act Meet ANNA)
    70 => Some (save fs.MAIN 1 "Rankine" "Late")
    80 | 110 => Some (see fs.MAIN 2 "Merged" "Celsius Fahrenheit Late Left Merged Rankine Right ")
    81 | 111 => Some (act Gone BEN)
    113 => Some (act Same README)
    100 => Some (see fs.MAIN 2 "Merged" "Celsius Fahrenheit Late Left Merged Rankine Right ")
    101 => Some (see fs.MAIN 2 "Late" "Celsius Fahrenheit Late Left Merged Rankine Right ")
    102 => Some (act Old ANNA)
    103 => Some (act Gone BEN)
    _ => None
  }
}

fn name branch int -> str = if branch == std.fs.MAIN then "Main" else if branch == ANNA then "Anna" else "Ben"

-- The same step of a rebooted program finds its own receipts.
fn request n int, k int -> std.fs.RequestId = std.fs.RequestId { u64 (100 + PART), u64 (2 * n + k + 1) }

fn branch root ref std.fs.Root, id int -> std.fs.Session = {
  let status, s = std.fs.branch root id
  assert status == std.fs.Ok
  try s
}

type Value = buffer 64 byte

fn path value str -> Value = {
  var p = buffer 64 byte
  for b in "saves/" { push p b }
  for b in value { push p b }
  p
}

-- Put a whole file in place of the revision seen, or of none.
fn store s ref std.fs.Session, name str, bytes str, seen std.fs.Token, flags int, id std.fs.RequestId -> std.fs.FileInfo = {
  use std.fs
  let edit = fs.open s name (if fs.same seen (fs.any ()) then fs.WRITE + fs.EXCLUSIVE else fs.WRITE) seen
  if edit.status != fs.Ok then print "replica: opening " name " gave " (int (u32 edit.status)) "\n"
  assert edit.status == fs.Ok
  fs_client.put s edit.file 0 bytes
  let done = fs.close s edit.file flags id
  assert done.status == fs.Ok
  done.info
}

type View = rec heads buffer 4 Value, display std.fs.Token

-- Read every head of the display, whole. The project's first revision has none.
fn heads root ref std.fs.Root, s ref std.fs.Session -> View = {
  use std.fs
  var view = View { }
  let display = fs.open s "display" fs.READ (fs.any ())
  if display.status == fs.Missing then return view
  assert display.status == fs.Ok
  view.display = display.info.revision
  if PART == 10 then identity "display" display.info
  loop {
    let status, head = fs.head s display.file view.heads.len
    if status == fs.End then break
    assert status == fs.Ok
    let granted, pin = fs.pin root head.blob
    assert granted == fs.Ok
    var reader = try pin
    let mapped, _, bytes = fs.mappayload (ref reader)
    assert mapped == fs.Ok
    var value = buffer 64 byte
    for b in bytes { push value b }
    push view.heads value
  }
  assert (fs.close s display.file 0 (fs_client.noid ())).status == fs.Ok
  view
}

-- A reopened disk must give each file the same identity and revision too, or a
-- later save would conflict on one disk alone.
fn identity name str, info std.fs.FileInfo = {
  print "replica: " name " is file " info.file " at " info.revision.epoch[0] " " info.revision.epoch[1] " " info.revision.serial "\n"
}

-- What the branch follows. A missing ancestor of a visible save is the
-- failure this test is for.
fn saves s ref std.fs.Session -> buffer byte = {
  use std.fs
  var found = buffer byte
  let folder = fs.open s "saves" fs.READ (fs.any ())
  if folder.status == fs.Missing then return found
  assert folder.status == fs.Ok
  let l = fs.list s folder.file
  assert l.status == fs.Ok
  loop {
    let r = fs.next s l.file
    if r.status == fs.End then break
    assert r.status == fs.Ok
    var bytes = arr 64 byte
    let read, n = fs.read s r.file 0 bytes
    assert read == fs.Ok && sys.fs.blobs.same bytes[0..n] r.data[0..r.count]
    for b in r.data[0..r.count] { push found b }
    push found 32
    if PART == 10 then identity r.data[0..r.count] r.info
    assert (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  }
  assert (fs.close s folder.file 0 (fs_client.noid ())).status == fs.Ok
  found
}

fn shown view ref View, step ref Step -> bool = {
  if view.heads.len != step.count then return false
  if step.count == 0 then return true
  for value in view.heads { if sys.fs.blobs.same value step.shows then return true }
  false
}

-- Do one step, unless it was done before a power cut.
-- Someone who starts empty can wait for a branch that has yet to arrive.
-- Closing it ends the wait of everyone who has seen it.
-- The first half is queued. The second waits until both are durable.
fn run root ref std.fs.Root, s ref std.fs.Session, home arr 16 byte, n int, plan Step = {
  use std.fs
  var step = plan
  let target = fs.FileRef { home, step.branch }
  var seen = fs.any ()
  loop {
    if step.op != See && step.op != Save && step.op != Stale && step.op != Close && step.op != Gone then break
    let there = step.op == Gone && fs.same seen (fs.any ())
    let woke = if there then fs.Ok else fs.wait s target seen
    let entry = fs.lookup s step.branch
    if step.op == Gone && entry.status == fs.Missing then return
    assert woke == fs.Ok && entry.status == fs.Ok
    seen = entry.info.revision
    assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
    if step.op == Gone then continue
    if step.op != See && step.op != Save then break
    var files = branch root step.branch
    if step.op == Save && (fs.recover (ref files) (request n 1)).status == fs.Ok then return
    var view = heads root (ref files)
    if !shown (ref view) (ref step) then continue
    let all = saves (ref files)
    if step.op == See then {
      if !sys.fs.blobs.same all step.follows then print "replica: follows " all "\n"
      assert sys.fs.blobs.same all step.follows
      print "replica: " (name step.branch) " shows " step.shows " among " step.count "\n"
      return
    }
    if (fs.recover (ref files) (request n 0)).status != fs.Ok then store (ref files) (path step.value) step.value (fs.any ()) 0 (request n 0)
    fs_peer_left.author (store (ref files) "display" step.value view.display fs.SYNC (request n 1))
    print "replica: saved " step.value " on " (name step.branch) "\n"
    return
  }
  if step.op == Note then note s home n else if step.op == Meet then meet s home else if step.op == Same then {
    fs_aliases.metadata s "README" fs.EDIT_INFO (fs_aliases.kind "") (request n 0).number
    print "replica: changed nothing\n"
  } else if step.op == Old then old root s home step.branch else catalogue root s n (ref step) seen
}

fn note s ref std.fs.Session, home arr 16 byte, n int = {
  use std.fs
  if PART == 0 then store s "README" TEXT (fs.any ()) fs.SYNC (request n 0)
  assert fs.wait s fs.FileRef { home, README } (fs.any ()) == fs.Ok
  let f = fs.open s "README" fs.READ (fs.any ())
  assert f.status == fs.Ok && f.info.file == README
  var bytes = arr 256 byte
  let read, size = fs.read s f.file 0 bytes
  assert read == fs.Ok && sys.fs.blobs.same bytes[0..size] (if PART == 10 then LATE else TEXT)
  assert (fs.close s f.file 0 (fs_client.noid ())).status == fs.Ok
  print "replica: read the note\n"
}

-- A new branch wakes nobody, since a wait follows one known file. The note
-- that tells of it does, and a save never arrives before what it builds on.
fn meet s ref std.fs.Session, home arr 16 byte = {
  loop {
    use std.fs
    let told = fs.lookup s README
    assert told.status == fs.Ok
    let seen = told.info.revision
    assert (fs.close s told.file 0 (fs_client.noid ())).status == fs.Ok
    let entry = fs.open s "Recovered" fs.READ (fs.any ())
    if entry.status == fs.Ok then {
      print "replica: here is Recovered\n"
      return
    }
    assert entry.status == fs.Missing && fs.wait s fs.FileRef { home, README } seen == fs.Ok
  }
}

-- A link names a branch by its File ID. Once closed it leads nowhere, also
-- when another branch has its name.
fn old root ref std.fs.Root, s ref std.fs.Session, home arr 16 byte, closed int = {
  use std.fs
  assert (fs.lookup s closed).status == fs.Missing
  let status, _ = fs.branch root closed
  assert status == fs.Missing
  for i in 0..2 {
    let entry = fs.open s (if i == 0 then "Anna" else "Recovered") fs.READ (fs.any ())
    assert entry.status == fs.Ok && entry.info.file != closed
    assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
    var files = branch root entry.info.file
    assert sys.fs.blobs.same (saves (ref files)) (if i == 0 then "Celsius Fahrenheit Left Rankine " else "Celsius Delisle Kelvin Onward Reaumur ")
    var view = heads root (ref files)
    assert view.heads.len == 1 && sys.fs.blobs.same view.heads[0] (if i == 0 then "Left" else "Onward")
  }
  assert (fs.open s "Anna at sea" fs.READ (fs.any ())).status == fs.Missing
  let late, _, _ = fs.late s 0
  assert late == fs.Missing
  print "replica: the old link leads nowhere\n"
}

-- The steps that edit the catalogue of branches itself.
-- This revision lacks a save that Main has, so it cannot take its place.
-- Whoever has it open can save nothing on it.
fn catalogue root ref std.fs.Root, s ref std.fs.Session, n int, step ref Step, seen std.fs.Token = {
  use std.fs
  let id = request n 0
  if (fs.recover s id).status == fs.Ok then return
  if step.op == Close || step.op == Rename then {
    var there = branch root step.branch
    let entry = fs.open s (name step.branch) fs.READ seen
    assert entry.status == fs.Ok && entry.info.file == step.branch
    if step.op == Rename then {
      let folder = fs.lookup s 1
      let moved = fs.move s entry folder "Anna at sea" fs.EXCLUSIVE id
      assert moved.status == fs.Ok
      fs_peer_left.author moved.info
      return
    }
    assert (fs.delete s entry.file id).status == fs.Ok
    let edit = fs.open (ref there) "display" fs.WRITE (fs.any ())
    assert edit.status == fs.Missing || edit.status == fs.Ok && (fs.close (ref there) edit.file fs.SYNC (request n 1)).status == fs.Missing
    print "replica: closed " (name step.branch) "\n"
    return
  }
  if step.op == Recover then {
    if (fs.recover s (request n 1)).status != fs.Ok then {
      let found, file, late = fs.late s 0
      assert found == fs.Ok && file == step.branch
      let opened, grant = fs.exact root (sha256 late)
      assert opened == fs.Ok
      var view = try grant
      assert sys.fs.blobs.same (saves (ref view)) "Celsius Delisle Kelvin Reaumur "
      store s "Recovered" late (fs.any ()) fs.SYNC (request n 1)
    }
    let entry = fs.open s "Recovered" fs.READ (fs.any ())
    assert entry.status == fs.Ok
    var files = branch root entry.info.file
    assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
    if (fs.recover (ref files) (request (n + 1) 1)).status != fs.Ok then {
      if (fs.recover (ref files) (request (n + 1) 0)).status != fs.Ok then store (ref files) (path "Onward") "Onward" (fs.any ()) 0 (request (n + 1) 0)
      let view = heads root (ref files)
      fs_peer_left.author (store (ref files) "display" "Onward" view.display fs.SYNC (request (n + 1) 1))
    }
    let again, _, _ = fs.late s 0
    assert again == fs.Missing
    let old = fs.lookup s README
    assert old.status == fs.Ok
    fs_peer_left.author (store s "README" LATE old.info.revision fs.SYNC id)
    print "replica: recovered what came late\n"
    return
  }
  var source = branch root (if step.op == Fork || step.op == Again then fs.MAIN else step.branch)
  let status, revision = fs.revision (ref source)
  assert status == fs.Ok
  if step.op == Fork || step.op == Again then {
    let made = store s (name step.branch) revision (fs.any ()) fs.SYNC id
    assert made.file == step.branch == (step.op == Fork)
    fs_peer_left.author made
    return
  }
  let main = fs.open s "Main" fs.WRITE (fs.any ())
  assert main.status == fs.Ok
  fs_client.put s main.file 0 revision
  assert (fs.close s main.file fs.SYNC id).status == fs.Conflict
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let top = fs.lookup (ref s) 1
  assert top.status == fs.Ok
  assert (fs.open (ref s) "Clock" fs.READ (fs.any ())).status == fs.Missing
  var n = 0
  loop {
    if let next = step n then run (ref root) (ref s) top.info.filesystem n next else break
    n = n + 1
  }
  print "replica: part " PART " done\n"
}
