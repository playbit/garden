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

-- Trees of 1, 2, 4 and up to 2,048 files, each made of two of the one before.
fn fill = {
  fs_local_branch.older ()
  var s = fs_project_branches.catalogue ()
  for n in 0..SAVES - 22 { fs_client.save s "a" "x" (u64 (100 + n)) }
  for k in 0..11 {
    copied s k (tree (k + 1)) (u64 (2 + 2 * k))
    var inner = buffer byte
    for b in tree (k + 1) { push inner b }
    push inner (byte 47)
    for b in tree (k + 1) { push inner b }
    copied s k inner (u64 (3 + 2 * k))
  }
  assert sys.fs.publication.rows.len == 4096 && sys.fs.history.len == SAVES
}

fn opened = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Main "
  var trunk = fs_project_branches.view std.fs.MAIN
  fs_client.body trunk "l/c/b" "x"
  fs_client.save trunk "l/c/b" "y" 2000
  let f = fs_client.opened trunk "more" (std.fs.WRITE + std.fs.EXCLUSIVE) (std.fs.any ())
  assert (std.fs.close trunk f std.fs.SYNC (fs_client.id 2001)).status == std.fs.Full
}

-- Nobody has saved, and a reader still finds Main and its body.
fn unsaved = {
  var s = fs_project_branches.catalogue ()
  fs_project_branches.names s "Main "
  fs_client.body s "Main" "GRDNREV2"
  var trunk = fs_project_branches.view std.fs.MAIN
  assert (std.fs.open trunk "a" std.fs.READ (std.fs.any ())).status == std.fs.Missing
}

fn main = {
  let stage = fs_project_branches.next 1
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-is-full!") sys.fs.MOUNT_COLLECTION stage 5000
  if stage == 0 then {
    unsaved ()
    fill ()
  } else opened ()
  fs_project_branches.done stage 1
  drop worker
}
