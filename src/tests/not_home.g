-- tests.not_home: a client of the compositor that is no home, beside
-- tests.embed's (cell/scene.h, SCENE_NODE_CELL and SCENE_MSG_KEYS): it
-- puts a CELL node naming cell 2 and asks for the keys to cell 2, and the
-- compositor refuses both, the node for REASON_CELL and the message as
-- KEYS, each the next refusal after what it sent, frames and unasked
-- INFOs passed over. An unknown node tag is refused on the same ring. tests.embed's header has the line.
-- run: not_home: a CELL node refused for its reason, 9, and KEYS refused, as a client that is no home's

-- The record header is 16 bytes; kind follows id and parent in scene_node.
fn main startup cap Mailbox = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "not_home: FAILED: opening the scene: run beside the compositor, as its client\n"
  scene.put bytes { id = 1, kind = scene.Cell, w = 100, h = 100, cell = 2 } ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  var m = try recv inbox
  while load u32 m 0 != u32 scene.MsgRefused { m = try recv inbox }
  let r = try decode scene.Refused m
  if r.what != scene.RefusedRecord || r.seq != 1 || r.reason != scene.BadCell then panic "not_home: FAILED: the CELL node was not refused as a client's that is no home\n"
  try send out (encode scene.Up { kind = scene.MsgKeys, cell = 2 })
  m = try recv inbox
  while load u32 m 0 != u32 scene.MsgRefused { m = try recv inbox }
  let k = try decode scene.Refused m
  if k.what != scene.RefusedKeys then panic "not_home: FAILED: KEYS was not refused\n"
  print "not_home: a CELL node refused for its reason, " (u32 r.reason) ", and KEYS refused, as a client that is no home's\n"
  let pos = int (load u64 bytes 8)
  scene.put bytes { id = 1, kind = scene.Box } ""
  store bytes (scene.RING_HEADER + pos + 16 + 8) (u32 99)
  try send out (encode scene.Up { kind = scene.MsgPresent })
  m = try recv inbox
  while load u32 m 0 != u32 scene.MsgRefused { m = try recv inbox }
  let bad = try decode scene.Refused m
  if bad.what != scene.RefusedRecord || bad.seq != 2 || bad.reason != scene.BadKind then panic "not_home: FAILED: unknown node kind was not refused\n"
  print "not_home: unknown node kind refused\n"
  exit 0
}
