-- tests.nothome: a client of the compositor that is no home, beside
-- tests.embed's (cell/scene.h, SCENE_NODE_CELL and SCENE_MSG_KEYS): it
-- puts a CELL node naming cell 2 and asks for the keys to cell 2, and the
-- compositor refuses both, the node for REASON_CELL and the message as
-- KEYS, each the next refusal after what it sent, frames and unasked
-- INFOs passed over. An unknown node tag is refused on the same ring. tests.embed's header has the line.
-- run: nothome: a CELL node refused for its reason, 9, and KEYS refused, as a client that is no home's

-- The record header is 16 bytes; kind follows id and parent in scene_node.
fn main = {
  let ring = try memcreate std.scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 std.scene.Ring { magic = std.scene.RING_MAGIC, size = u32 std.scene.RING_SIZE }
  let out, inbox = endpoint std.scene.Msg
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgRing, tag = 1 }) (Some ring)
  try send out (encode std.scene.Up { kind = std.scene.MsgInfo })
  let info = try decode std.scene.Info (try recv inbox)
  if info.kind != std.scene.MsgInfo then panic "nothome: FAILED: opening the scene: run beside the compositor, as its client\n"
  std.scene.put bytes std.scene.Node { id = 1, kind = std.scene.Cell, w = 100, h = 100, cell = 2 } ""
  try send out (encode std.scene.Up { kind = std.scene.MsgPresent })
  var m = try recv inbox
  while load u32 m 0 != u32 std.scene.MsgRefused { m = try recv inbox }
  let r = try decode std.scene.Refused m
  if r.what != std.scene.RefusedRecord || r.seq != 1 || r.reason != std.scene.BadCell then panic "nothome: FAILED: the CELL node was not refused as a client's that is no home\n"
  try send out (encode std.scene.Up { kind = std.scene.MsgKeys, cell = 2 })
  m = try recv inbox
  while load u32 m 0 != u32 std.scene.MsgRefused { m = try recv inbox }
  let k = try decode std.scene.Refused m
  if k.what != std.scene.RefusedKeys then panic "nothome: FAILED: KEYS was not refused\n"
  print "nothome: a CELL node refused for its reason, " (u32 r.reason) ", and KEYS refused, as a client that is no home's\n"
  let pos = int (load u64 bytes 8)
  std.scene.put bytes std.scene.Node { id = 1, kind = std.scene.Rect } ""
  store bytes (std.scene.RING_HEADER + pos + 16 + 8) (u32 99)
  try send out (encode std.scene.Up { kind = std.scene.MsgPresent })
  m = try recv inbox
  while load u32 m 0 != u32 std.scene.MsgRefused { m = try recv inbox }
  let bad = try decode std.scene.Refused m
  if bad.what != std.scene.RefusedRecord || bad.seq != 2 || bad.reason != std.scene.BadKind then panic "nothome: FAILED: unknown node kind was not refused\n"
  print "nothome: unknown node kind refused\n"
  exit 0
}
