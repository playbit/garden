-- Closed branches give their room back. More is saved on them than the disk
-- holds, while an entry, an open view and a closed branch that somebody
-- still reads keep their own files. Then one branch fills the disk.
const BODY int = 4 * std.fs.WINDOW
const SMALL int = 65536

-- Each page starts with its own number, so no two pages of the test match.
fn write s ref std.fs.Session, name str, salt int, n u64 -> std.fs.Status = writes s name BODY salt n

fn writes s ref std.fs.Session, name str, size int, salt int, n u64 -> std.fs.Status = {
  use std.fs
  let f = fs_client.opened s name fs.WRITE (fs.any ())
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  let part = if size < fs.WINDOW then size else fs.WINDOW
  for w in 0..size / part {
    for p in 0..part / 4096 { store data (p * 4096) (salt * BODY + w * fs.WINDOW + p * 4096) }
    let status, _ = fs.writememory s f (w * fs.WINDOW) (clone mem) part
    if status != fs.Ok then {
      assert (fs.close s f fs.DISCARD (fs_client.noid ())).status == fs.Ok
      return status
    }
  }
  let r = fs.close s f fs.SYNC (fs_client.id n)
  if r.status != fs.Ok then {
    assert (fs.close s f fs.DISCARD (fs_client.noid ())).status == fs.Stale
  }
  r.status
}

-- Read and do not map. A mapped body stays until its reader ends.
fn holds s ref std.fs.Session, f std.fs.Token, size int, salt int = {
  for p in 0..size / 4096 {
    var word = arr 8 byte
    let status, n = std.fs.read s f (p * 4096) word
    assert status == std.fs.Ok && n == 8 && load int word 0 == salt * BODY + p * 4096
  }
  var end = arr 8 byte
  let status, n = std.fs.read s f size end
  assert status == std.fs.Ok && n == 0
}

fn shows s ref std.fs.Session, name str, size int, salt int = {
  let f = fs_client.opened s name std.fs.READ (std.fs.any ())
  holds s f size salt
  assert (std.fs.close s f 0 (fs_client.noid ())).status == std.fs.Ok
}

fn shut s ref std.fs.Session, name str, n u64 -> std.fs.Status = {
  let r = std.fs.open s name std.fs.READ (std.fs.any ())
  assert r.status == std.fs.Ok
  let closed = std.fs.delete s r.file (fs_client.id n)
  assert (std.fs.close s r.file 0 (fs_client.noid ())).status == std.fs.Ok
  closed.status
}

-- One line of work after another, each closed when it is done.
fn churn s ref std.fs.Session, start str, first int, count int = {
  for i in first..first + count {
    let n = 1000 + 4 * u64 i
    let scratch = fs_project_branches.fork s "Scratch" start n
    var v = fs_project_branches.view scratch.file
    assert write v "map" (100 + i) (n + 1) == std.fs.Ok
    drop v
    assert shut s "Scratch" (n + 2) == std.fs.Ok
  }
}

fn swept bytes str, n u64 = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  let status, none = fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert status == fs.Missing
  if let _ = none then panic "a swept revision opened"
  let f = fs_client.opened s "Again" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fs_client.put s f 0 bytes
  assert (fs.close s f fs.SYNC (fs_client.id n)).status == fs.Missing
}

-- Publish a folder of two files with one save, and close the branch after a
-- later edit of one of them. The revision of that one save comes back.
fn published s ref std.fs.Session, start str, salt int, n u64 -> std.fs.Revision = {
  use std.fs
  let entry = fs_project_branches.fork s "Set" start n
  var v = fs_project_branches.view entry.file
  assert writes v "kit/day" SMALL salt (n + 1) == fs.Ok && writes v "kit/night" SMALL (salt + 1) (n + 2) == fs.Ok
  let folder = fs.open v "kit" fs.READ (fs.any ())
  let top = fs.lookup v 1
  assert (fs.copyat v folder top "kit 2" fs.EXCLUSIVE (fs_client.id (n + 3))).status == fs.Ok
  let one = fs_project_branches.selected v
  assert writes v "kit 2/day" SMALL (salt + 2) (n + 4) == fs.Ok
  drop v
  assert shut s "Set" (n + 5) == fs.Ok
  one
}

