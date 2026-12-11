-- std.scene.list: display lists (docs/scene.md 3.2, 3.6). A list is
-- draws alone, in order: each a node's record with no id, parent, order
-- or motion, and the placements after it when it is a glyph run, the
-- two padded to 16 bytes (cell/scene.h, "Display lists"). A program
-- writes one into bytes of its own and gives it to a canvas of a scene
-- (std.scene.trylist), which paints each draw as it paints a node of
-- that kind (std.scene.store.draw), or paints it itself, for the same
-- pixels (tests.scene_list).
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

-- The stock ranges can be named directly by a run. Look up their names
-- without touching either mapping until a glyph is drawn.
fn stockface name arr 32 byte -> opt text.FontKind = {
  if samename name text.fontname then return Some text.Inter
  if samename name (text.cjk.name ()) then return Some text.Cjk
  if samename name (text.noto.name ()) then return Some text.ColorEmoji
  None
}

fn validglyph kind text.FontKind, id u32 -> bool = {
  if kind == text.Cjk then return id < 65535
  if kind == text.ColorEmoji then return id >= u32 text.noto.FIRST && id <= u32 text.noto.LAST
  id < u32 text.inter.GLYPHS
}

-- The batch fade applies to outline instances; the color pass takes its alpha directly.
fn glyphrun g ref wgpu.Gpu, fonts opt ref paint.emoji.Fonts, index int, name arr 32 byte, k paint.Clip, x float, y float, em f32, weight u32, color u64, dim u32, onto wgpu.TextureView, placements (fn -> str) = {
  var face = text.ColorEmoji
  if index < 0 then {
    face = try stockface name
    let absent = face == text.Cjk && !text.cjk.ready () || face == text.ColorEmoji && text.noto.FONT.len == 0
    if absent then {
      text.fontinit ()
      let positions = placements ()
      var missing = arr 12 byte
      for i in 0..positions.len / PLACEMENT {
        store missing 4 (load i32 positions (i * PLACEMENT + 4))
        store missing 8 (load i32 positions (i * PLACEMENT + 8))
        paint.glyphs.run g text.Inter k x y em (u32 text.variation.ONE) color missing dim onto
      }
      return
    }
  }
  if face == text.ColorEmoji then {
    paint.emoji.run g (if index >= 0 then fonts else None) index name k x y em (store.faded color paint.batch.fade) dim onto {
      placements ()
    }
  } else paint.glyphs.run g face k x y em weight color (placements ()) dim onto
}

-- The draws of a list painted in order by the program that holds it,
-- each from x, y and inside clip k: a box as std.paint.box draws a
-- node's, a run of the named outline face as std.paint.glyphs.run does, cut
-- to its bounds. A part is drawn onto the target first whenever the
-- painter has no room for the next draw, so the caller draws the last
-- part, as after any draw. It stops at a draw that is no node's record
-- or does not end in the list. A scene does not paint by this: what
-- draws its frame draws a list's draws too (std.scene.store.draw), so
-- that a compositor holds one copy of what paints a box and a run.
fn draw g ref wgpu.Gpu, clip paint.Clip, x f32, y f32, draws str, dim u32, onto wgpu.TextureView = {
  let scale = paint.batch.screen.scale
  let k = store.snapclip clip scale
  var row = store.ListRow { }
  var off = 0
  while off + NODE_BYTES <= draws.len {
    if let n = decode Node draws[off..off + NODE_BYTES] then {
      let run = off + NODE_BYTES
      let size = (NODE_BYTES + int n.textsize + 15) / 16 * 16
      if off + size > draws.len || n.saidsize != 0 then return
      let lx = float x + float n.x
      let ly = float y + float n.y
      if n.kind == Box then {
        if !paint.room 1 then paint.part g onto
        paint.box k (store.snapbox n lx ly scale scale) (store.clampalpha n.color) dim
      } else if n.kind == GlyphRun then {
        let count = int n.textsize / PLACEMENT
        if count == 0 then return
        if !paint.room count then paint.part g onto
        let placements = draws[run..run + count * PLACEMENT]
        let shiftx, shifty = store.listshift (ref row) off n.rowfirst lx ly placements scale
        let gx, gy = store.glyphplace lx ly shiftx shifty scale
        glyphrun g None (-1) n.resource (store.clipwide k gx gy n.w n.h) gx gy n.em n.weight (store.clampalpha n.color) dim onto {
          placements
        }
      }
      off = off + size
    } else return
  }
}
