-- tests.scene_backdrop: the backdrop paint (cell/scene.h,
-- SCENE_PAINT_BACKDROP; std.paint.backdrop), in this program's own
-- cell: records put into scene 0 of std.scene.store, placed into a
-- frame, drawn with std.paint onto a target of binary16, whose pixels
-- are read back as they are. What is under the glass is mostly an edge:
-- white up to pixel 64 and black after it, which a Gaussian turns into
-- its own integral, so that each pixel's red says how far the picture
-- is from the Gaussian asked for. One frame has the white on nothing:
-- glass is opaque, its picture what a display shows of the frame,
-- which is the frame over black. One before it is of scene 1 under a
-- CELL node that dims it. After a frame with no glass, one has white
-- under two panes and the next under three, of which the third makes
-- the painter's textures grow while the second's draw waits. The last
-- frame has a pane away from the target's corner over a white corner,
-- whose picture is the product of two integrals: it says where the
-- picture is, each way.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_backdrop.g.bin
-- run: scene_backdrop: a blur below zero, past 64 and no number, a second number of the source, the paint with a blur of the box's own, on a group, an outline and a glyph run, in a display list and with a state's source were refused
-- run: scene_backdrop: an edge under glass was the Gaussian's integral at every pixel: by 2 pixels within <n>, by 8 within <n>, by 20 within <n>, by 64 within <n>, and by 4 units at two pixels a unit within <n> hundred-thousandths
-- run: scene_backdrop: white under glass stayed white to <n> hundred-thousandths, at the target's edge too; a tint was over the blur, the box's corners and border cut it, and a second pane read the first; a pane that made the painter's two textures grow left the pane before it its picture
-- run: scene_backdrop: a white corner under a pane away from the target's corner was the Gaussian's integral each way at every pixel of the pane within <n> hundred-thousandths, and sharp beside it
-- run: scene_backdrop: under a group at a half the glass was at half over the frame as it was, and the group had no picture though two boxes in it overlap, as it has with glass of no blur; in a group at a half inside that one it was at a quarter and neither had a picture; in three rounded clips it had none either
-- run: scene_backdrop: of nine panes in a frame eight were glass and the ninth its color; a frame with no glass in view, or glass of no blur, had no blur textures; glass in a dimmed scene was dimmed once, its tint and what is under it; over a frame with nothing in it glass was opaque, the frame over black
global frame std.scene.store.Frame

const W int = 128
const H int = 64

-- The frame's pixels.
global px arr 65536 byte

const WHITE u64 = 0x3C003C003C003C00
const BLACK u64 = 0x3C00000000000000
const RED u64 = 0x3C00000000003C00
const BLUE u64 = 0x3C003C0000000000
const HALFRED u64 = 0x3800000000003C00
const HALF u64 = 0x3800000000000000

-- Pixel x, y's number c as the target has it: red, green, blue, alpha.
fn pixel x int, y int, c int -> float = {
  let v = load u64 px[0..65536] (y * 1024 + x * 8)
  std.scene.store.unhalf (if c == 0 then v & 0xFFFF else if c == 1 then v >> 16 & 0xFFFF else if c == 2 then v >> 32 & 0xFFFF else v >> 48)
}

fn near a float, b float -> bool = a > b - 0.004 && a < b + 0.004
fn put n std.scene.Node -> bool = std.scene.store.put 0 n "" 0 std.scene.NoReason == std.scene.NoReason
fn why n std.scene.Node -> std.scene.RefusalReason = std.scene.store.put 0 n "" 0 std.scene.NoReason

-- A node of scene 1, which a CELL node of scene 0 shows.
fn within n std.scene.Node -> bool = std.scene.store.put 1 n "" 0 std.scene.NoReason == std.scene.NoReason

-- The f32 whose binary32 bits are v: a NaN, which no literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scene_backdrop: FAILED: no f32 of bits\n"

-- The error function, to 1.5e-7, and how much of a Gaussian of
-- deviation 1 is below z.
fn erf x float -> float = {
  let a = if x < 0 then 0 - x else x
  let t = 1 / (1 + 0.3275911 * a)
  let y = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * std.math.exp (0 - a * a)
  if x < 0 then 0 - y else y
}

