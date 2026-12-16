-- tests.motion_rest: a compositor's client that starts a motion and then
-- only waits (docs/scene.md 3.4). It puts a ground that takes
-- the pointer and a box, presents, and when it hears of that frame puts
-- the box across its tile by a spring and presents again. From then on
-- it reads its messages and counts the frames it hears of, until the
-- pointer comes: python3 tests/scene-motion.py moves the pointer once
-- the Display has stopped drawing, and the count says whether the
-- motion cost this cell a turn.
-- run: motion_rest: moving
-- run: motion_rest: the pointer came: 1 frames heard since the motion was put
fn main startup cap Mailbox = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  scene.put bytes { id = 1, kind = scene.Box, w = 1280, h = 800, color = 0x3C00362F362F362F, flags = scene.NODE_INPUT } ""
  var mover = scene.Node { id = 2, kind = scene.Box, order = 1, x = 40, y = 300, w = 120, h = 120, radii = scene.round 24, color = 0x3C003B3334CD2800 }
  scene.put bytes mover ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  var moving = false
  var frames = 0
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then {
      if kind == scene.MsgRefused then panic "motion_rest: FAILED: a record was refused\n"
      if kind == scene.MsgFrame then {
        if moving then frames = frames + 1 else {
          mover.x = 1120
          mover.curve = scene.Spring
          mover.duration = 500
          mover.bounce = 0.3
          scene.put bytes mover ""
          try send out (encode scene.Up { kind = scene.MsgPresent })
          moving = true
          print "motion_rest: moving\n"
        }
      }
      if kind == scene.MsgPointer && moving then {
        print "motion_rest: the pointer came: " frames " frames heard since the motion was put\n"
        return
      }
    }
  }
}
