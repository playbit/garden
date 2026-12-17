-- At three scales, a row sent in three packets against all sixty
-- placements in one painter draw. The group scrolls by half a unit
-- each way. A frozen frame keeps the row it was placed with.
-- ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_pixels.g.bin
-- run: scene_pixels: three retained and three canvas packets matched one draw at 1, 1.5 and 2 pixels per unit, at rest and scrolled half a unit; invalid row ids and canvas offsets used their own first placements

const W int = 768
const H int = 64
const BYTES int = W * H * 8
const BLACK u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00
const LETTERS str = "illillillillillillillillillillillillillillillillillillillill"

global frame std.scene.store.Frame
global actual arr BYTES byte
global expected arr BYTES byte

fn put n std.scene.Node, payload str = {
  assert std.scene.store.put 0 n payload 0 std.scene.NoReason == std.scene.NoReason
}

-- The row starts five units across and seven down on the display.
-- Each packet has only its own bounds and its own signed placements.
fn packets r ref std.text.Run, shift f32, named u32 = {
  put { id = 1, kind = std.scene.Group, x = 3, y = 3 } ""
  put { id = 2, parent = 1, kind = std.scene.Group, x = 2, y = 4, scrollx = shift, scrolly = shift } ""
  for j in 0..3 {
    use std.ui.latin
    latin.placed = 0
    let l, t, w, h = latin.bounded r 0 (j * 20) ((j + 1) * 20) latin.LINE
    let n = std.scene.Node { id = u32 (10 + j), parent = 2, kind = std.scene.GlyphRun, rowfirst = (if j == 1 then named else 10), x = f32 l, y = f32 t, w = f32 w, h = f32 h, em = latin.EM, weight = u32 (r.coord + std.text.variation.ONE), color = BLACK, resource = std.text.fontname, textsize = u32 latin.placed }
    put n latin.placements[0..latin.placed]
  }
}

fn place id int, scale f32 = {
  use std.scene.store
  store.open frame id scale 1 1
  store.advance 0 (u64 id)
  store.place frame 0 std.paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 } 0
  frame.drawn = frame.rows.len
}

-- No retained records in the reference. Position each glyph directly
-- from the shaped run's design-unit origin and the first snapped pen.
-- The same placements at every weight. For 13.75 units of black
-- medium text Engine paints 617 at 1x and 1.5x, 610 at 2x.
fn reference g ref std.wgpu.Gpu, target std.paint.sdr.Target, r ref std.text.Run, scale f32, shift f32, color u64 = {
  use std.ui.latin std.paint std.text
  var all = arr 720 byte
  let base = latin.LINE / 2 + latin.RISE
  let px = (5.0 + float shift) * float scale
  let py = (7.0 + float base + float shift) * float scale
  let x = float (int (px + 0.5)) / float scale
  let y = float (int (py + 0.5)) / float scale
  for i in 0..60 {
    let a = r.glyphs[i]
    store all (i * std.scene.PLACEMENT) std.scene.Placement { u32 a.id, i32 (latin.fixed (a.pen + a.dx)), i32 (-latin.fixed a.dy) }
  }
  paint.begin g paint.Screen { f32 W, f32 H, scale } frame.rounds[0..0]
  let coord = if color == WHITE then r.coord else text.variation.coord (if scale == 2 then 610 else 617)
  paint.glyphs.run g text.Inter paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 } x y latin.EM (u32 (coord + text.variation.ONE)) color all 0 target.view
  paint.part g target.view
  assert paint.sdr.capture g target expected[0..BYTES]
}

-- A missing id, a group and a run of another parent each fall back
-- to the packet's own first placement. The scene has no id 4097.
-- The first packet is far to the right. Its quarter-unit placement
-- still moves packet 11 on screen by a quarter unit at 1x.
fn fallbacks r ref std.text.Run = {
  use std.ui.latin std.scene std.text
  latin.placed = 0
  let l, t, w, h = latin.bounded r 0 20 40 latin.LINE
  let g = try decode scene.Placement latin.placements[0..scene.PLACEMENT]
  let x = 5.0 + float l + float g.x / 64.0
  let y = 7.0 + float t + float g.y / 64.0
  put { id = 13, parent = 1, kind = scene.GlyphRun, x = 400, w = f32 w, h = f32 h, em = latin.EM, weight = u32 (r.coord + text.variation.ONE), resource = text.fontname, textsize = 12 } latin.placements[0..12]
  put { id = 14, parent = 2, kind = scene.Group } ""
  var names = arr 5 u32
  names[1] = 4097
  names[2] = 14
  names[3] = 13
  names[4] = 0xFFFFFFFF
  for i in 0..names.len {
    packets r 0 names[i]
    place (30 + i) 1.5
    var found = false
    for j in 0..frame.drawn {
      let row = ref frame.rows[j]
      if row.tree.node.id == 11 then {
        assert row.x == 5.0 + float l + scene.store.pixelshift x 1.5 / 1.5 && row.y == 7.0 + float t + scene.store.pixelshift y 1.5 / 1.5
        found = true
      }
    }
    assert found
  }
  packets r 0 10
  var anchor = arr 12 byte
  store anchor 0 scene.Placement { 1, 16, 0 }
  put { id = 10, parent = 2, kind = scene.GlyphRun, x = scene.UNIT_MAX, w = 8, h = 16, em = latin.EM, weight = u32 (r.coord + text.variation.ONE), resource = text.fontname, textsize = 12 } anchor
  place 37 1
  var checked = false
  for j in 0..frame.drawn {
    if frame.rows[j].tree.node.id == 11 then {
      assert frame.rows[j].x == 5.0 + float l - 0.25
      checked = true
    }
  }
  assert checked
}

