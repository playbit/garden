-- Submit the next change before hearing that the previous one is shown.
-- Each INFO is an ordered barrier behind the preceding PRESENT on this endpoint.
-- Separate frames must return their own ring tails, even when the host
-- has received the second update before the first shown boundary.
fn main = {
  let ring = try memcreate std.scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 std.scene.Ring { magic = std.scene.RING_MAGIC, size = u32 std.scene.RING_SIZE }
  let out, inbox = endpoint std.scene.Msg
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgRing, tag = 1 }) (Some ring)
  var last = u64 0
  var overlap = false
  for turn in 0..12 {
    std.scene.put bytes std.scene.Node { id = 1, kind = std.scene.Rect, w = 40, h = 40, x = i32 turn, color = 0x3c003c003c003c00 } ""
    let first = load u64 bytes 8
    try send out (encode std.scene.Up { kind = std.scene.MsgPresent })
    try send out (encode std.scene.Up { kind = std.scene.MsgInfo })
    var info = false
    var heard = false
    while !info {
      let m = try recv inbox
      let k = try std.scene.kind m
      if k == std.scene.MsgInfo then info = true
      if k == std.scene.MsgFrame then {
        let f = try decode std.scene.Frame m
        assert f.tail == first && f.frame > last
        last = f.frame
        heard = true
      }
      assert k != std.scene.MsgRefused
    }
    let until = ticks () + hz () / 250
    while ticks () < until { }
    std.scene.put bytes std.scene.Node { id = 1, kind = std.scene.Rect, w = 40, h = 40, x = i32 (turn + 10), color = 0x3c00000000003c00 } ""
    let second = load u64 bytes 8
    try send out (encode std.scene.Up { kind = std.scene.MsgPresent })
    try send out (encode std.scene.Up { kind = std.scene.MsgInfo })
    var applied = false
    var finished = false
    while !finished || !applied {
      let m = try recv inbox
      let k = try std.scene.kind m
      assert k != std.scene.MsgRefused
      if k == std.scene.MsgInfo then applied = true
      if k == std.scene.MsgFrame then {
        let f = try decode std.scene.Frame m
        assert f.frame > last
        last = f.frame
        print "frametails: frame " f.frame " tail " f.tail " shown " f.shown " second INFO received " applied "\n"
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
  print "frametails: both presents and their shown tails passed\n"
}
