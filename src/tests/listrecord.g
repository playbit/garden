-- tests.listrecord: list records that are no list record (cell/scene.h,
-- "Display lists"), from a client beside the compositor, which refuses
-- each and stays. The library writes none of the last two, so those
-- records are written here by hand: a list for a node the scene has
-- not, a list for a box, a list that says more bytes than its record
-- has, and a record with no room for a list's header in the last 16
-- bytes of the ring, where a header read all the same would be read
-- past the ring. A whole list before them and one after are taken.
--   ./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
--     _build/tests/listrecord.g.bin _build/apps/gpu.bin
-- run: listrecord: a list for no node, one for a box, one of more bytes than its record and one in a record with no room for its header at the ring's end were each refused, and a whole list before them and after them was taken
const WHITE u64 = 0x3C003C003C003C00

-- The list every step gives: one box.
global draws arr 192 byte

-- What step writes into the ring: a canvas, a box and the canvas's
-- list at 0; that list for a node the scene has not at 1 and for the
-- box at 2; at 3 the list in a record whose header says 4096 bytes; at
-- 4 a record of a header alone in the ring's last 16 bytes, after
-- padding up to it, the compositor having read all before it; and the
-- canvas's list again at 5, which the ring's start has.
fn writes step int, bytes view byte = {
  use std.scene
  if step == 0 then {
    assert scene.list.add draws[0..192] 0 scene.Node { kind = scene.Box, w = 20, h = 20, color = WHITE } "" == 192
    scene.put bytes scene.Node { id = 1, kind = scene.Canvas, w = 40, h = 40 } ""
    scene.put bytes scene.Node { id = 2, kind = scene.Box, order = 1, x = 50, w = 40, h = 40, color = WHITE } ""
    assert scene.trylist bytes 1 draws[0..192]
  } else if step == 1 then assert scene.trylist bytes 9 draws[0..192] else if step == 2 then assert scene.trylist bytes 2 draws[0..192] else if step == 3 then {
    let body = scene.LIST_BYTES + 192
    let pos = scene.reserve bytes body
    assert pos >= 0
    scene.seq = scene.seq + 1
    store bytes (scene.RING_HEADER + pos) scene.Record { u32 ((16 + body + 15) / 16 * 16), scene.NodeList, scene.seq }
    store bytes (scene.RING_HEADER + pos + 16) scene.List { 1, 4096 }
    for t in 0..192 { bytes[scene.RING_HEADER + pos + 16 + scene.LIST_BYTES + t] = draws[t] }
    scene.publish bytes pos body
  } else if step == 4 then {
    let room = scene.RING_SIZE - scene.RING_HEADER
    let head = load u64 bytes 8
    let spot = int (head % u64 room)
    let pad = room - 16 - spot
    assert pad >= 16
    scene.seq = scene.seq + 1
    store bytes (scene.RING_HEADER + spot) scene.Record { u32 pad, scene.Pad, scene.seq }
    scene.seq = scene.seq + 1
    store bytes (scene.RING_HEADER + room - 16) scene.Record { 16, scene.NodeList, scene.seq }
    store bytes 8 (head + u64 (pad + 16))
  } else {
    assert scene.trylist bytes 1 draws[0..192]
    assert load u64 bytes 8 % u64 (scene.RING_SIZE - scene.RING_HEADER) == 224
  }
}

-- Why the compositor refuses the last record of step, which is the
-- one record it refuses of the step: NoReason where it refuses none.
fn reason step int -> std.scene.RefusalReason = {
  if step == 1 then std.scene.BadId else if step == 2 then std.scene.BadKind else if step == 3 || step == 4 then std.scene.BadText else std.scene.NoReason
}

-- Each step written and presented, and everything the compositor
-- says of it heard: an INFO is answered after the present before it
-- is applied, so the compositor has read the ring to its head by
-- then, whether or not the present showed a frame.
fn main = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  for step in 0..6 {
    writes step bytes
    try send out (encode scene.Up { kind = scene.MsgPresent })
    try send out (encode scene.Up { kind = scene.MsgInfo })
    var refused = 0
    var heard = false
    while !heard {
      let m = try recv inbox
      let k = try scene.kind m
      if k == scene.MsgInfo then heard = true
      if k == scene.MsgRefused then {
        let r = try decode scene.Refused m
        assert r.what == scene.RefusedRecord && r.seq == scene.seq && r.reason == reason step
        refused = refused + 1
      }
    }
    assert refused == (if reason step == scene.NoReason then 0 else 1)
    scene.tail = int (load u64 bytes 8)
  }
  print "listrecord: a list for no node, one for a box, one of more bytes than its record and one in a record with no room for its header at the ring's end were each refused, and a whole list before them and after them was taken\n"
}
