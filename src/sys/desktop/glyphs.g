-- Prepared geometry belongs to a glyph of the exact bundled face. The
-- cache is bounded by its glyph count and shared by clients and snapshots.
type Entry = rec ready bool, bounds std.outline.Bounds, texture std.canvas.Texture

global entries arr std.text.inter.GLYPHS Entry

fn prepare g ref std.wgpu.Gpu, id int = {
  if entries[id].ready then return
  var path = try std.text.truetype.path std.text.fontbytes std.text.face id
  if path.curves.len != 0 then {
    var words = arr std.outline.MAX_ROWS_BYTES byte
    let p = try std.outline.prepare path words 0
    let rows = (p.end + std.outline.WIDTH - 1) / std.outline.WIDTH
    entries[id].bounds = p.bounds
    entries[id].texture = std.canvas.picture g gpu.scene.renderer (u32 std.outline.WIDTH) (u32 rows) std.wgpu.FORMAT_RGBA8UNORM words[0..rows * std.outline.WIDTH * 4]
  }
  entries[id].ready = true
}

fn draw g ref std.wgpu.Gpu, r ref std.scene.host.Placed, dim u32 = {
  let n = ref r.tree.node
  let clip = std.canvas.clipto r.clip r.x r.y (int n.w) (int n.h)
  let scale = f32 n.srcw / f32 std.text.face.units
  for i in 0..int n.textsize / std.scene.PLACEMENT {
    let s = i * std.scene.PLACEMENT
    let p = try decode std.scene.Placement r.tree.text[s..s + std.scene.PLACEMENT]
    let id = int p.id
    prepare g id
    let b = entries[id].bounds
    if b.w == 0 then continue
    let box = std.outline.Bounds { f32 p.x / 64.0 + b.x * scale, f32 p.y / 64.0 + b.y * scale, b.w * scale, b.h * scale }
    std.canvas.placedcontour gpu.batch clip r.x r.y box (std.scene.host.clampalpha n.color) entries[id].texture.group dim
  }
}
