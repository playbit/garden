-- Click the left, middle or right part of the map to inspect eight bytes.
const ATLAS str = blob "3g1GXuT5qQ9itfb1pRFiyzrjgyLZdpE86U5xt3XMuGLk"
fn main startup cap Mailbox = {
  use std.scene
  print "atlas length " ATLAS.len "\n"
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split std.scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  scene.put bytes { id = 1, kind = scene.Box, w = 1280, h = 800, color = 0x3C00362F362F362F, flags = scene.NODE_INPUT } ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then if kind == scene.MsgPointer then {
      let p = try decode scene.Pointer msg
      if p.what == scene.PointerDown then {
        let pos = if p.x < 200 then 7 else if p.x < 400 then 4194307 else if p.x < 600 then ATLAS.len - 8 else 6291463
        var hex = buffer 16 byte
        for b in ATLAS[pos..pos + 8] {
          push hex "0123456789abcdef"[int b / 16]
          push hex "0123456789abcdef"[int b % 16]
        }
        print "atlas region " pos " " hex "\n"
      }
    }
  }
}
