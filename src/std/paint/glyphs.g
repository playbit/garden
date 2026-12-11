-- Inter's quadratic outlines live in one RGBA8 texture. An entry starts
-- at a row, and all sizes of a normalized weight share its curves and bands.
const ROWS int = 2048

const WEIGHTS int = 65

type Entry = rec
  glyph int,
  coord int,
  rows int,
  older int,
  newer int,
  part u64,
  bounds outline.Bounds

-- Links and row owners use the first row plus one, reserving zero for none.
global entries arr 2049 Entry

global heads arr text.inter.GLYPHS int
global owners arr ROWS int
global nextrow int
global atlas Texture

-- A glyph's normalized weights are linked from most to least recently used.
fn unlink slot int = {
  let e = ref entries[slot]
  if e.newer != 0 then entries[e.newer].older = e.older else heads[e.glyph] = e.older
  if e.older != 0 then entries[e.older].newer = e.newer
}

fn newest slot int = {
  let e = ref entries[slot]
  e.newer = 0
  e.older = heads[e.glyph]
  if e.older != 0 then entries[e.older].newer = slot
  heads[e.glyph] = slot
}

-- The pending part has been submitted before these rows can be overwritten.
fn evict slot int = {
  let e = ref entries[slot]
  unlink slot
  for row in slot - 1..slot - 1 + e.rows { owners[row] = 0 }
}

fn prepare g ref wgpu.Gpu, id int, coord int, target wgpu.TextureView -> int = {
  var slot = heads[id]
  var tail = 0
  var count = 0
  while slot != 0 {
    let e = ref entries[slot]
    if e.coord == coord then {
      if e.newer != 0 then {
        unlink slot
        newest slot
      }
      return slot
    }
    tail = slot
    slot = e.older
    count = count + 1
  }
  if atlas.group.id == 0 then {
    let size = wgpu.Extent3D { u32 outline.WIDTH, u32 ROWS, 1 }
    atlas = bound g (wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { size, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST })
  }
  var path = try text.truetype.path text.inter.FONT text.face id coord
  var scratch = arr outline.MAX_ROWS_BYTES byte
  var p = outline.Prepared { }
  var rows = 1
  if path.curves.len != 0 then {
    p = try outline.prepare path scratch 0
    rows = (p.end + outline.WIDTH - 1) / outline.WIDTH
  }
  if nextrow + rows > ROWS then nextrow = 0
  let first = nextrow
  nextrow = first + rows
  var pending = count == WEIGHTS && entries[tail].part == partnumber
  for row in first..nextrow {
    if owners[row] != 0 && entries[owners[row]].part == partnumber then pending = true
  }
  if pending then part g target
  if count == WEIGHTS then evict tail
  for row in first..nextrow { if owners[row] != 0 then evict owners[row] }
  slot = first + 1
  entries[slot] = Entry { glyph = id, coord = coord, rows = rows, bounds = p.bounds }
  newest slot
  for row in first..nextrow { owners[row] = slot }
  if p.end != 0 then {
    let pitch = outline.WIDTH * 4
    let dest = wgpu.TexelCopyTextureInfo { texture = atlas.texture, origin = wgpu.Origin3D { 0, u32 first, 0 } }
    wgpu.queue.writetexture g renderer.queue dest scratch[0..rows * pitch] wgpu.TexelCopyBufferLayout { 0, u32 pitch } wgpu.Extent3D { u32 outline.WIDTH, u32 rows, 1 }
  }
  slot
}

-- A run of Inter in color. Placements give the baseline in 26.6 units
-- from x, y. Weight is the normalized design coordinate plus 16384.
fn run g ref wgpu.Gpu, k Clip, x f32, y f32, em f32, weight u32, color u64, placements str, dim u32, target wgpu.TextureView = {
  let scale = em / f32 text.face.units
  let coord = int weight - text.variation.ONE
  for i in 0..placements.len / PLACEMENT {
    let s = i * PLACEMENT
    let id = int (load u32 placements s)
    let px = load i32 placements (s + 4)
    let py = load i32 placements (s + 8)
    let slot = prepare g id coord target
    let e = ref entries[slot]
    let b = e.bounds
    if b.w == 0 then continue
    let box = outline.Bounds { b.x * scale, b.y * scale, b.w * scale, b.h * scale }
    let next = batch.count
    contour k (f32 (float x + float px / 64.0)) (f32 (float y + float py / 64.0)) box color atlas.group dim (u32 ((slot - 1) * outline.WIDTH))
    if batch.count > next then e.part = partnumber
  }
}
