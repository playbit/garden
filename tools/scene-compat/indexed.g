const MINIMUM u32 = 1
-- Put an ordinary box before the record a mixed reader would reject.
-- An outline follows the resource, including index one in a collection.
fn main startup cap Mailbox = {
  use std.scene std.outline
  let out, inbox = std.mailbox.split scene.Msg startup
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let t = cpuTicks ()
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some (clone ring))
  try send out (encode scene.Up { kind = scene.MsgInfo, cell = MINIMUM })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgSupported then {
    assert load u64 bytes 8 == 0
    print "probe: incompatible before publish\n"
    return
  }
  print "probe: opened us " ((cpuTicks () - t) * 1000000 / cpuHz ()) "\n"
  var count = 0
  while scene.tryput bytes (scene.Node { id = 1, kind = scene.Box, w = 10, h = 10, color = 0x3C00000000003C00 }) "" {
    count = count + 1
  }
  assert count > 5000
  try send out (encode scene.Up { kind = scene.MsgPresent })
  let firstframe = try decode scene.Frame (try recv inbox)
  assert firstframe.kind == scene.MsgFrame && firstframe.tail == load u64 bytes 8
  scene.tail = int firstframe.tail
  print "probe: full ring " count "\n"
  let mem = try memcreate 4096
  let art = try map mem
  var path = outline.Path { }
  assert outline.move path outline.Point { 0, 0 }
  assert outline.line path outline.Point { 4, 0 }
  assert outline.line path outline.Point { 4, 4 }
  assert outline.line path outline.Point { 0, 4 }
  assert outline.close path
  let first = try outline.prepare path art 3
  let second = try outline.prepare path art first.end
  assert second.end <= 256
  store art 0 (u32 3)
  store art 4 (u32 first.end)
  store art 8 (u32 second.end)
  let hash = sha256 art[0..1024]
  let resource = scene.Resource { kind = scene.OutlineResource, w = 256, h = 1, format = scene.FORMAT_RGBA8, size = 1024, hash = hash }
  print "probe: sending first word " (load u32 art 0) "\n"
  try sendraw out (encode scene.Up { kind = scene.MsgResource, resource = resource, tag = 1 }) (Some mem)
  scene.put bytes { id = 1, kind = scene.Box, w = 10, h = 10, color = 0x3C00000000003C00 } ""
  assert scene.trystate bytes { id = 1, state = scene.STATE_PRESS, fields = scene.STATE_COLOR, color = 0 }
  scene.put bytes { id = 2, kind = scene.Outline, x = 10, w = 40, h = 40, resource = hash, rowfirst = 1, color = 0x3C003C0000000000 } ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  loop {
    let m = try recv inbox
    let k = try scene.kind m
    if k == scene.MsgRefused then panic "probe: late refusal\n"
    if k == scene.MsgFrame then {
      let frame = try decode scene.Frame m
      assert frame.tail == load u64 bytes 8
      print "probe: shown " frame.tail "\n"
      return
    }
  }
}
