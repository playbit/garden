-- Seed a parent, seal the same canonical bytes inside a development
-- fork, then reopen the parent after the temporary fork is retired.
fn main = {
  let id = sha256 (std.fs.blobinfo 3 1 2 (sha256 "abc"))
  let initial = sys.fs.blobs.pin id
  if initial.status == sys.fs.blobs.Unavailable then {
    assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
    assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
    let sealed = sys.fs.blobs.seal 1 2
    assert sealed.status == sys.fs.blobs.Ok && sys.fs.blobs.same sealed.pin.id id
  } else {
    assert initial.status == sys.fs.blobs.Ok
  }
  var again = sys.fs.blobs.pin id
  var bytes = arr 3 byte
  assert again.status == sys.fs.blobs.Ok && sys.fs.blobs.read again.pin 0 bytes == sys.fs.blobs.Ok
  assert sys.fs.blobs.same bytes "abc"
  if initial.status == sys.fs.blobs.Unavailable then print "blobs: locally sealed and reopened\n" else print "blobs: existing parent binding reopened\n"
}
