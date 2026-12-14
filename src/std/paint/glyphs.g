-- Both faces' quadratic outlines live in one RGBA8 texture. An entry starts
-- at a row, and all sizes of a normalized weight share its curves and bands.
const ROWS int = 2048

const WEIGHTS int = 65

type Entry = rec
  face text.FontKind,
  glyph int,
  coord int,
  rows int,
  older int,
  newer int,
  part u64,
  bounds outline.Bounds

-- Links and row owners use the first row plus one, reserving zero for none.
global entries arr 2049 Entry

global heads arr ROWS int
global owners arr ROWS int
global nextrow int
global atlas Texture

-- Bucket links run from newest to oldest. A face and glyph share the
-- bucket with other keys, but only their own weights count toward WEIGHTS.
fn unlink slot int = {
  let e = ref entries[slot]
  if e.newer != 0 then entries[e.newer].older = e.older else heads[e.glyph % ROWS] = e.older
  if e.older != 0 then entries[e.older].newer = e.newer
}

fn newest slot int = {
  let e = ref entries[slot]
  e.newer = 0
  e.older = heads[e.glyph % ROWS]
  if e.older != 0 then entries[e.older].newer = slot
  heads[e.glyph % ROWS] = slot
}

-- The pending part has been submitted before these rows can be overwritten.
fn evict slot int = {
  let e = ref entries[slot]
  unlink slot
  for row in slot - 1..slot - 1 + e.rows { owners[row] = 0 }
}

fn bands bytes str, face text.truetype.Face, id int, coord int, scratch view byte -> opt outline.Prepared = {
  if let found = text.truetype.path bytes face id coord then {
    var path = found
    if path.curves.len == 0 then return Some outline.Prepared { }
    return outline.prepare path scratch 0
  }
  None
}

-- If either bounded representation fills, cache this face's .notdef.
fn outlineof kind text.FontKind, id int, coord int, scratch view byte -> outline.Prepared = {
  let bytes = if kind == text.Cjk then text.cjk.bytes () else text.inter.FONT
  let face = if kind == text.Cjk then text.cjk.family.tt else text.face
  if let made = bands bytes face id coord scratch then return made
  try bands bytes face 0 coord scratch
}

fn prepare g ref wgpu.Gpu, kind text.FontKind, id int, coord int, target wgpu.TextureView -> int = {
  var slot = heads[id % ROWS]
  var tail = 0
  var count = 0
  while slot != 0 {
    let e = ref entries[slot]
    if e.face == kind && e.glyph == id then {
      if e.coord == coord then {
        if e.newer != 0 then {
          unlink slot
          newest slot
        }
        return slot
      }
      tail = slot
      count = count + 1
    }
    slot = e.older
  }
  if atlas.group.id == 0 then {
    let size = wgpu.Extent3D { u32 outline.WIDTH, u32 ROWS, 1 }
    atlas = bound g (wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { size, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST })
  }
  var scratch = arr outline.MAX_ROWS_BYTES byte
  let p = outlineof kind id coord scratch
  let rows = if p.end == 0 then 1 else (p.end + outline.WIDTH - 1) / outline.WIDTH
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
  entries[slot] = Entry { face = kind, glyph = id, coord = coord, rows = rows, bounds = p.bounds }
  newest slot
  for row in first..nextrow { owners[row] = slot }
  if p.end != 0 then {
    let pitch = outline.WIDTH * 4
    let dest = wgpu.TexelCopyTextureInfo { texture = atlas.texture, origin = wgpu.Origin3D { 0, u32 first, 0 } }
    wgpu.queue.writetexture g renderer.queue dest scratch[0..rows * pitch] wgpu.TexelCopyBufferLayout { 0, u32 pitch } wgpu.Extent3D { u32 outline.WIDTH, u32 rows, 1 }
  }
  slot
}

-- A run of one outline face. Placements give the baseline in 26.6 units
-- from x, y. Weight is the normalized design coordinate plus 16384.
-- Only the quad shrinks. The shader still maps the whole padded box.
-- Leave one quantization step for rounded control points and just over
-- half a device pixel for antialiasing and rasterizer subpixel rounding.
fn run g ref wgpu.Gpu, kind text.FontKind, k Clip, x float, y float, em f32, weight u32, color u64, placements str, dim u32, target wgpu.TextureView = {
  let units = if kind == text.Cjk then text.cjk.family.tt.units else text.face.units
  if units == 0 then return
  let scale = em / f32 units
  let coord = int weight - text.variation.ONE
  for i in 0..placements.len / PLACEMENT {
    let s = i * PLACEMENT
    let id = int (load u32 placements s)
    let px = load i32 placements (s + 4)
    let py = load i32 placements (s + 8)
    let slot = prepare g kind id coord target
    let e = ref entries[slot]
    let b = e.bounds
    if b.w == 0 then continue
    let box = outline.Bounds { b.x * scale, b.y * scale, b.w * scale, b.h * scale }
    let left = f32 (x + float px / 64.0)
    let baseline = f32 (y + float py / 64.0)
    let pad = high box.w box.h * (outline.PAD / (1 + 2 * outline.PAD) - 1.0 / 65535.0)
    let m = (f32 0.5 + 1.0 / 64.0) / batch.screen.scale - pad
    let ink = clipto k (left + box.x - m) (baseline + box.y - m) (box.w + 2 * m) (box.h + 2 * m)
    let next = batch.count
    contour ink left baseline box color atlas.group dim (u32 ((slot - 1) * outline.WIDTH))
    if batch.count > next then e.part = partnumber
  }
}
