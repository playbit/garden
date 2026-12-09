-- std.paint.glyphs: runs of the bundled face, Inter, as outlines. Keep
-- two normalized instances per glyph, independent of point size, shared
-- by everything the cell draws.
type Entry = rec
  ready bool,
  coord int,
  quad int,
  bounds outline.Bounds,
  texture Texture

type Glyph = rec entries arr 2 Entry, oldest int

global glyphs arr text.inter.GLYPHS Glyph

-- quad is the index of the last quad emitted with this group. Across
-- batch boundaries the index can be reused, so check the group there.
fn prepare g ref wgpu.Gpu, id int, coord int, target wgpu.TextureView -> int = {
  let glyph = ref glyphs[id]
  for i in 0..2 { if glyph.entries[i].ready && glyph.entries[i].coord == coord then return i }
  let i = glyph.oldest
  glyph.oldest = 1 - i
  let e = ref glyph.entries[i]
  if e.texture.group.id != 0 then {
    if e.quad < batch.count && batch.groups[e.quad].id == e.texture.group.id then part g target
    release g e.texture
  }
  e = Entry { ready = true, coord = coord }
  var path = try text.truetype.path text.inter.FONT text.face id coord
  if path.curves.len != 0 then {
    var words = arr outline.MAX_ROWS_BYTES byte
    let p = try outline.prepare path words 0
    let rows = (p.end + outline.WIDTH - 1) / outline.WIDTH
    e.bounds = p.bounds
    e.texture = picture g (u32 outline.WIDTH) (u32 rows) wgpu.FORMAT_RGBA8UNORM words[0..rows * outline.WIDTH * 4]
  }
  i
}

-- A run of Inter in color: each of placements, std.scene's twelve bytes a
-- glyph, at its baseline origin in 26.6 units from x, y, at em units to
-- the em and weight, the normalized weight plus 16384. A glyph's first
-- use at a weight makes its outline's texture, and a third weight of a
-- glyph gives up the older of its two.
fn run g ref wgpu.Gpu, k Clip, x f32, y f32, em f32, weight u32, color u64, placements str, dim u32, target wgpu.TextureView = {
  let scale = em / f32 text.face.units
  let coord = int weight - text.variation.ONE
  for i in 0..placements.len / PLACEMENT {
    let s = i * PLACEMENT
    let id = int (load u32 placements s)
    let px = load i32 placements (s + 4)
    let py = load i32 placements (s + 8)
    let slot = prepare g id coord target
    let e = ref glyphs[id].entries[slot]
    let b = e.bounds
    if b.w == 0 then continue
    let box = outline.Bounds { b.x * scale, b.y * scale, b.w * scale, b.h * scale }
    let next = batch.count
    contour k (f32 (float x + float px / 64.0)) (f32 (float y + float py / 64.0)) box color e.texture.group dim
    if batch.count > next then e.quad = next
  }
}
