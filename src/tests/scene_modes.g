-- tests.scene_modes: one scene, for the three ways a scene runs
-- (docs/scene.md 3.1): its records, which tests.scene_modes.central
-- sends to the compositor, tests.scene_modes.worker to a display owner in
-- a cell it spawned, and tests.scene_modes.in_program puts into the store
-- by a call. python3 tests/scene-modes.py boots each and says whether
-- the Display's frame is the same in all three.

const INK u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00
const GROUND u64 = 0x3C00362F362F362F
const RULE u64 = 0x3C0039C939C939C9
const BLUE u64 = 0x3C003B3334CD2800
const RED u64 = 0x3C00280030003A00
const HALFBLUE u64 = 0x38003B3334CD2800

-- The scene, a record at a time to body: a ground, boxes between pixels
-- with one radius and with four, borders opaque and half so, a group
-- that clips and is scrolled, with a card and a disc in it, two runs of
-- Inter, a half-opaque pill over the larger, and rules thinner than a
-- pixel.
fn records body (fn std.scene.Node, str) = {
  use std.scene
  std.text.fontinit ()
  body scene.Node { id = 1, kind = scene.Box, w = 1280, h = 800, color = GROUND } ""
  body scene.Node { id = 2, kind = scene.Box, order = 1, x = 40.5, y = 30.25, w = 200, h = 120, radii = scene.round 24, color = BLUE, border = 3, bordercolor = INK } ""
  var four = scene.Node { id = 3, kind = scene.Box, order = 2, x = 280, y = 30, w = 160.5, h = 120.5, color = RED, border = 8, bordercolor = HALFBLUE }
  four.radii[1] = 12
  four.radii[2] = 48
  four.radii[3] = 6
  body four ""
  body scene.Node { id = 4, kind = scene.Group, order = 3, x = 480, y = 30, w = 300, h = 120, flags = scene.NODE_SCROLL, contentw = 300, contenth = 400, scrolly = -37.5 } ""
  body scene.Node { id = 5, kind = scene.Box, parent = 4, x = 10, w = 280, h = 400, radii = scene.round 16, color = WHITE, border = 1, bordercolor = RULE } ""
  body scene.Node { id = 6, kind = scene.Box, parent = 4, order = 1, x = 30, y = 60, w = 100, h = 100, radii = scene.round 50, color = BLUE } ""
  run 7 4 40 200 48 700 "Garden" { n t => body n t }
  run 8 5 40.5 300.25 13.5 400 "three ways to run" { n t => body n t }
  body scene.Node { id = 9, kind = scene.Box, order = 6, x = 100, y = 205, w = 200, h = 40, radii = scene.round 20, color = HALFBLUE } ""
  for i in 0..8 {
    body scene.Node { id = u32 (10 + i), kind = scene.Box, order = u32 (7 + i), x = 840 + f32 i * 10.3, y = 30, w = 0.25 + f32 i * 0.25, h = 120, color = INK } ""
  }
}

-- A run of Inter as node id: said, 21 bytes at most, a glyph every 0.6 em from x, its
-- baseline an em under y, at em units to the em and weight.
fn run id u32, order u32, x f32, y f32, em f32, weight int, said str, body (fn std.scene.Node, str) = {
  use std.text std.scene
  var placed = buffer 256 byte
  for i in 0..said.len {
    let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 said[i])
    let one = encode scene.Placement { u32 glyph, i32 (float i * float em * 0.6 * 64), i32 (float em * 64) }
    for b in one { push placed b }
  }
  body scene.Node { id = id, kind = scene.GlyphRun, order = order, x = x, y = y, w = f32 said.len * em * 0.6, h = em * 1.5, color = INK, em = em, weight = u32 (text.variation.coord weight + text.variation.ONE), resource = text.fontname, textsize = u32 placed.len } placed
}

-- The frame's size, a pixel a unit.
const W int = 1280

const H int = 800

-- What Bedrock hashes of a frame of the Display (bedrock/display.c, dump): its
-- rows as a PNG's scanlines, a zero and then red, green and blue a
-- pixel, from XRGB8888, whose bytes in memory are B, G, R, X.
global scanlines arr 3072800 byte

-- The line a way of running the scene says its frame by: the SHA-256 Bedrock
-- would print for a Display that held px, W by H of XRGB8888.
fn say who str, px view byte = {
  var o = 0
  for y in 0..H {
    scanlines[o] = 0
    o = o + 1
    for x in 0..W {
      let i = (y * W + x) * 4
      scanlines[o] = px[i + 2]
      scanlines[o + 1] = px[i + 1]
      scanlines[o + 2] = px[i]
      o = o + 3
    }
  }
  let h = sha256 scanlines[0..o]
  var hex = buffer 64 byte
  let digits = "0123456789abcdef"
  for b in h {
    push hex digits[int (b >> 4)]
    push hex digits[int (b & 15)]
  }
  print "scene_modes: " who ": frame sha256 " hex[0..64] "\n"
}