-- Every save keeps its members for good: which files, under which names and
-- with which contents. A sweep takes the contents of one that nothing held.
fn members = {
  use sys.fs
  var sets = 0
  var whole = 0
  for i in 0..fs.publication.groups.len {
    let g = ref fs.publication.groups[i]
    let top = ref fs.publication.facts[g.start]
    if g.count != 3 || !fs.blobs.same top.name "kit 2" then continue
    for j in 1..3 {
      let f = ref fs.publication.facts[g.start + j]
      assert f.op == fs.resolver.Birth && f.parent == top.id && load int f.fields.body.bytes 8 == SMALL
      assert fs.blobs.same f.name "day" || fs.blobs.same f.name "night"
    }
    sets = sets + 1
    var one = fs.views.Groups { }
    fs.retention.keep one i
    if fs.retention.intact one then whole = whole + 1
  }
  assert sets == 2 && whole == 1
}

fn collected = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  assert write trunk "map" 1 1 == fs.Ok
  let start = fs_project_branches.selected trunk
  var gone = fs_project_branches.view (fs_project_branches.fork s "Gone" start 2).file
  assert write gone "map" 2 3 == fs.Ok
  var pin = fs_project_branches.fork s "Pin" (fs_project_branches.selected gone) 4
  assert write gone "map" 3 5 == fs.Ok
  let last = fs_project_branches.selected gone
  drop gone
  var lastinfo = fs_project_branches.entry s "Gone"
  var reader = fs_project_branches.pinned lastinfo
  let reading = fs_client.opened reader "map" fs.READ (fs.any ())
  var live = fs_project_branches.view (fs_project_branches.fork s "Live" start 6).file
  assert write live "map" 4 7 == fs.Ok
  let after = fs_project_branches.selected live
  let place = fs.lookup s 1
  assert place.status == fs.Ok
  let ready = fs.result (fs.call s { op = fs.COPY_PREPARE, destination = place.file, filesystem = lastinfo.filesystem, path = "Copied", mode = fs.EXCLUSIVE, request = fs_client.id 17 })
  assert ready.status == fs.Ok
  let from_entry = fs_client.opened s "Gone" fs.READ (fs.any ())
  var packet = fs.call s { op = fs.COPY_EXPORT, file = from_entry, mode = fs.EXCLUSIVE, expected = ready.file, filesystem = lastinfo.filesystem }
  assert packet.status == fs.Ok
  assert (fs.close s from_entry 0 (fs_client.noid ())).status == fs.Ok
  assert shut s "Gone" 8 == fs.Ok
  assert shut s "Live" 9 == fs.Ok
  var lent = fs_project_branches.view (fs_project_branches.fork s "Lent" start 14).file
  assert writes lent "map" SMALL 5 15 == fs.Ok
  let status, grant = fs.pin (ref fs_project_branches.root) (fs_project_branches.entry lent "map").blob
  assert status == fs.Ok
  var one = try grant
  drop lent
  assert shut s "Lent" 16 == fs.Ok

  let set = published s start 20 5000
  var kit = fs_project_branches.fork s "Kit" set 5010
  published s start 30 5020

  churn s start 0 36
  let window = fs.maprange one { } 4096 4096
  assert window.status == fs.Ok
  drop one
  shows trunk "map" BODY 1
  var pinned = fs_project_branches.pinned pin
  shows pinned "map" BODY 2
  holds reader reading BODY 3
  shows live "map" BODY 4
  drop reader
  drop live
  churn s start 36 4
  var both = fs_project_branches.pinned kit
  shows both "kit 2/day" SMALL 20
  shows both "kit 2/night" SMALL 21
  drop both
  swept last 10
  swept after 11
  let copied = fs.call s { op = fs.COPY_IMPORT, file = ready.file, memory = packet.memory, count = packet.count, request = fs_client.id 17 }
  assert copied.status == fs.Missing
  shows pinned "map" BODY 2

  -- What a swept branch had can be saved again.
  assert write trunk "map" 3 12 == fs.Ok
  shows trunk "map" BODY 3
  print "branches: 320 MiB of closed branches passed through\n"
}

