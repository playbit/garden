-- tests.uiassets: the kit's font and icons on screen (docs/home_plan.md
-- H1). A compositor client that sends ui.font and ui.icons as resources
-- and draws every glyph, white on the dark background and dark on a light
-- panel, and all of the icons in a grid, black on a light panel and white
-- on the dark background, each at its size. It presents once and stays
-- until its instance is halted, redrawing the background when its tile
-- changes size.
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=2
-- _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/gpu.bin,
-- then _build/garden load _build/tests/uiassets.g.bin client, garden shot
-- and garden halt.
-- run: uiassets: on screen

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "UI assets", about = "The kit's font and icons on screen", main = prog main }

fn main = {
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.KIND_RING, tag = 1 }) (Some ring)
  try send out (encode scene.Up { kind = scene.KIND_INFO })
  let reply = try recv inbox
  let info = try decode scene.Info reply
  if info.kind != scene.KIND_INFO then panic "uiassets: FAILED: opening the scene: run it as a client of the compositor\n"
  font = ui.font.send (clone out)
  icons = ui.icons.send (clone out)
  background bytes info.w info.h
  text bytes DARK LIGHT
  text bytes LIGHT_PANEL INK
  grid bytes false BLACK_ICONS
  grid bytes true WHITE_ICONS
  try send out (encode scene.Up { kind = scene.KIND_PRESENT })
  print "uiassets: on screen\n"
  loop {
    let m = try recv inbox
    let kind = load u32 m 0
    if kind == scene.KIND_FRAME then scene.tail = int (try decode scene.Frame m).tail else if kind == scene.KIND_INFO then {
      let size = try decode scene.Info m
      background bytes size.w size.h
      try send out (encode scene.Up { kind = scene.KIND_PRESENT })
    } else if kind == scene.KIND_REFUSED then panic "uiassets: FAILED: the compositor refused something\n"
  }
}

-- The screen: three lines of text on the dark background and the same on
-- a light panel, then the icons in a grid on another light panel and the
-- same on the dark background.

const BACKGROUND u32 = 0xFF202428
const PANEL u32 = 0xFFF5F5F5
const LIGHT u32 = 0xFFE8E8E8
const INK u32 = 0xFF202428
const LEFT int = 24
const ROW int = 18
const PITCH int = 24
const COLUMNS int = 17
const SENTENCE str = "The quick brown fox jumps over the lazy dog: 0123456789."

-- Where each block of the screen begins.

const DARK int = 24
const LIGHT_PANEL int = 88
const ICONS int = 184
const BLACK_ICONS int = 24
const WHITE_ICONS int = 464

-- The names of the two resources, once sent: what text and image nodes
-- name.

global font arr 32 byte
global icons arr 32 byte

-- The background, node 1, and the two light panels, nodes 2 and 3, under
-- the text and under the black icons.
fn background ring view byte, w u32, h u32 = {
  scene.put ring scene.Node { id = 1, kind = scene.NODE_RECT, w = w, h = h, color = BACKGROUND } ""
  panel ring 2 (LIGHT_PANEL - 8) (SENTENCE.len * ui.font.CELLW + 16) (3 * ROW + 12)
  panel ring 3 (ICONS - 8) (COLUMNS * PITCH + 8) ((ui.icons.COUNT + COLUMNS - 1) / COLUMNS * PITCH + 8)
}

fn panel ring view byte, id u32, y int, w int, h int = {
  scene.put ring scene.Node { id = id, kind = scene.NODE_RECT, x = i32 (LEFT - 8), y = i32 y, w = u32 w, h = u32 h, color = PANEL } ""
}

-- Three lines at y in a colour, nodes from 10 + y: the code points 32 to
-- 79, then 80 to 126, then a sentence.
fn text ring view byte, y int, color u32 = {
  line ring y 0 color 32 80
  line ring y 1 color 80 127
  scene.put ring scene.Node { id = u32 (10 + y + 2), kind = scene.NODE_TEXT, x = i32 LEFT, y = i32 (y + 2 * ROW), color = color, textsize = u32 SENTENCE.len, resource = font } SENTENCE
}

fn line ring view byte, y int, row int, color u32, lo int, hi int = {
  var t = buffer 64 byte
  for c in lo..hi { push t (byte c) }
  scene.put ring scene.Node { id = u32 (10 + y + row), kind = scene.NODE_TEXT, x = i32 LEFT, y = i32 (y + row * ROW), color = color, textsize = u32 t.len, resource = font } t[0..t.len]
}

-- Every icon in rows of COLUMNS from x, in black or in white, at its size
-- in units, its source the atlas's cell of PX pixels; nodes from 200 + x.
fn grid ring view byte, white bool, x int = {
  for i in 0..ui.icons.COUNT {
    let n = ui.icons.SIZE
    let px = ui.icons.PX
    scene.put ring scene.Node { id = u32 (200 + x + i), kind = scene.NODE_IMAGE, x = i32 (x + i % COLUMNS * PITCH), y = i32 (ICONS + i / COLUMNS * PITCH), w = u32 n, h = u32 n, srcx = u32 (ui.icons.srcx i), srcy = u32 (ui.icons.srcy i white), srcw = u32 px, srch = u32 px, resource = icons } ""
  }
}
