-- tests.clicker: the twin of tests/clicker.c (docs/m5.md 6), the second app
-- in the language (docs/lang_plan.md A6c, A6d, A6e). A compositor client: twelve
-- boxes that ask for input in a tile; a click turns one on or off, and a
-- text line under them says which was clicked last and when, from the
-- message's time. Every pointer and key message it gets is printed, so
-- that a scripted run's console is a transcript and its frames are the
-- state; it presents once per frame for four seconds of the display's
-- period, 240 frames at 60 Hz, 480 at 120, then exits. It lays itself out
-- at every INFO: the first, and each that comes unasked to say its tile
-- changed, as when a home shows it in a box of another size
-- (cell/scene.h), which it prints. In a tile of at least 680 by 460 it
-- draws what the C clicker draws.
-- ./run.sh compositor=0 gpu=2 input=tests/clicker.input frames=250
-- _build/apps/compositor.g.bin _build/tests/clicker.g.bin _build/apps/gpu.g.bin
-- The protocol is cell/scene.h's, spoken in the language by scene
-- (src/std/scene.g): the messages, the ring of node records and positioned glyphs.
-- run: clicker: pointer enter node 10 at 60,40, t <ms> ms
-- run: ... one line per pointer and key message of tests/clicker.input
-- run: clicker: 14 pointer messages, 2 key messages; on: 16

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "Clicker", about = "Twelve rects that turn on and off at a click", main = prog main }

fn main startup std.start.Grants = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  var grants = startup
  let ends = ref grants
  let sender = ends.sceneout
  let reader = ends.scenein
  let out = try sender
  let inbox = try reader
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let reply = try recv inbox
  let info = try decode scene.Info reply
  if info.kind != scene.MsgInfo then panic "clicker: FAILED: opening the scene: run with compositor=0 and the compositor first\n"
  layout bytes info
  if info.period == 0 then panic "clicker: FAILED: a period of zero\n"
  let frames = int ((4000000000 + info.period / 2) / info.period)
  for _ in 0..frames {
    try send out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = try recv inbox
      if let kind = scene.kind m then {
        if kind == scene.MsgFrame then {
          scene.tail = int (try decode scene.Frame m).tail
          break
        }
        match kind {
          scene.MsgPointer => pointer bytes (try decode scene.Pointer m)
          scene.MsgKey => key (try decode scene.Key m)
          scene.MsgInfo => resized bytes (try decode scene.Info m)
          scene.MsgRefused => panic "clicker: FAILED: the compositor refused something\n"
          _ => { }
        }
      }
    }
  }
  print CLICKER pointers " pointer messages, " keys " key messages; on:"
  for i in 0..BOXES { if on[i] then print " " (int FIRST_BOX + i) }
  print "\n"
  exit 0
}

-- The app: twelve boxes in a grid and a line of text under them, what
-- a pointer or a key message does to them, and what is counted for the
-- last line.

const CLICKER str = "clicker: "
const BOXES int = 12
const FIRST_BOX u32 = 10
const BACKGROUND_ID u32 = 1
const LINE_ID u32 = 2
const BACKGROUND u64 = 0x3C002556247D23B0
const OFF u64 = 0x3C002F5B2E352D55
const ON u64 = 0x3C00338A38173058
const WHITE u64 = 0x3C003C003C003C00

global on arr BOXES bool
global pointers int
global keys int
global first u64

-- The tile's width, as the INFO it was last laid out by said it.
global width u32

-- The tile's height, as that INFO said it.
global height u32

-- The grid's columns, as many as fit the tile.
global cols int

-- The grid's rows, enough for every box in those columns.
global rows int

-- The step from one row of the grid to the next.
global step int

-- The height of a box: 20 less than the step, at most 80.
global tall int

-- The tile of an INFO laid out: the ground over all of it; the grid in
-- as many columns 160 apart as fit beside a margin of 40, at most four,
-- its rows 120 apart, or closer where the tile is too short for them
-- and the line, but never under 30, its boxes 20 less than that, at
-- most 80 tall; and the line under them. A tile too short for rows 30
-- apart, under 460 high with one column down to 190 with four, cuts
-- off the last rows and the line.
fn layout ring view byte, info std.scene.Info = {
  width = info.w
  height = info.h
  std.scene.put ring { id = BACKGROUND_ID, kind = std.scene.Box, w = f32 info.w, h = f32 info.h, color = BACKGROUND } ""
  cols = (int info.w - 40) / 160
  if cols > 4 then cols = 4
  if cols < 1 then cols = 1
  rows = (BOXES + cols - 1) / cols
  step = 120
  if 60 + rows * step + 40 > int info.h then step = (int info.h - 100) / rows
  if step < 30 then step = 30
  tall = step - 20
  if tall > 80 then tall = 80
  for i in 0..BOXES { box ring i }
  line ring
}

-- An INFO it did not ask for: a size other than the tile's, printed and
-- laid out; one that says only a new period changes nothing, the frames
-- counted from the first INFO's period.
fn resized ring view byte, info std.scene.Info = {
  if info.w == width && info.h == height then return
  print CLICKER "tile " info.w "x" info.h "\n"
  layout ring info
}