fn full = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  shows trunk "map" BODY 3
  var pinned = fs_project_branches.view (fs_project_branches.entry s "Pin").file
  shows pinned "map" BODY 2
  let start = fs_project_branches.selected trunk
  fs_project_branches.fork s "Spare" start 18
  var kept = 0
  while kept < 40 {
    let status = write trunk "map" (200 + kept) (100 + u64 kept)
    if status != fs.Ok then {
      assert status == fs.Full
      break
    }
    kept = kept + 1
  }
  print "branches: " kept " saves filled the disk\n"
  assert kept > 8 && kept < 32
  shows trunk "map" BODY (199 + kept)
  assert (fs.recover trunk (fs_client.id (100 + u64 kept))).status == fs.Missing

  -- Smaller files take what is left. Each one that was saved is there.
  var small = 0
  while small < 200 {
    let status = writes trunk "small" SMALL (300 + small) (200 + u64 small)
    if status != fs.Ok then {
      assert status == fs.Full
      break
    }
    shows trunk "small" SMALL (300 + small)
    small = small + 1
  }
  print "branches: then " small " small ones\n"
  assert small < 200
  var notes = 0
  while notes < 200 {
    let f = fs_client.opened trunk "note" fs.WRITE (fs.any ())
    fs_client.put trunk f 0 "short"
    let r = fs.close trunk f fs.SYNC (fs_client.id (400 + u64 notes))
    if r.status != fs.Ok then {
      assert r.status == fs.Full
      break
    }
    notes = notes + 1
  }
  print "branches: and " notes " notes\n"
  assert notes < 200

  -- Closing a branch still works.
  assert shut s "Pin" 13 == fs.Ok

  -- Its room can be used once the service has seen that the view is gone.
  drop pinned
  while writes trunk "small" SMALL 499 599 != fs.Ok { yield () }
  for i in 0..40 { assert writes trunk "small" SMALL (500 + i) (600 + u64 i) == fs.Ok }
  assert write trunk "map" 6 15 == fs.Full
  shows trunk "map" BODY (199 + kept)
}

fn renamed s ref std.fs.Session, name str, n u64 -> std.fs.Status = {
  use std.fs
  let r = fs.open s name fs.READ (fs.any ())
  let top = fs.lookup s 1
  let moved = fs.move s r top name 0 (fs_client.id n)
  assert (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  assert (fs.close s top.file 0 (fs_client.noid ())).status == fs.Ok
  moved.status
}

-- The reserve is gone. Small saves can't take what the next close needs.
fn spent = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  -- A move that changes nothing is a record too.
  var moves = 0
  while moves < 400 && renamed trunk "small" (2000 + u64 moves) == fs.Ok { moves = moves + 1 }
  print "branches: and " moves " empty moves\n"
  assert moves < 400
  var more = 0
  while more < 400 && writes trunk "note" 5 more (1000 + u64 more) == fs.Ok { more = more + 1 }
  print "branches: and " more " without a reserve\n"
  assert more < 400
  assert shut s "Spare" 19 == fs.Ok
}

fn finished = {
  var s = fs_project_branches.catalogue ()
  -- Race is the folder of the file that arrived under it.
  fs_project_branches.names s "Kit Main Race "
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  shows trunk "small" SMALL 539
  let f = fs_client.opened trunk "map" std.fs.READ (std.fs.any ())
  var word = arr 8 byte
  let status, _ = std.fs.read trunk f 0 word
  assert status == std.fs.Ok
  holds trunk f BODY (load int word 0 / BODY)
  assert (std.fs.recover trunk (fs_client.id 12)).status == std.fs.Ok
  assert (std.fs.recover trunk (fs_client.id 15)).status == std.fs.Missing
}

