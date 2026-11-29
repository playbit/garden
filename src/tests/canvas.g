-- The same two submissions to an offscreen texture and a window drawable.
-- ./run.sh display=800x600 incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/canvas.g.bin
global batch std.canvas.Batch

fn main = std.wgpu.runsurface { g surface =>
  let adapter = try std.wgpu.requestadapter g
  let device = try std.wgpu.adapter.requestdevice g adapter
  let queue = std.wgpu.device.getqueue g device
  var renderer = std.canvas.start g device queue std.wgpu.FORMAT_RGBA16FLOAT
  magnifier g renderer
  weights g renderer
  var pixel = arr 8 byte
  store pixel 0 (u64 0x3C00000000004000)
  let red = std.canvas.picture g renderer 1 1 std.wgpu.FORMAT_RGBA16FLOAT pixel
  store pixel 0 (u64 0x3C003C0000000000)
  let blue = std.canvas.picture g renderer 1 1 std.wgpu.FORMAT_RGBA16FLOAT pixel
  let target = std.wgpu.device.createtexture g device std.wgpu.TextureDescriptor { std.wgpu.Extent3D { 8, 1, 1 }, std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  draw g renderer target 8 1 red.group blue.group
  if let s = surface then {
    std.wgpu.surface.configure g s std.wgpu.SurfaceConfiguration { device = device, mode = std.wgpu.EdrLinearP3, width = g.window.width, height = g.window.height, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
    loop { if let tick = std.wgpu.tick g then { if tick.drawable then break } else std.wgpu.wake g }
    let drawable = std.wgpu.surface.getcurrenttexture g s
    draw g renderer drawable g.window.width g.window.height red.group blue.group
    std.wgpu.surface.present g s
  }
  print "canvas: samples across two submissions passed\n"
}

fn draw g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, w u32, h u32, red std.wgpu.BindGroup, blue std.wgpu.BindGroup = {
  let view = std.wgpu.texture.createview g target
  std.canvas.begin g renderer batch std.canvas.Screen { w, h, 2, 0 }
  let clip = std.canvas.clipto (std.canvas.clipto std.canvas.Clip { 0, 0, int w, int h } 1 0 6 1) 2 0 4 1
  let texel = std.canvas.Clip { 0, 0, 1, 1 }
  for i in 0..std.canvas.INSTANCES - 2 { std.canvas.rect batch clip 2 0 1 1 0x3C003C0000000000 0 }
  std.canvas.image batch clip 1 0 3 1 texel red 0
  std.canvas.image batch clip 4 0 1 1 texel blue 0
  std.canvas.part g renderer batch red view
  std.canvas.rect batch clip 3 0 1 1 0x380000003C000000 0
  std.canvas.image batch clip 5 0 3 1 texel red 0
  std.canvas.part g renderer batch red view
  let buf = std.wgpu.device.createbuffer g renderer.device std.wgpu.BufferDescriptor { 64, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
  let enc = std.wgpu.device.createcommandencoder g renderer.device
  std.wgpu.commandencoder.copytexturetobuffer g enc std.wgpu.TexelCopyTextureInfo { texture = target } std.wgpu.TexelCopyBufferInfo { buf, 0, 256, 1 } std.wgpu.Extent3D { 8, 1, 1 }
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g renderer.queue cmd
  var px = arr 64 byte
  assert std.wgpu.buffer.mapasync g buf std.wgpu.MAP_READ 0 64 px
  assert load u64 px 8 == 0 && load u64 px 16 == 0x3C00000000004000
  assert load u64 px 24 == 0x3C00000038003C00 && load u64 px 32 == 0x3C003C0000000000
  assert load u64 px 40 == 0x3C00000000004000 && load u64 px 48 == 0
  std.wgpu.buffer.unmap g buf
  std.wgpu.buffer.release g buf
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.commandencoder.release g enc
  std.wgpu.textureview.release g view
}

-- Sample alpha on a transparent target. Both instances use the same texture
-- and bind group. Only the placement and premultiplied ink change.
-- Two copies of every contour have the same nonzero fill as one.
-- At 1x, ink covers (.5,22.5)..(4.5,26.5). At 1.5x it covers
-- (17.25,33.75)..(23.25,39.75). Alpha equals overlap width times height.
fn magnifier g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer = {
  var path = std.ui.vector.magnifier ()
  var bytes = arr 4096 byte
  let prepared = try std.outline.prepare path bytes 0
  let rows = (prepared.end + std.outline.WIDTH - 1) / std.outline.WIDTH
  let size = rows * std.outline.WIDTH * 4
  assert std.outline.valid bytes[0..size]
  let resource = std.canvas.picture g renderer (u32 std.outline.WIDTH) (u32 rows) std.wgpu.FORMAT_RGBA8UNORM bytes[0..size]
  var duplicate = path
  for c in path.curves { push duplicate.curves c }
  let twice = try std.outline.prepare duplicate bytes 0
  let twiceh = (twice.end + std.outline.WIDTH - 1) / std.outline.WIDTH
  let second = std.canvas.picture g renderer (u32 std.outline.WIDTH) (u32 twiceh) std.wgpu.FORMAT_RGBA8UNORM bytes[0..twiceh * std.outline.WIDTH * 4]
  var square = std.outline.Path { }
  assert std.outline.move square std.outline.Point { 0, 0 }
  assert std.outline.line square std.outline.Point { 4, 0 }
  assert std.outline.line square std.outline.Point { 4, 4 }
  assert std.outline.line square std.outline.Point { 0, 4 }
  assert std.outline.close square
  let rect = try std.outline.prepare square bytes 0
  assert rect.bounds.w == 5 && rect.bounds.h == 5
  let shape = std.canvas.picture g renderer (u32 std.outline.WIDTH) 1 std.wgpu.FORMAT_RGBA8UNORM bytes[0..1024]
  let extent = std.wgpu.Extent3D { 96, 64, 1 }
  let target = std.wgpu.device.createtexture g renderer.device std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  let view = std.wgpu.texture.createview g target
  let clip = std.canvas.Clip { 0, 0, 96, 64 }
  std.canvas.begin g renderer batch std.canvas.Screen { 96, 64, 2, 0 }
  std.canvas.contour batch clip 0 0 16 16 0x3C00000000003C00 resource.group 0
  std.canvas.contour batch clip 32 0 64 64 0x3C0000003C000000 resource.group 0
  std.canvas.contour batch clip 16 0 16 16 0x3C00000000003C00 second.group 0
  std.canvas.contour batch clip 0 22 5 5 0x3C003C003C003C00 shape.group 0
  let strip = std.canvas.Clip { 0, 44, 8, 49 }
  let origin = 0 - 3000000000
  std.canvas.contour batch strip origin 44 4000000000 5 0x3C003C003C003C00 shape.group 0
  std.canvas.part g renderer batch resource.group view
  std.canvas.begin g renderer batch std.canvas.Screen { 96, 64, 3, 0 }
  batch.cleared = true
  std.canvas.contour batch clip 11 22 5 5 0x3C003C003C003C00 shape.group 0
  std.canvas.part g renderer batch shape.group view
  let buf = std.wgpu.device.createbuffer g renderer.device std.wgpu.BufferDescriptor { 49152, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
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
  std.wgpu.buffer.release g buf
  std.wgpu.textureview.release g view
  std.wgpu.texture.release g target
  std.wgpu.bindgroup.release g shape.group
  std.wgpu.textureview.release g shape.view
  std.wgpu.texture.release g shape.texture
  std.wgpu.bindgroup.release g second.group
  std.wgpu.textureview.release g second.view
  std.wgpu.texture.release g second.texture
  std.wgpu.bindgroup.release g resource.group
  std.wgpu.textureview.release g resource.view
  std.wgpu.texture.release g resource.texture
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
  let clip = std.canvas.Clip { 0, 0, 96, 64 }
  var shapes = arr 18 std.canvas.Texture
  std.canvas.begin g renderer batch std.canvas.Screen { 96, 64, 2, 0 }
  for row in 0..3 {
    let d = f32 (row + 1) * 0.25
    let mid = (8 + d) * 0.5
    for col in 0..6 {
      let flipped = col >= 3
      let left = if flipped then f32 8 else f32 0
      let right = 8 - left
      var p = std.outline.Path { }
      assert std.outline.move p std.outline.Point { left, 0 }
      assert std.outline.line p std.outline.Point { right, 0 }
      assert std.outline.line p std.outline.Point { right, d }
      if col % 3 == 1 then assert std.outline.line p std.outline.Point { (if flipped then 8 - mid else mid), mid }
      if col % 3 == 2 then {
        for i in 0..17 {
          let x = mid + 0.125 - f32 i * 0.015625
          assert std.outline.line p std.outline.Point { (if flipped then 8 - x else x), 2 * mid - x }
        }
      }
      assert std.outline.line p std.outline.Point { (if flipped then 8 - d else d), 8 }
      assert std.outline.line p std.outline.Point { left, 8 }
      assert std.outline.close p
      var data = arr 1024 byte
      let prepared = try std.outline.prepare p data 0
      assert prepared.bounds.w == 10 && prepared.bounds.h == 10
      let i = 6 * row + col
      shapes[i] = std.canvas.picture g renderer 256 1 std.wgpu.FORMAT_RGBA8UNORM data
      std.canvas.contour batch clip (10 * col) (10 * row) 10 10 0x3C003C003C003C00 shapes[i].group 0
    }
  }
  std.canvas.part g renderer batch shapes[0].group view
  for t in shapes {
    std.wgpu.bindgroup.release g t.group
    std.wgpu.textureview.release g t.view
    std.wgpu.texture.release g t.texture
  }
}

fn snapshot g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, buf std.wgpu.Buffer, pixels view byte = {
  let enc = std.wgpu.device.createcommandencoder g renderer.device
  std.wgpu.commandencoder.copytexturetobuffer g enc std.wgpu.TexelCopyTextureInfo { texture = target } std.wgpu.TexelCopyBufferInfo { buf, 0, 768, 64 } std.wgpu.Extent3D { 96, 64, 1 }
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g renderer.queue cmd
  assert std.wgpu.buffer.mapasync g buf std.wgpu.MAP_READ 0 49152 pixels
  std.wgpu.buffer.unmap g buf
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.commandencoder.release g enc
}

-- Opposing bow-tie edges, both parameterized in ascending y. The last
-- cases include two intersections on the same monotone pair and a
-- horizontal tangent at each endpoint of opposing arcs.
type Bow = rec a std.outline.Curve, b std.outline.Curve

fn bow row int -> Bow = {
  var a = std.outline.Curve { std.outline.Point { 0, 0 }, std.outline.Point { 2, 2 }, std.outline.Point { 4, 4 } }
  var b = std.outline.Curve { std.outline.Point { 4, 0 }, std.outline.Point { 2, 2 }, std.outline.Point { 0, 4 } }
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
    a.b = std.outline.Point { 0.875, 3.5 }
    b.b = std.outline.Point { 3.25, 1.25 }
  }
  if row == 5 then {
    a.b = std.outline.Point { 3.5, 1.25 }
    a.c.x = 3.75
    b.a.x = 0.25
    b.b = std.outline.Point { 0.5, 2.75 }
    b.c.x = 4
  }
  if row == 6 then {
    a.b = std.outline.Point { 3, 0 }
    b.b = std.outline.Point { 3, 4 }
  }
  Bow { a, b }
}

fn arc path ref std.outline.Path, b std.outline.Point, c std.outline.Point, subdivide bool = {
  if subdivide then {
    let left, right = std.outline.split std.outline.Curve { path.pen, b, c } 0.5
    assert std.outline.quad path left.b left.c
    assert std.outline.quad path right.b right.c
  } else assert std.outline.quad path b c
}

fn bows g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, view std.wgpu.TextureView = {
  let clip = std.canvas.Clip { 0, 0, 96, 64 }
  var shapes = arr 14 std.canvas.Texture
  std.canvas.begin g renderer batch std.canvas.Screen { 96, 64, 2, 0 }
  for row in 0..7 {
    let edges = bow row
    for col in 0..2 {
      var p = std.outline.Path { }
      assert std.outline.move p edges.a.a
      arc (ref p) edges.a.b edges.a.c (col == 1)
      assert std.outline.line p edges.b.c
      arc (ref p) edges.b.b edges.b.a (col == 1)
      assert std.outline.close p
      var data = arr 1024 byte
      let prepared = try std.outline.prepare p data 0
      assert prepared.bounds.w == 5 && std.outline.valid data
      if row == 0 && col == 0 then markformat data
      let i = 2 * row + col
      shapes[i] = std.canvas.picture g renderer 256 1 std.wgpu.FORMAT_RGBA8UNORM data
      std.canvas.contour batch clip (5 * col) (5 * row) 5 5 0x3C003C003C003C00 shapes[i].group 0
    }
  }
  std.canvas.part g renderer batch shapes[0].group view
  for t in shapes {
    std.wgpu.bindgroup.release g t.group
    std.wgpu.textureview.release g t.view
    std.wgpu.texture.release g t.texture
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
  for k in 0..18 {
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
  sys.desktop.gpu.scene.renderer = copy renderer
  let extent = std.wgpu.Extent3D { 96, 64, 1 }
  let target = std.wgpu.device.createtexture g renderer.device std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  let view = std.wgpu.texture.createview g target
  let batch = ref sys.desktop.gpu.batch
  std.canvas.begin g sys.desktop.gpu.scene.renderer batch std.canvas.Screen { 96, 64, 2, 0 }
  var row = std.scene.host.Placed { tree = std.scene.host.TreeNode { node = std.scene.Node { kind = std.scene.GlyphRun } }, clip = std.canvas.Clip { 0, 0, 96, 64 } }
  row.tree.node = std.scene.Node { kind = std.scene.GlyphRun, w = 32, h = 64, textsize = u32 std.scene.PLACEMENT, srcw = 14, srch = u32 (std.text.variation.coord 550 + std.text.variation.ONE), color = 0x3C003C003C003C00 }
  let id = try std.text.truetype.glyph std.text.fontbytes std.text.face 65
  store row.tree.text 0 std.scene.Placement { u32 id, 0, 32 * 64 }
  sys.desktop.glyphs.draw g row 0 view
  row.x = 16
  row.tree.node.srcw = 28
  sys.desktop.glyphs.draw g row 0 view
  assert batch.count == 2 && batch.groups[0].id != 0 && batch.groups[0].id == batch.groups[1].id
  let first = batch.groups[0].id
  row.x = 96
  sys.desktop.glyphs.draw g row 0 view
  assert batch.count == 2
  row.x = 44
  row.tree.node.srch = 0
  sys.desktop.glyphs.draw g row 0 view
  assert batch.count == 3 && batch.groups[2].id != first
  row.x = 68
  row.tree.node.srch = u32 (std.text.variation.ONE * 2)
  sys.desktop.glyphs.draw g row 0 view
  assert batch.cleared && batch.count == 1
  std.canvas.part g sys.desktop.gpu.scene.renderer batch batch.groups[0] view
  let buf = std.wgpu.device.createbuffer g renderer.device std.wgpu.BufferDescriptor { 49152, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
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
  row.tree.node.srcw = 14
  for frame in 0..3 {
    std.canvas.begin g sys.desktop.gpu.scene.renderer batch std.canvas.Screen { 96, 64, 2, 0 }
    row.tree.node.srch = u32 (std.text.variation.coord (400 + frame * 100) + std.text.variation.ONE)
    for j in 0..26 {
      let letter = try std.text.truetype.glyph std.text.fontbytes std.text.face (u32 (65 + j))
      row.x = 3 * j
      store row.tree.text 0 std.scene.Placement { u32 letter, 0, 32 * 64 }
      sys.desktop.glyphs.draw g row 0 view
    }
    assert !batch.cleared && batch.count == 26
    std.canvas.part g sys.desktop.gpu.scene.renderer batch batch.groups[0] view
  }
  print "canvas: A-Z at weights 400, 500 and 600 each fit in one submission\n"
}
