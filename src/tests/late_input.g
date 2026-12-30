-- tests.late_input: a client that takes no message for a second hears all
-- that it was sent meanwhile, in the order it was sent (docs/m5.md 4). A
-- client of the compositor with one box, driven by tests/late_input.input:
--   ./run.sh incognito=1 compositor=0 gpu=2 input=tests/late_input.input \
--     _build/apps/compositor.g.bin _build/tests/late_input.g.bin _build/apps/gpu.g.bin
-- It checks each message but a pointer's move against the script's, in
-- order, and ends at the last of them, or after ten seconds without it.
-- run: late_input: a client that took nothing for a second heard 20 keys pressed and let go, the frame it asked for, its surface ended and the next key, in that order
type Heard = rec what int, v int

global wants buffer 64 Heard = buffer 64 Heard
global seen int = 0

const ENTER int = 1
const LEAVE int = 2
const DOWN int = 4
const UP int = 5
const FRAME int = 8
const ENDED int = 9
const KEYDOWN int = 10
const KEYUP int = 11

fn want what int, v int = { push wants Heard { what, v } }

-- What the script's lines have the client hear, by their times.
-- 1000 to 1100: onto the box, and a press, which gives it the keys.
-- 1200: key 48, at which it takes nothing for half a second. 1250: 20
-- keys, more than twice what its Channel holds. After the half second it
-- puts a surface, presents and takes nothing for as long again: the frame
-- that shows the surface has the pointer leave the box, and it is told of
-- the frame. 2000: a press beside the surface ends it, and the pointer is
-- on the box again. 2100: a key.
fn script = {
  want ENTER 0
  want DOWN 1
  want UP 1
  want KEYDOWN 48
  want KEYUP 48
  for code in 16..26 {
    want KEYDOWN code
    want KEYUP code
  }
  for code in 30..40 {
    want KEYDOWN code
    want KEYUP code
  }
  want LEAVE 0
  want FRAME 0
  want ENDED 10
  want ENTER 0
  want KEYDOWN 44
  want KEYUP 44
}

fn main startup cap Mailbox = {
  use std.scene
  script ()
  let mem = try memcreate scene.RING_SIZE
  let bytes = try map mem
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some mem)
  scene.put bytes { id = 1, kind = scene.Box, w = 300, h = 300, color = 0x3C00000000003C00, flags = scene.NODE_INPUT } ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  var stalled = false
  let deadline = monotime () + 10sec
  loop {
    let m = select {
      recv inbox message => try message
      until deadline => {
        print "late_input: heard " seen " of " wants.len " messages\n"
        panic "late_input: FAILED: nothing more came\n"
      }
    }
    match try scene.kind m {
      scene.MsgFrame => { if stalled then heard FRAME 0 }
      scene.MsgPointer => {
        let p = try decode scene.Pointer m
        if p.what == scene.PointerEnter then heard ENTER 0
        if p.what == scene.PointerLeave then heard LEAVE 0
        if p.what == scene.PointerDown then heard DOWN (int p.button)
        if p.what == scene.PointerUp then heard UP (int p.button)
      }
      scene.MsgEnded => heard ENDED (int (try decode scene.Ended m).node)
      scene.MsgKey => {
        let k = try decode scene.Key m
        heard (if k.value == scene.KeyDown then KEYDOWN else KEYUP) (int k.code)
        if k.code == 48 && k.value == scene.KeyDown then {
          stalled = true
          std.time.sleep 500ms
          scene.put bytes { id = 10, kind = scene.Surface, x = 20, y = 400, w = 50, h = 50 } ""
          try send out (encode scene.Up { kind = scene.MsgPresent })
          std.time.sleep 500ms
        }
      }
      _ => panic "late_input: FAILED: a message that is not the script's\n"
    }
  }
}

-- The client heard this: it is the script's next, and the last of them
-- ends the test.
fn heard what int, v int = {
  let w = wants[seen]
  if w.what != what || w.v != v then {
    print "late_input: FAILED: heard " what " of " v " where the script has " w.what " of " w.v ", " seen " before it\n"
    exit 1
  }
  seen = seen + 1
  if seen == wants.len then {
    print "late_input: a client that took nothing for a second heard 20 keys pressed and let go, the frame it asked for, its surface ended and the next key, in that order\n"
    exit 0
  }
}
