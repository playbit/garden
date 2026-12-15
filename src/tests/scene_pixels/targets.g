-- A 1x inspector picture of a frozen 2x frame. Half-unit edges of that
-- display remain half a picture pixel, including a wide box's near edge.
fn picture g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target = {
  use std.paint std.scene
  let clip = paint.Clip { 0, 0, f32 W, f32 H, 0 }
  let screen = paint.Screen { f32 W, f32 H, 1 }
  scene.store.clearnodes 0
  put { id = 1, kind = scene.Group, x = 8.25, y = 8.25 } ""
  put { id = 2, parent = 1, kind = scene.Box, x = -16777216, y = -16777216, w = 16777216, h = 16777216, color = WHITE } ""
  put { id = 3, kind = scene.Box, x = 20.25, y = 10.25, w = 4, h = 3, color = WHITE } ""
  place 60 2
  paint.begin g screen frame.rounds[0..0]
  paint.box clip { x = -1, y = -1, w = 9.5, h = 9.5 } WHITE 0
  paint.box clip { x = 20.5, y = 10.5, w = 4, h = 3 } WHITE 0
  paint.part g target.view
  assert paint.sdr.capture g target expected[0..BYTES]
  scene.store.draw g fonts frame screen target.view
  paint.part g target.view
  assert paint.sdr.capture g target actual[0..BYTES]
  same 60
}

-- A 213-unit tile at 1.5x ends at device pixel 319.5. Use a 9-unit
-- tile on the shorter vertical axis. Both the root tile and a program
-- painting its own display list round the clip to the box's edge.
fn tiles g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, axis int, local bool = {
  use std.scene.store std.scene std.paint
  let scale = f32 1.5
  let screen = paint.Screen { f32 W, f32 H, scale }
  let split = if axis == 0 then f32 213 else f32 9
  let red = u64 0x3C00000000003C00
  let blue = u64 0x3C003C0000000000
  store.open frame 61 scale 1 1
  if local then paint.begin g screen frame.rounds[0..0]
  for i in 0..2 {
    let w = if axis == 0 then split else f32 12
    let h = if axis == 1 then split else f32 12
    let x = if axis == 0 then f32 i * split else f32 0
    let y = if axis == 1 then f32 i * split else f32 0
    let clip = paint.Clip { x, y, x + w, y + h, 0 }
    var n = scene.Node { kind = scene.Box, w = w, h = h, color = (if i == 0 then red else blue) }
    if local then {
      var list = arr 192 byte
      let end = scene.list.add list 0 n ""
      scene.list.draw g clip x y list[0..end] 0 target.view
    } else {
      n.id = 1
      n.flags = scene.NODE_INPUT
      store.clearnodes i
      assert store.put i n "" 0 scene.NoReason == scene.NoReason
      store.advance i 61
      store.place frame i clip (u32 i)
    }
  }
  if !local then {
    frame.drawn = frame.rows.len
    frame.above = frame.drawn
    let pick = store.pick frame (if axis == 0 then split + 0.125 else 4) (if axis == 1 then split + 0.125 else 4) (-1)
    assert pick >= 0 && frame.rows[pick].slot == 1
    let tree = ref frame.rows[pick].tree
    assert (if axis == 0 then tree.visx else tree.visy) == split
    store.draw g fonts frame screen target.view
  }
  paint.part g target.view
  assert paint.sdr.capture g target actual[0..BYTES]
  let join = if axis == 0 then 320 else 14
  for i in join - 2..join + 2 {
    let x = if axis == 0 then i else 6
    let y = if axis == 1 then i else 6
    assert load u64 actual ((y * W + x) * 8) == (if i < join then red else blue)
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
    for i in 0..2 { store.make i }
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    picture g fonts target
    for axis in 0..2 {
      tiles g fonts target axis false
      tiles g fonts target axis true
    }
    print "scene_pixels: the 1x picture matched the 2x frame in scene units and root tiles and local lists shared both screen edges\n"
  }
}
