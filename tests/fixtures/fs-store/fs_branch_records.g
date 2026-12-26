-- Records of a remote author that no honest client writes, or that only
-- concurrent edits produce. Each is refused or installed whole, and the
-- service goes on: an untrusted record never ends it.
const AUTHOR u64 = 77

fn token serial int -> std.fs.Token = {
  var t = std.fs.Token { serial = u64 serial }
  t.epoch[0] = AUTHOR
  t.epoch[1] = 1
  t
}

fn event serial int -> std.fs.Token = {
  var t = token serial
  t.serial = t.serial | sys.fs.collection.CATALOG
  t
}

fn add wire ref buffer byte, bytes str = { for b in bytes { push wire b } }

fn addint wire ref buffer byte, n int = {
  var b = arr 8 byte
  store b 0 n
  add wire b
}

fn addtoken wire ref buffer byte, t std.fs.Token = {
  var b = arr 24 byte
  store b 0 t
  add wire b
}

-- An inline body close, with dependencies already in v8 order.
fn small serial int, file int, parent int, deps slice std.fs.Token, name str, body str, branch int, time int, entry slice std.fs.Token, form int -> buffer byte = {
  var wire = buffer byte
  add wire "GRDNFIL9"
  addint wire 900
  addint wire serial
  add wire sys.fs.filesystem
  addtoken wire (token serial)
  addint wire 1
  addint wire file
  addint wire parent
  addint wire 5
  addint wire 6
  var last = arr 4 byte
  store last 0 (u16 deps.len)
  last[2] = byte name.len
  last[3] = byte body.len
  add wire last
  for t in deps { addtoken wire t }
  add wire name
  add wire body
  for t in entry { addtoken wire t }
  addint wire branch
  addint wire time
  var tail = arr 8 byte
  store tail 0 (u32 entry.len)
  store tail 4 (u32 form)
  add wire tail
  wire
}

fn deliver serial int, bytes str -> std.fs.Status = {
  var author = arr 2 u64
  author[0] = AUTHOR
  author[1] = 1
  var grants = arr sys.fs.peer.GRANTS sys.fs.peer.Grant
  grants[0] = sys.fs.peer.Grant { author, 1, 1000, 1999, 1 }
  var start = sys.fs.peer.Frame { index = serial, size = bytes.len, digest = sha256 bytes }
  var slot = 0
  sys.fs.peer.publish grants (ref start) bytes slot
}

fn none -> buffer std.fs.Token = buffer std.fs.Token

fn one t std.fs.Token -> buffer std.fs.Token = {
  var b = buffer std.fs.Token
  push b t
  b
}

-- A v7 payload with one changed or born row.
fn large serial int, file int, parent int, flags int, deps slice std.fs.Token, descriptor std.fs.BlobInfo, name str, kind str -> buffer byte = {
  var wire = buffer byte
  add wire "GRDNFIL9"
  addint wire 900
  addint wire serial
  add wire sys.fs.filesystem
  addtoken wire (token serial)
  addint wire 1
  addint wire 0
  addint wire file
  addint wire parent
  addint wire flags
  addtoken wire { }
  var counts = arr 16 byte
  store counts 0 (u32 deps.len)
  store counts 4 (u32 1)
  add wire counts
  for t in deps { addtoken wire t }
  addint wire (-1)
  addint wire file
  addtoken wire { }
  add wire (sha256 descriptor)
  add wire descriptor
  var last = arr 4 byte
  store last 0 (u16 name.len)
  store last 2 (u16 kind.len)
  add wire last
  add wire name
  add wire kind
  addint wire 0
  addint wire 0
  var tail = arr 8 byte
  store tail 4 (u32 7)
  add wire tail
  wire
}

-- A v7 payload that moves or deletes. For a delete, prior is the revision of
-- the file that its author saw, and removed the files under it.
fn record prior std.fs.Token, serial int, op int, file int, parent int, flags int, deps slice std.fs.Token, removed slice int, name str, branch int, time int, entry slice std.fs.Token -> buffer byte = {
  var wire = buffer byte
  add wire "GRDNFIL9"
  addint wire 900
  addint wire serial
  add wire sys.fs.filesystem
  addtoken wire (token serial)
  addint wire 1
  addint wire op
  addint wire file
  addint wire parent
  addint wire flags
  addtoken wire prior
  var counts = arr 16 byte
  store counts 0 (u32 deps.len)
  store counts 8 (u32 removed.len)
  store counts 12 (u32 name.len)
  add wire counts
  for t in deps { addtoken wire t }
  for i in removed { addint wire i }
  add wire name
  for t in entry { addtoken wire t }
  addint wire branch
  addint wire time
  var tail = arr 8 byte
  store tail 0 (u32 entry.len)
  store tail 4 (u32 7)
  add wire tail
  wire
}

