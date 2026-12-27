-- A project has a local branch from before it had Main (GRDNBRN1). A file
-- there has the contents that a branch in the project's one history had too.
-- That one is closed and the disk swept.
const SIZE int = 65536

fn name -> arr 16 byte = try decode arr 16 byte "weather-prefixed"

fn client port wchan std.fs.Attach, stage int, finish wchan bool = {
  use std.fs
  fs_project_branches.root = fs.Root { port }
  var s = fs_project_branches.catalogue ()
  match stage {
    0 => assert fs_branch_collect.writes s "map" SIZE 1 1 == fs.Ok
    1 => assert fs_branch_collect.writes s "map" SIZE 2 2 == fs.Ok
    2 => {
      var trunk = fs_project_branches.view fs.MAIN
      let gone = fs_project_branches.fork s "Gone" (fs_project_branches.selected trunk) 3
      var v = fs_project_branches.view gone.file
      assert fs_branch_collect.writes v "map" SIZE 2 4 == fs.Ok
      drop v
      assert fs_branch_collect.shut s "Gone" 5 == fs.Ok
      fs_branch_collect.shows trunk "map" SIZE 1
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

fn main = {
  use sys.fs.branch sys.fs
  let stage = fs_project_branches.next 3
  if stage == 1 || stage == 3 then branch.id = name ()
  let kind = if stage == 2 then fs.MOUNT_COLLECTION else fs.MOUNT_PROJECT
  let worker = fs_project_branches.mount (name ()) kind stage 100
  if stage == 0 then fs_local_branch.older ()
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) stage finish
  assert try recv ended
  if stage == 0 then assert branch.create (name ()) == std.fs.Ok
  if stage == 2 then swept ()
  fs_project_branches.done stage 3
  drop worker
}
