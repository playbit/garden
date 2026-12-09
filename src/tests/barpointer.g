-- tests.barpointer: what a client hears of the pointer around its
-- scroll groups' bars (cell/scene.h, "Scrollbars"), which the
-- compositor routes. A client of the compositor with a list, a list
-- with a list in it that reaches under its bar and a thin row that
-- scrolls both ways, a list a little over 40 units high that scrolls
-- both ways, two whose scroll ends between two pixels, one that grows,
-- and a box, driven by
-- tests/barpointer.input:
--   ./run.sh incognito=1 compositor=0 gpu=2 input=tests/barpointer.input \
--     _build/apps/compositor.g.bin _build/tests/barpointer.g.bin _build/apps/gpu.bin
-- It checks each pointer message and each scroll it is told against
-- the script's, in order, and ends at the last of them. A move it is
-- told of is not in the script: where the pointer
-- came onto a node says where it was.
-- run: barpointer: a client heard the pointer leave for a bar and nothing of it there, its group scrolled by a press beside the thumb and by the thumb's drag while the left button held it, a bar there for a press as it went and over a list inside its list, no bar of that list for a wheel on the outer one's, nothing from the drag of a thumb with no room on its rail, a drag to the end as far as the wheel goes and no further, as its group grows too, and a list's bars still there after the wheel on a thin row in it: passed
type Heard = rec what int, node int, v int

global wants buffer 64 Heard = buffer 64 Heard
global seen int = 0

const ENTER int = 1
const LEAVE int = 2
const DOWN int = 4
const UP int = 5
const WHEEL int = 6
const SCROLLED int = 7

fn want what int, node int, v int = { push wants Heard { what, node, v } }

