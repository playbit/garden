-- tests.scenefx: the effect paint and its one entry, a shimmer
-- (cell/scene.h, SCENE_PAINT_EFFECT; std.fx), in this program's own
-- cell: records put into scene 0 of std.scene.store, placed into a
-- frame at a tick, drawn with std.paint onto a target of binary16,
-- whose pixels are read back as they are. The display's tick is a 64th
-- of a second here and the shimmer's wave 128 units long, one length a
-- second: a band's middle is at twice the tick, and every 128 from it.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/scenefx.g.bin
-- run: scenefx: an effect not of the catalog, a shimmer's numbers out of their ranges, an effect or a seed without the paint, the paint with a blur, on a group, an outline and a run of a color font, and a box's or a run's draw of it in a display list were refused
-- run: scenefx: a shimmering box was its color's box times the wave at every pixel, with a band at its middle, past it and at its edge, the same pixels a period later, after it was put again and for a seed of a half: frame <n>
-- run: scenefx: a shimmer kept the display ticking while it showed, one for each that did, two boxes showing one band where it is, and not with bands as what is between them, with a color of no alpha inside a border that showed, out of the frame's clip or under a group at no opacity
-- run: scenefx: under a group at a half a shimmering box was at half the wave, in the group's picture too, at two pixels a unit the band was at the same unit, and a border was not the wave's
-- run: scenefx: a shimmering run of two glyphs was its color's run times the wave at each of <n> inked pixels, and so it was between boxes of a color and one that shimmers
-- run: scenefx: a wave half as long, of which a length passes in twice the time, had its band a quarter as far on and half as wide, and the next band a length after it
-- run: scenefx: a wave whose length passes in 64.64 ticks passed in 65: the same pixels 65 ticks on, and others 64 on; one whose length passes in an eighth of a tick passed in one
-- run: scenefx: of what still moved an effect was counted apart: one of one for a box that shimmers, two of two for two, and one of two for one that moves by a curve
-- run: scenefx: a frame drawn again after its scene's clock went on 31 ticks, of twice the time each, was the pixels it was, and a frame placed then was others
global frame std.scene.store.Frame

const W int = 128
const H int = 64

-- The frame's pixels, those of the frame kept to compare with, and
-- those of the shimmer half a crossing in.
global px arr 65536 byte

global kept arr 65536 byte
global mid arr 65536 byte

const HALF u64 = 0x3800000000000000
const RED u64 = 0x3C00
const OPAQUE u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00

-- The shimmer the test draws but where it says otherwise: a wave of
-- WAVE units, a length a second, a quarter of the color's alpha between
-- bands and all of it at a band's middle.
const LOW float = 0.25

const HIGH float = 1.0
const WAVE float = 128

-- Pixel x, y's alpha as the target has it, and as the frame kept had
-- it.
fn alpha x int, y int -> float = std.scene.store.unhalf (load u64 px[0..65536] (y * 1024 + x * 8) >> 48)

fn was x int, y int -> float = std.scene.store.unhalf (load u64 kept[0..65536] (y * 1024 + x * 8) >> 48)
fn near a float, b float -> bool = a > b - 0.002 && a < b + 0.002
fn put n std.scene.Node -> bool = std.scene.store.put 0 n "" 0 std.scene.NoReason == std.scene.NoReason
fn why n std.scene.Node -> std.scene.RefusalReason = std.scene.store.put 0 n "" 0 std.scene.NoReason

-- The f32 whose binary32 bits are v: a NaN, which no literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scenefx: FAILED: no f32 of bits\n"

-- A shimmer's four numbers.
fn numbers period f32, wave f32, low f32, high f32 -> arr 4 f32 = {
  var n = arr 4 f32
  n[0] = period
  n[1] = wave
  n[2] = low
  n[3] = high
  n
}

-- The box the test shimmers: 64 by 16 from 8, 8, white, the shimmer
-- above with that seed.
fn box id u32, seed u32 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Box, x = 8, y = 8, w = 64, h = 16, color = WHITE, paint = std.scene.EffectPaint, effect = std.scene.EFFECT_SHIMMER, seed = seed, source = numbers 1 (f32 WAVE) (f32 LOW) (f32 HIGH) }

