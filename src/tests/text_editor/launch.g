-- Run the actual Home starter and editor. Answer the first few scene
-- frames here so opening and a rail close can be tested without a GPU.
fn main tx wchan std.fs.Attach = {
  use std.scene sys.home.launch std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let clock = fs_client.save (ref s) CLOCK INITIAL 1
  let control, inbox = channel scene.host.Boot 2
  launch.control = Some control
  let target = fs.FileRef { clock.filesystem, clock.file }
  let start = monotime ()
  launch.edit sys.home.frame.FILES sys.home.views.PERSONAL fs.Root { clone root.tx } target "Clock" "" { }
  select { recv launch.started app => launch.open app }
  assert launch.windows[0].scene != 0
  var client = try recv inbox
  assert client.kind == u32 sys.BootClient
  let writer = client.send
  let reader = client.recv
  let down = try writer
  let up = try reader
  let ring = try recv up
  assert ring.kind == u32 scene.MsgRing
  let info = try recv up
  assert info.kind == u32 scene.MsgInfo
  try send down (encode scene.Info { kind = scene.MsgInfo, w = 480, h = 320, cell = client.cell })
  present (clone up)
  print "text editor: Home launch through first Present " ((monotime () - start) / 1us) " us\n"
  try send down (encode scene.Frame { kind = scene.MsgFrame })
  fs_client.save (ref s) CLOCK "bad\r\n" 2
  present (clone up)
  try send down (encode scene.Frame { kind = scene.MsgFrame })
  fs_client.save (ref s) CLOCK OTHER 3
  let saved = monotime ()
  present (clone up)
  print "text editor: external SYNC reply to refreshed Present " ((monotime () - saved) / 1us) " us\n"
  var input = scene.Key { kind = scene.MsgKey, value = scene.KeyDown, logical = 63, textsize = 1 }
  input.text[0] = 63
  try send down (encode input)
  launch.requestclose 0
  assert launch.windows[0].scene == client.cell
  try send down (encode scene.Frame { kind = scene.MsgFrame })
  present (clone up)
  fs_client.body (ref s) CLOCK OTHER
  try send down (encode scene.Key { kind = scene.MsgKey, value = scene.KeyDown, logical = 115, modifiers = scene.MOD_META })
  try send down (encode scene.Frame { kind = scene.MsgFrame })
  for item in up {
    if item.kind == u32 scene.MsgPresent then try send down (encode scene.Frame { kind = scene.MsgFrame })
  }
  select { await launch.windows[0].child result => assert try result == 0 }
  fs_client.body (ref s) CLOCK "offset_minutes = 120\n?"
  launch.close 0
  let gone = try recv inbox
  assert gone.kind == u32 sys.BootGone && gone.cell == client.cell
  fs_client.admissions (ref root)
  print "text editor: close waited for the draft and its save\n"
}

fn present up rchan std.scene.host.Up = {
  loop {
    let item = try recv up
    if item.kind == u32 std.scene.MsgPresent then return
  }
}
