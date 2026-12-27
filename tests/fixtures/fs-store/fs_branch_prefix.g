-- A project has a local branch from before it had branches in one history
-- (GRDNBRN1), which shares its files. Then Main is closed and the disk swept.
const SIZE int = 65536

fn name -> arr 16 byte = try decode arr 16 byte "weather-prefixed"

fn client port wchan std.fs.Attach, stage int, finish wchan bool = {
  use std.fs
  fs_project_branches.root = fs.Root { port }
  var s = fs_project_branches.catalogue ()
  match stage {
    0 => {
      assert fs_branch_collect.writes s "map" SIZE 1 1 == fs.Ok
      assert fs_branch_collect.writes s "map" SIZE 2 2 == fs.Ok
    }
    1 => {
      let main = fs_project_branches.entry s "Main"
      var trunk = fs_project_branches.view main.file
      assert fs_branch_collect.writes trunk "map" SIZE 3 3 == fs.Ok
      drop trunk
      assert fs_branch_collect.shut s "Main" 4 == fs.Ok
    }
    _ => fs_branch_collect.shows s "map" SIZE 2
  }
  try send finish true
}

fn swept = {
  use sys.fs
  fs_branch_collect.sweep ()
  var all = fs.views.Groups { }
  for i in 0..fs.publication.groups.len { fs.retention.set all i true }
  assert fs.retention.intact all
}

-- A local branch can't be taken from a project that has branches.
fn late -> arr 16 byte = try decode arr 16 byte "weather-too-late"

fn refused = {
  use sys.fs
  let _, rx = channel std.fs.Attach 1
  var m = fs.Mount { root = rx, filesystem = name (), error = fs.MOUNT_PROJECT, first = 302, last = 401 }
  m.epoch[0] = 4
  fs.branch.id = late ()
  assert fs.restore m std.fs.Ok == std.fs.Denied
}

-- A project that could not get branches keeps the disk's room.
fn abandoned = {
  use sys.fs
  assert fs.retention.reserve () == 0
  fs.collection.abandon ()
  var none = arr 1 byte
  assert recordread (fs.retention.reservekey ()) 0 none[0..0] < 0
}

fn main = {
  use sys.fs.branch sys.fs
  let stage = fs_project_branches.next 3
  if stage == 3 then {
    refused ()
    fs_project_branches.done stage 3
    return
  }
  if stage == 2 then branch.id = name ()
  let kind = if stage == 1 then fs.MOUNT_COLLECTION else fs.MOUNT_PROJECT
  let worker = fs_project_branches.mount (name ()) kind stage 100
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) stage finish
  assert try recv ended
  if stage == 0 then assert branch.create (name ()) == std.fs.Ok
  if stage == 0 then abandoned ()
  if stage == 1 then {
    swept ()
    assert branch.create (late ()) == std.fs.Ok
  }
  fs_project_branches.done stage 3
  drop worker
}