-- The part of a color's alpha the wave leaves at pixel x, measured at
-- its centre, with a band's middle at mid, in pixels at a pixel a
-- unit.
fn band x int, mid float -> float = {
  var off = float x + 0.5 - mid
  if off < 0 then off = -off
  off = off - WAVE * float (int (off / WAVE))
  if off > WAVE / 2 then off = WAVE - off
  let far = off / (WAVE / 4)
  LOW + (HIGH - LOW) * (if far < 1 then 1 - far else 0)
}

-- How many pixels of rows y0 to y1 are not the kept frame's times the
-- wave with a band's middle at mid, and how many of them the kept
-- frame inked.
fn amiss y0 int, y1 int, mid float -> int, int = {
  var wrong = 0
  var inked = 0
  for y in y0..y1 {
    for x in 0..W {
      if was x y > 0.002 then inked = inked + 1
      if !near (alpha x y) (was x y * band x mid) then wrong = wrong + 1
    }
  }
  wrong, inked
}

-- Whether the frame's pixels are those kept (mid), byte for byte.
fn asmid -> bool = {
  for i in 0..65536 { if px[i] != mid[i] then return false }
  true
}

-- The frame's pixels as one number, what two runs of the test compare:
-- each byte after 65,599 times the bytes before it, modulo 2^31 - 1.
fn hash -> int = {
  var h = 0
  for i in 0..65536 { h = (h * 65599 + int px[i]) % 2147483647 }
  h
}

global draws arr 1024 byte

-- How many pixels the run inked.
global runink int = 0

-- What the store refuses of an effect, and that it takes the box the
-- frames below draw. A color font's run is tried with a font the test
-- tells the store of and a glyph of it: taken with its color, refused
-- with an effect. A canvas's list is taken with a box of a color and
-- refused with the same box of an effect.
fn refusals = {
  use std.scene std.scene.store
  var n = box 1 0
  assert why n == scene.NoReason
  n.effect = 2
  assert why n == scene.BadSource
  n.effect = 0
  assert why n == scene.BadSource
  n = box 1 0
  n.source = numbers 0.1 128 0 1
  assert why n == scene.BadSource
  n.source = numbers 65 128 0 1
  assert why n == scene.BadSource
  n.source = numbers 1 0.5 0 1
  assert why n == scene.BadSource
  n.source = numbers 1 70000 0 1
  assert why n == scene.BadSource
  n.source = numbers 1 128 (-0.1) 1
  assert why n == scene.BadSource
  n.source = numbers 1 128 0 1.5
  assert why n == scene.BadSource
  n.source = numbers 1 128 1.5 1
  assert why n == scene.BadSource
  n.source = numbers 1 128 0 (-0.1)
  assert why n == scene.BadSource
  n.source = numbers (bits 0x7FC00000) 128 0 1
  assert why n == scene.BadNumber
  n.source = numbers 0.125 65536 0 1
  assert why n == scene.NoReason
  n.source = numbers 64 1 1 0
  assert why n == scene.NoReason
  n = box 1 0
  n.paint = scene.ColorPaint
  n.source = numbers 0 0 0 0
  assert why n == scene.BadKind
  n.effect = 0
  n.seed = 7
  assert why n == scene.BadKind
  n.seed = 0
  assert why n == scene.NoReason
  n = box 1 0
  n.blur = 2
  assert why n == scene.BadKind
  n = box 1 0
  n.reserved[0] = 1
  assert why n == scene.BadKind
  n = box 1 0
  n.reserved[1] = 1
  assert why n == scene.BadKind
  n = box 1 0
  n.kind = scene.Group
  n.color = 0
  assert why n == scene.BadKind
  n.kind = scene.Outline
  n.color = WHITE
  assert why n == scene.BadKind
  var name = arr 32 byte
  name[0] = 1
  store.resources[0].used = true
  store.resources[0].r = store.Resource { kind = u32 scene.ColorFontResource, hash = name }
  store.resources[0].sent[0] = true
  store.resourcecount = 1
  store.colorbases[0][0] = 2
  let one = encode scene.Placement { 1, 0, 0 }
  var run = scene.Node { id = 2, kind = scene.GlyphRun, w = 60, h = 40, color = WHITE, em = 32, resource = name, textsize = u32 scene.PLACEMENT }
  assert store.put 0 run one[0..scene.PLACEMENT] 0 scene.NoReason == scene.NoReason
  run.paint = scene.EffectPaint
  run.effect = scene.EFFECT_SHIMMER
  run.source = numbers 1 128 0 1
  assert store.put 0 run one[0..scene.PLACEMENT] 0 scene.NoReason == scene.BadSource
  assert store.delete 0 2
  store.resources[0].used = false
  store.resources[0].r = store.Resource { }
  store.resources[0].sent[0] = false
  store.resourcecount = 0
  store.colorbases[0][0] = 0
  assert put scene.Node { id = 3, kind = scene.Canvas, w = 64, h = 16 }
  var draw = box 0 0
  draw.paint = scene.ColorPaint
  draw.effect = 0
  draw.source = numbers 0 0 0 0
  var end = scene.list.add draws[0..1024] 0 draw ""
  assert end > 0 && store.list 0 3 draws[0..1024] 0 end == scene.NoReason
  end = scene.list.add draws[0..1024] 0 (box 0 0) ""
  assert end > 0 && store.list 0 3 draws[0..1024] 0 end == scene.BadKind
  assert listedrun false == scene.NoReason && listedrun true == scene.BadKind
  assert store.delete 0 3 && store.delete 0 1
  print "scenefx: an effect not of the catalog, a shimmer's numbers out of their ranges, an effect or a seed without the paint, the paint with a blur, on a group, an outline and a run of a color font, and a box's or a run's draw of it in a display list were refused\n"
}

