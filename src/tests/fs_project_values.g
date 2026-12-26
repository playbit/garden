-- Exercise both sides of the inline limit, plus a copy and pinned reader.
fn main tx wchan std.fs.Attach = {
  use std.fs sys.fs.blobs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  var data = arr 97 byte
  for i in 0..97 { data[i] = byte (i + 1) }
  if (fs.recover (ref s) (fs_client.id 10)).status == fs.Missing then {
    fs_client.save (ref s) "empty" "" 10
    let first = fs_client.save (ref s) "setting" data[0..32] 11
    let original = fs.lookup s first.file
    let target = fs.FileRef { first.filesystem, first.file }
    let writer = fs.replace s target first.revision
    assert writer.status == fs.Ok
    fs_client.put (ref s) writer.file 0 data[0..64]
    fs_client.closeok (ref s) writer.file fs.SYNC 12
    assert (fs.replace s target first.revision).status == fs.Conflict
    fs_client.reads (ref s) original.file data[0..32]
    let current = fs.lookup s first.file
    let parent = fs.lookup s 1
    assert (fs.copyat s current parent "duplicate" 0 (fs_client.id 13)).status == fs.Ok
    fs_client.save (ref s) "setting" data[0..96] 14
    fs_client.save (ref s) "larger" data 15
  }
  fs_client.body (ref s) "empty" ""
  fs_client.body (ref s) "duplicate" data[0..64]
  let setting = fs_moves.reader (ref s) "setting"
  var region = fs.maprange s setting.file 31 80
  assert region.status == fs.Ok && region.count == 65
  if let memory = region.memory then {
    let window = try map memory
    assert blobs.same window[0..65] data[31..96]
  } else panic "missing window"
  let larger = fs_moves.reader (ref s) "larger"
  let ok, _, bytes = fs.mapping s larger.file
  assert ok == fs.Ok && blobs.same bytes data
  print "fspeer: mixed project values verified\n"
}