fn below z float -> float = 0.5 * (1 + erf (z / 1.4142135624))

-- The test ends, saying what and a number of it.
fn fail what str, n int = {
  print "scene_backdrop: FAILED: " what " " n "\n"
  panic "scene_backdrop: FAILED\n"
}

-- A box of a color, and a pane of glass: a box of the backdrop paint
-- with that blur and tint, after its siblings that are no glass, which
-- are what it is over.
fn fill id u32, x f32, y f32, w f32, h f32, color u64 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Box, x = x, y = y, w = w, h = h, color = color }

fn glass id u32, x f32, y f32, w f32, h f32, blur f32, tint u64 -> std.scene.Node = {
  var n = fill id x y w h tint
  n.paint = std.scene.BackdropPaint
  n.source[0] = blur
  n.order = 1
  n
}

-- The scenes emptied: every node the test puts, and scene 1 shown by
-- none of scene 0.
fn wipe = {
  use std.scene.store
  for id in 1..IDS { let _ = store.delete 0 (u32 (IDS - id)) }
  store.mounts[1] = store.Mount { }
  for id in 1..3 { let _ = store.delete 1 (u32 id) }
}

const IDS int = 120

-- How far the red of rows 8, 32 and 56 is, from pixel x0 to x1, from
-- an edge at pixel 64 seen through a Gaussian of dev pixels, at most,
-- in hundred-thousandths.
fn off dev float, x0 int, x1 int -> int = {
  var worst = float 0
  for row in 0..3 {
    for x in x0..x1 {
      var d = pixel x (8 + 24 * row) 0 - below ((64 - (float x + 0.5)) / dev)
      if d < 0 then d = 0 - d
      if d > worst then worst = d
    }
  }
  int (worst * 100000)
}

-- What the store refuses of a backdrop paint, and that it takes the
-- pane the frames below draw.
fn refusals = {
  use std.scene std.scene.store
  var n = glass 1 0 0 64 32 8 0
  assert why n == scene.NoReason
  n.source[0] = -1
  assert why n == scene.BadSource
  n.source[0] = 64.5
  assert why n == scene.BadSource
  n.source[0] = bits 0x7FC00000
  assert why n != scene.NoReason
  n.source[0] = 64
  assert why n == scene.NoReason
  n.source[1] = 1
  assert why n == scene.BadKind
  n.source[1] = 0
  n.blur = 2
  assert why n == scene.BadKind
  n.blur = 0
  n.kind = scene.Group
  assert why n == scene.BadKind
  n.kind = scene.Outline
  assert why n != scene.NoReason
  n.kind = scene.GlyphRun
  assert why n != scene.NoReason
  n.kind = scene.Box
  assert why n == scene.NoReason
  assert store.state 0 { id = 1, state = scene.STATE_HOVER, fields = scene.STATE_COLOR, color = RED } == scene.NoReason
  var sourced = scene.State { id = 1, state = scene.STATE_PRESS, fields = scene.STATE_SOURCE }
  sourced.source[0] = 4
  assert store.state 0 sourced == scene.BadSource
  assert put { id = 2, kind = scene.Canvas, w = 64, h = 32 }
  var draws = arr 256 byte
  var end = scene.list.add draws[0..256] 0 (fill 0 0 0 8 8 RED) ""
  assert end > 0 && store.list 0 2 draws[0..256] 0 end == scene.NoReason
  end = scene.list.add draws[0..256] 0 (glass 0 0 0 8 8 4 0) ""
  assert end > 0 && store.list 0 2 draws[0..256] 0 end == scene.BadKind
  wipe ()
  print "scene_backdrop: a blur below zero, past 64 and no number, a second number of the source, the paint with a blur of the box's own, on a group, an outline and a glyph run, in a display list and with a state's source were refused\n"
}

-- The frames, one after another.
const STEPS int = 27

-- The scale each is drawn at.
fn scale step int -> f32 = if step == 4 then 2 else 1

-- The edge the glass is over: black, and white up to pixel 64, at
-- scale pixels a unit.
fn edge scale f32 = {
  assert put (fill 1 0 0 (f32 W / scale) (f32 H / scale) BLACK)
  assert put (fill 5 0 0 (64 / scale) (f32 H / scale) WHITE)
}

