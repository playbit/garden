-- tests.scene_modes.central: the scene of tests.scene_modes sent to a
-- compositor, as any client sends one: a ring, the records, a present.
-- It ends when it hears that its frame is on the Display.
--   ./run.sh incognito=1 compositor=0 gpu=2 frames=8 _build/apps/compositor.g.bin
--     _build/tests/scene_modes/central.g.bin _build/apps/gpu.g.bin
-- run: scene_modes: shown
fn main startup cap Mailbox = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  records { n said => scene.put bytes n said }
  try send out (encode scene.Up { kind = scene.MsgPresent })
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then {
      if kind == scene.MsgRefused then panic "scene_modes: FAILED: a record was refused\n"
      if kind == scene.MsgFrame then {
        print "scene_modes: shown\n"
        return
      }
    }
  }
}