-- What the store says of a list for canvas 3 of one draw, a run of
-- one glyph of the bundled face, of the effect paint when shaded: a
-- run's draw has no check of an effect's numbers after the paint's.
fn listedrun shaded bool -> std.scene.RefusalReason = {
  use std.scene std.text
  text.fontinit ()
  let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 "H"[0])
  let one = encode scene.Placement { u32 glyph, 0, i32 (32 * 64) }
  var n = scene.Node { kind = scene.GlyphRun, x = 4, y = 4, w = 60, h = 40, color = WHITE, em = 32, weight = u32 (text.variation.coord 400 + text.variation.ONE), resource = text.fontname }
  if shaded then {
    n.paint = scene.EffectPaint
    n.effect = scene.EFFECT_SHIMMER
    n.source = numbers 1 (f32 WAVE) (f32 LOW) (f32 HIGH)
  }
  let end = scene.list.add draws[0..1024] 0 n one[0..scene.PLACEMENT]
  assert end > 0
  scene.store.list 0 3 draws[0..1024] 0 end
}

-- A run of two glyphs, 60 by 40 from 40, 20, of that paint, at that
-- place among its siblings.
fn run shaded bool, order u32 = {
  use std.scene std.text
  text.fontinit ()
  let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 "H"[0])
  var places = buffer 64 byte
  for i in 0..2 {
    let one = encode scene.Placement { u32 glyph, i32 (i * 24 * 64), i32 (32 * 64) }
    for b in one { push places b }
  }
  var n = scene.Node { id = 1, kind = scene.GlyphRun, order = order, x = 40, y = 20, w = 60, h = 40, color = WHITE, em = 32, weight = u32 (text.variation.coord 400 + text.variation.ONE), resource = text.fontname, textsize = u32 places.len }
  if shaded then {
    n.paint = scene.EffectPaint
    n.effect = scene.EFFECT_SHIMMER
    n.source = numbers 1 (f32 WAVE) (f32 LOW) (f32 HIGH)
  }
  assert scene.store.put 0 n places[0..places.len] 0 scene.NoReason == scene.NoReason
}

