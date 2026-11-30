-- A private retained read is keyed by the physical grant, mount, file and descriptor.
fn pinned s ref std.fs.Session, f std.fs.FileInfo, want std.fs.Status = {
  use std.fs
  var q = fs.Request { op = fs.RETAINED_MAP, filesystem = f.filesystem, offset = f.file }
  for i in 0..f.blob.len { q.data[i] = f.blob[i] }
  var reply = fs.call s q
  assert reply.status == want
  if let memory = reply.memory then {
    assert want == fs.Ok
    let bytes = try map memory
    assert sys.fs.blobs.same bytes[0..8] "revision"
  } else assert want != fs.Ok
}

fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var owner = fsclient.connected (ref service)
  let s = ref owner
  let root = fs.lookup s 1
  let item = fsclient.save s "project/data" "revision" 1
  let project = fsmoves.reader s "project"
  let sibling = fsclient.save s "other" "" 2
  var source = fsnamespace.delegated (ref service) project.info.file
  var other = fsnamespace.delegated (ref service) sibling.file
  let file = fsmoves.reader (ref source) "data"
  let retained = fs.call (ref source) fs.Request { op = fs.RETAIN, file = file.file }
  assert retained.status == fs.Ok && fsmoves.samebody retained.info item
  fsnamespace.release (ref source) file.file
  pinned (ref source) item fs.Ok
  pinned (ref other) item fs.Missing
  let data = fsmoves.reader s "project/data"
  assert (fs.move s data root "outside" 0 (fsclient.id 3)).status == fs.Ok
  fsnamespace.release s data.file
  let target = fsclient.save s "temporary" "target" 4
  let link = fsaliases.metadata s "project" fs.EDIT_INFO (fsaliases.target target) 5
  let targetfile = fsmoves.reader s "temporary"
  assert (fs.delete s targetfile.file (fsclient.id 6)).status == fs.Ok
  let identity = fs.call (ref source) fs.Request { op = fs.GRANT_INFO }
  assert identity.status == fs.Ok && identity.info.file == project.info.file
  assert sys.fs.blobs.same identity.info.filesystem item.filesystem
  pinned (ref source) item fs.Ok
  var different = item
  different.filesystem[0] = different.filesystem[0] ^ byte 1
  pinned (ref source) different fs.Missing
  assert (fs.delete s project.file (fsclient.id 7)).status == fs.Ok
  let gone = fs.call (ref source) fs.Request { op = fs.GRANT_INFO }
  assert gone.status == fs.Denied
  pinned (ref source) item fs.Denied
  print "fs: retained revision survived a dangling grant and refused another grant\n"
}
