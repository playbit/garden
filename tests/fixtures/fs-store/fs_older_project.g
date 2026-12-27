-- Takes the place of the filesystem service for a boot whose saves are the
-- plain records from before every project had Main.
fn main boot rchan sys.fs.Mount = {
  var m = try recv boot
  let mounted = sys.fs.mount m
  assert mounted == std.fs.Ok
  fs_local_branch.older ()
  sys.fs.sessions m mounted
}
