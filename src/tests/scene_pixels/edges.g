-- Draw the same visible corner and border first with a nearby off-screen
-- edge, then with that edge over sixteen million units away. Adjoining
-- boxes share display pixel 13 at 1.5x through all three paint paths.
fn wide g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, axis int, way int, far bool, border bool = {
  use std.scene std.scene.store std.paint
  let scale = f32 1.5
  let screen = paint.Screen { f32 W, f32 H, scale }
  let clip = paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 }
  store.clearnodes 0
  let offset = if way == 1 then f32 0 else f32 8
  let ox = if axis == 0 then 0.4 + offset else f32 0.4
  let oy = if axis == 1 then 0.4 + offset else f32 0.4
  put { id = 1, kind = scene.Group, x = ox, y = oy } ""
  var list = arr 512 byte
  var end = 0
  for i in 0..2 {
    let span = if i == 1 then f32 8 else if far then f32 16777216 else f32 48
    let start = (if i == 0 then 8 - span else f32 8) - offset
    var n = scene.Node { kind = scene.Box, x = (if axis == 0 then start else 2), y = (if axis == 1 then start else 2), w = (if axis == 0 then span else 12), h = (if axis == 1 then span else 12), color = (if i == 0 then WHITE else u64 0x3C003C0000000000) }
    if border && i == 0 then {
      n.radii = scene.round 3
      n.border = 1
      n.bordercolor = 0x3C00000000003C00
    }
    end = scene.list.add list end n ""
    if way == 0 then {
      n.id = u32 (i + 2)
      n.parent = 1
      put n ""
    }
  }
  if way == 1 then {
    put { id = 2, parent = 1, kind = scene.Canvas, w = 30, h = 30 } ""
    assert store.list 0 2 list[0..end] 0 end == scene.NoReason
  }
  if way == 2 then {
    paint.begin g screen frame.rounds[0..0]
    scene.list.draw g clip ox oy list[0..end] 0 target.view
  } else {
    place 57 scale
    store.draw g fonts frame screen target.view
  }
  paint.part g target.view
  let bytes = if far then actual[0..BYTES] else expected[0..BYTES]
  assert paint.sdr.capture g target bytes
  if far then same way
  if !border then {
    let x = if axis == 0 then 12 else 8
    let y = if axis == 1 then 12 else 8
    assert load u64 bytes ((y * W + x) * 8) == WHITE
  }
}

-- Adjacent groups, embedded cells and canvases clip their children at
-- 13.5 device pixels. Their boxes and their draw-time clips meet at 14.
-- Supply the one-texel pictures the frame would receive from sync.
-- A pointer just past the logical join still reaches its second side,
-- even though the first side draws one third of a unit farther.
fn clips g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, axis int, way int = {
  use std.scene std.paint
  let red = u64 0x3C00000000003C00
  let blue = u64 0x3C003C0000000000
  scene.store.clearnodes 0
  var textures = arr 2 paint.Texture
  for i in 0..2 {
    let across = f32 (1 + i * 8)
    let w = if axis == 0 then f32 8 else f32 12
    let h = if axis == 1 then f32 8 else f32 12
    var n = scene.Node { id = u32 (1 + i), kind = scene.Group, x = (if axis == 0 then across else 1), y = (if axis == 1 then across else 1), w = w, h = h }
    var box = scene.Node { kind = scene.Box, w = w, h = h, color = (if i == 0 then red else blue) }
    if way == 1 then {
      n.kind = scene.Cell
      n.cell = u32 (20 + i)
    } else if way >= 2 then n.kind = scene.Canvas
    n.flags = scene.NODE_INPUT
    put n ""
    if way == 0 then {
      box.id = u32 (3 + i)
      box.parent = n.id
      put box ""
    } else if way == 1 then {
      box.id = 1
      box.flags = scene.NODE_INPUT
      scene.store.clearnodes (i + 1)
      assert scene.store.put (i + 1) box "" 0 scene.NoReason == scene.NoReason
      scene.store.mounts[i + 1] = scene.store.Mount { 0, u16 n.id }
    } else if way == 2 then {
      var list = arr 192 byte
      let end = scene.list.add list 0 box ""
      assert scene.store.list 0 n.id list[0..end] 0 end == scene.NoReason
    } else {
      var texel = arr 8 byte
      store texel 0 box.color
      textures[i] = paint.picture g 1 1 std.wgpu.FORMAT_RGBA16FLOAT texel
      assert scene.store.texture 0 { id = n.id, texture = n.id, w = 1, h = 1 } 1 == scene.NoReason
      let slot = scene.store.nodes[scene.store.node 0 n.id].texture - 1
      scene.store.showngroups[0][slot] = textures[i].group
    }
  }
  place 58 1.5
  let hit = scene.store.pick frame (if axis == 0 then 9.125 else 4) (if axis == 1 then 9.125 else 4) (-1)
  assert hit >= 0
  let row = ref frame.rows[hit].tree
  assert (if axis == 0 then row.visx else row.visy) == 9
  scene.store.draw g fonts frame paint.Screen { f32 W, f32 H, 1.5 } target.view
  paint.part g target.view
  assert paint.sdr.capture g target actual[0..BYTES]
  for i in 12..16 {
    let x = if axis == 0 then i else 6
    let y = if axis == 1 then i else 6
    assert load u64 actual ((y * W + x) * 8) == (if i < 14 then red else blue)
  }
  for i in 1..3 { scene.store.mounts[i] = scene.store.Mount { } }
  if way == 3 then for i in 0..2 { paint.release g textures[i] }
}

-- Each shadow moves a distant edge back to pixel 5. Four quarter-black
-- Plus Darker draws subtract all of white without taking a group target.
fn shadows g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target = {
  use std.scene std.paint
  scene.store.clearnodes 0
  put { id = 1, kind = scene.Box, w = 8, h = 8, color = WHITE } ""
  for i in 0..4 {
    let id = u32 (2 + i * 2)
    put { id = id, kind = scene.Group, order = 1, blend = scene.PlusDarker } ""
    var n = scene.Node { id = id + 1, parent = id, kind = scene.Box, flags = scene.NODE_PIXEL_SHADOW, x = 5592407, w = 1, h = 8, color = 0x3400000000000000 }
    n.source[0] = -16777216
    put n ""
  }
  place 59 3
  assert frame.scopen == 4 && frame.targetbytes == 0
  scene.store.draw g fonts frame paint.Screen { f32 W, f32 H, 3 } target.view
  paint.part g target.view
  assert paint.sdr.capture g target actual[0..BYTES]
  for x in 4..9 {
    assert load u64 actual ((W + x) * 8) == (if x >= 5 && x < 8 then BLACK else WHITE)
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
    for i in 0..3 { store.make i }
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    for axis in 0..2 {
      for way in 0..3 {
        for border in 0..2 {
          for far in 0..2 { wide g fonts target axis way (far != 0) (border != 0) }
        }
      }
      for way in 0..4 { clips g fonts target axis way }
    }
    shadows g fonts target
    print "scene_pixels: wide edges, borders and clips matched on both axes\n"
  }
}
