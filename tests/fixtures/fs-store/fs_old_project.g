-- A project from before it had branches takes in another device's saves from
-- that time, goes on with both, and opens again with the same Main.
fn before = {
  fs_local_branch.older ()
  var s = fs_project_branches.catalogue ()
  fs_client.save s "forecast" "rain" 1
  fs_client.save s "forecast" "sun" 2
}

-- The entry names what the branch shows.
fn agrees trunk ref std.fs.Session = {
  var s = fs_project_branches.catalogue ()
  fs_client.body s "Main" (fs_project_branches.selected trunk)
}

-- One of the writers has a name before this device's, and one after it.
fn joined = {
  var trunk = fs_project_branches.view std.fs.MAIN
  agrees trunk
  assert fs_branch_records.deliver 1 (fs_branch_records.untagged (fs_branch_records.small 1 1001 1 (fs_branch_records.none ()) "after" "a" 0 0 (fs_branch_records.none ()) 8) "GRDNFIL8") == std.fs.Ok
  fs_branch_records.below = fs_branch_records.AUTHOR
  assert fs_branch_records.deliver 2 (fs_branch_records.untagged (fs_branch_records.small 2 1002 1 (fs_branch_records.none ()) "ahead" "b" 0 0 (fs_branch_records.none ()) 8) "GRDNFIL8") == std.fs.Ok
  fs_branch_records.below = 0
  fs_client.save trunk "forecast" "fog" 3
  agrees trunk
  -- A move to the same place is a record that names Main's assignment.
  var s = fs_project_branches.catalogue ()
  let main = std.fs.open s "Main" std.fs.READ (std.fs.any ())
  let top = std.fs.lookup s 1
  assert (std.fs.move s main top "Main" 0 (fs_client.id 4)).status == std.fs.Ok
}

fn shown n u64 = {
  var trunk = fs_project_branches.view std.fs.MAIN
  agrees trunk
  fs_client.body trunk "after" "a"
  fs_client.body trunk "ahead" "b"
  fs_client.body trunk "forecast" "fog"
  assert (std.fs.recover trunk (fs_client.id 2)).status == std.fs.Ok
  if n != 0 then {
    fs_client.save trunk "next" "snow" n
    agrees trunk
  } else fs_client.body trunk "next" "snow"
}

fn main = {
  let stage = fs_project_branches.next 3
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-from-old") sys.fs.MOUNT_COLLECTION stage 100
  match stage {
    0 => before ()
    1 => joined ()
    2 => shown 5
    _ => shown 0
  }
  fs_project_branches.done stage 3
  drop worker
}
