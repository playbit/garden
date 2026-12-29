-- Two devices share one project with branches and meet only through their
-- records. Each boot mounts one device's journal out of the same disposable
-- store, takes the records that the other has written, and works on alone.
const FAR int = 5000

-- Offer every record of the other journal, newest first or oldest first,
-- until all are installed. A save that arrives before what it follows is
-- missing something, and changes nothing.
fn deliver other int, newest bool -> int = {
  use sys.fs
  var count = 0
  while fs_project_branches.exists (fs.physicalkey (other + count + 1)) { count = count + 1 }
  var early = 0
  for _ in 0..count {
    var waiting = false
    for i in 0..count {
      let slot = if newest then count - i else i + 1
      let result = offer (fs.physicalkey (other + slot))
      if result == std.fs.Missing then {
        waiting = true
        early = early + 1
      } else assert result == std.fs.Ok
    }
    if !waiting then return early
  }
  if count != 0 then panic "a record never found what it follows"
  0
}

fn offer k std.fs.Digest -> std.fs.Status = {
  use sys.fs
  var header = arr 72 byte
  let size = recordread k 0 header
  assert size > header.len && size <= fs.peer.MAX
  let stamp = try decode std.fs.Token header[40..64]
  for h in fs.history { if std.fs.same h.stamp stamp then return std.fs.Ok }
  var bytes = buffer byte
  for _ in 0..size { push bytes 0 }
  assert recordread k 0 bytes == size
  let grant = fs.peer.Grant { stamp.epoch, load int header 64, 2, 9999, 1 }
  let groups = fs.publication.groups.len
  let records = fs.history.len
  let result = fs.group_wire.receive grant bytes
  if result != std.fs.Ok then { assert groups == fs.publication.groups.len && records == fs.history.len }
  result
}

-- What the catalogue shows, whichever order its records came in.
fn shown -> std.fs.Digest = {
  use sys.fs
  var sum = try decode std.fs.Digest (arr 32 byte)
  for r in fs.publication.rows { add sum r.file.id r.parent r.name r.fields.body.bytes }
  for h in fs.projection.currentheads { add sum h.id (int h.body.stamp.seq) "" h.body.bytes }
  sum
}

fn add sum ref std.fs.Digest, a int, b int, name str, body str = {
  var item = buffer byte
  var numbers = arr 24 byte
  store numbers 0 a
  store numbers 8 b
  store numbers 16 name.len
  for x in numbers { push item x }
  for x in name { push item x }
  for x in body { push item x }
  let d = sha256 item
  for i in 0..32 { sum[i] = sum[i] ^ d[i] }
}

fn begun = {
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  fs_client.save trunk "forecast" "seed" 1
  let seed = fs_project_branches.selected trunk
  let anna = fs_project_branches.fork s "Anna" seed 2
  fs_project_branches.fork s "Ben" seed 3
  fs_project_branches.fork s "Late" seed 4
  fs_project_branches.fork s "Both" seed 5
  var hers = fs_project_branches.view anna.file
  fs_client.save hers "forecast" "rain" 6
}

-- Main takes Anna's tested revision, on whichever device this is.
fn forward s ref std.fs.Session, n u64 = {
  var main = fs_project_branches.entry s "Main"
  var hers = fs_project_branches.view (fs_project_branches.entry s "Anna").file
  let result = std.fs.publish s (fs_branch_merge.reference main) (fs_branch_merge.digest main) (fs_project_branches.selected hers) (fs_client.id n)
  assert result.status == std.fs.Ok
}

-- The far device writes to a branch that the near one closes, and renames
-- one that the near one writes to.
fn far = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Anna Ben Both Late Main "
  forward s 10
  var late = fs_project_branches.view (fs_project_branches.entry s "Late").file
  fs_client.save late "forecast" "late work" 11
  fs_branch_merge.renaming s "Ben" "Benoit" 12
  var both = fs_project_branches.view (fs_project_branches.entry s "Both").file
  fs_client.save both "forecast" "far" 13
}

fn near = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  forward s 20
  let gone = fs.open s "Late" fs.READ (fs.any ())
  assert (fs.delete s gone.file (fs_client.id 21)).status == fs.Ok
  assert (fs.close s gone.file 0 (fs_client.noid ())).status == fs.Ok
  var his = fs_project_branches.view (fs_project_branches.entry s "Ben").file
  var both = fs_project_branches.view (fs_project_branches.entry s "Both").file
  -- One author alternates between two branches.
  fs_client.save his "forecast" "sun" 22
  fs_client.save both "forecast" "near" 23
  fs_client.save his "notes" "ben" 24
}

-- Both devices took the same revision, so Main has two assignments of one
-- revision. Two different saves on Both are two revisions, and it shows
-- their join. The closed branch stays closed on both, and the work that its
-- close had not seen is kept.
-- The contents of the forecast in the one save that this token names.
fn alternative token str -> std.fs.Digest = {
  use std.fs
  var bytes = buffer 80 byte
  for b in "GRDNREV2" { push bytes b }
  for b in token { push bytes b }
  let status, view = fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert status == fs.Ok
  var one = try view
  let saves, contents = fs_branch_merge.heads one "forecast"
  assert saves == 1 && contents == 1
  (fs_project_branches.entry one "forecast").blob
}

