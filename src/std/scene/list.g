-- std.scene.list: display lists (docs/scene.md 3.2, 3.6). A list is
-- draws alone, in order: each a node's record with no id, parent, order
-- or motion, and the placements after it when it is a glyph run, the
-- two padded to 16 bytes (cell/scene.h, "Display lists"). A program
-- writes one into bytes of its own and gives it to a canvas of a scene
-- (std.scene.trylist), which paints each draw as it paints a node of
-- that kind (std.scene.store.draw), or paints it itself, for the same
-- pixels (tests.scenelist).
--
--     std.scene.list.add bytes end draw placements     a draw onto the list's end: the new end
--     std.scene.list.draw g clip x y draws dim onto    the draws through std.paint, from x, y

-- A draw at the end of the list bytes[0..end]: where the list ends
-- now, or -1 and nothing written when bytes, or a list
-- (std.scene.LIST_MAX), has no room for it. placements are a glyph
-- run's, and alone: a draw says nothing (n.saidsize is zero).
fn add bytes view byte, end int, n Node, placements str -> int = {
  let size = (NODE_BYTES + placements.len + 15) / 16 * 16
  if end + size > bytes.len || end + size > LIST_MAX then return -1
  var m = n
  m.textsize = u32 placements.len
  store bytes end m
  for t in 0..placements.len { bytes[end + NODE_BYTES + t] = placements[t] }
  for t in NODE_BYTES + placements.len..size { bytes[end + t] = 0 }
  end + size
}

-- The draws of a list painted in order by the program that holds it,
-- each from x, y and inside clip k: a box as std.paint.box draws a
-- node's, a run of the bundled face as std.paint.glyphs.run does, cut
-- to its bounds. A part is drawn onto the target first whenever the
-- painter has no room for the next draw, so the caller draws the last
-- part, as after any draw. It stops at a draw that is no node's record
-- or does not end in the list. A scene does not paint by this: what
-- draws its frame draws a list's draws too (std.scene.store.draw), so
-- that a compositor holds one copy of what paints a box and a run.
fn draw g ref wgpu.Gpu, k paint.Clip, x f32, y f32, draws str, dim u32, onto wgpu.TextureView = {
  var row = store.ListRow { }
  var off = 0
  while off + NODE_BYTES <= draws.len {
    if let n = decode Node draws[off..off + NODE_BYTES] then {
      let run = off + NODE_BYTES
      let size = (NODE_BYTES + int n.textsize + 15) / 16 * 16
      if off + size > draws.len || n.saidsize != 0 then return
      if n.kind == Box then {
        if !paint.room 1 then paint.part g onto
        let bx, by, bw, bh = store.snapbox (x + n.x) (y + n.y) n.w n.h paint.batch.screen.scale
        paint.box k paint.Box { bx, by, bw, bh, n.radii, store.clampalpha n.bordercolor, n.border, n.blur } (store.clampalpha n.color) dim
      } else if n.kind == GlyphRun then {
        let count = int n.textsize / PLACEMENT
        if count == 0 then return
        if !paint.room count then paint.part g onto
        let placements = draws[run..run + count * PLACEMENT]
        let lx = x + n.x
        let ly = y + n.y
        let shiftx, shifty = store.listshift (ref row) off n.rowfirst (float x + float n.x) (float y + float n.y) placements paint.batch.screen.scale
        let gx, gy = store.glyphplace lx ly shiftx shifty paint.batch.screen.scale
        paint.glyphs.run g (paint.clipto k (f32 gx) (f32 gy) n.w n.h) gx gy n.em n.weight (store.clampalpha n.color) placements dim onto
      }
      off = off + size
    } else return
  }
}
