-- tests.surfacepointer: what a client hears of the pointer and the keys
-- while a surface of its shows (cell/scene.h, "Surfaces"), which the
-- compositor routes. A client of the compositor with a box, a list
-- three groups deep and a surface over that list with a list of its
-- own, driven by tests/surfacepointer.input:
--   ./run.sh incognito=1 compositor=0 gpu=2 input=tests/surfacepointer.input \
--     _build/apps/compositor.g.bin _build/tests/surfacepointer.g.bin _build/apps/gpu.bin
-- It checks each pointer message but a move, each key, each scroll and
-- each end it is told against the script's, in order, and ends at the
-- last of them. When it hears a surface ended it deletes it, and it
-- puts a second surface when it hears key 48 pressed.
-- run: surfacepointer: a client heard the wheel scroll its surface's list over a deeper list of its tile, nothing of the pointer, the wheel or a key beside the surface, the surface ended by a press there and nothing of that button, a second button's press and release, a key held since before a surface through it, and Escape end one
type Heard = rec what int, node int, v int

global wants buffer 32 Heard = buffer 32 Heard
global seen int = 0

const ENTER int = 1
const LEAVE int = 2
const DOWN int = 4
const UP int = 5
const WHEEL int = 6
const SCROLLED int = 7
const ENDED int = 8
const KEYDOWN int = 9
const KEYUP int = 10

fn want what int, node int, v int = { push wants Heard { what, node, v } }

-- What the script's lines have the client hear, by their times: a
-- pointer's coming with where on the node it came, a button with which,
-- a scroll with where the group is, and a key with its code.
-- 500: onto the surface's list. 700: the wheel scrolls that list, and
-- not the deeper one of the tile under it. 900: onto the box beside the
-- surface, which hears nothing of it. 1000 to 1150: nor of the wheel
-- and a key there. 1300: the left button there ends the surface and is
-- nobody's. The frame without the surface has the pointer on the box.
-- 1600: the right button is the box's. 1700: the left button's release
-- is nobody's still. 1800: the right button's is the box's.
-- 1900: key 48 goes to the box, which puts a second surface: the
-- pointer leaves the box as it shows. 2200: the key's release goes to
-- the box all the same. 2300 to 2350: a key pressed now is nobody's.
-- 2400: Escape ends the surface, and the pointer is on the box again.
-- 2700: a key goes to the box.
fn script = {
  want ENTER 12 30
  want SCROLLED 11 (-50)
  want LEAVE 12 0
  want ENDED 10 0
  want ENTER 1 150
  want DOWN 1 3
  want UP 1 3
  want KEYDOWN 1 48
  want LEAVE 1 0
  want KEYUP 1 48
  want ENDED 20 0
  want ENTER 1 150
  want KEYDOWN 1 30
  want KEYUP 1 30
}

fn main = {
  use std.scene
  script ()
  let mem = try memcreate scene.RING_SIZE
  let bytes = try map mem
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some mem)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "surfacepointer: FAILED: opening the scene\n"
  scene.put bytes scene.Node { id = 1, kind = scene.Box, w = 300, h = 300, color = 0x3C00000000003C00, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 3, kind = scene.Group, order = 1, x = 400, w = 300, h = 300 } ""
  scene.put bytes scene.Node { id = 4, parent = 3, kind = scene.Group, w = 300, h = 300 } ""
  scene.put bytes scene.Node { id = 5, parent = 4, kind = scene.Group, w = 300, h = 300, contenth = 900, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 6, parent = 5, kind = scene.Box, w = 300, h = 900, color = 0x3C0000003C000000, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 10, kind = scene.Surface, x = 420, y = 20, w = 200, h = 200 } ""
  scene.put bytes scene.Node { id = 11, parent = 10, kind = scene.Group, w = 200, h = 200, contenth = 600, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 12, parent = 11, kind = scene.Box, w = 200, h = 600, color = 0x3C003C0000000000, flags = scene.NODE_INPUT } ""
  loop {
    try send out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = try recv inbox
      if let kind = scene.kind m then {
        if kind == scene.MsgFrame then {
          scene.tail = int (try decode scene.Frame m).tail
          break
        }
        if kind == scene.MsgRefused then panic "surfacepointer: FAILED: a record was refused\n"
        if kind == scene.MsgPointer then {
          let p = try decode scene.Pointer m
          if p.what == scene.PointerEnter then heard ENTER (int p.node) (int p.x)
          if p.what == scene.PointerLeave then heard LEAVE (int p.node) 0
          if p.what == scene.PointerDown then heard DOWN (int p.node) (int p.button)
          if p.what == scene.PointerUp then heard UP (int p.node) (int p.button)
          if p.what == scene.PointerWheel then heard WHEEL (int p.node) 0
        }
        if kind == scene.MsgScrolled then {
          let s = try decode scene.Scrolled m
          heard SCROLLED (int s.node) (int s.scrolly)
        }
        if kind == scene.MsgEnded then {
          let e = try decode scene.Ended m
          heard ENDED (int e.node) 0
          if !scene.trydelete bytes e.node then panic "surfacepointer: FAILED: NODE_DELETE into the ring\n"
        }
        if kind == scene.MsgKey then {
          let k = try decode scene.Key m
          if k.value == scene.KeyDown then heard KEYDOWN (int k.node) (int k.code)
          if k.value == scene.KeyUp then heard KEYUP (int k.node) (int k.code)
          if k.value == scene.KeyDown && k.code == 48 then {
            scene.put bytes scene.Node { id = 20, kind = scene.Surface, x = 420, y = 20, w = 200, h = 200 } ""
            scene.put bytes scene.Node { id = 21, parent = 20, kind = scene.Box, w = 200, h = 200, color = 0x3C003C0000000000, flags = scene.NODE_INPUT } ""
          }
        }
      }
    }
  }
}

-- The client heard this: it is the script's next, and the last of them
-- ends the test.
fn heard what int, node int, v int = {
  if seen >= wants.len || wants[seen].what != what || wants[seen].node != node || wants[seen].v != v then {
    print "surfacepointer: FAILED: heard " what " of node " node " with " v " as number " seen
    if seen < wants.len then print ", where the script has " wants[seen].what " of node " wants[seen].node " with " wants[seen].v
    print "\n"
    exit 1
  }
  seen = seen + 1
  if seen == wants.len then {
    print "surfacepointer: a client heard the wheel scroll its surface's list over a deeper list of its tile, nothing of the pointer, the wheel or a key beside the surface, the surface ended by a press there and nothing of that button, a second button's press and release, a key held since before a surface through it, and Escape end one\n"
    exit 0
  }
}
