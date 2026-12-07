-- The same two submissions to an offscreen texture and a window drawable.
-- ./run.sh display=800x600 incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/canvas.g.bin
global batch std.canvas.Batch

fn main = std.wgpu.runsurface { g surface =>
  use std.wgpu std.canvas
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  var renderer = canvas.start g device queue wgpu.FORMAT_RGBA16FLOAT
  magnifier g renderer
  weights g renderer
  boxes g renderer
  var pixel = arr 8 byte
  store pixel 0 (u64 0x3C00000000004000)
  let red = canvas.picture g renderer 1 1 wgpu.FORMAT_RGBA16FLOAT pixel
  store pixel 0 (u64 0x3C003C0000000000)
  let blue = canvas.picture g renderer 1 1 wgpu.FORMAT_RGBA16FLOAT pixel
  let target = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { 8, 1, 1 }, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  draw g renderer target 8 1 red.group blue.group
  if let s = surface then {
    wgpu.surface.configure g s wgpu.SurfaceConfiguration { device = device, mode = wgpu.EdrLinearP3, width = g.window.width, height = g.window.height, usage = wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
    loop { if let tick = wgpu.tick g then { if tick.drawable then break } else wgpu.wake g }
    let drawable = wgpu.surface.getcurrenttexture g s
    draw g renderer drawable g.window.width g.window.height red.group blue.group
    wgpu.surface.present g s
  }
  print "canvas: samples across two submissions passed\n"
}

fn draw g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, w u32, h u32, red std.wgpu.BindGroup, blue std.wgpu.BindGroup = {
  use std.canvas std.wgpu
  let view = wgpu.texture.createview g target
  var none = arr 1 canvas.Round
  canvas.begin g renderer batch canvas.Screen { f32 w, f32 h, 1 } none[0..0]
  let clip = canvas.clipto (canvas.clipto canvas.Clip { 0, 0, f32 w, f32 h, 0 } 1 0 6 1) 2 0 4 1
  let texel = canvas.Source { 0, 0, 1, 1 }
  for _ in 0..canvas.INSTANCES - 2 {
    canvas.box batch clip canvas.Box { x = 2, w = 1, h = 1 } 0x3C003C0000000000 0
  }
  canvas.image batch clip canvas.Box { x = 1, w = 3, h = 1 } texel red 0
  canvas.image batch clip canvas.Box { x = 4, w = 1, h = 1 } texel blue 0
  canvas.part g renderer batch red view
  canvas.box batch clip canvas.Box { x = 3, w = 1, h = 1 } 0x380000003C000000 0
  canvas.image batch clip canvas.Box { x = 5, w = 3, h = 1 } texel red 0
  canvas.part g renderer batch red view
  let buf = wgpu.device.createbuffer g renderer.device wgpu.BufferDescriptor { 64, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  let enc = wgpu.device.createcommandencoder g renderer.device
  wgpu.commandencoder.copytexturetobuffer g enc wgpu.TexelCopyTextureInfo { texture = target } wgpu.TexelCopyBufferInfo { buf, 0, 256, 1 } wgpu.Extent3D { 8, 1, 1 }
  let cmd = wgpu.commandencoder.finish g enc
  wgpu.queue.submit g renderer.queue cmd
  var px = arr 64 byte
  assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 64 px
  assert load u64 px 8 == 0 && load u64 px 16 == 0x3C00000000004000
  assert load u64 px 24 == 0x3C00000038003C00 && load u64 px 32 == 0x3C003C0000000000
  assert load u64 px 40 == 0x3C00000000004000 && load u64 px 48 == 0
  wgpu.buffer.unmap g buf
  wgpu.buffer.release g buf
  wgpu.commandbuffer.release g cmd
  wgpu.commandencoder.release g enc
  wgpu.textureview.release g view
}

-- Sample alpha on a transparent target. Both instances use the same texture
-- and bind group. Only the placement and premultiplied ink change.
-- Two copies of every contour have the same nonzero fill as one.
-- At 1x, ink covers (.5,22.5)..(4.5,26.5). At 1.5x it covers
-- (17.25,33.75)..(23.25,39.75). Alpha equals overlap width times height.
fn magnifier g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer = {
  use std.outline std.wgpu std.canvas std.wgpu.texture
  var path = std.ui.vector.magnifier ()
  var bytes = arr 4096 byte
  let prepared = try outline.prepare path bytes 0
  let rows = (prepared.end + outline.WIDTH - 1) / outline.WIDTH
  let size = rows * outline.WIDTH * 4
  assert outline.valid bytes[0..size]
  let resource = canvas.picture g renderer (u32 outline.WIDTH) (u32 rows) wgpu.FORMAT_RGBA8UNORM bytes[0..size]
  var duplicate = path
  for c in path.curves { push duplicate.curves c }
  let twice = try outline.prepare duplicate bytes 0
  let twiceh = (twice.end + outline.WIDTH - 1) / outline.WIDTH
  let second = canvas.picture g renderer (u32 outline.WIDTH) (u32 twiceh) wgpu.FORMAT_RGBA8UNORM bytes[0..twiceh * outline.WIDTH * 4]
  var square = outline.Path { }
  assert outline.move square outline.Point { 0, 0 }
  assert outline.line square outline.Point { 4, 0 }
  assert outline.line square outline.Point { 4, 4 }
  assert outline.line square outline.Point { 0, 4 }
  assert outline.close square
  let rect = try outline.prepare square bytes 0
  assert rect.bounds.w == 5 && rect.bounds.h == 5
  let shape = canvas.picture g renderer (u32 outline.WIDTH) 1 wgpu.FORMAT_RGBA8UNORM bytes[0..1024]
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = texture.createview g target
  let clip = canvas.Clip { 0, 0, 96, 64, 0 }
  var none = arr 1 canvas.Round
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1 } none[0..0]
  canvas.contour batch clip 0 0 outline.Bounds { 0, 0, 16, 16 } 0x3C00000000003C00 resource.group 0
  canvas.contour batch clip 32 0 outline.Bounds { 0, 0, 64, 64 } 0x3C0000003C000000 resource.group 0
  canvas.contour batch clip 16 0 outline.Bounds { 0, 0, 16, 16 } 0x3C00000000003C00 second.group 0
  canvas.contour batch clip 0 22 outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shape.group 0
  let strip = canvas.Clip { 0, 44, 8, 49, 0 }
  canvas.contour batch strip (-12000000) 44 outline.Bounds { 0, 0, 16000000, 5 } 0x3C003C003C003C00 shape.group 0
  canvas.part g renderer batch resource.group view
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1.5 } none[0..0]
  batch.cleared = true
  canvas.contour batch clip 11 22 outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shape.group 0
  canvas.part g renderer batch shape.group view
  let buf = wgpu.device.createbuffer g renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var pixels = arr 49152 byte
  snapshot g renderer target buf pixels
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
  diagonals g renderer view
  snapshot g renderer target buf pixels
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
  bows g renderer view
  snapshot g renderer target buf pixels
  checkbows pixels
  wgpu.buffer.release g buf
  wgpu.textureview.release g view
  texture.release g target
  wgpu.bindgroup.release g shape.group
  wgpu.textureview.release g shape.view
  texture.release g shape.texture
  wgpu.bindgroup.release g second.group
  wgpu.textureview.release g second.view
  texture.release g second.texture
  wgpu.bindgroup.release g resource.group
  wgpu.textureview.release g resource.view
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
fn diagonals g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, view std.wgpu.TextureView = {
  use std.canvas std.wgpu
  let clip = canvas.Clip { 0, 0, 96, 64, 0 }
  var shapes = arr 18 canvas.Texture
  var none = arr 1 canvas.Round
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1 } none[0..0]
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
      shapes[i] = canvas.picture g renderer 256 1 wgpu.FORMAT_RGBA8UNORM data
      canvas.contour batch clip (f32 (10 * col)) (f32 (10 * row)) outline.Bounds { 0, 0, 10, 10 } 0x3C003C003C003C00 shapes[i].group 0
    }
  }
  canvas.part g renderer batch shapes[0].group view
  for t in shapes {
    wgpu.bindgroup.release g t.group
    wgpu.textureview.release g t.view
    wgpu.texture.release g t.texture
  }
}