-- Two boxes touch at display x=9, under different parents. At 1.5x
-- rounding each parent's origin first would put their adjoining edges
-- one pixel apart. Retarget both groups and check the join in motion.
fn joined g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target = {
  use std.scene std.scene.store
  store.clearnodes 0
  store.setperiod 10000000
  put { id = 1, kind = scene.Group, x = 0.25 } ""
  put { id = 2, kind = scene.Group, x = 0.5 } ""
  put { id = 3, parent = 1, kind = scene.Box, y = 2, w = 8.75, h = 6, color = 0x3C00000000003C00 } ""
  put { id = 4, parent = 2, kind = scene.Box, x = 8.5, y = 2, w = 12, h = 6, color = 0x3C003C0000000000 } ""
  for i in 0..5 {
    if i == 1 then {
      put { id = 1, kind = scene.Group, x = 1.25, curve = scene.Linear, duration = 40 } ""
      put { id = 2, kind = scene.Group, x = 1.5, curve = scene.Linear, duration = 40 } ""
    }
    place (50 + i) 1.5
    let left = ref frame.rows[1].tree
    let right = ref frame.rows[3].tree
    if left.x + left.node.w != right.x then {
      print "scene_pixels: moving boxes in frame " i " at " (int (left.x * 64)) "," (int (right.x * 64)) " (26.6), width " (int (left.node.w * 64)) "\n"
      panic "scene_pixels: boxes separated in the scene\n"
    }
    if i == 1 && !(right.x > 9 && right.x < 10) then {
      print "scene_pixels: box at " (int (right.x * 64)) " (26.6) at first moving frame\n"
      panic "scene_pixels: expected an intermediate position\n"
    }
    let edge = int (float right.x * 1.5 + 0.5)
    store.draw g fonts frame std.paint.Screen { f32 W, f32 H, 1.5 } target.view
    std.paint.part g target.view
    assert std.paint.sdr.capture g target actual[0..BYTES]
    for x in 3..28 {
      let off = (6 * W + x) * 8
      let color = load u64 actual off
      let want = if x < edge then u64 0x3C00000000003C00 else u64 0x3C003C0000000000
      if color != want then {
        print "scene_pixels: frame " i " pixel " x ",6 at edge " edge ": got " color " want " want "\n"
        panic "scene_pixels: wrong colour at shared edge\n"
      }
    }
  }
}

-- Check every binary16 channel of the captured image.
fn same i int = {
  var ink = 0
  for j in 0..BYTES {
    if expected[j] != 0 then ink = ink + 1
    if actual[j] != expected[j] then {
      print "scene_pixels: frame " i " pixel " (j / 8 % W) "," (j / 8 / W) " byte " (j % 8) " actual " actual[j] " reference " expected[j] "\n"
      panic "scene_pixels: pixels differ\n"
    }
  }
  assert ink != 0
}

-- Obtain the actual kit commands. A box before the line makes its
-- first command's offset differ from the start of the list.
fn canvasbytes ink u64 -> int = {
  use std.ui std.scene
  ui.drawat = 0
  ui.drawns[0] = ui.Drawn { }
  ui.draw.box 0 0 0 0 0 WHITE
  let _ = ui.draw.text 0 0 LETTERS ink
  ui.drawat = -1
  let end = ui.drawns[0].len
  var off = scene.NODE_BYTES
  for _ in 0..3 {
    let n = try decode scene.Node ui.drawbytes[off..off + scene.NODE_BYTES]
    assert n.kind == scene.GlyphRun && n.rowfirst == u32 (scene.NODE_BYTES + 1) && int n.textsize == 20 * scene.PLACEMENT
    off = off + (scene.NODE_BYTES + int n.textsize + 15) / 16 * 16
  }
  assert off == end
  end
}