-- How far from the Gaussian asked for a pixel under glass may be, in
-- hundred-thousandths: the worst of an edge was 442 and of a corner,
-- which has the error of each way, 624. And what two blurs by 8 pixels
-- are one of, the root of the sum of their squares, which a pane over
-- a pane must be within TOLD of and one pane must not: one is 7,000
-- off it.
const WITHIN int = 1000

const TWICE float = 11.3137085
const TOLD int = 1500

-- Equal parts encoded half-luminance white and red after dimming.
const DIMMED float = 0.554

-- The edge, and over it a group at a half that holds a pane of glass
-- of that blur over its upper half and two red boxes that overlap
-- under it. With deep the pane is in a group at a half of its own in
-- that group, after the boxes.
fn grouped blur f32, deep bool = {
  edge 1
  assert put { id = 10, kind = std.scene.Group, order = 1, flags = std.scene.NODE_OPACITY, color = HALF }
  if deep then assert put { id = 11, parent = 10, kind = std.scene.Group, flags = std.scene.NODE_OPACITY, color = HALF }
  var n = glass 2 0 0 (f32 W) 32 blur 0
  n.parent = if deep then 11 else 10
  assert put n
  for i in 0..2 {
    var b = fill (u32 (3 + i)) (f32 (80 + 8 * i)) 40 16 16 RED
    b.parent = 10
    assert put b
  }
}

-- What the worst pixel of each edge was off by, of the white under
-- panes and of the corner.
global offs arr 5 int

global uniform int
global cornered int

-- The painter's two textures' sides after the frame of two panes.
global heldw int

global heldh int

-- The pane of the last frame, away from the target's corner and from
-- the picture's texels, which are 4 pixels a side: pixels PX to
-- PX + PW, PY to PY + PH, over the corner of the white at 64, 32.
const PX int = 58

const PY int = 11
const PW int = 50
const PH int = 30

