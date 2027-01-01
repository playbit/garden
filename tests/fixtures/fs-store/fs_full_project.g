-- A disk from before projects had branches, whose tree held as many files as
-- it could and whose journal has room for a few more saves. It still opens,
-- and everything is on Main.
const SAVES int = sys.fs.GENERATIONS - 4

fn tree k int -> buffer byte = {
  var name = buffer byte
  push name (byte (97 + k))
  name
}

fn copied s ref std.fs.Session, k int, path str, n u64 = {
  let source = std.fs.open s (tree k) std.fs.READ (std.fs.any ())
  let top = std.fs.lookup s 1
  assert (std.fs.copyat s source top path 0 (fs_client.id n)).status == std.fs.Ok
  assert (std.fs.close s source.file 0 { }).status == std.fs.Ok
  assert (std.fs.close s top.file 0 { }).status == std.fs.Ok
}

-- Trees of 1, 2, 4 and up to 8,192 files, each made of two of the one before.
fn fill = {
  fs_local_branch.older ()
  var s = fs_project_branches.catalogue ()
  for n in 0..SAVES - 26 { fs_client.save s "a" "x" (u64 (100 + n)) }
  for k in 0..13 {
    copied s k (tree (k + 1)) (u64 (2 + 2 * k))
    var inner = buffer byte
    for b in tree (k + 1) { push inner b }
    push inner (byte 47)
    for b in tree (k + 1) { push inner b }
    copied s k inner (u64 (3 + 2 * k))
  }
  assert sys.fs.publication.rows.len == sys.fs.tree.FILES && sys.fs.history.len == SAVES
}

fn born -> std.fs.Token = sys.fs.publication.token sys.fs.publication.groups[0].edit.stamp

fn opened = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Main "
  -- With Main closed, a branch takes none of its room and one more file on it
  -- is still refused.
  let whole = sys.fs.revision.single sys.fs.history[sys.fs.history.len - 1].stamp
  let extra = fs_project_branches.fork s "Extra" whole 1999
  fs_branch_records.above = 80000
  assert fs_branch_records.deliver 1 (fs_branch_records.small 1 81001 1 (fs_branch_records.none ()) "one more" "x" std.fs.MAIN 0 (fs_branch_records.one (born ())) 8) == std.fs.Full
  var trunk = fs_project_branches.view std.fs.MAIN
  fs_client.body trunk "l/c/b" "x"
  fs_client.save trunk "l/c/b" "y" 2000
  let f = fs_client.opened trunk "more" (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  assert (std.fs.close trunk f std.fs.SYNC (fs_client.id 2001)).status == std.fs.Full
  -- Four open views of that size leave no room for another one, and all of it
  -- for the catalogue.
  var second = fs_project_branches.view extra.file
  fs_client.body second "l/c/b" "x"
  var third = fs_project_branches.view (fs_project_branches.fork s "Third" whole 2003).file
  fs_client.body third "l/c/b" "x"
  var fourth = fs_project_branches.view (fs_project_branches.fork s "Fourth" whole 2004).file
  fs_client.body fourth "l/c/b" "x"
  let first = fs_project_branches.fork s "First" (sys.fs.revision.single sys.fs.history[0].stamp) 2002
  let status, none = std.fs.branch (ref fs_project_branches.root) first.file
  assert status == std.fs.Full
  if let _ = none then panic "a view opened without room"
}

-- Nobody has saved, and a reader still finds Main and its body.
fn unsaved = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Main "
  fs_client.body s "Main" "GRDNREV2"
  var trunk = fs_project_branches.view std.fs.MAIN
  assert (std.fs.open trunk "a" std.fs.READ (std.fs.any ())).status == std.fs.Missing
}

fn reopened = {
  var trunk = fs_project_branches.view std.fs.MAIN
  fs_client.body trunk "l/c/b" "y"
  fs_client.body trunk "k/c/b" "x"
}

fn main = {
  let stage = fs_project_branches.next 2
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-is-full!") sys.fs.MOUNT_COLLECTION stage 20000
  if stage == 0 then {
    unsaved ()
    fill ()
  } else if stage == 1 then opened () else reopened ()
  fs_project_branches.done stage 2
  drop worker
}
