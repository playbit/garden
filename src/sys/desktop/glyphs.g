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
  use std.wgpu std.text
  let glyph = ref glyphs[id]
  for i in 0..2 { if glyph.entries[i].ready && glyph.entries[i].coord == coord then return i }
  let i = glyph.oldest
  glyph.oldest = 1 - i
  let e = ref glyph.entries[i]
  if e.texture.group.id != 0 then {
    if e.quad < gpu.batch.count && gpu.batch.groups[e.quad].id == e.texture.group.id then {
      std.canvas.part g gpu.scene.renderer gpu.batch gpu.scene.cursor.group target
    }
    wgpu.bindgroup.release g e.texture.group
    wgpu.textureview.release g e.texture.view
    wgpu.texture.release g e.texture.texture
  }
  e = Entry { ready = true, coord = coord }
  var path = try text.truetype.path text.inter.FONT text.face id coord
  if path.curves.len != 0 then {
    use std.outline
    var words = arr outline.MAX_ROWS_BYTES byte
    let p = try outline.prepare path words 0
    let rows = (p.end + outline.WIDTH - 1) / outline.WIDTH
    e.bounds = p.bounds
    e.texture = std.canvas.picture g gpu.scene.renderer (u32 outline.WIDTH) (u32 rows) wgpu.FORMAT_RGBA8UNORM words[0..rows * outline.WIDTH * 4]
  }
  i
}

fn draw g ref std.wgpu.Gpu, r ref std.scene.host.Placed, dim u32, target std.wgpu.TextureView = {
  use std.scene
  let n = ref r.tree.node
  let clip = std.canvas.clipto r.clip r.x r.y n.w n.h
  let scale = n.em / f32 std.text.face.units
  let coord = int n.weight - std.text.variation.ONE
  for i in 0..int n.textsize / scene.PLACEMENT {
    let s = i * scene.PLACEMENT
    let p = try decode scene.Placement r.tree.text[s..s + scene.PLACEMENT]
    let id = int p.id
    let slot = prepare g id coord target
    let e = ref glyphs[id].entries[slot]
    let b = e.bounds
    if b.w == 0 then continue
    let box = std.outline.Bounds { b.x * scale, b.y * scale, b.w * scale, b.h * scale }
    let next = gpu.batch.count
    std.canvas.contour gpu.batch clip (f32 (float r.x + float p.x / 64.0)) (f32 (float r.y + float p.y / 64.0)) box (scene.host.clampalpha n.color) e.texture.group dim
    if gpu.batch.count > next then e.quad = next
  }
}