-- The scene before frame step is drawn.
-- From a blurred frame to a blend alone. Against white, half
-- and black, use black, just outside the SDR range, and white.
-- Soft Light over linear red -1024 exceeds binary16. A following
-- Multiply by black must still get a finite backdrop.
fn before step int = {
  use std.scene
  wipe ()
  if step < 4 then {
    edge 1
    assert put (glass 2 0 0 (f32 W) (f32 H) (match step {
      0 => 2
      1 => 8
      2 => 20
      _ => 64
    }) 0)
  } else match step {
    4 => {
      edge 2
      assert put (glass 2 0 0 64 32 4 0)
    }
    5 | 21 | 22 => {
      assert put (fill 1 0 0 (f32 W) (f32 H) WHITE)
      assert put (glass 2 0 0 96 48 8 0)
      assert put (glass 3 100 4 28 24 2 0)
      if step != 21 then assert put (glass 4 100 36 28 28 40 0)
    }
    20 => assert put (fill 1 0 0 (f32 W) (f32 H) WHITE)
    26 => {
      assert put (fill 1 0 0 8 8 0x3C0000000000E400)
      assert put { id = 2, kind = scene.Group, order = 1, blend = scene.SoftLight }
      assert put { id = 3, parent = 2, kind = scene.Box, w = 8, h = 8, color = BLACK }
      assert put { id = 4, kind = scene.Group, order = 2, blend = scene.Multiply }
      assert put { id = 5, parent = 4, kind = scene.Box, w = 4, h = 8, color = BLACK }
    }
    24 | 25 => {
      assert put (fill 1 0 0 8 8 0x3C00000038003C00)
      assert put { id = 2, kind = scene.Group, order = 1, blend = (if step == 24 then scene.ColorBurn else scene.ColorDodge) }
      var n = fill 3 0 0 8 8 (if step == 24 then 0x3C003C0094000000 else 0x3C003C003C010000)
      n.parent = 2
      assert put n
    }
    23 => {
      assert put (fill 1 0 0 (f32 W) (f32 H) BLACK)
      assert put (fill 5 0 0 64 32 WHITE)
      assert put (glass 2 (f32 PX) (f32 PY) (f32 PW) (f32 PH) 8 0)
    }
    6 => {
      edge 1
      assert put (glass 2 0 0 (f32 W) (f32 H) 2 HALFRED)
    }
    7 => {
      assert put (fill 1 0 0 (f32 W) (f32 H) WHITE)
      var n = glass 2 32 16 64 32 4 RED
      n.radii = scene.round 16
      n.border = 2
      n.bordercolor = BLUE
      assert put n
    }
    8 => {
      edge 1
      assert put (glass 2 0 0 (f32 W) (f32 H) 8 0)
      assert put (glass 3 0 0 (f32 W) (f32 H) 8 0)
    }
    9 => grouped 8 false
    10 => {
      edge 1
      for i in 0..3 {
        var g = scene.Node { id = u32 (10 + i), kind = scene.Group, order = 1, w = f32 W, h = f32 H, radii = scene.round 4 }
        if i > 0 then g.parent = u32 (9 + i)
        assert put g
      }
      var n = glass 2 0 0 (f32 W) (f32 H) 8 0
      n.parent = 12
      assert put n
    }
    11 => {
      assert put (fill 1 0 0 (f32 W) (f32 H) BLACK)
      for i in 0..64 { assert put (fill (u32 (20 + i)) (f32 (2 * i)) 0 1 (f32 H) WHITE) }
      for i in 0..9 { assert put (glass (u32 (90 + i)) (f32 (4 + 13 * i)) 8 12 48 4 0) }
    }
    12 => {
      edge 1
      assert put (glass 2 200 0 64 32 8 0)
    }
    13 => {
      edge 1
      assert put (glass 2 0 0 (f32 W) (f32 H) 0 HALFRED)
    }
    14 => {
      edge 1
      assert put (glass 2 0 0 (f32 W) (f32 H) 8 0)
    }
    15 => edge 1
    16 => grouped 0 false
    18 => grouped 8 true
    17 => {
      assert put { id = 1, kind = scene.Cell, w = f32 W, h = f32 H, cell = 12, flags = scene.NODE_DIM }
      scene.store.mounts[1] = scene.store.Mount { 0, 1 }
      assert within (fill 1 0 0 (f32 W) (f32 H) WHITE)
      assert within (glass 2 0 0 64 (f32 H) 8 HALFRED)
    }
    _ => {
      assert put (fill 5 0 0 64 (f32 H) WHITE)
      assert put (glass 2 0 0 (f32 W) 32 8 0)
    }
  }
}

