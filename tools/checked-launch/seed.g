-- Both launchers use the entry-relative key "disk".
persist disk sys.home.drawings.Disk

fn main = {
  use std.fs std.session sys.home.look
  var root = try sys.home.drawings.mount ()
  disk = sys.home.drawings.disk
  commit disk
  let status, grant = fs.session (ref root)
  assert status == fs.Ok
  var s = try grant
  let a, _ = session.create (ref s) "Drawings/Original" (look.unhex "ORIGINAL") (session.request ())
  let b, _ = session.create (ref s) "Drawings/Other" (look.unhex "OTHER") (session.request ())
  assert a == fs.Ok && b == fs.Ok
  let c, _ = session.create (ref s) "Drawings/Comment" (look.unhex "COMMENT") (session.request ())
  let d, _ = session.create (ref s) "Drawings/Changed" (look.unhex "CHANGED") (session.request ())
  assert c == fs.Ok && d == fs.Ok
  print "seeded sessions\n"
  std.time.sleep 60sec
}