const STEPS int = 27

-- The display's tick of frame step, and its pixels a unit.
fn tick step int -> u64 = if step == 2 || step == 6 then 52 else if step == 3 then 4 else if step == 4 then 84 else if step == 14 then 10 else if step == 19 then 24 else if step == 21 then 85 else if step == 22 then 84 else if step == 23 then 90 else if step == 24 then 100 else if step > 24 then 131 else if step >= 16 && step < 20 then 35 else 20

fn scale step int -> f32 = if step == 14 then 2 else 1

-- The scene of frame step.
fn before step int = {
  use std.scene.store std.scene
  if step == 0 then {
    var n = box 1 0
    n.paint = scene.ColorPaint
    n.effect = 0
    n.source = numbers 0 0 0 0
    assert put n
  } else if step == 1 then assert put (box 1 0) else if step == 5 then {
    assert store.delete 0 1 && put (box 1 0)
  } else if step == 6 then assert put (box 1 0x80000000) else if step == 7 then {
    var n = box 1 0
    n.source = numbers 1 128 0.5 0.5
    assert put n
  } else if step == 8 then {
    var n = box 1 0
    n.color = 0x00003C003C003C00
    n.border = 2
    n.bordercolor = WHITE
    assert put n
  } else if step == 9 then {
    var n = box 1 0
    n.x = 200
    assert put n
  } else if step == 10 then {
    assert put (box 1 0)
    var n = box 2 0
    n.x = 200
    assert put n
  } else if step == 11 then {
    var n = box 2 0
    n.x = 40
    n.y = 32
    assert put n
  } else if step == 12 then {
    assert store.delete 0 2 && store.delete 0 1
    assert put scene.Node { id = 10, kind = scene.Group, flags = scene.NODE_OPACITY }
    var n = box 1 0
    n.parent = 10
    assert put n
  } else if step == 13 then {
    assert put scene.Node { id = 10, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
    var n = box 2 0
    n.parent = 10
    n.order = 1
    n.y = 16
    assert put n
  } else if step == 14 then {
    assert store.delete 0 10
    var n = box 1 0
    n.x = 4
    n.y = 4
    n.w = 32
    n.h = 8
    assert put n
  } else if step == 15 then {
    var n = box 1 0
    n.border = 2
    n.bordercolor = OPAQUE | RED
    assert put n
  } else if step == 16 then {
    assert store.delete 0 1
    run false 0
  } else if step == 17 then run true 0 else if step == 18 then {
    run true 1
    var n = box 2 0
    n.order = 2
    n.y = 0
    n.h = 4
    assert put n
    assert put scene.Node { id = 3, kind = scene.Box, x = 104, y = 4, w = 16, h = 4, color = WHITE }
    assert put scene.Node { id = 4, kind = scene.Box, order = 3, x = 104, y = 60, w = 16, h = 4, color = WHITE }
  } else if step == 19 then {
    assert store.delete 0 4 && store.delete 0 3 && store.delete 0 2 && store.delete 0 1
    var n = box 1 0
    n.source = numbers 2 64 (f32 LOW) (f32 HIGH)
    assert put n
  } else if step == 20 then {
    var n = box 1 0
    n.source = numbers 1.01 128 (f32 LOW) (f32 HIGH)
    assert put n
  } else if step == 23 then {
    var n = box 1 0
    n.source = numbers 1.01 128 (f32 LOW) (f32 HIGH)
    n.x = 24
    n.curve = scene.Linear
    n.duration = 2000
    assert put n
  } else if step == 24 then assert put (box 1 0) else if step == 25 then store.setperiod 31250000 else if step == 26 then store.setperiod 15625000
}

-- What frame step showed. A band's middle is at twice the tick: at 40,
-- the box's own, at tick 20 (steps 1, 5, 10) and a period later (4),
-- past the box at 104 (2), where a seed of a half brings it back to 40
-- (6), and at the box's edge, 8 (3). A second box shows the same band
-- at 40, where its own edge is (11). Two boxes that overlap under the
-- group are its picture, which begins at 8, 8: where one alone is,
-- half the wave (13). At two pixels a unit and tick 10 the middle is
-- at unit 20, between pixels 39 and 40, and the band 32 units either
-- side of it (14). The run has a band's middle at 70 (17). A box of
-- the painter's own pipeline, the run, a shimmering box and another of
-- the painter's own, drawn in that order in one part, are each as they
-- are alone (18). A wave of 64 units of which a length passes in two
-- seconds has a band's middle at 12 at tick 24, three sixteenths of a
-- length on, the band 16 either side of it, and the next 64 on (19).
-- A wave whose length passes in 1.01 seconds, 64.64 ticks, passes in
-- 65: at tick 20 a band's middle is 20 65ths of a length on, between
-- pixels 39 and 40 (20), the frame 65 ticks on is that one byte for
-- byte (21), and the one 64 ticks on is not (22). A length that
-- passes in less than half a tick passes in one: the wave is where it
-- was at every tick.
fn after step int = {
  use std.scene.store
  if step == 0 then {
    assert near (alpha 40 12) 1 && near (alpha 4 12) 0 && store.stillmoving == 0
    kept = px
  } else if step == 1 then {
    let wrong, inked = amiss 0 H 40
    assert wrong == 0 && inked == 64 * 16
    assert near (alpha 39 12) 0.98828125 && near (alpha 40 12) 0.98828125 && near (alpha 8 12) 0.26171875 && near (alpha 71 12) 0.26171875
    assert store.stillmoving == 1
    mid = px
  } else if step == 2 then {
    let wrong, _ = amiss 0 H 104
    assert wrong == 0 && near (alpha 8 12) LOW && near (alpha 71 12) LOW
  } else if step == 3 then {
    let wrong, _ = amiss 0 H 8
    assert wrong == 0 && near (alpha 8 12) 0.98828125 && near (alpha 40 12) LOW
  } else if step == 4 || step == 5 then assert asmid () else if step == 6 then {
    assert asmid ()
    print "scenefx: a shimmering box was its color's box times the wave at every pixel, with a band at its middle, past it and at its edge, the same pixels a period later, after it was put again and for a seed of a half: frame " (hash ()) "\n"
  } else if step == 7 then {
    assert near (alpha 8 12) 0.5 && near (alpha 40 12) 0.5 && store.stillmoving == 0
  } else if step == 8 then {
    for x in 10..70 { assert alpha x 12 == 0 }
    assert near (alpha 8 12) 1 && near (alpha 9 12) 1 && near (alpha 70 12) 1 && near (alpha 71 12) 1 && near (alpha 40 9) 1
    assert store.stillmoving == 0
  } else if step == 9 then {
    assert near (alpha 40 12) 0 && store.stillmoving == 0 && store.effects == 0
  } else if step == 10 then {
    assert asmid () && store.stillmoving == 1 && store.effects == 1
  } else if step == 11 then {
    assert store.stillmoving == 2 && store.effects == 2 && near (alpha 40 12) 0.98828125 && near (alpha 40 40) 0.98828125 && near (alpha 56 40) 0.61328125 && near (alpha 72 40) LOW
  } else if step == 12 then {
    assert near (alpha 40 12) 0 && store.stillmoving == 0
    print "scenefx: a shimmer kept the display ticking while it showed, one for each that did, two boxes showing one band where it is, and not with bands as what is between them, with a color of no alpha inside a border that showed, out of the frame's clip or under a group at no opacity\n"
  } else if step == 13 then {
    assert frame.scopen == 1 && frame.scopes[0].used && store.stillmoving == 2
    assert near (alpha 40 10) 0.494140625 && near (alpha 8 10) 0.130859375 && near (alpha 40 30) 0.494140625
  } else if step == 14 then {
    assert near (alpha 40 12) 0.994140625 && near (alpha 39 12) 0.994140625 && near (alpha 8 12) 0.630859375 && near (alpha 71 12) 0.630859375 && near (alpha 40 7) 0
  } else if step == 15 then {
    assert near (alpha 8 8) 1 && near (alpha 9 16) 1 && near (alpha 40 16) 0.98828125 && near (alpha 12 16) 0.35546875
    print "scenefx: under a group at a half a shimmering box was at half the wave, in the group's picture too, at two pixels a unit the band was at the same unit, and a border was not the wave's\n"
  } else if step == 16 then {
    kept = px
    assert store.stillmoving == 0
  } else if step == 17 then {
    let wrong, inked = amiss 0 H 70
    assert wrong == 0 && inked > 200 && store.stillmoving == 1
    runink = inked
  } else if step == 18 then {
    let wrong, _ = amiss 8 60 70
    assert wrong == 0 && store.stillmoving == 2 && near (alpha 40 2) 0.30859375 && near (alpha 110 6) 1 && near (alpha 110 62) 1 && near (alpha 110 2) 0
    print "scenefx: a shimmering run of two glyphs was its color's run times the wave at each of " runink " inked pixels, and so it was between boxes of a color and one that shimmers\n"
  } else if step == 19 then {
    assert near (alpha 12 12) 0.9765625 && near (alpha 11 12) 0.9765625 && near (alpha 20 12) 0.6015625 && near (alpha 28 12) LOW && near (alpha 44 12) LOW && near (alpha 68 12) 0.6484375
    assert store.stillmoving == 1
    print "scenefx: a wave half as long, of which a length passes in twice the time, had its band a quarter as far on and half as wide, and the next band a length after it\n"
  } else if step == 20 then {
    assert near (alpha 39 12) 0.997314453125 && near (alpha 8 12) 0.276123046875 && store.stillmoving == 1
    mid = px
    let least = std.fx.pack std.scene.EFFECT_SHIMMER (numbers 0.125 128 (f32 LOW) (f32 HIGH)) 0 7 1.0
    assert least[0] == 0
  } else if step == 21 then assert asmid () else if step == 22 then {
    assert !asmid ()
    print "scenefx: a wave whose length passes in 64.64 ticks passed in 65: the same pixels 65 ticks on, and others 64 on; one whose length passes in an eighth of a tick passed in one\n"
  } else if step == 23 then {
    assert store.stillmoving == 2 && store.effects == 1
    print "scenefx: of what still moved an effect was counted apart: one of one for a box that shimmers, two of two for two, and one of two for one that moves by a curve\n"
  } else if step == 24 then mid = px else if step == 25 then assert asmid () else if step == 26 then {
    assert !asmid ()
    print "scenefx: a frame drawn again after its scene's clock went on 31 ticks, of twice the time each, was the pixels it was, and a frame placed then was others\n"
  }
}

-- A frame of scene 0 at that tick and scale, read back; or, again, the
-- frame placed last drawn once more after the scene's clock went on to
-- that tick (and, before 25, the display's period changed), as a
-- compositor draws the frame a window shows for its picture when a
-- later one is under way.
fn shows g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, id int, when u64, scale f32, again bool = {
  use std.scene.store std.paint
  if again then store.advance 0 when else {
    store.open frame id scale 1 1
    store.advance 0 when
    store.place frame 0 paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 } 0
    frame.drawn = frame.rows.len
  }
  store.draw g fonts frame paint.Screen { f32 W, f32 H, scale } target.view
  paint.part g target.view
  if !paint.sdr.capture g target px[0..65536] then panic "scenefx: FAILED: the frame was not read back\n"
}

-- The frames the test shows, one after another: main draws each from
-- one place, since what draws a frame is compiled into every place
-- that calls it, and is large.
fn main = {
  use std.wgpu
  wgpu.run { g =>
    use std.scene.store std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    store.make 0
    store.setperiod 15625000
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    refusals ()
    for step in 0..STEPS {
      before step
      shows g fonts target (step + 1) (tick step) (scale step) (step == 25)
      after step
    }
  }
}
