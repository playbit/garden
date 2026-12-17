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

-- Perceptual Display P3 channel for estimating ink brightness only.
-- x^(1/2.4) = sqrt(x) / cbrt(sqrt(sqrt(x))). Above the linear toe
-- the fourth root is in [0.236, 1], so five Newton steps suffice.
fn encoded bits u64 -> float = {
  let x = store.unhalf (bits & 0xFFFF)
  if x <= 0 then return 0
  if x >= 1 then return 1
  if x <= 0.0031308 then return 12.92 * x
  let root = math.sqrt x
  let fourth = math.sqrt root
  var c = float 1
  for _ in 0..5 { c = (2 * c + fourth / (c * c)) / 3 }
  1.055 * root / c - 0.055
}

-- Playbit Engine 0d4cf03c. Thicken dark stems in small type as it
-- is painted. Leave advances, placements and the declared weight alone.
-- Alpha (including a group fade) must not change the glyph's shape.
fn inkweight face text.FontKind, weight u32, pixels f32, color u64 -> u32 = {
  use text.variation text.cjk
  if pixels >= 52 || color & 0xFFFFFFFFFFFF == 0x3C003C003C00 then return weight
  let light = 0.2290 * encoded color + 0.6917 * encoded (color >> 16) + 0.0793 * encoded (color >> 32)
  let strength = (1 - light) * (if pixels <= 26 then float 1 else 2 - float pixels / 26)
  let bytes = if face == text.Cjk then cjk.bytes () else text.inter.FONT
  let axis = if face == text.Cjk then cjk.family.axis else variation.interaxis
  let base = variation.designweight bytes axis (int weight - variation.ONE)
  let dark = float base * 0.8167 + 208.50
  let result = math.nearest (float base + (dark - float base) * strength)
  if result <= base then return weight
  let limited = if result > axis.maximum then axis.maximum else result
  u32 (variation.normalized bytes axis limited + variation.ONE)
}

-- Use the display scale even when drawing an inspector picture or
-- an opacity group. Changing targets must not change the outlines.
-- The batch fade applies to outline instances; the color pass takes its alpha directly.
fn glyphrun g ref wgpu.Gpu, fonts opt ref paint.emoji.Fonts, index int, name arr 32 byte, k paint.Clip, x float, y float, em f32, scale f32, weight u32, color u64, dim u32, onto wgpu.TextureView, placements (fn -> str) = {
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
  } else {
    let drawn = inkweight face weight (em * scale) color
    paint.glyphs.run g face k x y em drawn color (placements ()) dim onto
  }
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
        glyphrun g None (-1) n.resource (store.clipwide k gx gy n.w n.h) gx gy n.em scale n.weight (store.clampalpha n.color) dim onto {
          placements
        }
      }
      off = off + size
    } else return
  }
}