-- What frame step must be.
fn after step int = {
  use std.paint
  let made = paint.scratch.w != 0
  if step < 4 then {
    if !made then panic "scene_backdrop: FAILED: a frame with glass was drawn onto no blur textures\n"
    offs[step] = off (match step {
      0 => 2.0
      1 => 8.0
      2 => 20.0
      _ => 64.0
    }) 0 W
    if offs[step] > WITHIN then fail "an edge under glass is not the Gaussian's integral: hundred-thousandths off" offs[step]
    if step == 1 && off TWICE 0 W <= TOLD then fail "a blur by 8 is not told from one by 8 twice: hundred-thousandths apart" (off TWICE 0 W)
    for x in 0..W {
      if !near (pixel x 32 1) (pixel x 32 0) || !near (pixel x 32 2) (pixel x 32 0) || !near (pixel x 32 3) 1 then panic "scene_backdrop: FAILED: white and black under glass are not a grey that is opaque\n"
    }
  } else match step {
    4 => {
      offs[4] = off 8 0 W
      if offs[4] > WITHIN then fail "an edge under glass at two pixels a unit is not the Gaussian's integral: hundred-thousandths off" offs[4]
    }
    5 | 21 | 22 => {
      var worst = float 0
      for y in 0..H {
        for x in 0..W {
          var d = pixel x y 3 - 1
          if d < 0 then d = 0 - d
          if d > worst then worst = d
          if !near (pixel x y 0) 1 then panic "scene_backdrop: FAILED: white under glass is not white\n"
        }
      }
      if int (worst * 100000) > uniform then uniform = int (worst * 100000)
      if step == 21 then {
        heldw = paint.scratch.w
        heldh = paint.scratch.h
      }
      if step == 22 && paint.scratch.w <= heldw && paint.scratch.h <= heldh then fail "the third pane's picture fits the painter's textures as two panes left them, so that the frame says nothing of a pane's draw that waits while they grow: their width" heldw
    }
    26 => {
      assert load u64 px (1024 + 8) == BLACK
      assert load u64 px (1024 + 6 * 8) == 0x3C00000000007BFF
    }
    24 | 25 => {
      assert paint.scratch.w == 0
      assert near (pixel 1 1 0) 1 && near (pixel 1 1 2) 0
      assert near (pixel 1 1 1) (if step == 24 then 0 else 1)
    }
    23 => {
      var worst = float 0
      for y in PY..PY + PH {
        for x in PX..PX + PW {
          var d = pixel x y 0 - below ((64 - (float x + 0.5)) / 8) * below ((32 - (float y + 0.5)) / 8)
          if d < 0 then d = 0 - d
          if d > worst then worst = d
        }
      }
      cornered = int (worst * 100000)
      if cornered > WITHIN then fail "a white corner under a pane away from the target's corner is not the Gaussian's integral each way: hundred-thousandths off" cornered
      if !near (pixel (PX - 1) 20 0) 1 || !near (pixel 63 (PY - 1) 0) 1 || !near (pixel 64 (PY - 1) 0) 0 || !near (pixel 63 (PY + PH) 0) 0 || !near (pixel 20 5 0) 1 || !near (pixel 100 50 0) 0 then panic "scene_backdrop: FAILED: beside a pane away from the target's corner the frame is not the sharp corner\n"
    }
    6 => {
      if !near (pixel 10 32 0) 1 || !near (pixel 10 32 1) 0.5 || !near (pixel 10 32 3) 1 then panic "scene_backdrop: FAILED: a tint of half red over white is not white less half its green\n"
      if !near (pixel 118 32 0) 0.5 || !near (pixel 118 32 1) 0 || !near (pixel 118 32 3) 1 then panic "scene_backdrop: FAILED: a tint of half red over black is not half red\n"
    }
    7 => {
      if !near (pixel 64 32 1) 0 || !near (pixel 64 32 0) 1 then panic "scene_backdrop: FAILED: a red tint in a pane's middle is not red\n"
      if !near (pixel 33 17 1) 1 || !near (pixel 94 46 1) 1 then panic "scene_backdrop: FAILED: a pane's round corner did not cut it\n"
      if !near (pixel 64 16 2) 1 || !near (pixel 64 16 0) 0 then panic "scene_backdrop: FAILED: a pane's border is not over its glass\n"
    }
    8 => {
      let o = off TWICE 0 W
      if o > TOLD then fail "a pane over a pane is not the edge blurred twice: hundred-thousandths off" o
    }
    9 | 18 => {
      if frame.scopen != 0 then fail "a group at an opacity with glass in it has a picture: frame" step
      let part = if step == 9 then 0.5 else 0.25
      for x in 40..88 {
        let sharp = if x < 64 then 1.0 else 0.0
        let want = part * below ((64 - (float x + 0.5)) / 8) + (1 - part) * sharp
        if !near (pixel x 16 0) want then fail "glass under a group at a half, or two, is not that much of it over the frame, at pixel" x
      }
      if !near (pixel 92 48 0) 0.75 || !near (pixel 100 48 0) 0.5 || !near (pixel 92 48 1) 0 then panic "scene_backdrop: FAILED: two boxes that overlap beside glass under a group at a half are not each at a half\n"
    }
    10 => {
      for q in 0..frame.scopen {
        if frame.scopes[q].used then panic "scene_backdrop: FAILED: a group in three rounded clips with glass in it has a picture\n"
      }
      if off 8 16 112 > WITHIN then panic "scene_backdrop: FAILED: glass in three rounded clips is not the edge blurred\n"
    }
    11 => {
      for i in 0..9 {
        for x in 0..12 {
          let a = pixel (4 + 13 * i + x) 32 0
          let glazed = a > 0.4 && a < 0.6
          let sharp = near a (if (4 + 13 * i + x) % 2 == 0 then 1.0 else 0.0)
          if i < 8 && !glazed || i == 8 && !sharp then fail "of nine panes the first eight are not glass and the ninth its color: pane" i
        }
      }
    }
    12 | 13 | 15 | 20 => {
      if paint.scratch.w != 0 then fail "a frame with no glass that reads kept a texture for it: frame" step
      if step == 13 && (!near (pixel 10 32 1) 0.5 || !near (pixel 118 32 0) 0.5 || !near (pixel 66 32 0) 0.5 || !near (pixel 62 32 1) 0.5) then panic "scene_backdrop: FAILED: glass of no blur is not a box of its color\n"
    }
    14 => {
      if !made then panic "scene_backdrop: FAILED: glass in view again was drawn onto no texture\n"
    }
    16 => {
      if !near (pixel 92 48 0) 0.5 || !near (pixel 100 48 0) 0.5 then panic "scene_backdrop: FAILED: two boxes that overlap in a group at a half with glass of no blur are not one thing at a half: the group has no picture, so that it has none says nothing of glass\n"
    }
    17 => {
      if !near (pixel 100 32 0) 0.73536 || !near (pixel 100 32 1) 0.73536 then panic "scene_backdrop: FAILED: white in a dimmed scene is not grey at a half\n"
      for c in 0..3 {
        if !near (pixel 10 32 c) DIMMED then fail "glass in a dimmed scene is not its dimmed tint over what was dimmed under it: thousandths" (int (pixel 10 32 c * 1000))
      }
      if !near (pixel 10 32 3) 1 then panic "scene_backdrop: FAILED: glass in a dimmed scene is not opaque\n"
    }
    _ => {
      for x in 0..W {
        if !near (pixel x 16 3) 1 then fail "glass over a frame with nothing in it is not opaque, at pixel" x
        var d = pixel x 16 0 - below ((64 - (float x + 0.5)) / 8)
        if d < 0 then d = 0 - d
        if int (d * 100000) > WITHIN then fail "white on nothing under glass is not the Gaussian's integral over black, at pixel" x
      }
      if !near (pixel 100 48 3) 0 || !near (pixel 10 48 3) 1 then panic "scene_backdrop: FAILED: beside the glass the frame is not the white box on nothing\n"
    }
  }
}

