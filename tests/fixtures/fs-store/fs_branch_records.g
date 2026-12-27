-- Records of a remote author that no honest client writes, or that only
-- concurrent edits produce. Each is refused or installed whole, and the
-- service goes on: an untrusted record never ends it.
const AUTHOR u64 = 77

-- Taken from AUTHOR for a writer whose name sorts before every mount's.
global below u64

-- The author may make files from 1000 to 1999, moved up by this.
global above int

-- The author writes in the name of this mount.
global forged bool

-- No grant names the author.
global unnamed bool

fn token serial int -> std.fs.Token = {
  var t = std.fs.Token { serial = u64 serial }
  t.epoch[0] = AUTHOR - below
  t.epoch[1] = 1
  if forged then t.epoch = sys.fs.epoch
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
  author[0] = AUTHOR - below
  author[1] = 1
  var grants = arr sys.fs.peer.GRANTS sys.fs.peer.Grant
  if !unnamed then grants[0] = sys.fs.peer.Grant { author, 1, 1000 + above, 1999 + above, 1 }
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

-- The same record as before projects had branches, without a trailer.
fn untagged wire str, magic str -> buffer byte = {
  var old = buffer byte
  add old magic
  add old wire[8..wire.len - 24]
  old
}

-- Somebody's edit of the catalogue reaches a project with saves and changes
-- no file of Main.
fn plain = {
  var s = fs_project_branches.catalogue ()
  fs_client.save s "forecast" "sun" 1
  assert deliver 5 (small 5 1000 1 (none ()) "Theirs" "GRDNREV2" 0 0 (none ()) 8) == std.fs.Ok
  fs_client.body s "forecast" "sun"
  assert (std.fs.open s "Theirs" std.fs.READ (std.fs.any ())).status == std.fs.Missing
}

-- Saves from before the project had branches can arrive at any time, in both
-- layouts. They are on Main, concurrent with what is there, and are stored as
-- they came. One that names a save of another branch is damaged.
fn older s ref std.fs.Session, trunk ref std.fs.Session = {
  let first = untagged (small 50 1050 1 (none ()) "older" "sleet" 0 0 (none ()) 8) "GRDNFIL8"
  assert deliver 50 first == std.fs.Ok && deliver 50 first == std.fs.Ok
  fs_client.body trunk "older" "sleet"
  let x = std.fs.blobinfo 1 5 6 (sha256 "x")
  let second = untagged (large 51 1051 1 1 (one (token 50)) x "older still" "") "GRDNFIL7"
  assert deliver 51 second == std.fs.Ok && deliver 51 second == std.fs.Ok
  assert (std.fs.open trunk "older still" std.fs.READ (std.fs.any ())).status == std.fs.Ok
  var both = one (token 50)
  push both (token 51)
  let third = untagged (large 54 1053 1 1 both x "after both" "") "GRDNFIL7"
  assert deliver 54 third == std.fs.Ok && deliver 54 third == std.fs.Ok
  assert deliver 52 (untagged (small 52 1052 1 (one (token 44)) "stray" "x" 0 0 (none ()) 8) "GRDNFIL8") == std.fs.Damaged
  fs_client.body trunk "before" "1"
  let info = fs_project_branches.entry s "Main"
  assert info.file == std.fs.MAIN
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

-- The owner deletes a branch while somebody else puts a file under it.
fn orphaned s ref std.fs.Session, trunk ref std.fs.Session = {
  let file = (fs_project_branches.fork s "Shelf" (fs_project_branches.selected trunk) 16).file
  let seen = last ()
  var v = fs_project_branches.view file
  close s "Shelf" 17
  assert deliver 130 (small 130 1004 file (one seen) "note" "z" 0 0 (none ()) 8) == std.fs.Ok
  fs_client.body v "before" "1"
  let f = fs_client.opened v "before" std.fs.WRITE (std.fs.any ())
  assert (std.fs.close v f std.fs.SYNC (fs_client.id 18)).status == std.fs.Missing
  -- What is left is a folder, which can't become a branch again.
  let w = fs_client.opened s "Shelf" std.fs.WRITE (std.fs.any ())
  fs_client.put s w 0 "GRDNREV2"
  assert (std.fs.close s w std.fs.SYNC (fs_client.id 19)).status == std.fs.Invalid
  -- It still tells of a save that the close had not seen.
  let base = try sys.fs.revision.parse (fs_project_branches.selected trunk)
  assert deliver 131 (small 131 1019 1 base "shelved" "y" file 9 (one seen) 8) == std.fs.Ok
  let status, id, start = std.fs.late s (file - 1)
  assert status == std.fs.Ok && id == file
  let found, view = std.fs.exact (ref fs_project_branches.root) (sha256 start)
  assert found == std.fs.Ok
  var shelved = try view
  fs_client.body shelved "shelved" "y"
  fs_project_branches.fork s "Shelved" start 37
  close s "Shelved" 38
}

-- Main is renamed like any branch. Nobody closes it, here or elsewhere.
fn permanent s ref std.fs.Session = {
  let source = std.fs.open s "Main" std.fs.READ (std.fs.any ())
  let top = std.fs.lookup s 1
  assert (std.fs.move s source top "Weather" 0 (fs_client.id 40)).status == std.fs.Ok
  let main = std.fs.lookup s std.fs.MAIN
  assert main.status == std.fs.Ok && (std.fs.delete s main.file (fs_client.id 41)).status == std.fs.Invalid
  var ids = buffer int
  push ids std.fs.MAIN
  assert deliver 153 (record main.info.revision 153 std.fs.DELETE std.fs.MAIN 0 0 (one (last ())) ids "" 0 0 (none ())) != std.fs.Ok
  let _ = fs_project_branches.view std.fs.MAIN
  let again = std.fs.open s "Weather" std.fs.READ (std.fs.any ())
  assert (std.fs.move s again top "Main" 0 (fs_client.id 42)).status == std.fs.Ok
}

-- The first closed branch after this ID with saves that no close had seen.
fn late s ref std.fs.Session, after int -> int, std.fs.Revision = {
  let status, id, bytes = std.fs.late s after
  assert status == (if id == 0 then std.fs.Missing else std.fs.Ok)
  return id, bytes
}

fn close s ref std.fs.Session, name str, n u64 = {
  let gone = std.fs.open s name std.fs.READ (std.fs.any ())
  assert (std.fs.delete s gone.file (fs_client.id n)).status == std.fs.Ok
}

fn missing s ref std.fs.Session, file int = {
  assert (std.fs.lookup s file).status == std.fs.Missing
  let status, none = std.fs.branch (ref fs_project_branches.root) file
  assert status == std.fs.Missing
  if let _ = none then panic "a closed branch opened"
}

-- A close is final. A rename and a save by somebody who had not heard of it
-- are kept, and neither brings the branch back. The save can be found by the
-- old ID and goes on under a new one, which may have the old name.
fn closed s ref std.fs.Session, trunk ref std.fs.Session = {
  let file = (fs_project_branches.fork s "Draft" (fs_project_branches.selected trunk) 30).file
  var v = fs_project_branches.view file
  fs_client.save v "d/x" "1" 31
  let seen = last ()
  var save = seen
  save.serial = save.serial - sys.fs.collection.CATALOG
  fs_client.save v "d/y" "2" 32
  close s "Draft" 33
  let nothing, _ = late s 0
  assert nothing == 0
  assert deliver 40 (record { } 40 std.fs.MOVE file 1 0 (one seen) (buffer int) "Back" 0 0 (none ())) == std.fs.Ok
  missing s file
  let renamed, _ = late s 0
  assert renamed == 0
  assert deliver 48 (small 48 1007 1 (one save) "z" "late" file 9 (one seen) 8) == std.fs.Ok
  missing s file
  let id, bytes = late s 0
  assert id == file
  let past, _ = late s file
  assert past == 0
  let status, pinned = std.fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert status == std.fs.Ok
  var kept = try pinned
  fs_client.body kept "d/x" "1"
  fs_client.body kept "z" "late"
  assert (std.fs.open kept "d/y" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  -- A session from before the close still reads what it had, and saves nothing.
  fs_client.body v "d/y" "2"
  let f = fs_client.opened v "d/y" std.fs.WRITE (std.fs.any ())
  assert (std.fs.close v f std.fs.SYNC (fs_client.id 34)).status == std.fs.Missing
  let next = (fs_project_branches.fork s "Draft" bytes 35).file
  assert next != file
  missing s file
  var on = fs_project_branches.view next
  fs_client.body on "z" "late"
  let taken, _ = late s 0
  assert taken == 0
  -- Closing what was made of it gives it up.
  close s "Draft" 36
  let given, _ = late s 0
  assert given == 0
}

-- A branch has a concurrent ordinary body, which makes it undecided. Somebody
-- who saw only that body deletes the file. The branch is closed, and what was
-- saved on it is late.
fn undecided s ref std.fs.Session = {
  assert deliver 41 (small 41 1005 1 (none ()) "undecided" "x" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 42 (small 42 1005 0 (one (event 41)) "" "GRDNREV2" 0 0 (none ()) 8) == std.fs.Ok
  var v = fs_project_branches.view 1005
  assert deliver 43 (small 43 1005 0 (one (event 41)) "" "y" 0 0 (none ()) 8) == std.fs.Ok
  assert deliver 44 (small 44 1006 1 (none ()) "f" "v" 1005 9 (one (event 42)) 8) == std.fs.Ok
  assert deliver 49 (small 49 1008 1 (none ()) "g" "w" 1005 9 (one (event 42)) 8) == std.fs.Ok
  assert (std.fs.open v "f" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  var ids = buffer int
  push ids 1005
  assert deliver 45 (record (token 43) 45 std.fs.DELETE 1005 0 0 (one (event 43)) ids "" 0 0 (none ())) == std.fs.Ok
  missing s 1005
  unseen s
}

fn unseen s ref std.fs.Session = {
  let id, bytes = late s 0
  assert id == 1005
  let status, pinned = std.fs.exact (ref fs_project_branches.root) (sha256 bytes)
  assert status == std.fs.Ok
  var kept = try pinned
  fs_client.body kept "f" "v"
  fs_client.body kept "g" "w"
}

-- Records that name a revision's body without its bytes, before and after a
-- record that has them. Neither had seen that record, so neither is a branch.
fn unordered = {
  let x = std.fs.blobinfo 1 5 6 (sha256 "x")
  let bytes = sys.fs.revision.single (token 44)
  let d = std.fs.blobinfo 32 5 6 (sha256 bytes)
  -- The records' author has sent these contents ahead.
  assert sys.fs.blobs.begin 32 == sys.fs.blobs.Ok && sys.fs.blobs.append bytes == sys.fs.blobs.Ok
  assert sys.fs.blobs.same (sys.fs.blobs.finish 5 6 true).pin.id (sha256 d)
  for i in 0..2 {
    let n = 60 + 10 * i
    assert deliver n (large n (1011 + i) 1 3 (none ()) x (if i == 0 then "early" else "late") "k") == std.fs.Ok
    if i == 1 then assert deliver 66 (small 66 1013 1 (none ()) "names it" bytes 0 0 (none ()) 8) == std.fs.Ok
    assert deliver (n + 1) (large (n + 1) (1011 + i) 0 1 (one (event n)) d "" "k") == std.fs.Ok
  }
  for file in 1011..1013 {
    let status, none = std.fs.branch (ref fs_project_branches.root) file
    assert status == std.fs.Invalid
    if let _ = none then panic "a branch from somebody else's bytes"
  }
  let _ = fs_project_branches.view 1013
}

-- A refused revision is forgotten. A later record that names its descriptor
-- names nothing.
fn refusedbody trunk ref std.fs.Session, seen std.fs.Token = {
  let body = sys.fs.revision.single (token 44)
  let d = std.fs.blobinfo 32 5 6 (sha256 body)
  assert deliver 46 (small 46 std.fs.MAIN 0 (one seen) "" body 0 0 (none ()) 8) != std.fs.Ok
  assert deliver 47 (large 47 1005 0 1 (one (event 44)) d "" "") != std.fs.Ok
  fs_client.body trunk "before" "1"
}

-- A project that its person shared takes everybody's saves, whichever files
-- they made. Only what nobody else can have is refused: a save by this mount
-- that this mount does not have.
fn shared = {
  unnamed = true
  below = 2
  let theirs = small 301 7001 1 (none ()) "theirs" "x" 0 0 (none ()) 8
  assert deliver 301 theirs == std.fs.Denied
  sys.fs.peer.whole = true
  assert deliver 301 theirs == std.fs.Ok
  assert sys.fs.tree.byid 7001 >= 0
  forged = true
  assert deliver 302 (small 302 7002 1 (none ()) "ours" "x" 0 0 (none ()) 8) == std.fs.Denied
  assert sys.fs.tree.byid 7002 < 0
  sys.fs.peer.whole = false
  forged = false
  unnamed = false
  below = 0
}

fn faults = {
  var s = fs_project_branches.catalogue ()
  let main = fs_project_branches.entry s "Main"
  var trunk = fs_project_branches.view main.file
  trailer ()
  fs_client.save trunk "before" "1" 10
  let seen = last ()
  planted trunk
  mixed s
  labelled ()
  closed s trunk
  undecided s
  refusedbody trunk seen
  unordered ()
  orphaned s trunk
  older s trunk
  permanent s
  shared ()
}

fn finished = {
  var mixed = fs_project_branches.view 1002
  fs_client.body mixed "new" "kept"
  var labelled = fs_project_branches.view 1003
  fs_client.body labelled "new" "kept"
  var s = fs_project_branches.catalogue ()
  assert (std.fs.open s "Draft" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  assert (std.fs.open s "Back" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  missing s 1005
  unseen s
}

fn main = {
  let stage = fs_project_branches.next 2
  let kind = if stage == 0 then sys.fs.MOUNT_PROJECT else sys.fs.MOUNT_COLLECTION
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-records!") kind stage 100
  match stage {
    0 => plain ()
    1 => faults ()
    _ => finished ()
  }
  fs_project_branches.done stage 2
  drop worker
}
