-- Submit the next change before hearing that the previous one is shown.
-- Each INFO is an ordered barrier behind the preceding PRESENT on this endpoint.
-- Separate frames must return their own ring tails, even when the host
-- has received the second update before the first shown boundary.
fn main startup cap Mailbox = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  var last = u64 0
  var overlap = false
  for turn in 0..12 {
    scene.put bytes { id = 1, kind = scene.Box, w = 40, h = 40, x = f32 turn, color = 0x3c003c003c003c00 } ""
    let first = load u64 bytes 8
    try send out (encode scene.Up { kind = scene.MsgPresent })
    try send out (encode scene.Up { kind = scene.MsgInfo })
    var info = false
    var heard = false
    while !info {
      let m = try recv inbox
      let k = try scene.kind m
      if k == scene.MsgInfo then info = true
      if k == scene.MsgFrame then {
        let f = try decode scene.Frame m
        assert f.tail == first && f.frame > last
        last = f.frame
        heard = true
      }
      assert k != scene.MsgRefused
    }
    let until = cpuTicks () + cpuHz () / 250
    while cpuTicks () < until { }
    scene.put bytes { id = 1, kind = scene.Box, w = 40, h = 40, x = f32 (turn + 10), color = 0x3c00000000003c00 } ""
    let second = load u64 bytes 8
    try send out (encode scene.Up { kind = scene.MsgPresent })
    try send out (encode scene.Up { kind = scene.MsgInfo })
    var applied = false
    var finished = false
    while !finished || !applied {
      let m = try recv inbox
      let k = try scene.kind m
      assert k != scene.MsgRefused
      if k == scene.MsgInfo then applied = true
      if k == scene.MsgFrame then {
        let f = try decode scene.Frame m
        assert f.frame > last
        last = f.frame
        print "frame_tails: frame " f.frame " tail " f.tail " shown " f.shown " second INFO received " applied "\n"
        if f.tail == second then {
          finished = true
          continue
        }
        assert !heard && f.tail == first
        heard = true
        if applied then overlap = true
      }
    }
    if overlap then break
  }
  assert overlap
  print "frame_tails: both presents and their shown tails passed\n"
}
