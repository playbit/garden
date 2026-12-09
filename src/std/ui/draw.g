-- std.ui.draw: what the block of a canvas draws (std.ui.canvas): the
-- draws of its display list, in the order of the calls, each from the
-- canvas's top left corner in units, y down, which may be between
-- units. A draw is no element: it has no key, no layout and no state,
-- and takes no input.
--
--     std.ui.draw.box x y w h radius color     a filled box with round corners
--     std.ui.draw.node n std.scene.Node        any draw a list takes: a box with a border or
--                                              a shadow (cell/scene.h, "Display lists")
--     std.ui.draw.text x y s ink -> int        a line of text from its top left corner, as
--                                              std.ui.text draws one: its width in units

-- A draw onto the end of the list of the canvas whose block this is.
-- One a list has no room for is not drawn, and the log says so
-- (std.ui.canvas).
fn put n scene.Node, placements str = {
  if drawat < 0 then panic "ui: FAILED: std.ui.draw outside the block of a canvas\n"
  let d = ref drawns[drawat]
  let end = scene.list.add drawbytes[d.off..d.off + scene.LIST_MAX] d.len n placements
  if end < 0 then drawlost = true else d.len = end
}

fn node n scene.Node = put n ""
fn box x f32, y f32, w f32, h f32, radius f32, color u64 = put scene.Node { kind = scene.Box, x = x, y = y, w = w, h = h, radii = scene.round radius, color = color } ""

-- How many glyphs a run of a canvas's text has at most: their
-- placements are a draw's payload (cell/scene.h, SCENE_TEXT_MAX).
const RUN int = 20

-- The line s in ink from x, y, its line's top left corner, in the
-- kit's face, size and line height: its width in units. Text of the
-- bundled face alone: a list takes no run of a colour font.
fn text x f32, y f32, s str, ink u64 -> int = {
  var r = std.text.shape s (latin.medium ())
  var start = 0
  while start < r.glyphs.len {
    let end = min r.glyphs.len (start + RUN)
    latin.placed = 0
    let l, t, w, h = latin.bounded (ref r) 0 start end latin.LINE
    put scene.Node { kind = scene.GlyphRun, x = x + f32 l, y = y + f32 t, w = f32 w, h = f32 h, em = latin.EM, weight = u32 (r.coord + std.text.variation.ONE), color = ink, resource = std.text.fontname } latin.placements[0..latin.placed]
    latin.placed = 0
    start = end
  }
  latin.across r.advance
}
