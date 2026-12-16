-- This application owns all its state. Reopen the same table only
-- after the old writer has ended.
persist visits int

type Start = rec window sketch_demo.viewer.Window, shown wchan int

fn main start Start = {
  use std.scene
  visits = visits + 1
  commit visits
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try send start.window.out scene.host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
  scene.put bytes { id = 1, kind = scene.Box, w = 80 * f32 visits, h = 80, color = sketch.client.BLUE } ""
  try send start.window.out scene.host.Up { kind = u32 scene.MsgPresent }
  for m in start.window.inbox {
    if try scene.kind m == scene.MsgFrame then try send start.shown visits
  }
}
