-- tests.quiet_pair: a node is told of the pointer's going and of its
-- moves as it was told of its coming (cell/scene.h, SCENE_NODE_QUIET),
-- whatever it says by then. A client of the compositor with two boxes
-- that take input, driven by tests/quiet_pair.input:
--   ./run.sh incognito=1 compositor=0 gpu=2 input=tests/quiet_pair.input \
--     _build/apps/compositor.g.bin _build/tests/quiet_pair.g.bin _build/apps/gpu.g.bin
-- The pointer comes onto the first box, which hears it, says QUIET,
-- and ten frames on moves from under the pointer: it hears the pointer
-- leave, since it was told of its coming. It moves back, quiet: it
-- hears nothing. A press on it, which a quiet box hears, has it stop
-- saying QUIET. The pointer moves on it and leaves for the second box:
-- the first hears neither, since it was not told the pointer came.
-- The second box hears the pointer come, says QUIET, is pressed and
-- released, and hears the pointer leave.
-- run: quiet_pair: a box that turned quiet under the pointer heard it leave when it moved away and when it was pressed first, and one that was quiet when the pointer came heard nothing of it but its press: passed
global enters int = 0

global leaves int = 0
global moves int = 0
global phase int = 0
global wait int = 0

fn main startup cap Mailbox = {
  use std.scene
  let mem = try memcreate scene.RING_SIZE
  let bytes = try map mem
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some mem)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "quiet_pair: FAILED: opening the scene\n"
  scene.put bytes (first 0 scene.NODE_INPUT) ""
  scene.put bytes (second scene.NODE_INPUT) ""
  loop {
    try send out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = try recv inbox
      if let kind = scene.kind m then {
        if kind == scene.MsgFrame then {
          scene.tail = int (try decode scene.Frame m).tail
          break
        }
        if kind == scene.MsgRefused then panic "quiet_pair: FAILED: a record was refused\n"
        if kind == scene.MsgPointer then heard bytes (try decode scene.Pointer m)
      }
    }
    if wait > 0 then {
      wait = wait - 1
      if wait == 0 then turn bytes
    }
  }
}

-- The first box, at y, with flags, and the second.
fn first y f32, flags u32 -> std.scene.Node = std.scene.Node { id = 1, kind = std.scene.Box, y = y, w = 200, h = 200, color = 0x3C00000000003C00, flags = flags }

fn second flags u32 -> std.scene.Node = std.scene.Node { id = 2, kind = std.scene.Box, x = 300, w = 100, h = 100, color = 0x3C0000003C000000, flags = flags }

-- Ten frames after the first box said QUIET it moves from under the
-- pointer, and ten after that back.
fn turn bytes view byte = {
  use std.scene
  if phase == 1 then {
    scene.put bytes (first 300 (scene.NODE_INPUT | scene.NODE_QUIET)) ""
    phase = 2
    wait = 10
  } else if phase == 2 then {
    scene.put bytes (first 0 (scene.NODE_INPUT | scene.NODE_QUIET)) ""
    phase = 3
  }
}

fn heard bytes view byte, p std.scene.Pointer = {
  use std.scene
  if p.node == 1 && p.what == scene.PointerEnter then {
    enters = enters + 1
    if phase == 0 then {
      scene.put bytes (first 0 (scene.NODE_INPUT | scene.NODE_QUIET)) ""
      phase = 1
      wait = 10
    }
  }
  if p.node == 1 && p.what == scene.PointerLeave then leaves = leaves + 1
  if p.node == 1 && p.what == scene.PointerMove && phase == 4 then moves = moves + 1
  if p.node == 1 && p.what == scene.PointerDown then {
    if phase != 3 || enters != 1 || leaves != 1 then {
      print "quiet_pair: FAILED: at its press the first box, in phase " phase ", had heard the pointer come " enters " times and go " leaves ", not once each\n"
      exit 1
    }
    scene.put bytes (first 0 scene.NODE_INPUT) ""
    phase = 4
  }
  if p.node == 2 && p.what == scene.PointerEnter then {
    if phase != 4 || enters != 1 || leaves != 1 || moves != 0 then {
      print "quiet_pair: FAILED: when the pointer came onto the second box the first, in phase " phase ", had heard it come " enters " times, go " leaves " and move " moves " since its press\n"
      exit 1
    }
    scene.put bytes (second (scene.NODE_INPUT | scene.NODE_QUIET)) ""
    phase = 5
  }
  if p.node == 2 && p.what == scene.PointerLeave && phase == 5 then {
    print "quiet_pair: a box that turned quiet under the pointer heard it leave when it moved away and when it was pressed first, and one that was quiet when the pointer came heard nothing of it but its press: passed\n"
    exit 0
  }
}