-- The newest catalogue event.
fn last -> std.fs.Token = {
  var t = std.fs.Token { }
  for g in sys.fs.publication.groups { if sys.fs.collection.catalogued g.edit.stamp then t = sys.fs.publication.token g.edit.stamp }
  t
}

-- A revision of a save that no journal has.
fn unknown -> buffer 32 byte = {
  var b = buffer 32 byte
  for c in "GRDNREV2" { push b c }
  for i in 0..24 { push b (byte (i + 1)) }
  b
}

fn founding -> std.fs.Status = {
  let status, tips = sys.fs.collection.everything ()
  assert status == std.fs.Ok
  deliver 5 (small 5 1000 1 (none ()) "Theirs" (sys.fs.revision.encode tips) 0 0 (none ()) 8)
}

-- Only its owner's mount gives a project with saves its first branch.
fn plain = {
  var s = fs_project_branches.catalogue ()
  fs_client.save s "forecast" "sun" 1
  assert founding () == std.fs.Denied && !sys.fs.collection.active
  fs_client.body s "forecast" "sun"
}

-- A refused trailer leaves nothing staged.
fn trailer = {
  assert deliver 1 (small 1 1000 1 (none ()) "x" "x" 0 0 (none ()) 9) == std.fs.Damaged
}

-- A file on a branch holds the bytes of a revision that nobody checked.
fn planted trunk ref std.fs.Session = {
  let f = fs_client.opened trunk "planted" std.fs.WRITE (std.fs.any ())
  fs_client.put trunk f 0 (unknown ())
  let info = fs_client.closeok trunk f std.fs.SYNC 11
  let status, none = std.fs.exact (ref fs_project_branches.root) (digest info)
  assert status == std.fs.Missing
  if let _ = none then panic "an unchecked revision opened"
  assert deliver 2 (named info.descriptor) == std.fs.Ok
}

fn digest info std.fs.FileInfo -> std.fs.Digest = try decode std.fs.Digest info.descriptor[32..64]

fn named d std.fs.BlobInfo -> buffer byte = large 2 1001 1 1 (none ()) d "named" ""

