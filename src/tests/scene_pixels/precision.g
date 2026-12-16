-- ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_pixels/precision.g.bin
-- run: scene_pixels: the four boxes shared their edges and the distant packet matched its direct glyph through all three painters

-- A scroll just below a half-pixel tie. Both axes of four abutting
-- rectangles round the common edge to 6 on a 1.5x screen. Do the same
-- in the scene and through both painters of the same display list.
fn precise g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target = {
  use std.paint
  let scroll = f32 (-0.6666666865348816)
  let scale = f32 1.5
  let screen = paint.Screen { f32 W, f32 H, scale }
  let clip = paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 }
  var colors = arr 4 u64
  colors[0] = 0x3C00000000003C00
  colors[1] = 0x3C0000003C000000
  colors[2] = 0x3C003C0000000000
  colors[3] = WHITE
  var list = arr 1024 byte
  for way in 0..3 {
    use std.scene std.scene.store
    store.clearnodes 0
    put { id = 1, kind = scene.Group, scrollx = scroll, scrolly = scroll } ""
    var end = 0
    for i in 0..4 {
      var n = scene.Node { kind = scene.Box, x = f32 (2 + i % 2 * 3), y = f32 (2 + i / 2 * 3), w = 3, h = 3, color = colors[i] }
      end = scene.list.add list end n ""
      n.id = u32 (i + 2)
      n.parent = 1
      if way == 0 then put n ""
    }
    if way == 1 then {
      put { id = 2, parent = 1, kind = scene.Canvas, w = 20, h = 20 } ""
      assert store.list 0 2 list[0..end] 0 end == scene.NoReason
    }
    if way == 2 then {
      paint.begin g screen frame.rounds[0..0]
      scene.list.draw g clip scroll scroll list[0..end] 0 target.view
    } else {
      place 55 scale
      store.draw g fonts frame screen target.view
    }
    paint.part g target.view
    assert paint.sdr.capture g target actual[0..BYTES]
    for y in 2..11 {
      for x in 2..11 {
        let i = (if x >= 6 then 1 else 0) + (if y >= 6 then 2 else 0)
        if load u64 actual ((y * W + x) * 8) != colors[i] then {
          print "scene_pixels: join of " way " at " x "," y "\n"
          panic "scene_pixels: fractional scroll opened a seam\n"
        }
      }
    }
  }
}

-- A large negative packet origin is cancelled by a positive 26.6
-- placement. Group, canvas and local list must place the ink at the
-- same snapped baseline as a painter drawing the glyph directly.
fn distant g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, r ref std.text.Run = {
  use std.scene std.paint std.ui.latin std.text
  let screen = paint.Screen { f32 W, f32 H, 1 }
  let clip = paint.Clip { 0, 0, f32 W, f32 H, 0 }
  let weight = u32 (r.coord + text.variation.ONE)
  var small = arr 12 byte
  var huge = arr 12 byte
  let gid = u32 r.glyphs[0].id
  store small 0 scene.Placement { gid, 0, 0 }
  store huge 0 scene.Placement { gid, 1073741312, 1073741568 }
  paint.begin g screen frame.rounds[0..0]
  paint.glyphs.run g text.Inter clip 8 12 latin.EM weight WHITE small 0 target.view
  paint.part g target.view
  assert paint.sdr.capture g target expected[0..BYTES]
  let origin = f32 0.4
  var list = arr 256 byte
  var n = scene.Node { kind = scene.GlyphRun, x = -16777200, y = -16777200, w = 16777216, h = 16777216, em = latin.EM, weight = weight, color = WHITE, resource = text.fontname, textsize = 12 }
  let end = scene.list.add list 0 n huge
  n.id = 2
  n.parent = 1
  for way in 0..3 {
    scene.store.clearnodes 0
    put { id = 1, kind = scene.Group, x = origin, y = origin } ""
    if way == 0 then put n huge else if way == 1 then {
      put { id = 2, parent = 1, kind = scene.Canvas, w = 32, h = 32 } ""
      assert scene.store.list 0 2 list[0..end] 0 end == scene.NoReason
    }
    if way == 2 then {
      paint.begin g screen frame.rounds[0..0]
      scene.list.draw g clip origin origin list[0..end] 0 target.view
    } else {
      place 56 1
      scene.store.draw g fonts frame screen target.view
    }
    paint.part g target.view
    assert paint.sdr.capture g target actual[0..BYTES]
    same way
  }
}

-- A shadow with no rounded width or height draws no quad. Even a
-- neighbouring box inside its blur needs no opacity-group texture.
fn emptyshadows = {
  for axis in 0..2 {
    use std.scene
    scene.store.clearnodes 0
    put { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = 0x3800000000000000 } ""
    put { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = (if axis == 0 then 0.25 else 4), h = (if axis == 1 then 0.25 else 4), blur = 4, color = WHITE } ""
    put { id = 3, parent = 1, kind = scene.Box, x = 4, y = 4, w = 3, h = 3, color = WHITE } ""
    place 62 1
    assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[2].fade == 0.5
  }
}

fn main startup cap Mailbox = {
  use std.wgpu
  wgpu.run startup { g =>
    use std.scene.store std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    store.make 0
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    var r = std.text.shape LETTERS (std.ui.latin.medium ())
    emptyshadows ()
    precise g fonts target
    distant g fonts target (ref r)
    print "scene_pixels: the four boxes shared their edges and the distant packet matched its direct glyph through all three painters\n"
  }
}
