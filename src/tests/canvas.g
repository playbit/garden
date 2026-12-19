-- The same two submissions to an offscreen texture and a window drawable.
-- ./run.sh display=800x600 incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/canvas.g.bin

fn main startup cap Mailbox = std.wgpu.runsurface startup { g surface =>
  use std.wgpu std.paint
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  paint.start g device queue wgpu.FORMAT_RGBA16FLOAT
  magnifier g
  weights g
  let font = std.text.cjk.bytes ()
  if font.len != 0 then cjk g font
  boxes g
  shadows g
  var pixel = arr 8 byte
  store pixel 0 (u64 0x3C00000000004000)
  let red = paint.picture g 1 1 wgpu.FORMAT_RGBA16FLOAT pixel
  store pixel 0 (u64 0x3C003C0000000000)
  let blue = paint.picture g 1 1 wgpu.FORMAT_RGBA16FLOAT pixel
  let target = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { 8, 1, 1 }, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  draw g target 8 1 red.group blue.group
  if let s = surface then {
    wgpu.surface.configure g s { device = device, mode = wgpu.EdrLinearP3, width = g.window.width, height = g.window.height, usage = wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
    loop { if let tick = wgpu.tick g then { if tick.drawable then break } else wgpu.wake g }
    let drawable = wgpu.surface.getcurrenttexture g s
    draw g drawable g.window.width g.window.height red.group blue.group
    wgpu.surface.present g s
  }
  print "canvas: samples across two submissions passed\n"
}

-- Half green over red 2. Decode half the encoded value of each.
fn draw g ref std.wgpu.Gpu, target std.wgpu.Texture, w u32, h u32, red std.wgpu.BindGroup, blue std.wgpu.BindGroup = {
  use std.paint std.wgpu std.scene.store
  let view = wgpu.texture.createview g target
  let ink = paint.target g w h
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { f32 w, f32 h, 1 } none[0..0]
  let clip = paint.clipto (paint.clipto paint.Clip { 0, 0, f32 w, f32 h, 0 } 1 0 6 1) 2 0 4 1
  let texel = paint.Source { 0, 0, 1, 1 }
  for _ in 0..paint.INSTANCES - 2 { paint.box clip { x = 2, w = 1, h = 1 } 0x3C003C0000000000 0 }
  paint.image clip { x = 1, w = 3, h = 1 } texel red 0
  paint.image clip { x = 4, w = 1, h = 1 } texel blue 0
  paint.part g ink.view
  paint.box clip { x = 3, w = 1, h = 1 } 0x380000003C000000 0
  paint.image clip { x = 5, w = 3, h = 1 } texel red 0
  paint.part g ink.view
  paint.present g ink view
  paint.release g ink
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 64, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  let enc = wgpu.device.createcommandencoder g paint.renderer.device
  wgpu.command_encoder.copytexturetobuffer g enc { texture = target } wgpu.TexelCopyBufferInfo { buf, 0, 256, 1 } wgpu.Extent3D { 8, 1, 1 }
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g paint.renderer.queue cmd
  var px = arr 64 byte
  assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 64 px
  let hdr = load u64 px 16
  assert load u64 px 8 == 0 && hdr >> 16 == 0x3C0000000000
  let r = store.unhalf (hdr & 65535)
  assert r > 1.996 && r < 2.004
  let mix = load u64 px 24
  let mr = store.unhalf (mix & 65535)
  let mg = store.unhalf (mix >> 16 & 65535)
  assert mix >> 32 == 0x3C000000 && mr > 0.414 && mr < 0.417 && mg > 0.213 && mg < 0.215
  assert load u64 px 32 == 0x3C003C0000000000
  assert load u64 px 40 == hdr && load u64 px 48 == 0
  wgpu.buffer.unmap g buf
  wgpu.buffer.release g buf
  wgpu.command_buffer.release g cmd
  wgpu.command_encoder.release g enc
  wgpu.texture_view.release g view
}

-- Sample alpha on a transparent target. Both instances use the same texture
-- and bind group. Only the placement and premultiplied ink change.
-- Two copies of every contour have the same nonzero fill as one.
-- At 1x, ink covers (.5,22.5)..(4.5,26.5). At 1.5x it covers
-- (17.25,33.75)..(23.25,39.75). Alpha equals overlap width times height.
fn magnifier g ref std.wgpu.Gpu = {
  use std.outline std.wgpu std.paint std.wgpu.texture
  var path = std.ui.vector.magnifier ()
  var bytes = arr 4096 byte
  let prepared = try outline.prepare path bytes 0
  let rows = (prepared.end + outline.WIDTH - 1) / outline.WIDTH
  let size = rows * outline.WIDTH * 4
  assert outline.valid bytes[0..prepared.end * 4]
  let resource = paint.picture g (u32 outline.WIDTH) (u32 rows) wgpu.FORMAT_RGBA8UNORM bytes[0..size]
  var duplicate = path
  for c in path.curves { push duplicate.curves c }
  let twice = try outline.prepare duplicate bytes 0
  let twiceh = (twice.end + outline.WIDTH - 1) / outline.WIDTH
  let second = paint.picture g (u32 outline.WIDTH) (u32 twiceh) wgpu.FORMAT_RGBA8UNORM bytes[0..twiceh * outline.WIDTH * 4]
  var square = outline.Path { }
  assert outline.move square outline.Point { 0, 0 }
  assert outline.line square outline.Point { 4, 0 }
  assert outline.line square outline.Point { 4, 4 }
  assert outline.line square outline.Point { 0, 4 }
  assert outline.close square
  let rect = try outline.prepare square bytes 0
  assert rect.bounds.w == 5 && rect.bounds.h == 5
  let shape = paint.picture g (u32 outline.WIDTH) 1 wgpu.FORMAT_RGBA8UNORM bytes[0..1024]
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g paint.renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = texture.createview g target
  let clip = paint.Clip { 0, 0, 96, 64, 0 }
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  paint.contour clip 0 0 outline.Bounds { 0, 0, 16, 16 } 0x3C00000000003C00 resource.group 0 0
  paint.contour clip 32 0 outline.Bounds { 0, 0, 64, 64 } 0x3C0000003C000000 resource.group 0 0
  paint.contour clip 16 0 outline.Bounds { 0, 0, 16, 16 } 0x3C00000000003C00 second.group 0 0
  paint.contour clip 0 22 outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shape.group 0 0
  let strip = paint.Clip { 0, 44, 8, 49, 0 }
  paint.contour strip (-12000000) 44 outline.Bounds { 0, 0, 16000000, 5 } 0x3C003C003C003C00 shape.group 0 0
  paint.part g view
  paint.begin g paint.Screen { 96, 64, 1.5 } none[0..0]
  paint.batch.cleared = true
  paint.contour clip 11 22 outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shape.group 0 0
  paint.part g view
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var pixels = arr 49152 byte
  snapshot g target buf pixels
  for y in 0..2 { for x in 0..2 { alpha pixels (4 * x) (22 + 4 * y) 0x3400 } }
  alpha pixels 17 33 0x3200
  alpha pixels 23 33 0x2C00
  alpha pixels 17 39 0x3880
  alpha pixels 23 39 0x3200
  alpha pixels 1 46 0x3C00
  alpha pixels 8 46 0
  print "canvas: square corners 1/4 at 1x, 3/16 1/16 9/16 3/16 at 1.5x; clipped wide outline passed\n"
  sample pixels 0 16 0
  sample pixels 32 64 16
  for y in 0..16 {
    for x in 0..16 {
      let off = y * 768 + x * 8
      assert load u64 pixels off == load u64 pixels (off + 16 * 8)
    }
  }
  print "canvas: repeated same-winding contours match at all 256 pixels\n"
  diagonals g view
  snapshot g target buf pixels
  for row in 0..3 {
    let small = if row == 0 then 0x2800 else if row == 1 then 0x3000 else 0x3480
    let large = if row == 0 then 0x39C0 else if row == 1 then 0x3B00 else 0x3BC0
    for col in 0..6 {
      for x in 2..8 {
        let px = 10 * col + (if col >= 3 then 9 - x else x)
        alpha pixels px (10 * row + 10 - x) small
        alpha pixels px (10 * row + 9 - x) large
      }
    }
  }
  print "canvas: 216 diagonal pixel areas match across offsets, splits and reflections\n"
  bows g view
  snapshot g target buf pixels
  checkbows pixels
  wgpu.buffer.release g buf
  wgpu.texture_view.release g view
  texture.release g target
  wgpu.bind_group.release g shape.group
  wgpu.texture_view.release g shape.view
  texture.release g shape.texture
  wgpu.bind_group.release g second.group
  wgpu.texture_view.release g second.view
  texture.release g second.texture
  wgpu.bind_group.release g resource.group
  wgpu.texture_view.release g resource.view
  texture.release g resource.texture
}

-- Allow quantization of normalized points and half-float conversion.
fn alpha pixels str, x int, y int, expected int = {
  let result = int (load u16 pixels (768 * y + x * 8 + 6))
  if result < expected - 3 || result > expected + 3 then {
    print "canvas: alpha at " x "," y " = " result ", expected " expected "\n"
    panic "canvas: alpha outside tolerance"
  }
}

-- From the inside edge of the rim to the far end of the handle.
fn sample pixels str, start int, size int, channel u64 = {
  let center = size * 39 / 100
  assert load u64 pixels (768 * center + 8 * (start + center)) == 0
  var rim = false
  var levels = arr 15361 byte
  var partial = 0
  var example = u64 0
  for y in 0..size {
    for x in 0..size {
      let rgba = load u64 pixels (768 * y + 8 * (start + x))
      let alpha = rgba >> 48
      assert rgba == alpha << 48 | alpha << channel
      if x == center && y < center && alpha == 0x3C00 then rim = true
      if alpha != 0 && alpha < 0x3C00 && levels[int alpha] == 0 then {
        levels[int alpha] = 1
        partial = partial + 1
        example = alpha
      }
    }
  }
  assert rim && partial > 16
  for t in size * 55 / 100..size * 82 / 100 {
    assert load u64 pixels (768 * t + 8 * (start + t)) >> 48 > 0x3800
  }
  print "canvas: icon " size " center alpha 0, rim 1, partial levels " partial " (sample binary16 " example "), diagonal joined\n"
}

-- A diagonal x+y=8+d clips a triangle off a unit pixel. At the three
-- offsets d=1/4,1/2,3/4 the area on one row is d*d/2; on the next it is
-- 1-(1-d)*(1-d)/2. Each row compares whole, split, and densely split edges and their mirrors.
fn diagonals g ref std.wgpu.Gpu, view std.wgpu.TextureView = {
  use std.paint std.wgpu
  let clip = paint.Clip { 0, 0, 96, 64, 0 }
  var shapes = arr 18 paint.Texture
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  for row in 0..3 {
    let d = f32 (row + 1) * 0.25
    let mid = (8 + d) * 0.5
    for col in 0..6 {
      use std.outline
      let flipped = col >= 3
      let left = if flipped then f32 8 else f32 0
      let right = 8 - left
      var p = outline.Path { }
      assert outline.move p outline.Point { left, 0 }
      assert outline.line p outline.Point { right, 0 }
      assert outline.line p outline.Point { right, d }
      if col % 3 == 1 then assert outline.line p outline.Point { (if flipped then 8 - mid else mid), mid }
      if col % 3 == 2 then {
        for i in 0..17 {
          let x = mid + 0.125 - f32 i * 0.015625
          assert outline.line p outline.Point { (if flipped then 8 - x else x), 2 * mid - x }
        }
      }
      assert outline.line p outline.Point { (if flipped then 8 - d else d), 8 }
      assert outline.line p outline.Point { left, 8 }
      assert outline.close p
      var data = arr 1024 byte
      let prepared = try outline.prepare p data 0
      assert prepared.bounds.w == 10 && prepared.bounds.h == 10
      let i = 6 * row + col
      shapes[i] = paint.picture g 256 1 wgpu.FORMAT_RGBA8UNORM data
      paint.contour clip (f32 (10 * col)) (f32 (10 * row)) outline.Bounds { 0, 0, 10, 10 } 0x3C003C003C003C00 shapes[i].group 0 0
    }
  }
  paint.part g view
  for t in shapes {
    wgpu.bind_group.release g t.group
    wgpu.texture_view.release g t.view
    wgpu.texture.release g t.texture
  }
}

fn snapshot g ref std.wgpu.Gpu, target std.wgpu.Texture, buf std.wgpu.Buffer, pixels view byte = {
  use std.wgpu
  let enc = wgpu.device.createcommandencoder g std.paint.renderer.device
  wgpu.command_encoder.copytexturetobuffer g enc { texture = target } wgpu.TexelCopyBufferInfo { buf, 0, 768, 64 } wgpu.Extent3D { 96, 64, 1 }
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g std.paint.renderer.queue cmd
  assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 49152 pixels
  wgpu.buffer.unmap g buf
  wgpu.command_buffer.release g cmd
  wgpu.command_encoder.release g enc
}

-- Opposing bow-tie edges, both parameterized in ascending y. The last
-- cases include two intersections on the same monotone pair and a
-- horizontal tangent at each endpoint of opposing arcs.
type Bow = rec a std.outline.Curve, b std.outline.Curve

fn bow row int -> Bow = {
  use std.outline
  var a = outline.Curve { outline.Point { 0, 0 }, outline.Point { 2, 2 }, outline.Point { 4, 4 } }
  var b = outline.Curve { outline.Point { 4, 0 }, outline.Point { 2, 2 }, outline.Point { 0, 4 } }
  if row == 1 then {
    a.b.x = 1.5
    b.b.x = 1.5
  }
  if row == 2 then {
    a.b.x = 1
    b.b.x = 2.5
  }
  if row == 3 then {
    a.b.x = 3
    b.b.x = 1.25
  }
  if row == 4 then {
    a.b = outline.Point { 0.875, 3.5 }
    b.b = outline.Point { 3.25, 1.25 }
  }
  if row == 5 then {
    a.b = outline.Point { 3.5, 1.25 }
    a.c.x = 3.75
    b.a.x = 0.25
    b.b = outline.Point { 0.5, 2.75 }
    b.c.x = 4
  }
  if row == 6 then {
    a.b = outline.Point { 3, 0 }
    b.b = outline.Point { 3, 4 }
  }
  Bow { a, b }
}

fn arc path ref std.outline.Path, b std.outline.Point, c std.outline.Point, subdivide bool = {
  use std.outline
  if subdivide then {
    let left, right = outline.split outline.Curve { path.pen, b, c } 0.5
    assert outline.quad path left.b left.c
    assert outline.quad path right.b right.c
  } else assert outline.quad path b c
}

fn bows g ref std.wgpu.Gpu, view std.wgpu.TextureView = {
  use std.paint std.wgpu
  let clip = paint.Clip { 0, 0, 96, 64, 0 }
  var shapes = arr 14 paint.Texture
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  for row in 0..7 {
    let edges = bow row
    for col in 0..2 {
      use std.outline
      var p = outline.Path { }
      assert outline.move p edges.a.a
      arc (ref p) edges.a.b edges.a.c (col == 1)
      assert outline.line p edges.b.c
      arc (ref p) edges.b.b edges.b.a (col == 1)
      assert outline.close p
      var data = arr 1024 byte
      let prepared = try outline.prepare p data 0
      assert prepared.bounds.w == 5 && outline.valid data[0..prepared.end * 4]
      if row == 0 && col == 0 then markformat data[0..prepared.end * 4]
      let i = 2 * row + col
      shapes[i] = paint.picture g 256 1 wgpu.FORMAT_RGBA8UNORM data
      paint.contour clip (f32 (5 * col)) (f32 (5 * row)) outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shapes[i].group 0 0
    }
  }
  paint.part g view
  for t in shapes {
    wgpu.bind_group.release g t.group
    wgpu.texture_view.release g t.view
    wgpu.texture.release g t.texture
  }
}

-- Independent area reference: clip the two directly parameterized x
-- coordinates to the pixel at each of 2048 evenly spaced y positions.
fn checkbows pixels str = {
  for row in 0..7 {
    let edges = bow row
    for y in 0..5 {
      for x in 0..5 {
        var area = f32 0
        for k in 0..2048 {
          let slice = f32 y - 0.5 + (f32 k + 0.5) / 2048
          if slice <= 0 || slice >= 4 then continue
          let a = scanx edges.a slice
          let z = scanx edges.b slice
          let left = std.outline.high (f32 x - 0.5) (std.outline.low a z)
          let right = std.outline.low (f32 x + 0.5) (std.outline.high a z)
          area = area + std.outline.high 0 (right - left)
        }
        area = area / 2048
        for col in 0..2 {
          let bits = u32 (load u16 pixels (768 * (5 * row + y) + 8 * (5 * col + x) + 6))
          let e = bits >> 10
          let value = if e == 0 then f32 bits / 16777216 else f32 (1024 + (bits & 1023)) / f32 (u32 1 << 25 - e)
          if value < area - 0.0008 || value > area + 0.0008 then {
            print "canvas: crossing case " row "," col " pixel " x "," y " half " bits "\n"
            panic "canvas: crossing area"
          }
        }
      }
    }
  }
  print "canvas: 350 self-crossing line and curved bow-tie samples match the slice reference, including subdivided contours\n"
}

-- Invert y on the test arc by bisection; the production intersection
-- finder instead eliminates the other parameter with a line or quartic.
fn scanx edge std.outline.Curve, y f32 -> f32 = {
  var low = f32 0
  var high = f32 1
  for _ in 0..18 {
    let t = 0.5 * (low + high)
    if 2 * (1 - t) * t * edge.b.y + 4 * t * t < y then low = t else high = t
  }
  let t = 0.5 * (low + high)
  let u = 1 - t
  u * u * edge.a.x + 2 * u * t * edge.b.x + t * t * edge.c.x
}

-- The straight bow has one interior ordering event. Only horizontal lists
-- admit events; their two reserved bits distinguish them from future entries.
fn markformat data view byte = {
  var found = 0
  var vertical = false
  for band in 0..16 {
    let h = load u32 data (4 * band)
    for j in 0..int (h & 511) {
      let offset = 4 * (int (h >> 9) + j)
      let word = load u32 data offset
      if word >= 0x80000000 then {
        found = found + 1
        store data offset (word | 0x40000000)
        assert !std.outline.valid data
        store data offset word
      } else if band >= 8 && !vertical then {
        store data offset (u32 0x80000000)
        assert !std.outline.valid data
        store data offset word
        vertical = true
      }
    }
  }
  assert found == 1 && vertical
}

-- Inter at two sizes and three weights in one draw group. A submitted A
-- must keep its pixels when its weight or its atlas rows are evicted.
fn weights g ref std.wgpu.Gpu = {
  use std.paint std.paint.glyphs std.text std.text.variation std.wgpu
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g paint.renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = wgpu.texture.createview g target
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  let white = u64 0x3C003C003C003C00
  text.fontinit ()
  let id = try text.truetype.glyph text.inter.FONT text.face 65
  var placed = arr 12 byte
  store placed 0 (u32 id)
  store placed 8 (i32 (32 * 64))
  let medium = u32 (variation.coord 550 + variation.ONE)
  glyphs.run g text.Inter paint.Clip { 0, 0, 32, 64, 0 } 0 0 14 medium white placed 0 view
  glyphs.run g text.Inter paint.Clip { 16, 0, 48, 64, 0 } 16 0 28 medium white placed 0 view
  assert paint.batch.count == 2 && paint.batch.groups[0].id != 0 && paint.batch.groups[0].id == paint.batch.groups[1].id
  let first = paint.batch.groups[0].id
  glyphs.run g text.Inter paint.Clip { 96, 0, 96, 64, 0 } 96 0 28 medium white placed 0 view
  assert paint.batch.count == 2
  glyphs.run g text.Inter paint.Clip { 44, 0, 76, 64, 0 } 44 0 28 0 white placed 0 view
  assert paint.batch.count == 3 && paint.batch.groups[2].id == first
  glyphs.run g text.Inter paint.Clip { 68, 0, 96, 64, 0 } 68 0 28 (u32 (variation.ONE * 2)) white placed 0 view
  assert !paint.batch.cleared && paint.batch.count == 4 && paint.batch.groups[3].id == first
  paint.part g view
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var px = arr 49152 byte
  snapshot g target buf px
  var counts = arr 4 int
  for y in 0..64 {
    for x in 0..96 {
      if load u16 px ((96 * y + x) * 8 + 6) != 0 then {
        let i = if x < 16 then 0 else if x < 44 then 1 else if x < 68 then 2 else 3
        counts[i] = counts[i] + 1
      }
    }
  }
  assert counts[0] > 0 && counts[1] > 2 * counts[0] && counts[2] > 0 && counts[3] > counts[2]
  print "canvas: weight 550 at 14 and 28 reused group " first ", covered pixels " counts[0] " " counts[1] "; weights 100 and 900: " counts[2] " " counts[3] "\n"
  var reference = arr 32 byte
  let other = try text.truetype.glyph text.inter.FONT text.face 66
  for pressure in 0..3 {
    paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
    glyphs.run g text.Inter paint.Clip { 0, 0, 96, 64, 0 } 16 0 28 medium white placed 0 view
    if pressure == 1 then {
      for i in 0..glyphs.WEIGHTS { let _ = glyphs.prepare g text.Inter id i view }
    }
    if pressure == 2 then {
      for i in 0..glyphs.ROWS + 1 { let _ = glyphs.prepare g text.Inter other i view }
    }
    assert paint.batch.cleared == (pressure != 0)
    paint.part g view
    snapshot g target buf px
    let pixels = sha256 px
    if pressure == 0 then reference = pixels else assert std.scene.samename reference pixels
  }
  print "canvas: pending outlines survived weight and texture eviction\n"
  for frame in 0..3 {
    paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
    let weight = u32 (variation.coord (400 + frame * 100) + variation.ONE)
    for j in 0..26 {
      let letter = try text.truetype.glyph text.inter.FONT text.face (u32 (65 + j))
      store placed 0 (u32 letter)
      glyphs.run g text.Inter paint.Clip { 0, 0, 96, 64, 0 } (float (3 * j)) 0 14 weight white placed 0 view
    }
    assert !paint.batch.cleared && paint.batch.count == 26
    paint.part g view
  }
  print "canvas: A-Z at weights 400, 500 and 600 each fit in one submission\n"
}

-- Run after the caller has installed the verified CJK mapping.
-- Equal numeric glyph IDs, in both faces or in the same hash bucket, do
-- not share curves. Inserting a 66th weight leaves the other face intact.
-- CJK glyph zero has 800 by 1000 units of ink in its 1000-unit em.
fn cjk g ref std.wgpu.Gpu, bytes str = {
  use std.paint.glyphs std.paint std.text std.text.truetype std.wgpu
  text.fontinit ()
  text.cjk.family = try text.cjk.open bytes
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g paint.renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = wgpu.texture.createview g target
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  let id = try truetype.glyph bytes text.cjk.family.tt 65
  let inter = glyphs.prepare g text.Inter id 1 view
  let cjk = glyphs.prepare g text.Cjk id 1 view
  let collision = glyphs.prepare g text.Cjk (id + glyphs.ROWS) 1 view
  assert inter != cjk && collision != inter && collision != cjk
  for weight in 2..glyphs.WEIGHTS + 2 { let _ = glyphs.prepare g text.Inter id weight view }
  assert glyphs.owners[inter - 1] == 0 || glyphs.entries[inter].face != text.Inter || glyphs.entries[inter].glyph != id || glyphs.entries[inter].coord != 1
  assert glyphs.prepare g text.Cjk id 1 view == cjk
  assert glyphs.prepare g text.Cjk (id + glyphs.ROWS) 1 view == collision
  let snow = try truetype.glyph bytes text.cjk.family.tt 0x2603
  let dragon = try truetype.glyph bytes text.cjk.family.tt 0x9F98
  var path = try truetype.path bytes text.cjk.family.tt snow 0
  var scratch = arr std.outline.MAX_ROWS_BYTES byte
  if let _ = std.outline.prepare path scratch 0 then assert false
  if let _ = truetype.path bytes text.cjk.family.tt dragon 0 then assert false
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var pixels = arr 49152 byte
  var reference = arr 32 byte
  var placed = arr 12 byte
  for i in 0..3 {
    store placed 0 (u32 (if i == 0 then 0 else if i == 1 then snow else dragon))
    paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
    glyphs.run g text.Cjk paint.Clip { 0, 0, 96, 64, 0 } 16 48 32 (u32 text.variation.ONE) 0x3C003C003C003C00 placed 0 view
    assert paint.batch.count == 1
    paint.part g view
    snapshot g target buf pixels
    let hash = sha256 pixels
    if i == 0 then {
      reference = hash
      var left = 96
      var right = -1
      var top = 64
      var bottom = -1
      for y in 0..64 {
        for x in 0..96 {
          if load u16 pixels ((96 * y + x) * 8 + 6) != 0 then {
            if x < left then left = x
            if x > right then right = x
            if y < top then top = y
            if y > bottom then bottom = y
          }
        }
      }
      assert right - left >= 24 && right - left <= 27 && bottom - top >= 31 && bottom - top <= 33
    } else assert std.scene.samename reference hash
  }
  print "canvas: CJK and Inter keep separate weights; both dense outlines match CJK glyph zero at its own em\n"
}

-- ---- Boxes ----

-- A box's corners in pixels: its rectangle and four radii, each cut to
-- half its shorter side, as the shader cuts them.
type Shape = rec
  x0 float,
  y0 float,
  x1 float,
  y1 float,
  radii arr 4 float

-- A box of b's units as a shape in pixels at scale.
fn shape b std.paint.Box, scale float -> Shape = {
  var s = Shape { float b.x * scale, float b.y * scale, float (b.x + b.w) * scale, float (b.y + b.h) * scale, arr 4 float }
  let most = (if s.x1 - s.x0 < s.y1 - s.y0 then s.x1 - s.x0 else s.y1 - s.y0) / 2
  for i in 0..4 {
    let r = float b.radii[i] * scale
    s.radii[i] = if r < most then r else most
  }
  s
}

-- Where the shape's top and bottom edges are at x, which is inside it.
fn edges s ref Shape, x float -> float, float = {
  let left = x - s.x0
  let right = s.x1 - x
  let w = s.x1 - s.x0
  let h = s.y1 - s.y0
  let r = s.radii
  let top = std.paint.cornerheight left r[0] w h r[1] r[3] + std.paint.cornerheight right r[1] w h r[0] r[2]
  let bottom = std.paint.cornerheight left r[3] w h r[2] r[0] + std.paint.cornerheight right r[2] w h r[3] r[1]
  s.y0 + top, s.y1 - bottom
}

-- How much of the pixel at px, py the shape covers: its area there, by
-- 256 slices across the part of the pixel between the shape's sides.
fn area s ref Shape, px int, py int -> float = {
  let lo = if float px > s.x0 then float px else s.x0
  let hi = if float (px + 1) < s.x1 then float (px + 1) else s.x1
  if hi <= lo || float (py + 1) <= s.y0 || float py >= s.y1 then return 0
  var sum = float 0
  for k in 0..256 {
    let top, bottom = edges s (lo + (hi - lo) * (float k + 0.5) / 256)
    let a = if top > float py then top else float py
    let b = if bottom < float (py + 1) then bottom else float (py + 1)
    if b > a then sum = sum + (b - a)
  }
  sum * (hi - lo) / 256
}

-- A binary16 as a number.
fn half bits u32 -> float = {
  let e = bits >> 10 & 31
  let m = float (bits & 1023)
  if e == 0 then m / 16777216 else (1024 + m) / float (u32 1 << 25 - e)
}

fn alphaat pixels str, x int, y int -> float = half (u32 (load u16 pixels (768 * y + x * 8 + 6)))

const WHITE u64 = 0x3C003C003C003C00

-- b less its border: the box the border's inner edge is, its corners'
-- radii less by the border's width, as the shader draws it.
fn inset b std.paint.Box -> std.paint.Box = {
  var less = std.paint.Box { x = b.x + b.borderw, y = b.y + b.borderw, w = b.w - 2 * b.borderw, h = b.h - 2 * b.borderw }
  for i in 0..4 { less.radii[i] = if b.radii[i] > b.borderw then b.radii[i] - b.borderw else 0 }
  less
}

-- The largest difference, over the target's pixels, between what is drawn
-- at scale and the area of each pixel it covers: a white box b, or of a
-- box with a border its white border alone, and inside the rounded clip
-- cut when that has a width, the part of each pixel that both cover.
fn worst g ref std.wgpu.Gpu, target std.wgpu.Texture, view std.wgpu.TextureView, buf std.wgpu.Buffer, b std.paint.Box, cut std.paint.Round, scale f32 -> float = {
  use std.paint
  var pixels = arr 49152 byte
  var rounds = arr 1 paint.Round
  rounds[0] = cut
  let clipped = cut.x1 > cut.x0
  let framed = b.borderw > 0
  var drawn = b
  if framed then drawn.border = WHITE
  paint.begin g paint.Screen { 96, 64, scale } rounds[0..(if clipped then 1 else 0)]
  paint.box paint.Clip { 0, 0, 96, 64, (if clipped then 1 else 0) } drawn (if framed then 0 else WHITE) 0
  paint.part g view
  snapshot g target buf pixels
  var outer = shape b (float scale)
  var inner = shape (inset b) (float scale)
  var hole = shape { x = cut.x0, y = cut.y0, w = cut.x1 - cut.x0, h = cut.y1 - cut.y0, radii = cut.radii } (float scale)
  var most = float 0
  for y in 0..64 {
    for x in 0..96 {
      var want = area outer x y
      if framed then want = want - area inner x y
      if clipped then want = want * area hole x y
      let d = alphaat pixels x y - want
      if d > most then most = d
      if -d > most then most = -d
    }
  }
  most
}

-- Boxes drawn by the pipeline's own coverage (docs/scene.md 3.3).
-- At each display scale, half a pixel to four to a unit, every pixel's
-- alpha is within CORNER of the area of the pixel the shape covers: a
-- square box between pixels, a disc, a box of four different radii, a
-- box of radius 1 at 16 places between pixels, a round box smaller than
-- a pixel, a border alone, and a rounded clip. A disc moved a tenth of
-- a unit at a time moves by that each time. A border is a band inside
-- the box's edge over its fill, a rounded clip cuts what is drawn
-- inside it, and an image whose source is narrower than a texel reads
-- that texel and not the one after it.
const CORNER float = 0.001

-- A pill keeps the arc at its tip and eases into the long edge.
-- In a disc both halves of every corner are circular.
-- The quad clears clip 2. Clip 1 in the high byte must still cut it.
fn boxes g ref std.wgpu.Gpu = {
  use std.paint std.wgpu std.scene
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g paint.renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = wgpu.texture.createview g target
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  assert paint.cornerheight 2 10 40 20 10 10 == 4
  assert paint.cornerheight 10 10 40 20 10 10 > 0.05
  assert paint.cornerheight 10 10 20 20 10 10 == 0
  assert paint.cornerheight 11 10 20 20 0 10 > 0
  var corner = float 0
  for halves in 1..9 {
    let scale = f32 halves * 0.5
    var shapes = arr 27 paint.Box
    var cuts = arr 27 paint.Round
    shapes[0] = paint.Box { x = 1.3, y = 0.85, w = 9.45, h = 6.2 }
    shapes[1] = paint.Box { x = 0.95, y = 1.25, w = 6.7, h = 6.7 }
    for i in 0..4 { shapes[1].radii[i] = 3.35 }
    shapes[2] = paint.Box { x = 9.4, y = 1.3, w = 11.2, h = 9.1 }
    shapes[2].radii[0] = 1
    shapes[2].radii[1] = 2.5
    shapes[2].radii[2] = 4
    shapes[3] = shapes[2]
    shapes[3].x = 9.0625
    shapes[3].y = 1.0625
    for k in 0..16 {
      shapes[4 + k] = paint.Box { x = 1 + f32 k / 16, y = 1 + f32 (k * 5 % 16) / 16, w = 6, h = 6 }
      for i in 0..4 { shapes[4 + k].radii[i] = 1 }
    }
    shapes[20] = paint.Box { x = 3.3, y = 2.6, w = 0.6, h = 0.45 }
    for i in 0..4 { shapes[20].radii[i] = 0.3 }
    shapes[21] = shapes[3]
    shapes[21].borderw = 1.25
    shapes[22] = paint.Box { x = 0, y = 0, w = 192, h = 128 }
    cuts[22] = paint.Round { 3.3, 2.4, 18, 12, arr 4 f32 }
    cuts[22].radii[0] = 4
    cuts[22].radii[1] = 1
    cuts[22].radii[2] = 2.5
    shapes[23] = paint.Box { x = 1.25, y = 1.5, w = 20, h = 10, radii = scene.round 5, borderw = 1.25 }
    shapes[24] = paint.Box { x = 1.5, y = 1.25, w = 12, h = 12, radii = scene.round 99 }
    shapes[25] = paint.Box { x = 1.5, y = 1.25, w = 10, h = 13, radii = scene.round 99 }
    shapes[26] = paint.Box { x = 1.5, y = 1.25, w = 12, h = 12 }
    shapes[26].radii[0] = 6
    shapes[26].radii[1] = 6
    shapes[26].radii[3] = 2
    var most = arr 7 float
    for c in 0..27 {
      let d = worst g target view buf shapes[c] cuts[c] scale
      let of = match c {
        0 => 0
        1 => 1
        2 => 2
        3 => 2
        20 => 4
        21 => 5
        22 => 6
        23 => 5
        24 => 1
        25 => 1
        26 => 2
        _ => 3
      }
      if d > most[of] then most[of] = d
      if d > corner then corner = d
    }
    print "canvas: boxes at " halves " halves of a pixel to a unit: off the area by at most " (int (most[0] * 100000)) " (square), " (int (most[1] * 100000)) " (disc), " (int (most[2] * 100000)) " (four radii), " (int (most[3] * 100000)) " (radius 1 at 16 places), " (int (most[4] * 100000)) " (under a pixel), " (int (most[5] * 100000)) " (border), " (int (most[6] * 100000)) " (rounded clip) hundred-thousandths\n"
  }
  assert corner < CORNER
  print "canvas: box coverage at 8 scales: within " (int (corner * 100000)) " hundred-thousandths of the area\n"
  var pixels = arr 49152 byte
  var cut = arr 2 paint.Round
  cut[0] = paint.Round { 30, 2, 50, 22, arr 4 f32 }
  for i in 0..4 { cut[0].radii[i] = 8 }
  cut[1] = paint.Round { 0, -8, 96, 64, scene.round 8 }
  for halves in 1..5 {
    let scale = f32 halves * 0.5
    var last = float 0
    for k in 0..21 {
      var disc = paint.Box { x = 10 + f32 k * 0.1, y = 4, w = 12, h = 12 }
      for i in 0..4 { disc.radii[i] = 6 }
      paint.begin g paint.Screen { 96, 64, scale } cut[0..0]
      paint.box paint.Clip { 0, 0, 96, 64, 0 } disc 0x3C003C003C003C00 0
      paint.part g view
      snapshot g target buf pixels
      var sum = float 0
      var moment = float 0
      for y in 0..64 {
        for x in 0..96 {
          let a = alphaat pixels x y
          sum = sum + a
          moment = moment + a * (float x + 0.5)
        }
      }
      let centre = moment / sum
      let expected = (16 + float k * 0.1) * float scale
      let step = centre - last
      if centre - expected > 0.02 || expected - centre > 0.02 || k > 0 && (step < 0.05 * float scale || step > 0.15 * float scale) then {
        print "canvas: the disc at step " k " of scale " halves "/2: centre " (int (centre * 1000)) ", expected " (int (expected * 1000)) " thousandths of a pixel\n"
        panic "canvas: a disc that does not move by its tenth of a unit"
      }
      last = centre
    }
  }
  print "canvas: a disc moved a tenth of a unit 20 times moved by it each time, at 4 scales\n"
  paint.begin g paint.Screen { 96, 64, 1 } cut
  let all = paint.Clip { 0, 0, 96, 64, 0 }
  var framed = paint.Box { x = 2, y = 2, w = 20, h = 10, border = 0x3C003C0000000000, borderw = 2 }
  for i in 0..4 { framed.radii[i] = 3 }
  paint.box all framed 0x3C00000000003C00 0
  var inside = all
  inside.round = 2 + 256
  paint.box inside { x = 26, y = 0, w = 30, h = 30 } 0x3C003C003C003C00 0
  paint.part g view
  snapshot g target buf pixels
  assert load u64 pixels (768 * 3 + 10 * 8) == 0x3C003C0000000000 && load u64 pixels (768 * 6 + 12 * 8) == 0x3C00000000003C00
  assert load u64 pixels (768 * 10 + 3 * 8) == 0x3C003C0000000000 && load u64 pixels (768 * 12 + 12 * 8) == 0
  assert load u64 pixels (768 * 2 + 30 * 8) == 0 && load u64 pixels (768 * 12 + 40 * 8) == 0x3C003C003C003C00
  assert load u64 pixels (768 * 12 + 28 * 8) == 0 && load u64 pixels (768 * 21 + 49 * 8) == 0
  print "canvas: a border inside a box's edge over its fill, and a rounded clip, passed\n"
  var strip = arr 96 byte
  store strip 80 WHITE
  let atlas = paint.picture g 12 1 wgpu.FORMAT_RGBA16FLOAT strip
  paint.begin g paint.Screen { 96, 64, 1 } cut[0..0]
  paint.image all { x = 2, y = 2, w = 4, h = 4 } paint.Source { 10.99995, 0, 0.00004, 1 } atlas.group 0
  paint.part g view
  snapshot g target buf pixels
  assert load u64 pixels (768 * 4 + 4 * 8) == WHITE
  print "canvas: a source narrower than a texel read that texel, not the next\n"
  paint.release g atlas
  wgpu.buffer.release g buf
  wgpu.texture_view.release g view
  wgpu.texture.release g target
}

-- ---- Shadows ----

-- The normal curve at each 256th up to 6.25, and the part of it below
-- each: the first by its formula, the second by Simpson's rule from the
-- middle, which is good to a part in 10 to the 15th a step.
global curve arr 1601 float = arr 1601 float

global below arr 1601 float = arr 1601 float

fn bell z float -> float = std.math.exp (-z * z / 2) * 0.3989422804014327

fn tabulate = {
  below[0] = 0.5
  for i in 0..1601 {
    let a = float i / 256
    curve[i] = bell a
    if i < 1600 then below[i + 1] = below[i] + (bell a + 4 * bell (a + 0.001953125) + bell (a + 0.00390625)) / 1536
  }
}

-- The part of the normal curve below z: the table's nearest entry and
-- two terms of the curve's series from there, good to a part in 10 to
-- the 9th.
fn under z float -> float = {
  let a = if z < 0 then -z else z
  if a >= 6.25 then return if z < 0 then float 0 else 1
  let i = std.math.nearest (a * 256)
  let d = a - float i / 256
  let v = below[i] + d * curve[i] * (1 - float i / 256 * d / 2)
  if z < 0 then 1 - v else v
}

-- The integral of under from far below up to z.
fn heap z float -> float = z * under z + bell z

-- How much of the pixel row py a half plane above a, blurred by sigma,
-- covers: the mean over the row's height of what is under a there.
fn rows a float, py int, sigma float -> float = sigma * (heap ((a - float py) / sigma) - heap ((a - float py - 1) / sigma))

-- What the pixel at px, py reads of a white shape seen through a
-- Gaussian of sigma pixels: the Gaussian's integral over the shape, in
-- its mean over the pixel, by slices 128 to a pixel across the shape,
-- each a column whose top and bottom the shape's edges are.
fn shade s ref Shape, sigma float, px int, py int -> float = {
  let lo = if float px - 6 * sigma > s.x0 then float px - 6 * sigma else s.x0
  let hi = if float px + 1 + 6 * sigma < s.x1 then float px + 1 + 6 * sigma else s.x1
  if hi <= lo then return 0
  let n = int ((hi - lo) * 128) + 1
  let step = (hi - lo) / float n
  var sum = float 0
  var top = float 0
  var bottom = float 0
  var part = float 0
  for k in 0..n {
    let x = lo + (float k + 0.5) * step
    let t, b = edges s x
    if k == 0 || t != top || b != bottom then {
      top = t
      bottom = b
      part = rows b py sigma - rows t py sigma
    }
    sum = sum + (under ((float px + 1 - x) / sigma) - under ((float px - x) / sigma)) * part
  }
  sum * step
}

-- The largest difference between a white box b with a blur, drawn at
-- scale inside clip, and the Gaussian's integral, over one pixel in
-- seven of those the clip leaves; and what the alpha of all the
-- target's pixels adds up to. A pixel outside the clip must be clear.
fn shadow g ref std.wgpu.Gpu, target std.wgpu.Texture, view std.wgpu.TextureView, buf std.wgpu.Buffer, b std.paint.Box, clip std.paint.Clip, scale f32 -> float, float = {
  use std.paint
  var pixels = arr 49152 byte
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, scale } none[0..0]
  paint.box clip b WHITE 0
  paint.part g view
  snapshot g target buf pixels
  var s = shape b (float scale)
  let sigma = float b.blur * float scale
  var most = float 0
  var sum = float 0
  for y in 0..64 {
    for x in 0..96 {
      let a = alphaat pixels x y
      sum = sum + a
      let inside = float x >= float clip.x0 * float scale && float (x + 1) <= float clip.x1 * float scale && float y >= float clip.y0 * float scale && float (y + 1) <= float clip.y1 * float scale
      if !inside then {
        if a != 0 then panic "canvas: a shadow outside its clip"
      } else if (x * 3 + y * 5) % 7 == 0 then {
        let d = a - shade (ref s) sigma x y
        if d > most then most = d
        if -d > most then most = -d
      }
    }
  }
  most, sum
}

