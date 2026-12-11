-- std.ui.draw: what the block of a canvas draws (std.ui.canvas): the
-- draws of its display list, in the order of the calls, each from the
-- canvas's top left corner in units, y down, which may be between
-- units. A draw is no element: it has no key, no layout and no state,
-- and takes no input.
--
--     std.ui.draw.box x y w h radius color     a filled box with round corners
--     std.ui.draw.text x y s ink -> int        a line of text from its top left corner, as
--                                              std.ui.text draws one: its width in units
--
-- Every draw is one the scene takes: the kit makes the records, and
-- holds a program's numbers to what a node may carry.

-- Whether draw n has a place and a colour a node may carry: a place
-- that is a number within std.scene.UNIT_MAX, and a red, a green and
-- a blue that are numbers (cell/scene.h, SCENE_REASON_NUMBER,
-- SCENE_REASON_COLOR).
fn sound n scene.Node -> bool = {
  let c = n.color
  n.x >= -scene.UNIT_MAX && n.x <= scene.UNIT_MAX && n.y >= -scene.UNIT_MAX && n.y <= scene.UNIT_MAX && c & 0x7C00 != 0x7C00 && c >> 16 & 0x7C00 != 0x7C00 && c >> 32 & 0x7C00 != 0x7C00
}

-- A draw onto the end of the list of the canvas whose block this is.
-- One a list has no room for is not drawn, and the log says so
-- (std.ui.canvas); one that is not sound is not drawn.
fn put n scene.Node, placements str = {
  if drawat < 0 then panic "ui: FAILED: std.ui.draw outside the block of a canvas\n"
  if !sound n then return
  let d = ref drawns[drawat]
  let end = scene.list.add drawbytes[d.off..d.off + scene.LIST_MAX] d.len n placements
  if end < 0 then drawlost = true else d.len = end
}

-- A box of w by h with its corners radius round, in color. A width, a
-- height or a radius below nothing is none, as an element's is; a box
-- with a size that is no number, or past what a node may carry
-- (std.scene.UNIT_MAX), is not drawn.
fn box x f32, y f32, w f32, h f32, radius f32, color u64 = {
  let wide = if w < 0 then 0 else w
  let high = if h < 0 then 0 else h
  let round = if radius < 0 then 0 else radius
  if !(wide <= scene.UNIT_MAX && high <= scene.UNIT_MAX && round <= scene.UNIT_MAX) then return
  put { kind = scene.Box, x = x, y = y, w = wide, h = high, radii = scene.round round, color = color } ""
}

-- How many glyphs a run of a canvas's text has at most: their
-- placements are a draw's payload (cell/scene.h, SCENE_TEXT_MAX).
const RUN int = 20

-- The line s in ink from x, y, its line's top left corner, in the
-- kit's face, size and line height: its width in units. Text of the
-- bundled face alone: a list takes no run of a colour font.
fn text x f32, y f32, s str, ink u64 -> int = {
  var r = std.text.shape s (latin.medium ())
  var start = 0
  let first = if drawat < 0 then u32 0 else u32 (drawns[drawat].len + 1)
  while start < r.glyphs.len {
    let end = min r.glyphs.len (start + RUN)
    latin.placed = 0
    let l, t, w, h = latin.bounded (ref r) 0 start end latin.LINE
    put { kind = scene.GlyphRun, rowfirst = first, x = x + f32 l, y = y + f32 t, w = f32 w, h = f32 h, em = latin.EM, weight = u32 (r.coord + std.text.variation.ONE), color = ink, resource = std.text.fontname } latin.placements[0..latin.placed]
    latin.placed = 0
    start = end
  }
  latin.across r.advance
}