-- Render exactly those commands in a retained canvas or locally.
fn canvaspaint g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, end int, scale f32, shift f32, local bool = {
  use std.scene std.paint std.ui
  let screen = paint.Screen { f32 W, f32 H, scale }
  let clip = paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 }
  if local then {
    paint.begin g screen frame.rounds[0..0]
    scene.list.draw g clip (5 + shift) (7 + shift) ui.drawbytes[0..end] 0 target.view
  } else {
    put { id = 1, kind = scene.Group, x = 3, y = 3, scrollx = shift, scrolly = shift } ""
    put { id = 2, parent = 1, kind = scene.Canvas, x = 2, y = 4, w = 380, h = 26 } ""
    assert scene.store.list 0 2 ui.drawbytes[0..end] 0 end == scene.NoReason
    place 39 scale
    scene.store.draw g fonts frame screen target.view
  }
  paint.part g target.view
  assert paint.sdr.capture g target actual[0..BYTES]
}

-- A box, the first command's payload, a forward offset and a huge
-- offset each render the middle packet exactly as a fresh row does.
fn canvases g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, r ref std.text.Run = {
  use std.scene std.ui
  scene.store.clearnodes 0
  var end = 0
  for ink in 0..2 {
    let color = if ink == 0 then WHITE else BLACK
    end = canvasbytes color
    for i in 0..6 {
      let scale = 1 + f32 (i / 2) / 2
      let shift = if i % 2 == 0 then f32 0 else f32 (-0.5)
      reference g target r scale shift color
      for way in 0..2 {
        canvaspaint g fonts target end scale shift (way != 0)
        same i
      }
    }
  }
  let off = scene.NODE_BYTES + (scene.NODE_BYTES + 20 * scene.PLACEMENT + 15) / 16 * 16
  var n = try decode scene.Node ui.drawbytes[off..off + scene.NODE_BYTES]
  var words = arr 5 u32
  words[1] = 1
  words[2] = u32 (2 * scene.NODE_BYTES + 1)
  words[3] = u32 end
  words[4] = 0xFFFFFFFF
  for i in 0..words.len {
    n.rowfirst = words[i]
    store ui.drawbytes off n
    for way in 0..2 {
      canvaspaint g fonts target end 1.5 0 (way != 0)
      if i == 0 && way == 0 then for j in 0..BYTES { expected[j] = actual[j] }
      same i
    }
  }
}

-- The paint adjustment is independent of alpha. Light and large
-- text retain the exact supplied coordinate, including intermediate
-- values that do not correspond to an integral design weight.
-- The right tip of the circumflex crosses the packet edge at weight 617.
-- The dollar descends farther at 400 than at either 350 or 494.
fn weights = {
  use std.text.variation std.text std.scene.list std.ui.latin
  var accent = text.shape "Î" (latin.medium ())
  latin.placed = 0
  let left, _, width, _ = latin.boundsat (ref accent) 0 0 1 latin.LINE (13 * 64)
  latin.placed = 0
  assert left + width >= 5
  var dollar = text.shape "$" (variation.coord 350)
  let _, top, _, height = latin.boundsat (ref dollar) 0 0 1 latin.LINE (19 * 64)
  latin.placed = 0
  assert top + height >= 18
  let medium = u32 (variation.coord 500 + variation.ONE)
  assert list.inkweight text.Inter medium 26 0x3800000000000000 == u32 (variation.coord 617 + variation.ONE)
  assert list.inkweight text.Inter medium 39 BLACK == u32 (variation.coord 558 + variation.ONE)
  assert list.inkweight text.Inter medium 13 0x3C00340034003400 == u32 (variation.coord 554 + variation.ONE)
  assert list.inkweight text.Inter medium 13 0x3C00000040000000 == u32 (variation.coord 536 + variation.ONE)
  assert list.inkweight text.Inter 32768 13 BLACK == 32768
  assert list.inkweight text.Inter 17345 52 BLACK == 17345
  assert list.inkweight text.Inter 17345 26 WHITE == 17345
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
    weights ()
    assert r.glyphs.len == 60 && r.glyphs[0].dx == 0 && r.glyphs[0].dy == 0
    for i in 0..6 {
      let scale = 1 + f32 (i / 2) / 2
      let shift = if i % 2 == 0 then f32 0 else f32 (-0.5)
      packets (ref r) shift 10
      place (i + 1) scale
      put { id = 2, parent = 1, kind = std.scene.Group, x = 22, y = 14 } ""
      store.draw g fonts frame paint.Screen { f32 W, f32 H, scale } target.view
      paint.part g target.view
      assert paint.sdr.capture g target actual[0..BYTES]
      reference g target (ref r) scale shift BLACK
      same i
    }
    fallbacks (ref r)
    canvases g fonts target (ref r)
    joined g fonts target
    assert store.snap (-0.75) 1 == -1 && store.snap (-0.5) 1 == 0
    print "scene_pixels: three retained and three canvas packets matched one draw at 1, 1.5 and 2 pixels per unit, at rest and scrolled half a unit; invalid row ids and canvas offsets used their own first placements\n"
  }
}
