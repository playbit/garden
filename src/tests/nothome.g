-- tests.nothome: a client of the compositor that is no home, beside
-- tests.embed's (cell/scene.h, SCENE_NODE_CELL and SCENE_MSG_KEYS): it
-- puts a CELL node naming cell 2 and asks for the keys to cell 2, and the
-- compositor refuses both, the node for REASON_CELL and the message as
-- KEYS, each the next refusal after what it sent, frames and unasked
-- INFOs passed over; then it exits. tests.embed's header has the line.
-- run: nothome: a CELL node refused for its reason, 9, and KEYS refused, as a client that is no home's

fn main = {
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.KIND_RING, tag = 1 }) (Some ring)
  try send out (encode scene.Up { kind = scene.KIND_INFO })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.KIND_INFO then panic "nothome: FAILED: opening the scene: run beside the compositor, as its client\n"
  scene.put bytes scene.Node { id = 1, kind = scene.NODE_CELL, w = 100, h = 100, cell = 2 } ""
  try send out (encode scene.Up { kind = scene.KIND_PRESENT })
  var m = try recv inbox
  while load u32 m 0 != scene.KIND_REFUSED { m = try recv inbox }
  let r = try decode scene.Refused m
  if r.what != scene.REFUSED_RECORD || r.seq != 1 || r.reason != REASON_CELL then panic "nothome: FAILED: the CELL node was not refused as a client's that is no home\n"
  try send out (encode scene.Up { kind = scene.KIND_KEYS, cell = 2 })
  m = try recv inbox
  while load u32 m 0 != scene.KIND_REFUSED { m = try recv inbox }
  let k = try decode scene.Refused m
  if k.what != scene.REFUSED_KEYS then panic "nothome: FAILED: KEYS was not refused\n"
  print "nothome: a CELL node refused for its reason, " r.reason ", and KEYS refused, as a client that is no home's\n"
  exit 0
}

-- cell/scene.h, SCENE_REASON_CELL.
const REASON_CELL u32 = 9
