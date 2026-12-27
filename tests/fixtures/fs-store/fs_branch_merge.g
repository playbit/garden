-- Two people's branches meet in a review, and its result becomes Main. Each
-- stage starts cold on one disposable store.
fn joined a str, b str -> buffer byte = {
  var bytes = buffer byte
  for x in a { push bytes x }
  for x in b[8..b.len] { push bytes x }
  bytes
}

fn digest info ref std.fs.FileInfo -> std.fs.Digest = try decode std.fs.Digest info.descriptor[32..64]

fn reference info ref std.fs.FileInfo -> std.fs.FileRef = std.fs.FileRef { info.filesystem, info.file }

-- How many assignments a file has, and how many contents they give it.
fn heads s ref std.fs.Session, name str -> int, int = {
  use std.fs
  let r = fs.open s name fs.READ (fs.any ())
  assert r.status == fs.Ok
  var seen = buffer 8 fs.Digest
  var count = 0
  loop {
    let status, h = fs.head s r.file count
    if status == fs.End then break
    assert status == fs.Ok
    let d = try decode fs.Digest h.descriptor[32..64]
    var known = false
    for x in seen { if sys.fs.blobs.same x d then known = true }
    if !known then push seen d
    count = count + 1
  }
  assert (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  return count, seen.len
}

-- Send the close of a publication and leave before its reply.
fn cutpublish target ref std.fs.FileInfo, body str, n u64 = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  let r = fs.replace s (reference target) target.revision
  assert r.status == fs.Ok
  fs_client.put s r.file 0 body
  if let tx = s.tx then { try send tx fs.Request { op = fs.CLOSE, file = r.file, mode = fs.SYNC, request = fs_client.id n } } else panic "expected a session"
  drop s
}

-- Rename Main just before each of the first two closes that pass through.
fn relay requests rchan std.fs.Request, answer wchan std.fs.Reply, port wchan std.fs.Attach = {
  fs_project_branches.root = std.fs.Root { port }
  var s = fs_project_branches.catalogue ()
  var renames = 0
  for var q in requests {
    if q.op == std.fs.CLOSE && q.mode == std.fs.SYNC then {
      if renames == 0 then renaming s "Main" "Hub" 11
      if renames == 1 then renaming s "Hub" "Trunk" 18
      renames = renames + 1
    }
    if !send answer (std.fs.call s q) then return
  }
}

fn crossed target std.fs.FileRef, reviewed std.fs.Digest, next str, n u64 -> std.fs.Result = {
  let ask, requests = channel std.fs.Request 1
  let answer, replies = channel std.fs.Reply 1
  let _ = try spawn cell relay requests answer (clone fs_project_branches.root.tx)
  var s = std.fs.Session { Some ask, Some replies, false }
  std.fs.publish s target reviewed next (fs_client.id n)
}

fn renaming s ref std.fs.Session, source_name str, to str, n u64 = {
  use std.fs
  let source = fs.open s source_name fs.READ (fs.any ())
  let shelf = fs.lookup s 1
  assert (fs.move s source shelf to fs.EXCLUSIVE (fs_client.id n)).status == fs.Ok
  assert (fs.close s source.file 0 (fs_client.noid ())).status == fs.Ok
  assert (fs.close s shelf.file 0 (fs_client.noid ())).status == fs.Ok
}

