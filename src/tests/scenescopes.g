-- tests.scenescopes: a group's opacity and its rounded clip (cell/scene.h,
-- "Scopes"), in this program's own cell: records put into scene 0 of
-- std.scene.store, placed into a frame, drawn with std.paint onto a
-- target of binary16, whose pixels are read back as they are.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/scenescopes.g.bin
-- run: scenescopes: two half-opaque boxes that overlap under a half-opaque group were one picture at half, and two that do not were each drawn at half with no picture
-- run: scenescopes: a group's rounded clip cut its corners, its radii of 1000 cut to half its side, one inside another cut what the other left, and one inside two was a picture that all three cut, for the pointer too
-- run: scenescopes: a frame with no such group made no target, and an opacity on a box, a group's color beyond its alpha and the radii of a group that does not clip were refused
-- run: scenescopes: at two pixels a unit the group's picture began at its own pixel and was drawn where the group is
-- run: scenescopes: a group at a half with a box over another, inside a rounded clip, and one that clips to its own corners too, were cut by each clip once: every pixel within <n> ten-thousandths of a box at a half there, <n> of them on an edge
-- run: scenescopes: an opacity a put gave a group by a curve came from none by way of three quarters to a half, and one a put took went back the same way
global frame std.scene.store.Frame

const W int = 128
const H int = 64

global px arr 65536 byte

const HALF u64 = 0x3800000000000000
const RED u64 = 0x3C00
const BLUE u64 = 0x3C0000000000
const OPAQUE u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00

-- Pixel x, y as the target has it: red, green, blue and alpha, each a
-- binary16's bits, premultiplied.
fn pixel x int, y int -> u64 = load u64 px[0..65536] (y * 1024 + x * 8)

fn alpha x int, y int -> float = std.scene.store.unhalf (pixel x y >> 48)
fn put n std.scene.Node -> bool = std.scene.store.put 0 n "" 0 std.scene.NoReason == std.scene.NoReason

-- The scene placed and drawn as frame id at the display's tick and at
-- scale pixels a unit, and read back.
fn shows g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, id int, tick u64, scale f32 = {
  use std.scene.store std.paint
  store.open frame id scale 1 1
  store.advance 0 tick
  store.place frame 0 paint.Clip { 0, 0, f32 W / scale, f32 H / scale, 0 } 0
  frame.drawn = frame.rows.len
  store.draw g fonts frame paint.Screen { f32 W, f32 H, scale } target.view
  paint.part g target.view
  if !paint.sdr.capture g target px[0..65536] then panic "scenescopes: FAILED: the frame was not read back\n"
}

-- The frames the test shows, one after another: main draws each from
-- one place, since what draws a frame is compiled into every place
-- that calls it, and is large.
const STEPS int = 10

-- The display's tick of frame step, and its pixels a unit.
fn tick step int -> u64 = if step < 5 then u64 (step + 1) else if step == 5 then 100 else if step == 6 then 130 else if step == 7 then 162 else if step == 8 then 192 else 224

fn scale step int -> f32 = if step == 3 then 2 else 1

