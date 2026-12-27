-- One project's branches over cold starts of one disposable store: the files
-- of a project mounted by itself are Main's, two people save on their own
-- branches, and every view and pin opens again.
global root std.fs.Root

fn exists key std.fs.Digest -> bool = {
  var probe = arr 8 byte
  let n = recordread key 0 probe
  assert n == -66 || n > 0
  n > 0
}

fn mark stage int -> std.fs.Digest = {
  var bytes = arr 16 byte
  store bytes 0 (load u64 "branches" 0)
  store bytes 8 stage
  sha256 bytes
}

fn catalogue -> std.fs.Session = fs_client.connected (ref root)

fn view file int -> std.fs.Session = {
  let status, s = std.fs.branch (ref root) file
  assert status == std.fs.Ok
  try s
}

-- The exact view that an entry's descriptor names.
fn pinned info ref std.fs.FileInfo -> std.fs.Session = {
  let status, s = std.fs.exact (ref root) (try decode std.fs.Digest info.descriptor[32..64])
  assert status == std.fs.Ok
  var exact = try s
  assert sys.fs.blobs.same (sha256 (selected exact)) info.descriptor[32..64]
  exact
}

fn selected s ref std.fs.Session -> std.fs.Revision = {
  let status, bytes = std.fs.revision s
  assert status == std.fs.Ok
  bytes
}