fn review = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var main = fs_project_branches.entry s "Main"
  var trunk = fs_project_branches.view main.file
  fs_client.save trunk "forecast" "seed" 1
  let seed = fs_project_branches.selected trunk
  let anna = fs_project_branches.fork s "Anna" seed 2
  let ben = fs_project_branches.fork s "Ben" seed 3
  var hers = fs_project_branches.view anna.file
  var his = fs_project_branches.view ben.file
  fs_client.save hers "forecast" "rain" 4
  fs_client.save his "forecast" "sun" 5
  fs_client.save his "notes" "ben" 6
  let a = fs_project_branches.selected hers
  let b = fs_project_branches.selected his
  let found, common = fs.common s a b
  assert found == fs.Ok && sys.fs.blobs.same common seed
  let unnamed, _ = fs.common s "" ""
  assert unnamed == fs.Invalid

  -- Main takes Anna's work. The reply is lost, and the receipt shows it.
  main = fs_project_branches.entry s "Main"
  let before = digest main
  cutpublish main a 7
  assert fs.wait s (reference main) main.revision == fs.Ok
  assert (fs.recover s (fs_client.id 7)).status == fs.Ok
  assert (fs.publish s (reference main) before a (fs_client.id 7)).status == fs.Conflict
  assert (fs.publish s (reference main) before a (fs_client.id 8)).status == fs.Conflict
  fs_client.body trunk "forecast" "rain"

  -- The candidate starts from both. Nothing else shows Ben's files.
  main = fs_project_branches.entry s "Main"
  let reviewed = digest main
  let candidate = fork2 s "Review" (joined a b) 9
  var checked = fs_project_branches.view candidate.file
  let count, contents = heads checked "forecast"
  assert count == 2 && contents == 2
  fs_client.body checked "notes" "ben"
  assert (fs.open trunk "notes" fs.READ (fs.any ())).status == fs.Missing
  assert (fs_project_branches.selected checked).len == 56
  var shown = arr 8 byte
  let r = fs.open checked "forecast" fs.READ (fs.any ())
  let status, n = fs.read checked r.file 0 shown
  assert status == fs.Ok
  assert (fs.close checked r.file 0 (fs_client.noid ())).status == fs.Ok

  -- Keeping the bytes already shown is a decision that has both parents.
  fs_client.save checked "forecast" shown[0..n] 10
  let one, same = heads checked "forecast"
  assert one == 1 && same == 1
  let result = fs_project_branches.selected checked
  assert result.len == 32
  let left, l = fs.common s result a
  let right, q = fs.common s result b
  assert left == fs.Ok && right == fs.Ok && sys.fs.blobs.same l a && sys.fs.blobs.same q b

  -- Ben saves again, and Main is renamed twice while it is published.
  fs_client.save his "forecast" "fog" 12
  let landed = crossed (reference main) reviewed result 13
  assert landed.status == fs.Ok && landed.info.file == main.file
  fs_client.body trunk "forecast" shown[0..n]
  fs_client.body trunk "notes" "ben"
  assert (fs.publish s (reference main) reviewed (fs_project_branches.selected his) (fs_client.id 14)).status == fs.Conflict
  fs_client.body his "forecast" "fog"

  -- The target moves on past what a candidate already holds.
  let held = fs_project_branches.selected trunk
  let draft = fs_project_branches.fork s "Draft" held 15
  var work = fs_project_branches.view draft.file
  fs_client.save work "draft" "one" 16
  fs_client.save trunk "forecast" "wind" 17
  let again, kept = fs.common s (fs_project_branches.selected trunk) (fs_project_branches.selected work)
  assert again == fs.Ok && sys.fs.blobs.same kept held
}