fn pointer ring view byte, p std.scene.Pointer = {
  use std.scene
  if pointers == 0 then first = p.time
  pointers = pointers + 1
  print CLICKER "pointer " (what p.what) " node " p.node " at "
  units p.x
  print ","
  units p.y
  if p.what == scene.PointerDown || p.what == scene.PointerUp then print " button " p.button
  if p.what == scene.PointerWheel then {
    print " units "
    units p.value
  }
  print ", t " (p.time / 1000000) " ms\n"
  if p.what == scene.PointerDown && p.button == scene.BUTTON_LEFT && p.node >= FIRST_BOX && p.node < FIRST_BOX + u32 BOXES then {
    let i = int (p.node - FIRST_BOX)
    on[i] = !on[i]
    box ring i
    clicked = p.node
    when = (p.time - first + 5000000) / 10000000 * 10
    line ring
  }
}

fn key k std.scene.Key = {
  keys = keys + 1
  print CLICKER "key " k.code (keyword k.value) " for node " k.node "\n"
}

-- Box i of the grid, on or off: a node whose unnamed fields are zero.
fn box ring view byte, i int = std.scene.put ring { id = FIRST_BOX + u32 i, kind = std.scene.Box, x = f32 (40 + i % cols * 160), y = f32 (60 + i / cols * step), w = 120, h = f32 tall, color = (if on[i] then ON else OFF), flags = std.scene.NODE_INPUT } ""

-- The box clicked last, 0 for none.
global clicked u32

-- When it was clicked: from the first pointer message, to 10 ms, so that
-- a scripted boot's frames hash the same as the last boot's.
global when u64

-- The line under the grid: which box was clicked last and when.
-- Sixteen placements leave room for the whole label on the first packet.
-- The face name is the SHA-256 of src/std/text/inter.ttf in little-endian words.
fn line ring view byte = {
  var t = buffer 64 byte
  for c in "clicked: " { push t c }
  if clicked == 0 then {
    for c in "none" { push t c }
  } else {
    digits t (int clicked)
    for c in " at +" { push t c }
    digits t (int when)
    for c in " ms" { push t c }
  }
  var name = arr 32 byte
  store name 0 (u64 0x11B52FE5F54A04DC)
  store name 8 (u64 0xB9707A40077E2ED4)
  store name 16 (u64 0x55565990F088B2AA)
  store name 24 (u64 0x715F3B891776B8DA)
  var x = 40
  let packets = (t.len + 15) / 16
  for i in 0..packets {
    var payload = buffer 256 byte
    var pen = 0
    let end = (i + 1) * 16
    for j in i * 16..(if end < t.len then end else t.len) {
      let id, advance = letter t[j]
      for b in encode (std.scene.Placement { id, i32 (pen * 64), 13 * 64 }) { push payload b }
      pen = pen + advance
    }
    if i == 0 then for b in t { push payload b }
    std.scene.put ring { id = LINE_ID + u32 i, kind = std.scene.GlyphRun, rowfirst = LINE_ID, x = f32 x, y = f32 (60 + rows * step + 20), w = f32 pen, h = 16, em = 14, weight = 16384, color = WHITE, resource = name, textsize = u32 payload.len, saidsize = (if i == 0 then u32 t.len else 0) } payload[0..payload.len]
    x = x + pen
  }
  for i in packets..previous_packets { assert std.scene.trydelete ring (LINE_ID + u32 i) }
  previous_packets = packets
}

global previous_packets int

-- This fixture travels with std.scene alone in the source-sharing tests.
-- Only the letters of its label, in the same 14-unit Inter as the C twin.
fn letter c byte -> u32, int = {
  if c == " "[0] then return 246, 4
  if c == "+"[0] then return 200, 9
  if c >= "0"[0] && c <= "9"[0] then {
    let digit = int (c - "0"[0])
    let advance = if digit == 1 then 6 else if digit == 5 || digit == 7 then 8 else 9
    return u32 (147 + digit), advance
  }
  if c == ":"[0] then return 189, 4
  if c == "a"[0] then return 68, 8
  if c == "c"[0] then return 79, 8
  if c == "d"[0] then return 82, 9
  if c == "e"[0] then return 83, 8
  if c == "i"[0] then return 92, 3
  if c == "k"[0] then return 100, 8
  if c == "l"[0] then return 102, 3
  if c == "m"[0] then return 104, 12
  if c == "n"[0] then return 106, 8
  if c == "o"[0] then return 109, 8
  if c == "s"[0] then return 122, 7
  if c == "t"[0] then return 125, 5
  panic "unexpected clicker label"
}

-- A number of units, as tests/clicker.c prints it: whole, or to two
-- decimals.
fn units v f32 = {
  var a = v
  if a < 0 then {
    print "-"
    a = -a
  }
  let hundredths = int (a * 100 + 0.5)
  print (hundredths / 100)
  if a != f32 (int a) then print "." (hundredths / 10 % 10) (hundredths % 10)
}

fn digits t ref buffer 64 byte, v int = {
  var d = arr 20 byte
  var m = 20
  var x = v
  loop {
    m = m - 1
    d[m] = digit (x % 10)
    x = x / 10
    if x == 0 then break
  }
  for k in m..20 { push t d[k] }
}

-- The words printed for a pointer message's kind and a key's value.

fn what w std.scene.PointerAction -> str = match w {
  std.scene.PointerEnter => "enter"
  std.scene.PointerLeave => "leave"
  std.scene.PointerMove => "move"
  std.scene.PointerDown => "down"
  std.scene.PointerUp => "up"
  std.scene.PointerWheel => "wheel"
}

fn keyword v std.scene.KeyAction -> str = if v == std.scene.KeyDown then " down" else if v == std.scene.KeyUp then " up" else " repeat"
