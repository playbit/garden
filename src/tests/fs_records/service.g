-- The filesystem service without the Space of an archive.
fn main boot rchan sys.fs.Mount = {
  var mount = try recv boot
  sys.fs.run mount std.fs.Ok
}