-- The entry keeps the maximal saves of whatever revisions it is given.
fn fork2 s ref std.fs.Session, name str, body str, n u64 -> std.fs.FileInfo = {
  let f = fs_client.opened s name (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  fs_client.put s f 0 body
  fs_client.closeok s f std.fs.SYNC n
}

fn refusals = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.entry s "Trunk"
  let ben = fs_project_branches.entry s "Ben"
  var his = fs_project_branches.view ben.file
  let start = fs_project_branches.selected his
  -- Four concurrent saves have no revision. Three have.
  var tips = buffer byte
  for b in start { push tips b }
  for i in 0..3 {
    var name = try decode arr 5 byte "Side0"
    name[4] = 49 + byte i
    let side = fs_project_branches.fork s name start (20 + u64 i)
    var v = fs_project_branches.view side.file
    fs_client.save v name "side" (30 + u64 i)
    let more = fs_project_branches.selected v
    if i == 0 then trim tips
    if tips.len == 0 then { for b in more { push tips b } } else tips = joined tips more
    drop v
  }
  let three = fork2 s "Three" tips 40
  assert load int three.descriptor 8 == 80
  var extra = fs_project_branches.view trunk.file
  let last = fs_project_branches.selected extra
  let f = fs_client.opened s "Four" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fs_client.save extra "alone" "x" 41
  let alone = fs_project_branches.selected extra
  fs_client.put s f 0 (joined tips alone)
  assert (fs.close s f fs.SYNC (fs_client.id 42)).status == fs.Full
  assert (fs.open s "Four" fs.READ (fs.any ())).status == fs.Missing

  -- An ordinary body or type cannot take a branch's place.
  let w = fs_client.opened s "Three" fs.WRITE (fs.any ())
  fs_client.put s w 0 "hello"
  assert (fs.close s w fs.SYNC (fs_client.id 43)).status == fs.Invalid
  var note = fs_client.save s "readme" "about this project" 44
  let refused, none = fs.branch (ref fs_project_branches.root) note.file
  assert refused == fs.Invalid
  if let _ = none then panic "a note is no branch"
  let plain, _ = fs.selected s note.file
  assert plain == fs.Invalid
  assert (fs.publish s (reference note) (digest note) last (fs_client.id 46)).status == fs.Invalid
  -- A session has fewer handles than this.
  for _ in 0..20 { assert (fs.publish s (reference trunk) (sha256 last) last (fs_client.noid ())).status == fs.Invalid }
  let ready, narrow = fs.subtree (ref fs_project_branches.root) note.file
  assert ready == fs.Ok
  var part = try narrow
  let outside, _ = fs.common part last last
  let hidden, _ = fs.selected part trunk.file
  assert outside == fs.Denied && hidden == fs.Missing
  var bogus = buffer byte
  for b in last { push bogus b }
  bogus[8] = bogus[8] ^ 1
  let g = fs_client.opened s "Bogus" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fs_client.put s g 0 bogus
  assert (fs.close s g fs.SYNC (fs_client.id 45)).status == fs.Missing
}

fn closing = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  var anna = fs_project_branches.entry s "Anna"
  var hers = fs_project_branches.view anna.file
  let work = fs_project_branches.selected hers
  let staged = fs_client.opened hers "forecast" fs.WRITE (fs.any ())
  fs_client.put hers staged 0 "late"
  let gone = fs.open s "Anna" fs.READ (fs.any ())
  assert (fs.delete s gone.file (fs_client.id 50)).status == fs.Ok
  assert (fs.close hers staged fs.SYNC (fs_client.id 51)).status == fs.Missing
  fs_client.body hers "forecast" "rain"
  var seen = fs.lookup hers 1
  assert fs.wait hers (reference (ref seen.info)) seen.info.revision == fs.Missing
  let denied, none = fs.branch (ref fs_project_branches.root) anna.file
  assert denied == fs.Missing
  if let _ = none then panic "a closed branch opened"
  -- Trunk still holds her work, so it can start a new branch with her name.
  let again = fs_project_branches.fork s "Anna" work 52
  assert again.file != anna.file
  var next = fs_project_branches.view again.file
  fs_client.body next "forecast" "rain"
  assert (fs.recover next (fs_client.id 4)).status == fs.Missing
}

fn finished = {
  use std.fs
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Anna Ben Draft Review Side1 Side2 Side3 Three Trunk readme "
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Trunk").file
  var his = fs_project_branches.view (fs_project_branches.entry s "Ben").file
  var three = fs_project_branches.view (fs_project_branches.entry s "Three").file
  fs_client.body trunk "notes" "ben"
  fs_client.body trunk "forecast" "wind"
  fs_client.body trunk "alone" "x"
  fs_client.body his "forecast" "fog"
  fs_client.body three "Side1" "side"
  fs_client.body three "Side2" "side"
  fs_client.body three "Side3" "side"
  assert (fs.recover s (fs_client.id 7)).status == fs.Ok
  assert (fs.recover s (fs_client.id 13)).status == fs.Ok
}

-- The client is a cell of its own, as an app is.
fn client port wchan std.fs.Attach, stage int, finish wchan bool = {
  fs_project_branches.root = std.fs.Root { port }
  match stage {
    0 => review ()
    1 => refusals ()
    2 => closing ()
    _ => finished ()
  }
  try send finish true
}

fn main = {
  let stage = fs_project_branches.next 3
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-reviewed") sys.fs.MOUNT_COLLECTION stage 100
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) stage finish
  assert try recv ended
  fs_project_branches.done stage 3
  drop worker
}