fn sweep = {
  var cursor = 0
  while sys.fs.retention.reclaim cursor { }
}

-- A refused record write sweeps and tries again, and the save it writes
-- stays. This runs in the service's cell on a revision that nothing holds.
fn guards = {
  var kept = sys.fs.retention.held ()
  var old = sys.fs.views.Groups { }
  var slot = -1
  for i in 0..sys.fs.publication.groups.len {
    var one = sys.fs.views.Groups { }
    sys.fs.retention.keep one i
    if !sys.fs.retention.has (ref kept) i && sys.fs.retention.intact one then {
      old = one
      slot = i
    }
  }
  assert slot >= 0
  sys.fs.retention.writing = slot + 1
  sweep ()
  sys.fs.retention.writing = 0
  assert sys.fs.retention.intact old

  -- A copy holds what it is copying.
  let g = ref sys.fs.publication.groups[slot]
  trim sys.fs.copies.rows
  for f in sys.fs.publication.facts[g.start..g.start + g.count] {
    let d = f.fields.body.bytes
    if d.len != 64 then continue
    let info = std.fs.FileInfo { blob = sha256 d, descriptor = try decode std.fs.BlobInfo d }
    push sys.fs.copies.rows sys.fs.copies.Row { parent = -1, info = info }
  }
  sweep ()
  assert sys.fs.retention.intact old
  trim sys.fs.copies.rows
  sweep ()
  assert !sys.fs.retention.intact old
}

-- A record that saves this body on a branch, following that branch's birth.
fn saves serial int, file int, start str, body std.fs.BlobInfo, name str, branch int, birth std.fs.Token -> buffer byte = {
  let plain = fs_branch_records.large serial file 1 3 (try sys.fs.revision.parse start) body name "k"
  var wire = buffer byte
  for b in plain[0..plain.len - 24] { push wire b }
  fs_branch_records.addtoken wire birth
  fs_branch_records.addint wire branch
  fs_branch_records.addint wire 9
  var tail = arr 8 byte
  store tail 0 (u32 1)
  store tail 4 (u32 7)
  fs_branch_records.add wire tail
  wire
}