-- What the script's lines have the client hear, by their times: a
-- pointer's coming with where on the node it came, a button with which,
-- and a scroll with where the group is.
-- 500: onto the first list's box. 600: the wheel scrolls the list,
-- and its bars show. 800: onto the band along the edge, the bar's.
-- 900 to 1300: on the bar a wheel no group takes, the right button,
-- a move off it and the left button are no node's. 1400: with no
-- button held the pointer is on the box.
-- 1500: onto the bar. 1600: the left button beside the thumb brings
-- its middle there. 1700 to 2000: the right button down, the left up,
-- and a move scrolls nothing.
-- 2200: a press on the thumb, a unit lower on it than its middle,
-- scrolls nothing. 2300: its drag does.
-- 2500: off the list, and its bars go. 2550: back onto the bar as it
-- goes. 2600: a press beside the thumb. 3000: the drag, after the
-- bar would have gone. 3100: the button up on the bar, which is
-- there. 3200: onto the box.
-- 3300: onto the second list's box. 3400: the wheel. 3600: its bar.
-- 3800: its box. 4000: the list inside it. 4200: back. 4400: the
-- outer list's bar, which still shows, where the list inside is under
-- it. 4420: the wheel there scrolls the list inside. 4500: beside the
-- band, where that list's own bar would be, is its box: it shows no
-- bars. 4600: the outer list's bar again. 4700: a press beside its
-- thumb.
-- 4800: onto the short list's box. 4820: the wheel. 5000: its bar,
-- whose thumb has less than a pixel of its rail to go along. 5100: a
-- press on the thumb. 5200: its drag scrolls nothing.
-- 5400: onto the last list's box. 5420: the wheel. 5600: its bar.
-- 5700: a press beside the thumb. 5800: the drag past the rail's end
-- scrolls to the end, 199.8, and not to the pixel past it.
-- 6000: the box. 6100: the right button on it.
-- 6200: onto the box of a list whose end, 199.2, is no whole pixel.
-- 6220: the wheel. 6400: its bar, on the thumb. 6500: a press. 6600:
-- the drag past the rail's end scrolls to the end, and 6800: the wheel
-- there finds no more to scroll.
-- 7000: onto the box of a list that grows from 100 to 200 over a
-- minute. 7020: the wheel. 7200: its bar. 7300: a press beside the
-- thumb near the rail's end scrolls as far as the wheel may, 100, and
-- no further.
-- 7500: onto the second list's box. 7520: the wheel, and that list's
-- bars show. 7700: the wheel sideways on the thin row in it, which
-- has no bar. 8100: the list's bar is there still, and 8200: a press
-- beside its thumb.
fn script = {
  want ENTER 2 150
  want SCROLLED 1 (-50)
  want LEAVE 2 0
  want ENTER 2 150
  want LEAVE 2 0
  want SCROLLED 1 (-450)
  want SCROLLED 1 (-654)
  want SCROLLED 1 (-450)
  want SCROLLED 1 (-652)
  want ENTER 2 150
  want LEAVE 2 0
  want ENTER 13 20
  want SCROLLED 10 (-10)
  want LEAVE 13 0
  want ENTER 13 20
  want LEAVE 13 0
  want ENTER 12 50
  want LEAVE 12 0
  want ENTER 13 20
  want LEAVE 13 0
  want SCROLLED 11 (-20)
  want ENTER 12 230
  want LEAVE 12 0
  want SCROLLED 10 (-854)
  want ENTER 31 50
  want SCROLLED 30 (-10)
  want LEAVE 31 0
  want ENTER 41 50
  want SCROLLED 40 (-10)
  want LEAVE 41 0
  want SCROLLED 40 (-100)
  want SCROLLED 40 (-199)
  want ENTER 20 50
  want DOWN 20 3
  want UP 20 3
  want LEAVE 20 0
  want ENTER 51 50
  want SCROLLED 50 (-10)
  want LEAVE 51 0
  want SCROLLED 50 (-199)
  want ENTER 61 50
  want SCROLLED 60 (-10)
  want LEAVE 61 0
  want SCROLLED 60 (-100)
  want ENTER 13 30
  want SCROLLED 10 (-844)
  want SCROLLED 14 0
  want LEAVE 13 0
  want SCROLLED 10 (-450)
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
  if info.kind != scene.MsgInfo then panic "barpointer: FAILED: opening the scene\n"
  scene.put bytes scene.Node { id = 1, kind = scene.Group, w = 300, h = 300, contenth = 1200, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 2, parent = 1, kind = scene.Box, w = 300, h = 1200, color = 0x3C00000000003C00, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 10, kind = scene.Group, x = 400, w = 300, h = 300, contenth = 1200, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 13, parent = 10, kind = scene.Box, w = 300, h = 1200, color = 0x3C0000003C000000, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 11, parent = 10, order = 1, kind = scene.Group, x = 50, y = 50, w = 240, h = 150, contenth = 600, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 12, parent = 11, kind = scene.Box, w = 240, h = 600, color = 0x3C003C0000000000, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 14, parent = 10, order = 2, kind = scene.Group, x = 20, y = 990, w = 200, h = 12, contentw = 600, contenth = 14, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 30, kind = scene.Group, x = 150, y = 388, w = 300, h = 40.8, contentw = 600, contenth = 400, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 40, kind = scene.Group, x = 150, y = 430, w = 300, h = 100.2, contenth = 300, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 41, parent = 40, kind = scene.Box, w = 300, h = 300, color = 0x3C003C0000003C00, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 31, parent = 30, kind = scene.Box, w = 300, h = 400, color = 0x3C0000003C003C00, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 50, kind = scene.Group, x = 500, y = 400, w = 300, h = 100.8, contenth = 300, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 51, parent = 50, kind = scene.Box, w = 300, h = 300, color = 0x3C0000003C000000, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 60, kind = scene.Group, x = 850, y = 400, w = 300, h = 100, contenth = 300, flags = scene.NODE_SCROLL } ""
  scene.put bytes scene.Node { id = 61, parent = 60, kind = scene.Box, w = 300, h = 300, color = 0x3C003C0000000000, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 60, kind = scene.Group, x = 850, y = 400, w = 300, h = 200, contenth = 300, flags = scene.NODE_SCROLL, curve = scene.Linear, duration = 60000 } ""
  scene.put bytes scene.Node { id = 20, kind = scene.Box, y = 400, w = 100, h = 100, color = 0x3C003C003C003C00, flags = scene.NODE_INPUT } ""
  loop {
    try send out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = try recv inbox
      if let kind = scene.kind m then {
        if kind == scene.MsgFrame then {
          scene.tail = int (try decode scene.Frame m).tail
          break
        }
        if kind == scene.MsgRefused then panic "barpointer: FAILED: a record was refused\n"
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
      }
    }
  }
}

-- The client heard this: it is the script's next, and the last of them
-- ends the test.
fn heard what int, node int, v int = {
  if seen >= wants.len || wants[seen].what != what || wants[seen].node != node || wants[seen].v != v then {
    print "barpointer: FAILED: heard " what " of node " node " with " v " as number " seen
    if seen < wants.len then print ", where the script has " wants[seen].what " of node " wants[seen].node " with " wants[seen].v
    print "\n"
    exit 1
  }
  seen = seen + 1
  if seen == wants.len then {
    print "barpointer: a client heard the pointer leave for a bar and nothing of it there, its group scrolled by a press beside the thumb and by the thumb's drag while the left button held it, a bar there for a press as it went and over a list inside its list, no bar of that list for a wheel on the outer one's, nothing from the drag of a thumb with no room on its rail, a drag to the end as far as the wheel goes and no further, as its group grows too, and a list's bars still there after the wheel on a thin row in it: passed\n"
    exit 0
  }
}
