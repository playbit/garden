-- Interactive supplier for a standalone compositor. Keep the root
-- here and send only the artwork grant to the window program.
fn main startup std.start.Grants = {
  use std.fs
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  let attach, requests = channel fs.Attach 1
  let service = try spawn cell saved_program.mount "artwork" requests 1 2
  var root = fs.Root { attach }
  var files = fs_client.connected (ref root)
  let file = fs_client.save (ref files) ICON ORANGE 1
  let grant = fs_namespace.delegated (ref root) file.file
  let status, watch = fs.readonly (ref root) file.file
  assert status == fs.Ok
  let target = fs.FileRef { file.filesystem, file.file }
  var name = buffer 255 byte
  for b in ICON { push name b }
  let ask, asks = channel sys.text_editor.Ask 1
  let child = try spawn prog sys.text_editor.main sys.text_editor.Open { grant, try watch, target, name, try out, try inbox, asks, None, name }
  assert try await child == 0
  drop ask
  drop service
}