-- What is put before frame step is shown.
fn before step int = {
  use std.scene std.scene.store
  if step == 0 then {
    assert put scene.Node { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
    assert put scene.Node { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = HALF | RED }
    assert put scene.Node { id = 3, parent = 1, kind = scene.Box, order = 1, x = 16, y = 16, w = 24, h = 24, color = HALF | BLUE }
    assert put scene.Node { id = 4, kind = scene.Group, x = 64, flags = scene.NODE_OPACITY, color = HALF }
    assert put scene.Node { id = 5, parent = 4, kind = scene.Box, x = 4, y = 4, w = 10, h = 10, color = OPAQUE | RED }
    assert put scene.Node { id = 6, parent = 4, kind = scene.Box, x = 20, y = 4, w = 10, h = 10, color = OPAQUE | BLUE }
  } else if step == 1 then {
    assert put scene.Node { id = 7, kind = scene.Group, y = 40, w = 20, h = 20, radii = scene.round 1000 }
    assert put scene.Node { id = 8, parent = 7, kind = scene.Box, w = 20, h = 20, color = WHITE, flags = scene.NODE_INPUT }
    assert put scene.Node { id = 9, kind = scene.Group, x = 32, y = 40, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 10, parent = 9, kind = scene.Group, y = 4, w = 12, h = 12, radii = scene.round 3 }
    assert put scene.Node { id = 11, parent = 10, kind = scene.Box, w = 12, h = 12, color = WHITE, flags = scene.NODE_INPUT }
    assert put scene.Node { id = 12, kind = scene.Group, x = 64, y = 40, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 13, parent = 12, kind = scene.Group, w = 20, h = 20, radii = scene.round 9 }
    assert put scene.Node { id = 14, parent = 13, kind = scene.Group, y = 4, w = 12, h = 12, radii = scene.round 3 }
    assert put scene.Node { id = 15, parent = 14, kind = scene.Box, w = 12, h = 12, color = WHITE, flags = scene.NODE_INPUT }
  } else if step == 2 then {
    for id in 1..16 { let _ = store.delete 0 (u32 id) }
    assert put scene.Node { id = 2, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = HALF | RED }
  } else if step == 3 then {
    let _ = store.delete 0 2
    assert put scene.Node { id = 1, kind = scene.Group, x = 10, flags = scene.NODE_OPACITY, color = HALF }
    assert put scene.Node { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 12, h = 12, color = HALF | RED }
    assert put scene.Node { id = 3, parent = 1, kind = scene.Box, order = 1, x = 10, y = 10, w = 12, h = 12, color = HALF | BLUE }
  } else if step == 4 then {
    for id in 1..4 { let _ = store.delete 0 (u32 id) }
    assert put scene.Node { id = 1, kind = scene.Group, x = 8.5, y = 8.5, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
    assert put scene.Node { id = 3, parent = 2, kind = scene.Box, w = 20, h = 20, color = WHITE }
    assert put scene.Node { id = 4, parent = 2, kind = scene.Box, order = 1, x = 4, y = 4, w = 12, h = 12, color = WHITE }
    assert put scene.Node { id = 5, kind = scene.Group, x = 48.5, y = 8.5, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 6, parent = 5, kind = scene.Box, w = 20, h = 20, color = HALF | WHITE & 0x0000FFFFFFFFFFFF }
    assert put scene.Node { id = 7, kind = scene.Group, x = 8.5, y = 36.5, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 8, parent = 7, kind = scene.Group, w = 20, h = 20, radii = scene.round 6, flags = scene.NODE_OPACITY, color = HALF }
    assert put scene.Node { id = 9, parent = 8, kind = scene.Box, w = 20, h = 20, color = WHITE }
    assert put scene.Node { id = 10, parent = 8, kind = scene.Box, order = 1, x = 4, y = 4, w = 12, h = 12, color = WHITE }
    assert put scene.Node { id = 11, kind = scene.Group, x = 48.5, y = 36.5, w = 20, h = 20, radii = scene.round 10 }
    assert put scene.Node { id = 12, parent = 11, kind = scene.Group, w = 20, h = 20, radii = scene.round 6 }
    assert put scene.Node { id = 13, parent = 12, kind = scene.Box, w = 20, h = 20, color = HALF | WHITE & 0x0000FFFFFFFFFFFF }
  } else if step == 5 then {
    for id in 1..14 { let _ = store.delete 0 (u32 id) }
    assert put scene.Node { id = 1, kind = scene.Group }
    assert put scene.Node { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = OPAQUE | RED }
    assert put scene.Node { id = 3, parent = 1, kind = scene.Box, order = 1, x = 16, y = 16, w = 24, h = 24, color = OPAQUE | BLUE }
  } else if step == 6 then {
    assert put scene.Node { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF, curve = scene.Linear, duration = 1000 }
    store.advance 0 101
  } else if step == 8 then {
    assert put scene.Node { id = 1, kind = scene.Group, curve = scene.Linear, duration = 1000 }
    store.advance 0 163
  }
}

-- What frame step must have shown.
fn after step int = {
  use std.scene.store std.scene
  if step == 0 then {
    assert frame.scopen == 1 && frame.scopes[0].used && store.targets[0].w == 64 && store.targets[0].h == 64 && store.targets[1].w == 0
    assert pixel 8 8 == 0x3400000000003400 && pixel 20 20 == 0x3600340000003000 && pixel 34 34 == 0x3400340000000000 && pixel 50 50 == 0
    assert pixel 72 8 == 0x3800000000003800 && pixel 88 8 == 0x3800380000000000
    print "scenescopes: two half-opaque boxes that overlap under a half-opaque group were one picture at half, and two that do not were each drawn at half with no picture\n"
  } else if step == 1 then {
    assert frame.scopen == 2 && frame.scopes[1].forced && frame.scopes[1].used && store.targets[1].w == 64 && frame.roundn == 6
    assert pixel 0 40 == 0 && pixel 10 50 == WHITE && alpha 1 45 > 0 && alpha 1 45 < 1
    assert store.pick frame 10.5 50.5 (-1) >= 0 && store.pick frame 0.5 40.5 (-1) < 0 && frame.rounds[0].radii[0] == 10
    assert alpha 32 46 < 0.5 && alpha 43 44 < 0.5 && pixel 37 50 == WHITE
    assert alpha 64 46 < 0.5 && alpha 75 44 < 0.5 && pixel 69 50 == WHITE
    assert store.pick frame 37.5 50.5 (-1) >= 0 && store.pick frame 43.5 44.5 (-1) < 0 && store.pick frame 32.5 46.5 (-1) < 0
    assert store.pick frame 69.5 50.5 (-1) >= 0 && store.pick frame 65.5 44.5 (-1) < 0 && alpha 65 44 < 0.5
    print "scenescopes: a group's rounded clip cut its corners, its radii of 1000 cut to half its side, one inside another cut what the other left, and one inside two was a picture that all three cut, for the pointer too\n"
  } else if step == 2 then {
    assert frame.scopen == 0 && store.targets[0].w == 0 && store.targets[1].w == 0 && pixel 8 8 == 0x3800000000003800
    assert !put scene.Node { id = 3, kind = scene.Box, w = 4, h = 4, flags = scene.NODE_OPACITY, color = HALF }
    assert !put scene.Node { id = 3, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF | RED }
    assert !put scene.Node { id = 3, kind = scene.Group, color = HALF }
    assert !put scene.Node { id = 3, kind = scene.Text, radii = scene.round 2 }
    assert !put scene.Node { id = 3, kind = scene.Group, w = 20, radii = scene.round 2 } && !put scene.Node { id = 3, kind = scene.Group, radii = scene.round 2 }
    print "scenescopes: a frame with no such group made no target, and an opacity on a box, a group's color beyond its alpha and the radii of a group that does not clip were refused\n"
  } else if step == 3 then {
    assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].px == 28 && frame.scopes[0].py == 8 && frame.scopes[0].pw == 36 && frame.scopes[0].ph == 36
    assert pixel 27 10 == 0 && pixel 28 8 == 0x3400000000003400 && pixel 45 25 == 0x3600340000003000 && pixel 63 43 == 0x3400340000000000 && pixel 64 43 == 0 && pixel 70 50 == 0
    print "scenescopes: at two pixels a unit the group's picture began at its own pixel and was drawn where the group is\n"
  } else if step == 4 then {
    assert frame.scopen == 2 && frame.scopes[0].used && !frame.scopes[0].forced && frame.scopes[1].used && !frame.scopes[1].forced && frame.roundn == 6
    var edge = 0
    var worst = float 0
    for y in 6..59 {
      for x in 6..31 {
        let a = alpha x y
        let d = a - alpha (x + 40) y
        if d > worst then worst = d
        if -d > worst then worst = -d
        if a > 0.05 && a < 0.45 then edge = edge + 1
      }
    }
    assert edge >= 32 && worst < 0.004 && alpha 18 18 == 0.5 && alpha 18 46 == 0.5 && pixel 7 7 == 0 && pixel 7 35 == 0
    print "scenescopes: a group at a half with a box over another, inside a rounded clip, and one that clips to its own corners too, were cut by each clip once: every pixel within " (int (worst * 10000)) " ten-thousandths of a box at a half there, " edge " of them on an edge\n"
  } else if step == 5 then {
    assert frame.scopen == 0 && pixel 8 8 == OPAQUE | RED
  } else if step == 6 || step == 8 then {
    assert frame.scopen == 1 && alpha 8 8 > 0.74 && alpha 8 8 < 0.76
  } else if step == 7 then {
    assert frame.scopen == 1 && pixel 8 8 == 0x3800000000003800 && pixel 20 20 == 0x3800380000000000
  } else {
    assert frame.scopen == 0 && store.targets[0].w == 0 && pixel 8 8 == OPAQUE | RED
    print "scenescopes: an opacity a put gave a group by a curve came from none by way of three quarters to a half, and one a put took went back the same way\n"
  }
}

fn main = {
  use std.wgpu
  wgpu.run { g =>
    use std.scene.store std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    store.make 0
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    for step in 0..STEPS {
      before step
      shows g fonts target (step + 1) (tick step) (scale step)
      after step
    }
  }
}
