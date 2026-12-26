-- Every assignment observes the birth and competes with all other writers.
-- Keep one old version for a reader first inspecting heads after publication.
fn main = {
  use sys.fs sys.fs.publication
  let _, rx = channel std.fs.Attach 1
  var m = fs.Mount { root = rx, first = 2, last = 2 }
  fs.initialize m
  var info = std.fs.FileInfo { filesystem = fs.filesystem, file = 2, revision = std.fs.Token { fs.epoch, 1 } }
  info.descriptor = std.fs.blobinfo 0 1 1 (sha256 "")
  info.blob = sha256 info.descriptor
  var birth = fs.Saved { info = info, grant = 1, request = fs_client.id 1 }
  var command = publication.closecmd 0 0 "x" 2 fs.archive.BODY birth
  assert publication.local command birth false false == std.fs.Ok
  var base = publication.rows
  let ctx = publication.context ()
  for j in 2..fs.GENERATIONS + 1 {
    var epoch = fs.epoch
    epoch[0] = u64 j
    let stamp = std.fs.Token { epoch, 2 }
    info.revision = stamp
    store info.descriptor 24 j
    info.blob = sha256 info.descriptor
    var saved = fs.Saved { info = info, grant = 1, request = fs_client.id (u64 j) }
    var c = publication.closecmd 0 0 "x" 0 fs.archive.BODY saved
    var e = publication.event stamp ctx
    assert publication.apply base e c saved false false == std.fs.Ok
  }
  let node = fs.tree.byid 2
  fs.projection.pin 0 node 4
  fs.projection.pin 1 node fs.GENERATIONS
  assert fs.projection.pinned[0].len == 3 && fs.projection.pinned[1].len == fs.GENERATIONS - 1
  for i in 0..fs.projection.pinned[1].len {
    assert load int fs.projection.pinned[1][i].descriptor 24 == i + 2
  }
  print "fs: full concurrent head history and late pinned inspection verified\n"
}