-- A sweep keeps a save that arrives after its branch closed, until a new
-- branch that has it closes too. It is the same when the closed branch stays
-- as a folder. A save that follows one whose file went is still found, and
-- can't be opened or forked.
fn raced = {
  use sys.fs
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view std.fs.MAIN
  let start = fs_project_branches.selected trunk
  drop trunk
  var page = arr 4096 byte
  store page 0 777777
  assert fs.blobs.begin page.len == fs.blobs.Ok && fs.blobs.append page == fs.blobs.Ok
  let body = std.fs.blobinfo page.len 5 6 (sha256 page)
  assert fs.blobs.same (fs.blobs.finish 5 6 true).pin.id (sha256 body)
  let file = (fs_project_branches.fork s "Race" start 700).file
  let birth = fs_branch_records.last ()
  fs_branch_records.close s "Race" 701
  assert fs_branch_records.deliver 990 (saves 990 1090 start body "raced" file birth) == std.fs.Ok
  assert fs_branch_records.deliver 991 (fs_branch_records.small 991 1091 file (fs_branch_records.one birth) "note" "z" 0 0 (fs_branch_records.none ()) 8) == std.fs.Ok
  sweep ()
  let found, id, bytes = std.fs.late s 0
  assert found == std.fs.Ok && id == file
  let status, exact = std.fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert status == std.fs.Ok
  drop exact
  fs_project_branches.fork s "Raced" bytes 702
  let entry = fs.publication.groups.len - 1
  fs_branch_records.close s "Raced" 703
  let slot = fs.revision.slotof (fs_branch_records.token 990)
  loop {
    var kept = fs.retention.held ()
    if !fs.retention.has kept slot then break
    yield ()
  }

  -- An entry being written holds what it selects, also when it is a copy of
  -- one that closed. So does a transfer to another device.
  fs.retention.writing = entry + 1
  sweep ()
  fs.retention.writing = 0
  fs.peer.outgoing = Some fs.blobs.Pin { id = sha256 body }
  sweep ()
  fs.peer.outgoing = None
  assert (fs.blobs.descriptor (sha256 body) (sha256 body)).status == fs.blobs.Ok
  sweep ()
  assert (fs.blobs.descriptor (sha256 body) (sha256 body)).status != fs.blobs.Ok

  let after = fs_branch_records.one (fs_branch_records.token 990)
  assert fs_branch_records.deliver 992 (fs_branch_records.small 992 1092 1 after "after" "z" file 9 (fs_branch_records.one (fs_branch_records.event 990)) 8) == std.fs.Ok
  let again, same, next = std.fs.late s 0
  assert again == std.fs.Ok && same == file
  let missing, _ = std.fs.exact (ref fs_project_branches.root) (sha256 next)
  assert missing == std.fs.Missing
  let f = fs_client.opened s "Again" (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  fs_client.put s f 0 next
  assert (std.fs.close s f std.fs.SYNC (fs_client.id 704)).status == std.fs.Missing
}

-- With no room for the reserve, contents from another device are not kept.
fn crowded = {
  use sys.fs
  let _ = fs.retention.spend ()
  var piece = arr 65536 byte
  var filled = 0
  loop {
    for p in 0..16 { store piece (p * 4096) (filled * 16 + p + 1) }
    if recordstage piece.len != 0 then break
    if recordwrite 0 piece < 0 || recordfinish (sha256 piece) < 0 then break
    filled = filled + 1
  }
  let _ = recordfinish ""
  assert fs.retention.reserve () < 0
  let d = std.fs.blobinfo 4096 5 6 (sha256 "not here")
  assert !fs.peer.expect d && fs.peer.needed (sha256 d) && fs.peer.needed (sha256 d) && fs.peer.needs.len == 1
  assert fs.peer.using (sha256 d)
  assert fs.peer.expect d && fs.peer.unstored
  fs.peer.settled ()
  assert !fs.peer.unstored
  assert !fs.peer.expect d
  for i in 0..filled {
    for p in 0..16 { store piece (p * 4096) (i * 16 + p + 1) }
    assert recorddrop (sha256 piece) >= 0
  }
}

-- A record needs two files' contents. A program here saves the second while
-- the peer is asked for the first.
fn arrived = {
  use sys.fs
  let body = "saved here meanwhile"
  let d = std.fs.blobinfo body.len 5 6 (sha256 body)
  let first = std.fs.blobinfo 4096 5 6 (sha256 "still not here")
  assert fs.peer.needed (sha256 first) && fs.peer.needed (sha256 d)
  var r = fs.peer.Frame { }
  assert fs.peer.asks (ref r) && r.op == fs.peer.LACKING && fs.blobs.same r.digest (sha256 first)
  assert fs.blobs.begin body.len == fs.blobs.Ok && fs.blobs.append body == fs.blobs.Ok
  assert (fs.blobs.finish 5 6 true).status == fs.blobs.Ok
  assert fs.peer.asks (ref r) && fs.blobs.same r.digest (sha256 first)
  fs.peer.answered = 1
  assert !fs.peer.asks (ref r)
  fs.peer.settled ()
}

fn client port wchan std.fs.Attach, stage int, finish wchan bool = {
  fs_project_branches.root = std.fs.Root { port }
  match stage {
    0 => collected ()
    1 => full ()
    2 => finished ()
    _ => spent ()
  }
  try send finish true
}

fn run stage int = {
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) stage finish
  assert try recv ended
}

fn main = {
  let stage = fs_project_branches.next 2
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-collects") sys.fs.MOUNT_COLLECTION stage 100
  run stage
  match stage {
    0 => {
      guards ()
      raced ()
    }
    1 => {
      assert sys.fs.retention.spend ()
      run (-1)
      crowded ()
      arrived ()
      -- The mark of a finished stage needs room too.
      let _ = sys.fs.retention.spend ()
    }
    _ => members ()
  }
  fs_project_branches.done stage 2
  drop worker
}
