-- Interactive supplier for a standalone compositor. Keep the root
-- here and send only the artwork grant to the window program.
fn main startup std.start.Grants = {
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  let attach, requests = channel std.fs.Attach 1
  let service = try spawn cell saved_program.mount "artwork" requests 1 2
  var root = std.fs.Root { attach }
  var files = fs_client.connected (ref root)
  let file = fs_client.save (ref files) ICON ORANGE 1
  let grant = fs_namespace.delegated (ref root) file.file
  let target = std.fs.FileRef { file.filesystem, file.file }
  var name = buffer 255 byte
  for b in ICON { push name b }
  let close, closing = channel bool 1
  let child = try spawn prog sys.text_editor.main sys.text_editor.Open { grant, target, name, try out, try inbox, closing }
  assert try await child == 0
  drop close
  drop service
}