fn snapshot g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, buf std.wgpu.Buffer, pixels view byte = {
  use std.wgpu
  let enc = wgpu.device.createcommandencoder g renderer.device
  wgpu.commandencoder.copytexturetobuffer g enc wgpu.TexelCopyTextureInfo { texture = target } wgpu.TexelCopyBufferInfo { buf, 0, 768, 64 } wgpu.Extent3D { 96, 64, 1 }
  let cmd = wgpu.commandencoder.finish g enc
  wgpu.queue.submit g renderer.queue cmd
  assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 49152 pixels
  wgpu.buffer.unmap g buf
  wgpu.commandbuffer.release g cmd
  wgpu.commandencoder.release g enc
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

fn bows g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, view std.wgpu.TextureView = {
  use std.canvas std.wgpu
  let clip = canvas.Clip { 0, 0, 96, 64, 0 }
  var shapes = arr 14 canvas.Texture
  var none = arr 1 canvas.Round
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1 } none[0..0]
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
      assert prepared.bounds.w == 5 && outline.valid data
      if row == 0 && col == 0 then markformat data
      let i = 2 * row + col
      shapes[i] = canvas.picture g renderer 256 1 wgpu.FORMAT_RGBA8UNORM data
      canvas.contour batch clip (f32 (5 * col)) (f32 (5 * row)) outline.Bounds { 0, 0, 5, 5 } 0x3C003C003C003C00 shapes[i].group 0
    }
  }
  canvas.part g renderer batch shapes[0].group view
  for t in shapes {
    wgpu.bindgroup.release g t.group
    wgpu.textureview.release g t.view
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

-- Use the desktop's actual draw path. The first two quads name one
-- uploaded A at two em sizes. A third instance evicts the first after
-- submitting its queued quads. All four must survive in the target.
-- Three frames replace every letter's older instance. Each frame's
-- quads use only its current weight and can all be submitted together.
fn weights g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer = {
  use sys.desktop.gpu sys.desktop.glyphs std.text.variation std.wgpu std.text std.scene std.canvas
  gpu.scene.renderer = copy renderer
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = wgpu.texture.createview g target
  let batch = ref gpu.batch
  var none = arr 1 canvas.Round
  canvas.begin g gpu.scene.renderer batch canvas.Screen { 96, 64, 1 } none[0..0]
  var row = scene.host.Placed { tree = scene.host.TreeNode { node = scene.Node { kind = scene.GlyphRun } }, clip = canvas.Clip { 0, 0, 96, 64, 0 } }
  row.tree.node = scene.Node { kind = scene.GlyphRun, w = 32, h = 64, textsize = u32 scene.PLACEMENT, em = 14, weight = u32 (variation.coord 550 + variation.ONE), color = 0x3C003C003C003C00 }
  let id = try text.truetype.glyph text.inter.FONT text.face 65
  store row.tree.text 0 scene.Placement { u32 id, 0, 32 * 64 }
  glyphs.draw g row 0 view
  row.x = 16
  row.tree.node.em = 28
  glyphs.draw g row 0 view
  assert batch.count == 2 && batch.groups[0].id != 0 && batch.groups[0].id == batch.groups[1].id
  let first = batch.groups[0].id
  row.x = 96
  glyphs.draw g row 0 view
  assert batch.count == 2
  row.x = 44
  row.tree.node.weight = 0
  glyphs.draw g row 0 view
  assert batch.count == 3 && batch.groups[2].id != first
  row.x = 68
  row.tree.node.weight = u32 (variation.ONE * 2)
  glyphs.draw g row 0 view
  assert batch.cleared && batch.count == 1
  canvas.part g gpu.scene.renderer batch batch.groups[0] view
  let buf = wgpu.device.createbuffer g renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var px = arr 49152 byte
  snapshot g renderer target buf px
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
  row.tree.node.em = 14
  for frame in 0..3 {
    canvas.begin g gpu.scene.renderer batch canvas.Screen { 96, 64, 1 } none[0..0]
    row.tree.node.weight = u32 (variation.coord (400 + frame * 100) + variation.ONE)
    for j in 0..26 {
      let letter = try text.truetype.glyph text.inter.FONT text.face (u32 (65 + j))
      row.x = f32 (3 * j)
      store row.tree.text 0 scene.Placement { u32 letter, 0, 32 * 64 }
      glyphs.draw g row 0 view
    }
    assert !batch.cleared && batch.count == 26
    canvas.part g gpu.scene.renderer batch batch.groups[0] view
  }
  print "canvas: A-Z at weights 400, 500 and 600 each fit in one submission\n"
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

fn root v float -> float = {
  if v <= 0 then return 0
  var r = if v > 1 then v else 1
  for _ in 0..40 { r = (r + v / r) / 2 }
  r
}

-- A box of b's units as a shape in pixels at scale.
fn shape b std.canvas.Box, scale float -> Shape = {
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
  var top = s.y0
  var bottom = s.y1
  let left = x - s.x0
  let right = s.x1 - x
  if left < s.radii[0] then top = s.y0 + s.radii[0] - root (s.radii[0] * s.radii[0] - (s.radii[0] - left) * (s.radii[0] - left))
  if right < s.radii[1] then top = s.y0 + s.radii[1] - root (s.radii[1] * s.radii[1] - (s.radii[1] - right) * (s.radii[1] - right))
  if right < s.radii[2] then bottom = s.y1 - s.radii[2] + root (s.radii[2] * s.radii[2] - (s.radii[2] - right) * (s.radii[2] - right))
  if left < s.radii[3] then bottom = s.y1 - s.radii[3] + root (s.radii[3] * s.radii[3] - (s.radii[3] - left) * (s.radii[3] - left))
  top, bottom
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
fn inset b std.canvas.Box -> std.canvas.Box = {
  var less = std.canvas.Box { x = b.x + b.borderw, y = b.y + b.borderw, w = b.w - 2 * b.borderw, h = b.h - 2 * b.borderw }
  for i in 0..4 { less.radii[i] = if b.radii[i] > b.borderw then b.radii[i] - b.borderw else 0 }
  less
}

-- The largest difference, over the target's pixels, between what is drawn
-- at scale and the area of each pixel it covers: a white box b, or of a
-- box with a border its white border alone, and inside the rounded clip
-- cut when that has a width, the part of each pixel that both cover.
fn worst g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, view std.wgpu.TextureView, buf std.wgpu.Buffer, none std.wgpu.BindGroup, b std.canvas.Box, cut std.canvas.Round, scale f32 -> float = {
  use std.canvas
  var pixels = arr 49152 byte
  var rounds = arr 1 canvas.Round
  rounds[0] = cut
  let clipped = cut.x1 > cut.x0
  let framed = b.borderw > 0
  var drawn = b
  if framed then drawn.border = WHITE
  canvas.begin g renderer batch canvas.Screen { 96, 64, scale } rounds[0..(if clipped then 1 else 0)]
  canvas.box batch canvas.Clip { 0, 0, 96, 64, (if clipped then 1 else 0) } drawn (if framed then 0 else WHITE) 0
  canvas.part g renderer batch none view
  snapshot g renderer target buf pixels
  var outer = shape b (float scale)
  var inner = shape (inset b) (float scale)
  var hole = shape canvas.Box { x = cut.x0, y = cut.y0, w = cut.x1 - cut.x0, h = cut.y1 - cut.y0, radii = cut.radii } (float scale)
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

-- Boxes drawn by the pipeline's own coverage (docs/ui_plan.md 4, step 1).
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

fn boxes g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer = {
  use std.canvas std.wgpu std.wgpu.texture
  let extent = wgpu.Extent3D { 96, 64, 1 }
  let target = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  let view = texture.createview g target
  let buf = wgpu.device.createbuffer g renderer.device wgpu.BufferDescriptor { 49152, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var texel = arr 8 byte
  let none = canvas.picture g renderer 1 1 wgpu.FORMAT_RGBA16FLOAT texel
  var corner = float 0
  for halves in 1..9 {
    let scale = f32 halves * 0.5
    var shapes = arr 23 canvas.Box
    var cuts = arr 23 canvas.Round
    shapes[0] = canvas.Box { x = 1.3, y = 0.85, w = 9.45, h = 6.2 }
    shapes[1] = canvas.Box { x = 0.95, y = 1.25, w = 6.7, h = 6.7 }
    for i in 0..4 { shapes[1].radii[i] = 3.35 }
    shapes[2] = canvas.Box { x = 9.4, y = 1.3, w = 11.2, h = 9.1 }
    shapes[2].radii[0] = 1
    shapes[2].radii[1] = 2.5
    shapes[2].radii[2] = 4
    shapes[3] = shapes[2]
    shapes[3].x = 9.0625
    shapes[3].y = 1.0625
    for k in 0..16 {
      shapes[4 + k] = canvas.Box { x = 1 + f32 k / 16, y = 1 + f32 (k * 5 % 16) / 16, w = 6, h = 6 }
      for i in 0..4 { shapes[4 + k].radii[i] = 1 }
    }
    shapes[20] = canvas.Box { x = 3.3, y = 2.6, w = 0.6, h = 0.45 }
    for i in 0..4 { shapes[20].radii[i] = 0.3 }
    shapes[21] = shapes[3]
    shapes[21].borderw = 1.25
    shapes[22] = canvas.Box { x = 0, y = 0, w = 192, h = 128 }
    cuts[22] = canvas.Round { 3.3, 2.4, 18, 12, arr 4 f32 }
    cuts[22].radii[0] = 4
    cuts[22].radii[1] = 1
    cuts[22].radii[2] = 2.5
    var most = arr 7 float
    for c in 0..23 {
      let d = worst g renderer target view buf none.group shapes[c] cuts[c] scale
      let of = if c < 2 then c else if c < 4 then 2 else if c < 20 then 3 else c - 16
      if d > most[of] then most[of] = d
      if d > corner then corner = d
    }
    print "canvas: boxes at " halves " halves of a pixel to a unit: off the area by at most " (int (most[0] * 100000)) " (square), " (int (most[1] * 100000)) " (disc), " (int (most[2] * 100000)) " (four radii), " (int (most[3] * 100000)) " (radius 1 at 16 places), " (int (most[4] * 100000)) " (under a pixel), " (int (most[5] * 100000)) " (border), " (int (most[6] * 100000)) " (rounded clip) hundred-thousandths\n"
  }
  assert corner < CORNER
  print "canvas: box coverage at 8 scales: within " (int (corner * 100000)) " hundred-thousandths of the area\n"
  var pixels = arr 49152 byte
  var cut = arr 1 canvas.Round
  cut[0] = canvas.Round { 30, 2, 50, 22, arr 4 f32 }
  for i in 0..4 { cut[0].radii[i] = 8 }
  for halves in 1..5 {
    let scale = f32 halves * 0.5
    var last = float 0
    for k in 0..21 {
      var disc = canvas.Box { x = 10 + f32 k * 0.1, y = 4, w = 12, h = 12 }
      for i in 0..4 { disc.radii[i] = 6 }
      canvas.begin g renderer batch canvas.Screen { 96, 64, scale } cut[0..0]
      canvas.box batch canvas.Clip { 0, 0, 96, 64, 0 } disc 0x3C003C003C003C00 0
      canvas.part g renderer batch none.group view
      snapshot g renderer target buf pixels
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
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1 } cut
  let all = canvas.Clip { 0, 0, 96, 64, 0 }
  var framed = canvas.Box { x = 2, y = 2, w = 20, h = 10, border = 0x3C003C0000000000, borderw = 2 }
  for i in 0..4 { framed.radii[i] = 3 }
  canvas.box batch all framed 0x3C00000000003C00 0
  var inside = all
  inside.round = 1
  canvas.box batch inside canvas.Box { x = 26, y = 0, w = 30, h = 30 } 0x3C003C003C003C00 0
  canvas.part g renderer batch none.group view
  snapshot g renderer target buf pixels
  assert load u64 pixels (768 * 3 + 10 * 8) == 0x3C003C0000000000 && load u64 pixels (768 * 6 + 12 * 8) == 0x3C00000000003C00
  assert load u64 pixels (768 * 10 + 3 * 8) == 0x3C003C0000000000 && load u64 pixels (768 * 12 + 12 * 8) == 0
  assert load u64 pixels (768 * 2 + 30 * 8) == 0 && load u64 pixels (768 * 12 + 40 * 8) == 0x3C003C003C003C00
  assert load u64 pixels (768 * 12 + 28 * 8) == 0 && load u64 pixels (768 * 21 + 49 * 8) == 0
  print "canvas: a border inside a box's edge over its fill, and a rounded clip, passed\n"
  var strip = arr 96 byte
  store strip 80 WHITE
  let atlas = canvas.picture g renderer 12 1 wgpu.FORMAT_RGBA16FLOAT strip
  canvas.begin g renderer batch canvas.Screen { 96, 64, 1 } cut[0..0]
  canvas.image batch all canvas.Box { x = 2, y = 2, w = 4, h = 4 } canvas.Source { 10.99995, 0, 0.00004, 1 } atlas.group 0
  canvas.part g renderer batch none.group view
  snapshot g renderer target buf pixels
  assert load u64 pixels (768 * 4 + 4 * 8) == WHITE
  print "canvas: a source narrower than a texel read that texel, not the next\n"
  wgpu.bindgroup.release g atlas.group
  wgpu.textureview.release g atlas.view
  texture.release g atlas.texture
  wgpu.bindgroup.release g none.group
  wgpu.textureview.release g none.view
  texture.release g none.texture
  wgpu.buffer.release g buf
  wgpu.textureview.release g view
  texture.release g target
}
