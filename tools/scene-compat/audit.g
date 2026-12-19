-- Run with the packaged launcher's label on its private test disk.
-- Read the revision and every byte, including the saved entry point.
fn audit = {
  use std.fs
  var root = try sys.home.drawings.mount ()
  let status, grant = fs.session (ref root)
  assert status == fs.Ok
  var s = try grant
  fingerprint (ref s) "Drawings/Pine"
  fingerprint (ref s) "Drawings/Oak"
  fingerprint (ref s) "Drawings/Elm"
  print "checked drawings\n"
  std.time.sleep 30sec
}
fn fingerprint s ref std.fs.Session, name str = {
  use std.fs
  let file = fs.open s name fs.READ (fs.any ())
  if file.status == fs.Missing then return
  assert file.status == fs.Ok
  let status, r = std.session.inspect s file
  assert status == fs.Ok
  let n = load int file.info.descriptor 8
  var result = fs.maprange s file.file 0 n
  assert result.status == fs.Ok && result.count == n
  let memory = result.memory
  let mem = try memory
  let data = map slice byte mem
  print name " " r.target.file " " (sys.fs.shared.hex (sha256 (encode r.revision))) " " (sys.fs.shared.hex r.entry) " " n " " (sys.fs.shared.hex (sha256 data[0..n])) "\n"
  assert (fs.close s file.file 0 { }).status == fs.Ok
}