-- While a view of an entry is open, a concurrent edit gives the entry an
-- ordinary body too. It is no branch until somebody decides.
fn mixed s ref std.fs.Session = {
  assert deliver 10 (small 10 1002 1 (none ()) "mixed" "x" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 11 (small 11 1002 0 (one (event 10)) "" "GRDNREV2" 0 0 (none ()) 8) == std.fs.Ok
  var theirs = fs_project_branches.view 1002
  assert deliver 12 (small 12 1002 0 (one (event 10)) "" "y" 0 0 (none ()) 8) == std.fs.Ok
  assert (fs_project_branches.selected theirs).len == 8
  let f = fs_client.opened theirs "new" std.fs.WRITE (std.fs.any ())
  assert (std.fs.close theirs f std.fs.SYNC (fs_client.id 12)).status == std.fs.Missing
  let w = fs_client.opened s "mixed" std.fs.WRITE (std.fs.any ())
  fs_client.put s w 0 "GRDNREV2"
  fs_client.closeok s w std.fs.SYNC 13
  fs_client.save theirs "new" "kept" 14
}

-- A kind that no save on the branch follows does not stop the next save.
fn labelled = {
  assert deliver 20 (small 20 1003 1 (none ()) "labelled" "x" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 21 (small 21 1003 0 (one (event 20)) "" "GRDNREV2" 0 0 (none ()) 8) == std.fs.Ok
  -- Neither a new branch nor a new body for one can bring a kind along.
  var s = fs_project_branches.catalogue ()
  let empty = fs_project_branches.entry s "labelled"
  assert deliver 23 (large 23 1009 1 3 (one (event 21)) empty.descriptor "typed" "k") == std.fs.Damaged
  assert deliver 24 (large 24 1003 0 3 (one (event 21)) empty.descriptor "" "k") == std.fs.Damaged
  let d = std.fs.blobinfo 1 5 6 (sha256 "x")
  assert deliver 22 (large 22 1003 0 2 (one (event 20)) d "" "k") == std.fs.Ok
  -- Nor does a file that has a kind become one.
  assert deliver 25 (large 25 1009 1 3 (one (event 21)) d "typed" "k") == std.fs.Ok
  assert deliver 26 (large 26 1009 0 1 (one (event 25)) empty.descriptor "" "k") == std.fs.Damaged
  var theirs = fs_project_branches.view 1003
  fs_client.save theirs "new" "kept" 15
}

-- The owner deletes Main while somebody else puts a file under it.
fn orphaned s ref std.fs.Session, trunk ref std.fs.Session, main int = {
  let gone = std.fs.open s "Main" std.fs.READ (std.fs.any ())
  assert (std.fs.delete s gone.file (fs_client.id 16)).status == std.fs.Ok
  assert deliver 30 (small 30 1004 main (one (started ())) "note" "z" 0 0 (none ()) 8) == std.fs.Ok
  fs_client.body trunk "before" "1"
  let f = fs_client.opened trunk "before" std.fs.WRITE (std.fs.any ())
  assert (std.fs.close trunk f std.fs.SYNC (fs_client.id 17)).status == std.fs.Missing
}

-- A rename by somebody who knew only the first save brings a closed branch
-- back without the second. Its open view follows, and so does the journal.
fn revived s ref std.fs.Session, trunk ref std.fs.Session = {
  let file = (fs_project_branches.fork s "Revived" (fs_project_branches.selected trunk) 30).file
  var v = fs_project_branches.view file
  fs_client.save v "d/x" "1" 31
  let seen = last ()
  let later = (fs_client.save v "d/y" "2" 32).revision
  let gone = std.fs.open s "Revived" std.fs.READ (std.fs.any ())
  assert (std.fs.delete s gone.file (fs_client.id 33)).status == std.fs.Ok
  assert deliver 40 (record { } 40 std.fs.MOVE file 1 0 (one seen) (buffer int) "Back" 0 0 (none ())) == std.fs.Ok
  assert (std.fs.open v "d/y" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  -- A file opened before that can still be read, so the view holds its save.
  var kept = sys.fs.retention.held ()
  assert sys.fs.retention.has (ref kept) (sys.fs.revision.slotof later)
  let d = std.fs.open v "d" std.fs.READ (std.fs.any ())
  assert (std.fs.delete v d.file (fs_client.id 34)).status == std.fs.Ok
}

-- A save arrives while its branch is undecided, and a delete of the ordinary
-- body then decides. The view had to wait for that save's file.
fn undecided = {
  assert deliver 41 (small 41 1005 1 (none ()) "undecided" "x" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 42 (small 42 1005 0 (one (event 41)) "" "GRDNREV2" 0 0 (none ()) 8) == std.fs.Ok
  var v = fs_project_branches.view 1005
  assert deliver 43 (small 43 1005 0 (one (event 41)) "" "y" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 44 (small 44 1006 1 (none ()) "f" "v" 1005 9 (one (event 42)) 8) == std.fs.Ok
  assert (std.fs.open v "f" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  var ids = buffer int
  push ids 1005
  assert deliver 45 (record (token 43) 45 std.fs.DELETE 1005 0 0 (one (event 43)) ids "" 0 0 (none ())) == std.fs.Ok
  fs_client.body v "f" "v"
}

-- A refused revision is forgotten. A later record that names its descriptor
-- names nothing.
fn refusedbody trunk ref std.fs.Session, main int = {
  let body = sys.fs.revision.single (token 44)
  let d = std.fs.blobinfo 32 5 6 (sha256 body)
  assert deliver 46 (small 46 main 0 (one (started ())) "" body 0 0 (none ()) 8) != std.fs.Ok
  assert deliver 47 (large 47 1005 0 1 (one (event 44)) d "" "") != std.fs.Ok
  fs_client.body trunk "before" "1"
}

-- The founding event of this project.
fn started -> std.fs.Token = {
  for g in sys.fs.publication.groups { if sys.fs.collection.catalogued g.edit.stamp then return sys.fs.publication.token g.edit.stamp }
  panic "no founding"
}

fn faults = {
  var s = fs_project_branches.catalogue ()
  let main = fs_project_branches.entry s "Main"
  var trunk = fs_project_branches.view main.file
  trailer ()
  fs_client.save trunk "before" "1" 10
  planted trunk
  mixed s
  labelled ()
  revived s trunk
  undecided ()
  refusedbody trunk main.file
  orphaned s trunk main.file
}

fn finished = {
  var mixed = fs_project_branches.view 1002
  fs_client.body mixed "new" "kept"
  var labelled = fs_project_branches.view 1003
  fs_client.body labelled "new" "kept"
  var s = fs_project_branches.catalogue ()
  var back = fs_project_branches.view (fs_project_branches.entry s "Back").file
  fs_client.body back "before" "1"
  assert (std.fs.open back "d" std.fs.READ (std.fs.any ())).status == std.fs.Missing
}

fn main = {
  let stage = fs_project_branches.next 2
  let kind = if stage == 0 then sys.fs.MOUNT_PROJECT else sys.fs.MOUNT_COLLECTION
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-records!") kind stage
  match stage {
    0 => plain ()
    1 => faults ()
    _ => finished ()
  }
  fs_project_branches.done stage 2
  drop worker
}
