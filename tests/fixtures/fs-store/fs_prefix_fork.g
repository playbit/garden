-- Makes the GRDNBRN1 forks that Garden made before a project had branches in
-- one history. Only its reader is still in the service.
fn record id arr 16 byte = {
  use sys.fs sys.fs.branch
  let checked, digest = branch.prefix fs.history.len
  assert checked == std.fs.Ok
  let d = branch.Descriptor { load u64 "GRDNBRN1" 0, fs.filesystem, id, fs.history.len, digest }
  assert fs.membership.journal.write (branch.key id 0) (encode d) true == std.fs.Ok
}

fn create m ref sys.fs.Mount, id arr 16 byte = {
  record id
  sys.fs.branch.id = id
  assert sys.fs.branch.prepare m == std.fs.Ok
}

-- Takes the place of the branch owner for the boot that forks.
fn main boot rchan sys.fs.branch.Boot = {
  var b = try recv boot
  let m = ref b.mount
  let mounted = sys.fs.mount m
  assert mounted == std.fs.Ok
  create m b.branch
  sys.fs.sessions m mounted
}
