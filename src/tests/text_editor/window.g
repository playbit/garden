-- Interactive supplier for a standalone compositor. Keep the root
-- here and send only the artwork grant to the window program.
fn main startup std.start.Grants = {
  use std.fs
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  let setup, boot = channel sys.fs.Mount 1
  let service = try spawn prog sys.fs.main "artwork" boot
  let attach, requests = channel fs.Attach 1
  var id = arr 16 byte
  var epoch = arr 16 byte
  assert randombytes id && randombytes epoch
  try send setup sys.fs.Mount { root = requests, filesystem = id, epoch = try decode fs.Epoch epoch, first = 2, last = 256 }
  var root = fs.Root { attach }
  var files = fs_client.connected (ref root)
  let file = fs_client.save (ref files) ICON ORANGE 1
  let grant = fs_namespace.delegated (ref root) file.file
  let target = fs.FileRef { file.filesystem, file.file }
  var name = buffer 255 byte
  for b in ICON { push name b }
  let close, closing = channel bool 1
  let child = try spawn prog sys.text_editor.main sys.text_editor.Open { grant, target, name, try out, try inbox, closing }
  assert try await child == 0
  drop close
  drop service
}
