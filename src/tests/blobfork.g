-- Seed a parent, seal the same canonical bytes inside a development
-- fork, then reopen the parent after the temporary fork is retired.
fn main = {
  use sys.fs.blobs
  let id = sha256 (std.fs.blobinfo 3 1 2 (sha256 "abc"))
  let initial = blobs.pin id
  if initial.status == blobs.Unavailable then {
    assert blobs.begin 3 == blobs.Ok
    assert blobs.append "abc" == blobs.Ok
    let sealed = blobs.seal 1 2
    assert sealed.status == blobs.Ok && blobs.same sealed.pin.id id
  } else {
    assert initial.status == blobs.Ok
  }
  var again = blobs.pin id
  var bytes = arr 3 byte
  assert again.status == blobs.Ok && blobs.read again.pin 0 bytes == blobs.Ok
  assert blobs.same bytes "abc"
  if initial.status == blobs.Unavailable then print "blobs: locally sealed and reopened\n" else print "blobs: existing parent binding reopened\n"
}
