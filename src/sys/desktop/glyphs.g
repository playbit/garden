-- The host admits one bundled face. Keep two normalized instances per
-- glyph, independent of point size, shared by clients and snapshots.
type Entry = rec
  ready bool,
  coord int,
  quad int,
  bounds std.outline.Bounds,
  texture std.canvas.Texture

type Glyph = rec entries arr 2 Entry, oldest int

global glyphs arr std.text.inter.GLYPHS Glyph

-- quad is the index of the last quad emitted with this group. Across
-- batch boundaries the index can be reused, so check the group there.
fn prepare g ref std.wgpu.Gpu, id int, coord int, target std.wgpu.TextureView -> int = {
  let glyph = ref glyphs[id]
  for i in 0..2 { if glyph.entries[i].ready && glyph.entries[i].coord == coord then return i }
  let i = glyph.oldest
  glyph.oldest = 1 - i
  let e = ref glyph.entries[i]
  if e.texture.group.id != 0 then {
    if e.quad < gpu.batch.count && gpu.batch.groups[e.quad].id == e.texture.group.id then {
      std.canvas.part g gpu.scene.renderer gpu.batch gpu.scene.cursor.group target
    }
    std.wgpu.bindgroup.release g e.texture.group
    std.wgpu.textureview.release g e.texture.view
    std.wgpu.texture.release g e.texture.texture
  }
  e = Entry { ready = true, coord = coord }
  var path = try std.text.truetype.path std.text.fontbytes std.text.face id coord
  if path.curves.len != 0 then {
    var words = arr std.outline.MAX_ROWS_BYTES byte
    let p = try std.outline.prepare path words 0
    let rows = (p.end + std.outline.WIDTH - 1) / std.outline.WIDTH
    e.bounds = p.bounds
    e.texture = std.canvas.picture g gpu.scene.renderer (u32 std.outline.WIDTH) (u32 rows) std.wgpu.FORMAT_RGBA8UNORM words[0..rows * std.outline.WIDTH * 4]
  }
  i
}

fn draw g ref std.wgpu.Gpu, r ref std.scene.host.Placed, dim u32, target std.wgpu.TextureView = {
  let n = ref r.tree.node
  let clip = std.canvas.clipto r.clip r.x r.y (int n.w) (int n.h)
  let scale = f32 n.srcw / f32 std.text.face.units
  let coord = int n.srch - std.text.variation.ONE
  for i in 0..int n.textsize / std.scene.PLACEMENT {
    let s = i * std.scene.PLACEMENT
    let p = try decode std.scene.Placement r.tree.text[s..s + std.scene.PLACEMENT]
    let id = int p.id
    let slot = prepare g id coord target
    let e = ref glyphs[id].entries[slot]
    let b = e.bounds
    if b.w == 0 then continue
    let box = std.outline.Bounds { f32 p.x / 64.0 + b.x * scale, f32 p.y / 64.0 + b.y * scale, b.w * scale, b.h * scale }
    let next = gpu.batch.count
    std.canvas.placedcontour gpu.batch clip r.x r.y box (std.scene.host.clampalpha n.color) e.texture.group dim
    if gpu.batch.count > next then e.quad = next
  }
}