-- A frame of scene 0 at that scale, read back.
fn shows g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, id int, scale f32 = {
  use std.scene.store std.paint
  store.open frame id scale 1 1
  store.advance 0 0
  store.place frame 0 paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 } 0
  frame.drawn = frame.rows.len
  store.draw g fonts frame paint.Screen { f32 W, f32 H, scale } target.view
  paint.part g target.view
  if !paint.sdr.capture g target px[0..65536] then panic "scene_backdrop: FAILED: the frame was not read back\n"
}

-- The frames the test shows: main draws each from one place, since
-- what draws a frame is compiled into every place that calls it.
fn main startup cap Mailbox = {
  use std.wgpu
  wgpu.run startup { g =>
    use std.scene.store std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    store.make 1
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    refusals ()
    for step in 0..STEPS {
      before step
      shows g fonts target (step + 1) (scale step)
      after step
    }
    print "scene_backdrop: an edge under glass was the Gaussian's integral at every pixel: by 2 pixels within " offs[0] ", by 8 within " offs[1] ", by 20 within " offs[2] ", by 64 within " offs[3] ", and by 4 units at two pixels a unit within " offs[4] " hundred-thousandths\n"
    print "scene_backdrop: white under glass stayed white to " uniform " hundred-thousandths, at the target's edge too; a tint was over the blur, the box's corners and border cut it, and a second pane read the first; a pane that made the painter's two textures grow left the pane before it its picture\n"
    print "scene_backdrop: a white corner under a pane away from the target's corner was the Gaussian's integral each way at every pixel of the pane within " cornered " hundred-thousandths, and sharp beside it\n"
    print "scene_backdrop: under a group at a half the glass was at half over the frame as it was, and the group had no picture though two boxes in it overlap, as it has with glass of no blur; in a group at a half inside that one it was at a quarter and neither had a picture; in three rounded clips it had none either\n"
    print "scene_backdrop: of nine panes in a frame eight were glass and the ninth its color; a frame with no glass in view, or glass of no blur, had no blur textures; glass in a dimmed scene was dimmed once, its tint and what is under it; over a frame with nothing in it glass was opaque, the frame over black\n"
  }
}