fn met = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Anna Benoit Both Main "
  let mains, same = fs_branch_merge.heads s "Main"
  assert mains == 2 && same == 1
  let two, different = fs_branch_merge.heads s "Both"
  assert two == 2 && different == 2
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  var his = fs_project_branches.view (fs_project_branches.entry s "Benoit").file
  var both = fs_project_branches.view (fs_project_branches.entry s "Both").file
  let found, file, bytes = fs.late s 0
  assert found == fs.Ok && (fs.lookup s file).status == fs.Missing
  let shut, _ = fs.branch (ref fs_project_branches.root) file
  assert shut == fs.Missing
  let ok, lost = fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert ok == fs.Ok
  var late = try lost
  fs_client.body trunk "forecast" "rain"
  assert (fs_project_branches.selected trunk).len == 32
  fs_client.body his "forecast" "sun"
  fs_client.body his "notes" "ben"
  fs_client.body late "forecast" "late work"
  assert (fs.open both "notes" fs.READ (fs.any ())).status == fs.Missing
  assert (fs_project_branches.selected both).len == 56
  let saved, contents = fs_branch_merge.heads both "forecast"
  assert saved == 2 && contents == 2

  -- Each of the two is also a revision of its own, as its author left it.
  let sides = fs_project_branches.selected both
  let first = alternative sides[8..32]
  let second = alternative sides[32..56]
  assert !sys.fs.blobs.same first second

  -- The entry's own digest names one of the two saves. A review of only
  -- that one cannot publish over the other.
  var entry = fs_project_branches.entry s "Both"
  let joined = fs_project_branches.selected both
  let status, all = fs.selected s entry.file
  assert status == fs.Ok && sys.fs.blobs.same all joined
  assert !sys.fs.blobs.same (fs_branch_merge.digest entry) (sha256 joined)
  assert (fs.publish s (fs_branch_merge.reference entry) (fs_branch_merge.digest entry) joined (fs_client.id 40)).status == fs.Conflict
}

-- A save from both parents leaves one assignment on the entry. A branch with
-- the late work ends its place among what was lost.
fn resolved = {
  met ()
  var s = fs_project_branches.catalogue ()
  var entry = fs_project_branches.entry s "Both"
  let _, joined = std.fs.selected s entry.file
  assert (std.fs.publish s (fs_branch_merge.reference entry) (sha256 joined) joined (fs_client.id 41)).status == std.fs.Ok
  let one, _ = fs_branch_merge.heads s "Both"
  assert one == 1
  var both = fs_project_branches.view (fs_project_branches.entry s "Both").file
  fs_client.save both "forecast" "agreed" 30
  let _, _, bytes = std.fs.late s 0
  fs_project_branches.fork s "Kept" bytes 42
  settled true
}

fn settled near bool = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Anna Benoit Both Kept Main "
  let nothing, _, _ = std.fs.late s 0
  assert nothing == std.fs.Missing
  var kept = fs_project_branches.view (fs_project_branches.entry s "Kept").file
  fs_client.body kept "forecast" "late work"
  let count, contents = fs_branch_merge.heads s "Both"
  assert count == 1 && contents == 1
  var both = fs_project_branches.view (fs_project_branches.entry s "Both").file
  fs_client.body both "forecast" "agreed"
  assert (fs_project_branches.selected both).len == 32
  -- The other device's request has no receipt here. One store holds both
  -- devices, and with it what each noted of the other, so this can't ask a
  -- device for its own.
  assert (std.fs.recover both (fs_client.id (if near then 13 else 23))).status == std.fs.Missing
}

fn client port wchan std.fs.Attach, stage int, finish wchan bool = {
  fs_project_branches.root = std.fs.Root { port }
  match stage {
    0 => begun ()
    1 => far ()
    2 => near ()
    3 => met ()
    4 => resolved ()
    _ => settled (stage % 2 == 0)
  }
  try send finish true
}

-- An app on the far device is there before the project's first save, with one
-- session that waits and one that read the empty project.
fn app port wchan std.fs.Attach, ready wchan bool, start rchan bool, seen wchan bool = {
  use std.fs
  var root = fs.Root { port }
  var s = fs_client.connected root
  let top = fs.lookup s 1
  var waiting = fs_client.connected root
  if let tx = waiting.tx then {
    try send tx fs.Request { op = fs.WAIT, filesystem = top.info.filesystem, offset = 1, expected = top.info.revision }
  }
  fs_project_branches.names s "Main "
  try send ready true
  assert try recv start
  assert (fs.close s top.file 0 (fs_client.noid ())).status == fs.Ok
  let status, trunk = fs.branch root (fs_project_branches.entry s "Main").file
  assert status == fs.Ok
  if let _ = trunk then try send seen true
}

-- The far device starts empty and learns of the other branches from the near
-- one's records. Stage 2 is still apart from it.
fn main = {
  use sys.fs
  let stage = fs_project_branches.next 6
  let near = stage % 2 == 0
  fs.journalbase = if near then 0 else FAR
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-offline!") fs.MOUNT_COLLECTION stage 100
  let ready, waits = channel bool 1
  let start, told = channel bool 1
  let seen, done = channel bool 1
  let early_app = if stage == 1 then spawn cell app (clone fs_project_branches.root.tx) ready told seen else None
  if stage == 1 then assert try recv waits
  let early = if stage == 0 || stage == 2 then 0 else deliver (if near then FAR else 0) (stage == 3)
  if stage == 1 then {
    try send start true
    assert try recv done
  }
  drop early_app
  if stage == 3 then {
    assert early > 0
    assert fs.membership.journal.write (sha256 "offline shown") (shown ()) true == std.fs.Ok
  }
  if stage == 4 then {
    var other = arr 32 byte
    assert recordread (sha256 "offline shown") 0 other == 32
    assert fs.blobs.same other (shown ())
  }
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) stage finish
  assert try recv ended
  fs_project_branches.done stage 6
  drop worker
}