-- A branch is a file whose body is a revision.
fn fork s ref std.fs.Session, name str, start str, n u64 -> std.fs.FileInfo = {
  let f = fs_client.opened s name (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  fs_client.put s f 0 start
  let info = fs_client.closeok s f std.fs.SYNC n
  assert sys.fs.blobs.same info.descriptor[32..64] (sha256 start)
  info
}

fn entry s ref std.fs.Session, name str -> std.fs.FileInfo = {
  let r = std.fs.open s name std.fs.READ (std.fs.any ())
  assert r.status == std.fs.Ok
  assert (std.fs.close s r.file 0 { }).status == std.fs.Ok
  r.info
}

-- Does the save that holds this token follow the other one?
fn follows later std.fs.Token, earlier std.fs.Token -> bool = {
  let a = sys.fs.revision.slotof later
  let b = sys.fs.revision.slotof earlier
  assert a >= 0 && b >= 0
  sys.fs.resolver.sees (ref sys.fs.publication.groups[a]) b sys.fs.publication.groups[b].edit.stamp
}

fn names s ref std.fs.Session, expected str = {
  let l = std.fs.list s (std.fs.any ())
  assert l.status == std.fs.Ok
  var found = buffer byte
  loop {
    let r = std.fs.next s l.file
    if r.status == std.fs.End then break
    assert r.status == std.fs.Ok
    for b in r.data[0..r.count] { push found b }
    push found 32
    assert (std.fs.close s r.file 0 { }).status == std.fs.Ok
  }
  assert (std.fs.close s l.file 0 { }).status == std.fs.Ok
  if !sys.fs.blobs.same found expected then print "branches: listed " found "\n"
  assert sys.fs.blobs.same found expected
}

fn plain = {
  var s = catalogue ()
  fs_client.save s "forecast" "seed" 1
  fs_client.save s "style" "plain" 2
  fs_client.save s "station/display" "Celsius" 3
  let source = std.fs.open s "station" std.fs.READ (std.fs.any ())
  let top = std.fs.lookup s 1
  assert (std.fs.copyat s source top "spare" 0 (fs_client.id 4)).status == std.fs.Ok
  let refused, none = std.fs.branch (ref root) 2
  assert refused == std.fs.Denied
  if let _ = none then panic "a mount of Main opens nothing else"
}

fn collection = {
  use std.fs
  var s = catalogue ()
  names s "Main "
  var main = entry s "Main"
  var trunk = view main.file
  let old = selected trunk
  assert old.len == 32 && sys.fs.blobs.same (sha256 old) main.descriptor[32..64]
  let nowhere, nothing = fs.branch (ref root) 0
  assert nowhere == fs.Missing
  if let _ = nothing then panic "file zero is no branch"
  let first = fs.recover trunk (fs_client.id 1)
  assert first.status == fs.Ok && first.info.file == 2
  let anna = fork s "Anna" old 20
  let ben = fork s "Ben" old 21
  names s "Anna Ben Main "
  assert anna.file != ben.file && main.file == fs.MAIN
  var hers = view anna.file
  var pin = pinned main
  assert (fs.open pin "forecast" fs.WRITE (fs.any ())).status == fs.Denied
  assert sys.fs.blobs.same (selected pin) old
  let a1 = fs_client.save hers "forecast" "rain" 10
  assert a1.file == 2
  fs_client.body trunk "forecast" "seed"
  let m1 = fs_client.save trunk "forecast" "sun" 10
  let a2 = fs_client.save hers "style" "blue" 11
  let m2 = fs_client.save trunk "notes" "main" 11
  let a3 = fs_client.save hers "notes" "anna" 12
  assert m2.file != a3.file && m2.file > ben.file
  assert follows a2.revision a1.revision && follows a3.revision a2.revision && follows m2.revision m1.revision
  assert !follows a3.revision m2.revision && !follows a2.revision m1.revision && !follows m2.revision a2.revision
  fs_client.body hers "forecast" "rain"
  fs_client.body trunk "forecast" "sun"
  fs_client.body pin "forecast" "seed"
  assert (fs.lookup hers m2.file).status == fs.Missing
  assert (fs.recover hers (fs_client.id 10)).info.blob[0] == a1.blob[0]
  let same = selected hers
  assert same.len == 32 && sys.fs.blobs.same same[8..32] (encode a3.revision)
  let now = entry s "Anna"
  assert now.file == anna.file && sys.fs.blobs.same now.descriptor[32..64] (sha256 same)
  fs_client.body s "Anna" same
  -- An entry has no kind or alias of its own.
  let label = fs.open s "Anna" fs.EDIT_INFO (fs.any ())
  var kind = buffer 255 byte
  for b in "person" { push kind b }
  assert (fs.setinfo s label.file fs.Kind { kind }).status == fs.Ok
  assert (fs.close s label.file fs.SYNC (fs_client.id 13)).status == fs.Invalid
}

fn reopened = {
  use std.fs
  var s = catalogue ()
  names s "Anna Ben Main "
  var main = entry s "Main"
  let anna = entry s "Anna"
  var ben = entry s "Ben"
  var trunk = view main.file
  var hers = view anna.file
  var pin = pinned ben
  fs_client.body hers "forecast" "rain"
  fs_client.body hers "style" "blue"
  fs_client.body hers "notes" "anna"
  fs_client.body trunk "forecast" "sun"
  fs_client.body trunk "style" "plain"
  fs_client.body trunk "notes" "main"
  fs_client.body pin "forecast" "seed"
  assert (fs.open pin "notes" fs.READ (fs.any ())).status == fs.Missing
  let one = fs.recover hers (fs_client.id 10)
  let two = fs.recover trunk (fs_client.id 10)
  assert one.status == fs.Ok && two.status == fs.Ok && one.info.file == two.info.file && !fs.same one.info.revision two.info.revision
  assert (fs.recover trunk (fs_client.id 12)).status == fs.Missing
  -- Both files are File 2, yet Main's version can replace the other.
  let spare = fork s "Spare" (selected pin) 14
  var other = view spare.file
  let mine = fs.open trunk "forecast" fs.READ (fs.any ())
  let shelf = fs.lookup other 1
  assert (fs.copybetween trunk mine other shelf "forecast" 0 (fs_client.id 15)).status == fs.Ok
  fs_client.body other "forecast" "sun"
  let gone = fs.open s "Spare" fs.READ (fs.any ())
  assert (fs.delete s gone.file (fs_client.id 16)).status == fs.Ok
  let file = fs_client.save hers "forecast" "storm" 13
  let node = fs.open trunk "forecast" fs.READ (fs.any ())
  assert node.info.file == file.file && fs.same node.info.revision two.info.revision
  assert (fs.close trunk node.file 0 { }).status == fs.Ok
}

-- Replace an entry's body on condition of the revision last compared.
fn publish s ref std.fs.Session, target ref std.fs.FileInfo, body str, n u64 -> std.fs.Result = {
  use std.fs
  let r = fs.replace s fs.FileRef { target.filesystem, target.file } target.revision
  if r.status != fs.Ok then return r
  fs_client.put s r.file 0 body
  fs.close s r.file fs.SYNC (fs_client.id n)
}

fn waiting grant std.fs.Session, target std.fs.FileInfo -> std.fs.Status = {
  var s = grant
  std.fs.wait s std.fs.FileRef { target.filesystem, target.file } target.revision
}

-- What the other owners build on: a review reads one folder of a branch,
-- a group lands whole or not at all, a reader hears of it, and a tested
-- revision becomes the target's only if nothing it holds would be lost.
fn together = {
  use std.fs
  var s = catalogue ()
  var main = entry s "Main"
  var ben = entry s "Ben"
  var anna = entry s "Anna"
  var trunk = view main.file
  var his = view ben.file
  let start = selected trunk
  let moved = publish s ben start 30
  assert moved.status == fs.Ok && moved.info.file == ben.file
  fs_client.body his "notes" "main"
  fs_client.save his "report/day" "warm" 31
  fs_client.save his "report/night" "cold" 32
  let folder = fs.open his "report" fs.READ (fs.any ())
  assert folder.status == fs.Ok
  ben = entry s "Ben"
  let heard = spawn coro waiting (catalogue ()) ben
  let top = fs.lookup his 1
  let copied = fs.copyat his folder top "review" fs.EXCLUSIVE (fs_client.id 33)
  assert copied.status == fs.Ok
  assert try await heard == fs.Ok
  assert (fs.copyat his folder top "review" fs.EXCLUSIVE (fs_client.id 34)).status == fs.Occupied
  fs_client.body his "review/night" "cold"
  let granted, scoped = fs.connect (ref root) fs.ReadOnly (fs.branchview ben.file) copied.info.file
  assert granted == fs.Ok
  var reader = try scoped
  fs_client.body reader "day" "warm"
  assert (fs.lookup reader folder.info.file).status == fs.Missing
  assert (fs.open trunk "review" fs.READ (fs.any ())).status == fs.Missing
  let tested = selected his
  assert (publish s anna tested 35).status == fs.Conflict
  var stale = main
  let landed = publish s main tested 36
  assert landed.status == fs.Ok && landed.info.file == main.file
  let late = publish s stale tested 37
  assert late.status == fs.Conflict
  fs_client.body trunk "review/night" "cold"
  let source = fs.open s "Ben" fs.READ (fs.any ())
  let shelf = fs.lookup s 1
  assert (fs.move s source shelf "Benoit" fs.EXCLUSIVE (fs_client.id 38)).status == fs.Ok
  assert (entry s "Benoit").file == ben.file
  let more = fs_client.save his "forecast" "hail" 39
  assert more.file == 2
  fs_client.body trunk "forecast" "sun"
}

fn finished = {
  var s = catalogue ()
  names s "Anna Benoit Main "
  var trunk = view (entry s "Main").file
  var his = view (entry s "Benoit").file
  var hers = view (entry s "Anna").file
  fs_client.body trunk "review/night" "cold"
  fs_client.body trunk "forecast" "sun"
  fs_client.body his "forecast" "hail"
  fs_client.body hers "forecast" "storm"
  assert (std.fs.open hers "review" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  assert (std.fs.recover his (fs_client.id 33)).status == std.fs.Ok
  assert (std.fs.recover s (fs_client.id 36)).status == std.fs.Ok
}

fn service supplied sys.fs.Mount, mounted std.fs.Status -> int = {
  var m = supplied
  sys.fs.sessions m mounted
  0
}

-- Mount the stage's own epoch and File IDs over this disk's journal, for
-- clients in the same cell. The service lives as long as the task.
fn mount name arr 16 byte, kind int, stage int, ids int -> task int = {
  use sys.fs
  let tx, rx = channel std.fs.Attach 1
  let first = 2 + stage * ids
  var m = fs.Mount { root = rx, filesystem = name, error = kind, first = first, last = first + ids - 1 }
  m.epoch[0] = u64 (stage + 1)
  m.copydomain = sha256 "branches"
  let mounted = fs.restore m std.fs.Ok
  if mounted != std.fs.Ok then print "branches: mount " (int (u32 mounted)) "\n"
  assert mounted == std.fs.Ok
  root = std.fs.Root { tx }
  spawn coro service m mounted
}

-- The first stage this disk has not completed, or the last.
fn next last int -> int = {
  for stage in 0..last { if !exists (mark stage) then return stage }
  last
}

fn done stage int, last int = {
  use sys.fs
  if stage < last then { assert fs.membership.journal.write (mark stage) "complete" true == std.fs.Ok }
  print "fs: branches stage " stage " groups " fs.publication.groups.len " records " fs.history.len "\n"
}

-- An older Garden's local branch (GRDNBRN1) can't be made from this project.
fn forked = {
  use sys.fs
  let _, rx = channel std.fs.Attach 1
  var m = fs.Mount { root = rx, filesystem = name (), error = fs.MOUNT_PROJECT, first = 502, last = 601 }
  m.epoch[0] = 6
  fs.branch.id = name ()
  fs.branch.mode = fs.branch.FORK
  assert fs.restore m std.fs.Ok == std.fs.Denied
}

fn name -> arr 16 byte = try decode arr 16 byte "weather-branches"

fn main = {
  let stage = next 5
  if stage == 5 then {
    forked ()
    done stage 5
    return
  }
  let kind = if stage == 0 then sys.fs.MOUNT_PROJECT else sys.fs.MOUNT_COLLECTION
  let worker = mount (name ()) kind stage 100
  match stage {
    0 => plain ()
    1 => collection ()
    2 => reopened ()
    3 => together ()
    _ => finished ()
  }
  done stage 5
  drop worker
}