-- A box's blur (docs/scene.md 3.3): the box seen through a Gaussian
-- whose standard deviation is the blur, with no texture. What a pixel
-- reads is within SHADOW of the Gaussian's integral over the shape, in
-- its mean over the pixel, for a blur of a pixel or more: square and
-- round corners, four different radii, a disc, a menu's two round
-- corners at two pixels to a unit, a box smaller than its blur, corners
-- far larger than it, and the nearly level top of a disc 900 pixels
-- across. A blur of half a pixel is within HALF and one of a quarter
-- within FAINT, since the shader takes the pixel's own width for a
-- Gaussian's. The alpha of a whole shadow adds up to its box's area, a
-- clip cuts it at the clip's edge, and its fill is the fill's own color
-- and alpha.
const SHADOW float = 0.002

const HALF float = 0.004
const FAINT float = 0.015625

-- Integrate the missing corner area independently of the shader.
fn shadows g ref std.wgpu.Gpu = {
  use std.paint std.wgpu
  tabulate ()
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g paint.renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = wgpu.texture.createview g target
  let buf = wgpu.device.createbuffer g paint.renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var boxes = arr 13 paint.Box
  var scales = arr 13 f32
  boxes[0] = paint.Box { x = 30, y = 20, w = 36, h = 24, blur = 4 }
  boxes[1] = paint.Box { x = 30.3, y = 20.6, w = 36, h = 24, blur = 4 }
  for i in 0..4 { boxes[1].radii[i] = 8 }
  boxes[2] = paint.Box { x = 14.25, y = 9.5, w = 20, h = 13, blur = 2 }
  boxes[2].radii[2] = 6
  boxes[2].radii[3] = 6
  boxes[3] = paint.Box { x = 20, y = 14, w = 24, h = 14, blur = 1.5 }
  boxes[3].radii[0] = 1
  boxes[3].radii[1] = 2.5
  boxes[3].radii[2] = 4
  boxes[3].radii[3] = 7
  boxes[4] = paint.Box { x = 34, y = 18, w = 28, h = 28, blur = 4 }
  for i in 0..4 { boxes[4].radii[i] = 14 }
  boxes[5] = paint.Box { x = 10.1, y = 8.3, w = 20, h = 12, blur = 0.25 }
  for i in 0..4 { boxes[5].radii[i] = 3 }
  boxes[6] = paint.Box { x = 44, y = 28, w = 6, h = 4, blur = 5 }
  for i in 0..4 { boxes[6].radii[i] = 2 }
  boxes[7] = paint.Box { x = 8, y = 5, w = 30, h = 20, blur = 0.5 }
  for i in 0..4 { boxes[7].radii[i] = 10 }
  boxes[8] = paint.Box { x = 30.3, y = 20.6, w = 36, h = 24, blur = 1 }
  for i in 0..4 { boxes[8].radii[i] = 8 }
  boxes[9] = paint.Box { x = 30.3, y = 20.6, w = 36, h = 24, blur = 0.25 }
  for i in 0..4 { boxes[9].radii[i] = 8 }
  boxes[10] = paint.Box { x = -400, y = 10.3, w = 900, h = 900, blur = 1 }
  for i in 0..4 { boxes[10].radii[i] = 450 }
  boxes[11] = boxes[10]
  boxes[11].blur = 0.5
  boxes[12] = paint.Box { x = 30.25, y = 18.25, w = 32, h = 26, blur = 4, radii = std.scene.round 4 }
  for c in 0..13 { scales[c] = 1 }
  scales[2] = 2
  scales[3] = 1.5
  scales[5] = 2
  scales[7] = 2
  let all = paint.Clip { 0, 0, 96, 64, 0 }
  var worst = arr 3 float
  for c in 0..13 {
    let off, sum = shadow g target view buf boxes[c] all scales[c]
    var s = shape boxes[c] (float scales[c])
    let step = (s.x1 - s.x0) / 4096
    var area = float 0
    for i in 0..4096 {
      let top, bottom = edges (ref s) (s.x0 + (float i + 0.5) * step)
      area = area + step * (bottom - top)
    }
    let sigma = boxes[c].blur * scales[c]
    let class = if sigma >= 1 then 0 else if sigma >= 0.5 then 1 else 2
    if off > worst[class] then worst[class] = off
    let whole = c != 10 && c != 11
    if off >= (if class == 0 then SHADOW else if class == 1 then HALF else FAINT) || whole && (sum - area > area * 0.001 || area - sum > area * 0.001) then {
      print "canvas: shadow " c ", a blur of " (int (sigma * 100)) " hundredths of a pixel: off the Gaussian by " (int (off * 100000)) " hundred-thousandths, alpha " (int (sum * 100)) " of the box's " (int (area * 100)) " hundredths\n"
      panic "canvas: a shadow that is not the Gaussian's integral"
    }
  }
  let cut = paint.Clip { 20, 10, 50, 32, 0 }
  let off, _ = shadow g target view buf boxes[1] cut 1
  assert off < SHADOW
  var pixels = arr 49152 byte
  var none = arr 1 paint.Round
  paint.begin g paint.Screen { 96, 64, 1 } none[0..0]
  paint.box all boxes[0] 0x3400000000003C00 0
  paint.part g view
  snapshot g target buf pixels
  let middle = load u64 pixels (768 * 32 + 48 * 8)
  let far = load u64 pixels (768 * 32 + 8 * 8)
  assert middle >> 48 > 0x33F0 && middle >> 48 <= 0x3400 && middle & 0xFFFF > 0x33F0 && middle & 0xFFFF <= 0x3400 && middle >> 16 & 0xFFFFFFFF == 0 && far == 0
  print "canvas: 13 shadows within " (int (worst[0] * 100000)) " hundred-thousandths of the Gaussian's integral for a blur of a pixel or more, " (int (worst[1] * 100000)) " for half a pixel and " (int (worst[2] * 100000)) " for a quarter; a clip cut one, and one of a quarter red was a quarter red\n"
  wgpu.buffer.release g buf
  wgpu.texture_view.release g view
  wgpu.texture.release g target
}
