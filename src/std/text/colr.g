-- Vector pages compiled from Noto Color Emoji. The compiler stores paint
-- records in font coordinates. The GPU evaluates them at the requested size.
type Atlas = rec texture wgpu.Texture, bytes int, pieces int

-- Disk layout: count, sorted original glyph IDs, paint and curve byte lengths,
-- followed by the two word arrays. The page compiler owns their contents.
type Page = rec count int, paints int, curves int

fn open bytes str -> opt Page = {
  if bytes.len < 16 || bytes.len % 4 != 0 then return None
  let n = int (load u32 bytes 0)
  let paints = 4 * (3 + n)
  if n < 1 || n > 64 || paints > bytes.len then return None
  let size = int (load u32 bytes (paints - 8))
  let curves = paints + size
  if size < n * 4 || size % 4 != 0 || curves > bytes.len then return None
  if int (load u32 bytes (paints - 4)) != bytes.len - curves then return None
  var previous = -1
  for i in 0..n {
    let id = int (load u32 bytes (4 + 4 * i))
    if id <= previous || id > 65535 then return None
    previous = id
  }
  Some Page { n, paints, curves }
}

fn slot bytes str, page Page, gid u32 -> opt int = {
  var lo = 0
  var hi = page.count
  while lo < hi {
    let mid = (lo + hi) / 2
    let id = load u32 bytes (4 + 4 * mid)
    if gid == id then return Some mid
    if gid < id then { hi = mid } else { lo = mid + 1 }
  }
  None
}

fn scalar bytes str, offset int -> f32 = load f32 bytes (4 * offset)

-- A page supplies closed quadratic pieces. Fill the atlas locations in
-- its paint records once before uploading them. The caller owns scratch.
fn atlas g ref wgpu.Gpu, dev wgpu.Device, q wgpu.Queue, curves str, paints view byte, words view byte -> Atlas = {
  var end = 0
  var i = 0
  var paths = 0
  while i < curves.len / 4 {
    let dst = 4 * int (load u32 curves (4 * i))
    let n = int (load u32 curves (4 * i + 4))
    i = i + 2
    assert n > 0 && n <= 256 && n * 6 <= curves.len / 4 - i
    assert dst >= 0 && dst <= paints.len - 20
    var path = outline.Path { }
    for _ in 0..n {
      let a = outline.Point { scalar curves i, scalar curves (i + 1) }
      let b = outline.Point { scalar curves (i + 2), scalar curves (i + 3) }
      let c = outline.Point { scalar curves (i + 4), scalar curves (i + 5) }
      push path.curves outline.Curve { a, b, c }
      i = i + 6
    }
    var p = try outline.prepare path words end
    store paints dst (u32 p.first)
    store paints (dst + 4) p.bounds.x
    store paints (dst + 8) p.bounds.y
    store paints (dst + 12) p.bounds.w
    store paints (dst + 16) p.bounds.h
    end = p.end
    paths = paths + 1
  }
  let rows = (end + 255) / 256
  assert rows > 0 && rows * 1024 <= words.len
  let extent = wgpu.Extent3D { 256, u32 rows, 1 }
  let tex = wgpu.device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g q wgpu.TexelCopyTextureInfo { texture = tex } words[0..rows * 1024] wgpu.TexelCopyBufferLayout { 0, 1024 } extent
  Atlas { tex, rows * 1024, paths }
}

fn module g ref wgpu.Gpu, dev wgpu.Device, stages str -> wgpu.ShaderModule = {
  var code = buffer byte
  for c in PAINT { push code c }
  for c in stages { push code c }
  outline.gpu.module g dev code[0..code.len]
}

resource PAINT "std/text/colr.wgsl" = v1 "19750ecf2d19985c81bde163e6668e6a1a60491d5b545946ad2acf0b0d435751" 4346
