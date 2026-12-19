-- tests.scene_scopes: a group's opacity and its rounded clip (docs/scene.md
-- 3.5), in this program's own cell: records put into scene 0 of
-- std.scene.store, placed into a frame, drawn with std.paint onto a
-- target of binary16, whose pixels are read back as they are.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_scopes.g.bin
-- run: scene: a frame has no room for a group's rounded clip: drawn without
-- run: scene: a frame has no room for a group's picture: drawn without
-- run: scene_scopes: a group that takes input and one that scrolls were not picked in their own cut corners, 64 things apart under a group at a half had no picture and a 65th gave them one, a fade inside a fade left a quarter, a shadow's reach was in its group's picture, and a group clipped to nothing took no rounded clip
-- run: scene_scopes: a picture that would be no pixel wide at one and a half and at three pixels a unit was none, where at two it was one pixel, a group at no opacity over two boxes that overlap had no picture, nor had a group at a half under one at none, which under one at a half had one, nor one at a half over one at none or two groups under it, whose picture for two other boxes was no wider for a box under the group at none, one at one and a half pixels a unit was 60 pixels for 40 units from 3.3 units in, and a surface under a group at a half was placed after the group's rows at no fade
-- run: scene_scopes: with 17 rounded groups in the first of two tiles the second kept its corners, a group inside two rounded clips that had no picture was cut by those two, in a tile by the tile's corners, with the picture of a group in it, whose rows kept the corners they had, a picture whose group is itself inside two clips in it losing those two's corners, one that draws nothing had no picture and kept its own corners and those two's for the pointer, and a tile inside two rounded clips was a picture they cut, or without one kept its own corners and the nearer clip's
-- run: scene_scopes: 51 groups at fifteen sixteenths, one in the other through a tile, left a box <n> millionths, and a node a put gave another parent was there at once
-- run: scene_scopes: a group that does not clip, of no height or of no width, had no rounded clip, and its box was picked, while a spring had its width under zero in <n> frames, and the box of one that clips was picked in none of the <n> its width was under zero in
-- run: scene_scopes: a group at no opacity inside two rounded clips had no picture and kept its corners for the pointer, a group at a half after it had its own, a rounded group inside two had none under a group at none, where a box over it gave a group at a half around both none, nor over one, where nothing shows in it and it gave such a group none either, nor around another such group at none, one at a half in which nothing shows had none, a box that does not show widened no such picture, and an opacity with no picture was put once on a picture that has one in it and once on the picture after
-- run: scene_scopes: 64 groups open at once, through a tile, over eight pictures and nineteen rounded groups and tiles in which nothing shows each had its scope, the most a frame needs, and the one at no opacity hid its box
-- run: scene_scopes: two half-opaque boxes that overlap under a half-opaque group were one picture at half, and two that do not were each drawn at half with no picture
-- run: scene_scopes: a group's rounded clip cut its corners, its radii of 1000 cut to half its side, one inside another cut what the other left, and one inside two was a picture that all three cut, for the pointer too
-- run: scene_scopes: a frame with no such group made no target, and an opacity on a box, a group's color beyond its alpha and the radii of a group that does not clip were refused
-- run: scene_scopes: at two pixels a unit the group's picture began at its own pixel and was drawn where the group is
-- run: scene_scopes: a group at a half with a box over another, inside a rounded clip, and one that clips to its own corners too, were cut by each clip once: every pixel within <n> ten-thousandths of a box at a half there, <n> of them on an edge
-- run: scene_scopes: an opacity a put gave a group by a curve came from none by way of three quarters to a half, and one a put took went back the same way
-- run: scene_scopes: a picture that grew past its target's side had a larger one, a group with a picture inside one with a picture was drawn at a quarter, and of nine groups that each need a picture the ninth was drawn with its opacity on each box
-- run: scene_scopes: a run of two glyphs that overlap under a group at a half was drawn at a half with no picture, three quarters where they overlap, and with a box beside them in a picture, the same <n> pixels inked and none past a half
-- run: scene_scopes: a picture after a picture in a picture, all under a group at a half that has none, was drawn as a picture, a quarter where its two boxes overlap and where they do not
-- run: scene_scopes: the picture of a group in a tile inside two rounded clips, and inside three, and of one there with round corners of its own, was the same pixels at the tile's round corner when the frame had no picture left for the tile as when it had one
-- run: scene_scopes: a rounded group at no opacity inside two rounded clips took none of the frame's targets, the group at a half after it was drawn from the first, and one such group in a rounded group's picture left that picture as its box drew it
-- run: scene_scopes: after eight pictures a rounded group at no opacity inside two rounded clips was a scope with none, which cut the pointer, and each of the eight was drawn from its own
-- run: scene_scopes: 18 group blend modes, opacity and extended range addition passed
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
fn putin k int, n std.scene.Node -> bool = std.scene.store.put k n "" 0 std.scene.NoReason == std.scene.NoReason

-- Scene k placed as frame id, which nothing draws.
fn placed k int, id int = placedat k id 1

-- The same at scale pixels a unit, with the surfaces the walk met
-- placed after the rest.
fn placedat k int, id int, scale f32 = {
  use std.scene.store
  store.open frame id scale 1 1
  store.advance k (u64 id)
  store.place frame k std.paint.Clip { 0, 0, 400, 400, 0 } 0
  frame.above = frame.rows.len
  store.above frame std.paint.Clip { 0, 0, 400, 400, 0 }
  frame.drawn = frame.rows.len
}

-- Scenes 1 to 4 with nothing in them, and none of them shown by
-- another.
fn cleared = {
  for k in 1..5 {
    use std.scene.store
    store.mounts[k] = store.Mount { }
    for id in 1..120 { let _ = store.delete k (u32 id) }
  }
}

-- Eight groups at a half in scene k, ids from first, each over two
-- boxes that overlap: the eight pictures a frame has.
fn eight k int, first int = {
  for q in 0..8 {
    let g = u32 (first + q * 3)
    assert putin k { id = g, kind = std.scene.Group, order = u32 q, x = f32 (10 + q * 8), y = 60, flags = std.scene.NODE_OPACITY, color = HALF }
    assert putin k { id = g + 1, parent = g, kind = std.scene.Box, w = 4, h = 4, color = WHITE }
    assert putin k { id = g + 2, parent = g, kind = std.scene.Box, order = 1, x = 2, w = 4, h = 4, color = WHITE }
  }
}

-- Two very narrow boxes overlap under a group at a half. Their
-- display edges round to different pixels at 2x and to the same pixel
-- at 1.5x and 3x. Only the 2x group needs a picture one pixel wide.
-- A group at opacity 0 shows nothing and
-- has no picture either, nor has a group under it, whatever its own
-- opacity, two groups down too, nor one over it for what is under the
-- group at 0, which a picture that group has for other things is no
-- wider for. A picture at one and a half pixels a unit
-- is from the pixel its first unit is in to the one its last is in. A
-- surface under a group with an opacity is
-- not under that opacity (docs/scene.md 3.5): its rows come after
-- the group's, at no fade.
fn slivers = {
  use std.scene
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, x = 3.2499998, y = 4, w = 0.00000048, h = 10, color = WHITE }
  assert putin 1 { id = 3, parent = 1, kind = scene.Box, order = 1, x = 3.2499998, y = 6, w = 0.00000048, h = 10, color = WHITE }
  placedat 1 40 2
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].pw == 1
  placedat 1 41 1.5
  assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[1].fade == 0.5 && frame.rows[2].fade == 0.5
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, x = 1.6666666, y = 4, w = 0.00000012, h = 10, color = WHITE }
  assert putin 1 { id = 3, parent = 1, kind = scene.Box, order = 1, x = 1.6666666, y = 6, w = 0.00000012, h = 10, color = WHITE }
  placedat 1 42 3
  assert frame.scopen == 0 && frame.targetbytes == 0
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, w = 300, h = 300, color = WHITE }
  assert putin 1 { id = 3, parent = 1, kind = scene.Box, order = 1, x = 10, w = 300, h = 300, color = WHITE }
  placed 1 43
  assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[1].fade == 1 && frame.rows[2].fade == 1
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 3, parent = 2, kind = scene.Box, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 4, parent = 2, kind = scene.Box, order = 1, x = 10, w = 30, h = 30, color = WHITE }
  placed 1 46
  assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[2].fade == 1 && frame.rows[3].fade == 1
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  placed 1 47
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].fade == 0.75
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 3, parent = 2, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 4, parent = 3, kind = scene.Box, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 5, parent = 3, kind = scene.Box, order = 1, x = 10, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 6, parent = 1, kind = scene.Box, order = 1, x = 100, w = 30, h = 30, color = WHITE }
  placed 1 48
  assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[3].fade == 1 && frame.rows[4].fade == 1 && frame.rows[5].fade == 0.5
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  placed 1 49
  assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[3].fade == 1 && frame.rows[5].fade == 1
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 3, parent = 2, kind = scene.Box, x = 200, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 4, parent = 1, kind = scene.Box, order = 1, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 5, parent = 1, kind = scene.Box, order = 2, x = 10, w = 30, h = 30, color = WHITE }
  placed 1 50
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].px == 0 && frame.scopes[0].pw == 40 && frame.scopes[0].ph == 30
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 3, parent = 1, kind = scene.Box, order = 1, x = 10, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 1, kind = scene.Group, x = 3.3, flags = scene.NODE_OPACITY, color = HALF }
  placedat 1 45 1.5
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].px == 5 && frame.scopes[0].pw == 60 && frame.scopes[0].py == 0 && frame.scopes[0].ph == 45
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 4, parent = 1, kind = scene.Surface, order = 2, x = 5, y = 5, w = 40, h = 40 }
  assert putin 1 { id = 5, parent = 4, kind = scene.Box, w = 40, h = 40, color = WHITE }
  placed 1 44
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].end <= frame.above && frame.rows.len > frame.above
  for j in frame.above..frame.rows.len { assert frame.rows[j].fade == 0 }
  assert frame.rows[frame.rows.len - 1].tree.node.id == 5
  print "scene_scopes: a picture that would be no pixel wide at one and a half and at three pixels a unit was none, where at two it was one pixel, a group at no opacity over two boxes that overlap had no picture, nor had a group at a half under one at none, which under one at a half had one, nor one at a half over one at none or two groups under it, whose picture for two other boxes was no wider for a box under the group at none, one at one and a half pixels a unit was 60 pixels for 40 units from 3.3 units in, and a surface under a group at a half was placed after the group's rows at no fade\n"
}

-- What the store does where nothing needs to be drawn to say it, in
-- scenes 1 to 4: 1 and 4 a display owner's, 2 and 3 scenes it shows.
fn edges = {
  use std.scene std.scene.store
  for k in 1..5 { store.make k }
  assert putin 1 { id = 1, kind = scene.Group, w = 20, h = 20, radii = scene.round 10, flags = scene.NODE_INPUT }
  assert putin 1 { id = 2, kind = scene.Group, x = 40, w = 20, h = 20, radii = scene.round 10, flags = scene.NODE_SCROLL, contenth = 300 }
  assert putin 1 { id = 3, parent = 2, kind = scene.Box, w = 20, h = 300, color = WHITE }
  placed 1 1
  assert store.pick frame 0.5 0.5 (-1) < 0 && store.pick frame 10.5 10.5 (-1) == 0 && store.pick frame 40.5 0.5 0 < 0 && store.pick frame 50.5 10.5 0 == 1
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  for i in 0..64 {
    assert putin 1 { id = u32 (i + 2), parent = 1, kind = scene.Box, order = u32 i, x = f32 (i % 16 * 4), y = f32 (i / 16 * 4), w = 3, h = 3, color = WHITE }
  }
  placed 1 2
  assert frame.scopen == 0 && frame.rows[1].fade == 0.5 && frame.rows[64].fade == 0.5
  assert putin 1 { id = 66, parent = 1, kind = scene.Box, order = 64, y = 40, w = 3, h = 3, color = WHITE }
  placed 1 3
  assert frame.scopen == 1 && frame.scopes[0].used && frame.rows[1].fade == 0
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 3, parent = 2, kind = scene.Box, w = 8, h = 8, color = WHITE }
  assert putin 1 { id = 4, kind = scene.Group, order = 1, x = 40, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 5, parent = 4, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 6, parent = 5, kind = scene.Box, w = 8, h = 8, color = WHITE }
  assert putin 1 { id = 7, parent = 5, kind = scene.Box, order = 1, x = 4, w = 8, h = 8, color = WHITE }
  assert putin 1 { id = 8, kind = scene.Group, order = 2, y = 100, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 9, parent = 8, kind = scene.Box, x = 60, w = 10, h = 10, color = WHITE, blur = 4 }
  assert putin 1 { id = 10, parent = 8, kind = scene.Box, order = 1, x = 60, w = 10, h = 10, color = WHITE }
  assert putin 1 { id = 11, kind = scene.Group, order = 3, x = 5000, w = 20, h = 20, radii = scene.round 4 }
  placed 1 4
  assert frame.rows[2].fade == 0.75 && frame.scopen == 2 && frame.scopes[0].used && frame.scopes[0].fade == 0.75 && frame.scopes[0].px == 40 && frame.scopes[0].pw == 12
  assert frame.scopes[1].used && frame.scopes[1].px == store.under (float (60 - std.paint.REACH * 4 - 1)) && frame.scopes[1].px < 56 && frame.grouprounds == 0
  print "scene_scopes: a group that takes input and one that scrolls were not picked in their own cut corners, 64 things apart under a group at a half had no picture and a 65th gave them one, a fade inside a fade left a quarter, a shadow's reach was in its group's picture, and a group clipped to nothing took no rounded clip\n"
  cleared ()
  slivers ()
  cleared ()
  assert putin 1 { id = 1, kind = scene.Cell, w = 100, h = 100, radii = scene.round 20, cell = 12 }
  assert putin 1 { id = 2, kind = scene.Cell, order = 1, x = 100, w = 100, h = 100, radii = scene.round 20, cell = 13 }
  for i in 0..17 {
    assert putin 2 { id = u32 (i + 1), kind = scene.Group, order = u32 i, w = 10, h = 10, radii = scene.round 2 }
  }
  assert putin 3 { id = 1, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  store.mounts[2] = store.Mount { 1, 1 }
  store.mounts[3] = store.Mount { 1, 2 }
  placed 1 5
  assert frame.grouprounds == 16 && frame.cellrounds == 2 && store.pick frame 101.5 1.5 (-1) < 0 && store.pick frame 150.5 50.5 (-1) >= 0
  for i in 0..17 { let _ = store.delete 2 (u32 (i + 1)) }
  store.mounts[3] = store.Mount { }
  let _ = store.delete 1 2
  assert putin 2 { id = 100, kind = scene.Group, order = 9, w = 100, h = 100, radii = scene.round 1 }
  assert putin 2 { id = 101, parent = 100, kind = scene.Group, w = 100, h = 100, radii = scene.round 1, flags = scene.NODE_INPUT }
  assert putin 2 { id = 102, parent = 101, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 6
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].forced && store.pick frame 2.5 2.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  eight 2 1
  placed 1 7
  assert frame.scopen == 8 && store.pick frame 2.5 2.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0 && frame.rows[frame.rows.len - 1].clip.round / 256 == 1
  assert putin 2 { id = 103, parent = 101, kind = scene.Group, order = 1, blend = scene.PlusDarker }
  assert putin 2 { id = 104, parent = 103, kind = scene.Box, w = 100, h = 100, color = HALF, flags = scene.NODE_PIXEL_SHADOW }
  placed 1 69
  assert frame.scopen == 9 && frame.scopes[8].direct && frame.scopes[8].outer.round / 256 == 1
  assert frame.rows[frame.rows.len - 1].clip.round == frame.scopes[8].outer.round
  let _ = store.delete 2 104
  let _ = store.delete 2 103
  for id in 22..25 { let _ = store.delete 2 (u32 id) }
  assert putin 2 { id = 103, parent = 101, kind = scene.Group, order = 1, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 2 { id = 104, parent = 103, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  assert putin 2 { id = 105, parent = 103, kind = scene.Box, order = 1, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 70
  assert frame.scopen == 8 && frame.scopes[7].used && frame.scopes[7].outer.round / 256 == 1 && store.pick frame 2.5 2.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  assert frame.rows[frame.rows.len - 1].clip.round == store.SCENES + 2 && frame.rows[frame.rows.len - 4].clip.round == frame.scopes[7].outer.round
  let _ = store.delete 2 105
  let _ = store.delete 2 104
  let _ = store.delete 2 103
  assert putin 2 { id = 103, parent = 101, kind = scene.Group, order = 1, w = 100, h = 100, radii = scene.round 30 }
  assert putin 2 { id = 104, parent = 103, kind = scene.Group, w = 100, h = 100, radii = scene.round 1 }
  assert putin 2 { id = 105, parent = 104, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 71
  let inner = frame.rows.len - 1
  assert frame.scopen == 8 && frame.scopes[7].used && frame.scopes[7].forced && frame.rows[inner].clip.round == store.SCENES + 4 && frame.scopes[7].outer.round == store.SCENES + 1 + 256 && store.pick frame 7.5 7.5 (-1) == inner
  for id in 1..22 { let _ = store.delete 2 (u32 id) }
  placed 1 72
  assert frame.scopen == 2 && frame.scopes[1].used && frame.scopes[1].forced && frame.scopes[0].outer.round == store.SCENES + 1 + 256 && frame.scopes[1].outer.round == store.SCENES + 3 + (store.SCENES + 2) * 256 && store.pick frame 7.5 7.5 (-1) == 3 && store.pick frame 50.5 50.5 (-1) == frame.rows.len - 1
  cleared ()
  assert putin 4 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 30 }
  assert putin 4 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 3, parent = 2, kind = scene.Group, x = 10, y = 10, w = 80, h = 80, radii = scene.round 30, flags = scene.NODE_INPUT }
  assert putin 4 { id = 4, parent = 3, kind = scene.Box, w = 80, h = 80, flags = scene.NODE_INPUT }
  placed 4 8
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.targetbytes == 0
  assert store.pick frame 3.5 3.5 (-1) < 0 && store.pick frame 12.5 12.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  cleared ()
  assert putin 4 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 30 }
  assert putin 4 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 30 }
  assert putin 4 { id = 3, parent = 2, kind = scene.Cell, w = 100, h = 100, radii = scene.round 1, cell = 12 }
  assert putin 3 { id = 1, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  store.mounts[3] = store.Mount { 4, 3 }
  placed 4 9
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].forced && store.pick frame 3.5 3.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  cleared ()
  eight 4 50
  assert putin 4 { id = 1, kind = scene.Group, order = 9, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 3, parent = 2, kind = scene.Cell, w = 100, h = 100, radii = scene.round 30, cell = 12 }
  assert putin 3 { id = 1, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  store.mounts[3] = store.Mount { 4, 3 }
  placed 4 90
  assert frame.scopen == 8 && store.pick frame 3.5 3.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0 && frame.rows[frame.rows.len - 1].clip.round % 256 == 1 && frame.rows[frame.rows.len - 1].clip.round / 256 > 7
  cleared ()
  eight 4 50
  assert putin 4 { id = 1, kind = scene.Group, order = 9, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 3, parent = 2, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 4 { id = 4, parent = 3, kind = scene.Cell, w = 100, h = 100, radii = scene.round 30, cell = 12 }
  assert putin 3 { id = 1, kind = scene.Box, w = 100, h = 100, color = WHITE, flags = scene.NODE_INPUT }
  store.mounts[3] = store.Mount { 4, 4 }
  placed 4 10
  assert frame.scopen == 8 && store.pick frame 3.5 3.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0 && frame.rows[frame.rows.len - 1].clip.round % 256 == 1
  print "scene_scopes: with 17 rounded groups in the first of two tiles the second kept its corners, a group inside two rounded clips that had no picture was cut by those two, in a tile by the tile's corners, with the picture of a group in it, whose rows kept the corners they had, a picture whose group is itself inside two clips in it losing those two's corners, one that draws nothing had no picture and kept its own corners and those two's for the pointer, and a tile inside two rounded clips was a picture they cut, or without one kept its own corners and the nearer clip's\n"
  cleared ()
  for i in 0..20 {
    assert putin 1 { id = u32 (i + 1), parent = u32 i, kind = scene.Group, flags = scene.NODE_OPACITY, color = 0x3B80000000000000 }
  }
  assert putin 1 { id = 21, parent = 20, kind = scene.Cell, w = 100, h = 100, cell = 12 }
  for i in 0..31 {
    assert putin 2 { id = u32 (i + 1), parent = u32 i, kind = scene.Group, flags = scene.NODE_OPACITY, color = 0x3B80000000000000 }
  }
  assert putin 2 { id = 32, parent = 31, kind = scene.Box, w = 10, h = 10, color = WHITE }
  store.mounts[2] = store.Mount { 1, 21 }
  placed 1 11
  let left = int ((1.0 - float frame.rows[frame.rows.len - 1].fade) * 1000000.0)
  assert frame.scopen == 0 && left > 37100 && left < 37300
  cleared ()
  assert putin 4 { id = 1, kind = scene.Group, x = 50, y = 50 }
  assert putin 4 { id = 2, kind = scene.Box, order = 1, x = 80, y = 80, w = 10, h = 10, color = WHITE }
  placed 4 12
  assert putin 4 { id = 2, parent = 1, kind = scene.Box, x = 30, y = 30, w = 10, h = 10, color = WHITE, curve = scene.Linear, duration = 1000 }
  placed 4 13
  assert frame.rows[1].tree.x == 80 && frame.rows[1].tree.y == 80
  assert putin 4 { id = 2, parent = 1, kind = scene.Box, x = 40, y = 30, w = 10, h = 10, color = WHITE, curve = scene.Linear, duration = 1000 }
  placed 4 14
  placed 4 44
  assert frame.rows[1].tree.x > 84 && frame.rows[1].tree.x < 86
  cleared ()
  print "scene_scopes: 51 groups at fifteen sixteenths, one in the other through a tile, left a box " left " millionths, and a node a put gave another parent was there at once\n"
  unclipped ()
  spared ()
  crowded ()
}

-- A group that does not clip, one of its sizes zero, has no rounded
-- clip while a spring takes its other size under zero: what is in it
-- is shown and picked (docs/scene.md 3.4). One that clips clips
-- to nothing while a spring has a size of it under zero.
fn unclipped = {
  use std.scene std.scene.store
  assert putin 1 { id = 1, kind = scene.Group, x = 10, y = 10, w = 50 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, w = 20, h = 20, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 300
  assert frame.grouprounds == 0 && store.pick frame 15.5 15.5 (-1) == 1
  assert putin 1 { id = 1, kind = scene.Group, x = 10, y = 10, curve = scene.Spring, duration = 300, bounce = 0.8 }
  var under = 0
  for t in 301..380 {
    placed 1 t
    if store.nodes[store.node 1 1].cur[2] < 0 then under = under + 1
    assert frame.grouprounds == 0 && frame.rows[1].clip.round == 0 && store.pick frame 15.5 15.5 (-1) == 1
  }
  assert under > 10
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, x = 10, y = 10, h = 50 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, w = 20, h = 20, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 381
  assert frame.grouprounds == 0 && store.pick frame 15.5 15.5 (-1) == 1
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, x = 10, y = 10, w = 50, h = 40, radii = scene.round 8 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Box, w = 20, h = 20, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 382
  assert frame.grouprounds == 1 && store.pick frame 15.5 15.5 (-1) == 1
  assert putin 1 { id = 1, kind = scene.Group, x = 10, y = 10, w = 1, h = 40, radii = scene.round 8, curve = scene.Spring, duration = 300, bounce = 0.8 }
  var cut = 0
  for t in 383..462 {
    placed 1 t
    if store.nodes[store.node 1 1].cur[2] < 0 then {
      cut = cut + 1
      assert frame.grouprounds == 0 && store.pick frame 15.5 15.5 (-1) < 0
    }
  }
  assert cut > 10
  cleared ()
  print "scene_scopes: a group that does not clip, of no height or of no width, had no rounded clip, and its box was picked, while a spring had its width under zero in " under " frames, and the box of one that clips was picked in none of the " cut " its width was under zero in\n"
}

-- A group at opacity 0 whose rounded clip is inside two others has no
-- picture, of the eight a frame has or of their bytes, and stays a
-- scope, which is what cuts the pointer by its corners; a group at a
-- half after it has its own picture: only a group around another
-- hides it. Such a rounded group has none under a group at 0 either,
-- where it is nothing a group at a half around both must show, nor
-- over one, where nothing shows in it and it is as little to a group
-- at a half around it; nor when all that is in it is another such
-- group at 0. One with an opacity of its own, a half, in which
-- nothing shows has none as well, and with a box that shows its
-- picture is that box's, no wider for a box in it under a group at 0,
-- before the box or after it: a box over where the first would be
-- gives a group at a half around both no picture. And an opacity that
-- has no picture is put on the pictures in its group, each once: one
-- with a picture in it, and the one after that.
fn spared = {
  use std.scene std.scene.store
  assert putin 1 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 3, parent = 2, kind = scene.Group, x = 10, y = 10, w = 80, h = 80, radii = scene.round 30, flags = scene.NODE_OPACITY | scene.NODE_INPUT }
  assert putin 1 { id = 4, parent = 3, kind = scene.Box, w = 80, h = 80, color = WHITE, flags = scene.NODE_INPUT }
  assert putin 1 { id = 7, parent = 2, kind = scene.Group, order = 1, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 8, parent = 7, kind = scene.Box, w = 30, h = 30, color = WHITE }
  assert putin 1 { id = 9, parent = 7, kind = scene.Box, order = 1, x = 10, w = 30, h = 30, color = WHITE }
  placed 1 470
  assert frame.scopen == 2 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.scopes[1].used && frame.scopes[1].fade == 0.5 && frame.targetbytes == 32768
  assert store.pick frame 12.5 12.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  cleared ()
  rounded true
  placed 1 471
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.targetbytes == 0
  assert store.pick frame 12.5 12.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 6, parent = 2, kind = scene.Box, order = 1, x = 20, y = 20, w = 30, h = 30, color = WHITE }
  placed 1 472
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.rows[frame.rows.len - 1].fade == 0.5
  cleared ()
  rounded false
  placed 1 473
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.rows[4].fade == 1
  assert store.pick frame 12.5 12.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 6, parent = 2, kind = scene.Box, order = 1, x = 20, y = 20, w = 30, h = 30, color = WHITE }
  placed 1 475
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.rows[frame.rows.len - 1].fade == 0.5
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 3, parent = 2, kind = scene.Group, x = 10, y = 10, w = 80, h = 80, radii = scene.round 30, flags = scene.NODE_INPUT }
  assert putin 1 { id = 5, parent = 3, kind = scene.Group, w = 80, h = 80, radii = scene.round 2 }
  assert putin 1 { id = 6, parent = 5, kind = scene.Group, w = 80, h = 80, radii = scene.round 2, flags = scene.NODE_OPACITY | scene.NODE_INPUT }
  assert putin 1 { id = 4, parent = 6, kind = scene.Box, w = 80, h = 80, color = WHITE, flags = scene.NODE_INPUT }
  placed 1 476
  assert frame.scopen == 2 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && !frame.scopes[1].used && frame.scopes[1].forced && frame.targetbytes == 0
  assert store.pick frame 12.5 12.5 (-1) < 0 && store.pick frame 50.5 50.5 (-1) >= 0
  cleared ()
  assert putin 1 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 7, parent = 2, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 3, parent = 7, kind = scene.Group, x = 10, y = 10, w = 80, h = 80, radii = scene.round 30, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 1 { id = 5, parent = 3, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 4, parent = 5, kind = scene.Box, x = 50, y = 30, w = 20, h = 20, color = WHITE }
  assert putin 1 { id = 8, parent = 7, kind = scene.Box, order = 1, x = 65, y = 40, w = 30, h = 20, color = WHITE }
  placed 1 477
  assert frame.scopen == 1 && !frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 1 && frame.rows[frame.rows.len - 1].fade == 0.5 && frame.targetbytes == 0
  assert putin 1 { id = 6, parent = 3, kind = scene.Box, order = 1, y = 30, w = 20, h = 20, color = WHITE }
  assert putin 1 { id = 9, parent = 3, kind = scene.Group, order = 2, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 10, parent = 9, kind = scene.Box, x = 30, y = 30, w = 20, h = 20, color = WHITE }
  placed 1 478
  assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].forced && frame.scopes[0].fade == 0.75 && frame.scopes[0].px == 10 && frame.scopes[0].pw == 20 && frame.targetbytes == 32768
  cleared ()
  nested 1
  placed 1 474
  assert frame.scopen == 3 && frame.scopes[0].used && frame.scopes[1].used && frame.scopes[2].used
  assert frame.scopes[0].fade == 0.75 && frame.scopes[1].fade == 0.5 && frame.scopes[2].fade == 0.75 && frame.scopes[2].px == 54 && frame.scopes[2].pw == 15
  cleared ()
  print "scene_scopes: a group at no opacity inside two rounded clips had no picture and kept its corners for the pointer, a group at a half after it had its own, a rounded group inside two had none under a group at none, where a box over it gave a group at a half around both none, nor over one, where nothing shows in it and it gave such a group none either, nor around another such group at none, one at a half in which nothing shows had none, a box that does not show widened no such picture, and an opacity with no picture was put once on a picture that has one in it and once on the picture after\n"
}

-- A frame has a scope's record for every group the walk is inside at
-- once beside those it has left that stay, and this frame needs the
-- most one can, 91. In scene 1 two rounded groups at fifteen
-- sixteenths, one in the other. In them eight groups at a half, each
-- over two boxes that overlap: the frame's eight pictures. Then
-- fourteen rounded groups with nothing in them, which with the two
-- around them are a frame's sixteen rounded clips for groups, and five
-- rounded CELL nodes that show scenes with nothing in them: nineteen
-- rounded clips inside two others in which nothing shows, each of
-- which stays a scope. Then 29 groups at fifteen sixteenths, one in
-- the other, down to a rounded CELL node 32 deep, the sixth scene a
-- home shows. It shows scene 2: 30 such groups, one in the other, a
-- group at opacity 0 in the last, and in that a box and a group at
-- fifteen sixteenths. So 64 scopes are open at that last group, over
-- the eight with a picture and the nineteen that stay, and a frame
-- with a record less has none for it. The group at 0 has its own: its
-- box is not drawn. The deep CELL node's scope, in which nothing
-- shows then, stays as well.
fn crowded = {
  use std.scene.store std.scene
  let nearly = u64 0x3B80000000000000
  assert putin 1 { id = 1, kind = scene.Group, w = 300, h = 300, radii = scene.round 2, flags = scene.NODE_OPACITY, color = nearly }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 300, h = 300, radii = scene.round 2, flags = scene.NODE_OPACITY, color = nearly }
  for q in 0..8 {
    let g = u32 (90 + q * 3)
    assert putin 1 { id = g, parent = 2, kind = scene.Group, order = u32 q, x = f32 (10 + q * 8), y = 60, flags = scene.NODE_OPACITY, color = HALF }
    assert putin 1 { id = g + 1, parent = g, kind = scene.Box, w = 4, h = 4, color = WHITE }
    assert putin 1 { id = g + 2, parent = g, kind = scene.Box, order = 1, x = 2, w = 4, h = 4, color = WHITE }
  }
  for q in 0..14 {
    assert putin 1 { id = u32 (60 + q), parent = 2, kind = scene.Group, order = u32 (10 + q), x = f32 (q * 12), y = 200, w = 10, h = 10, radii = scene.round 3 }
  }
  for c in 0..5 {
    assert putin 1 { id = u32 (80 + c), parent = 2, kind = scene.Cell, order = u32 (30 + c), x = f32 (c * 25), y = 250, w = 20, h = 20, radii = scene.round 5, cell = u32 (20 + c) }
  }
  store.mounts[0] = store.Mount { 1, 80 }
  store.mounts[3] = store.Mount { 1, 81 }
  store.mounts[4] = store.Mount { 1, 82 }
  store.mounts[5] = store.Mount { 1, 83 }
  store.mounts[6] = store.Mount { 1, 84 }
  for i in 2..31 {
    assert putin 1 { id = u32 (i + 1), parent = u32 i, kind = scene.Group, order = 40, flags = scene.NODE_OPACITY, color = nearly }
  }
  assert putin 1 { id = 32, parent = 31, kind = scene.Cell, w = 100, h = 100, radii = scene.round 20, cell = 12 }
  for i in 0..30 {
    assert putin 2 { id = u32 (i + 1), parent = u32 i, kind = scene.Group, flags = scene.NODE_OPACITY, color = nearly }
  }
  assert putin 2 { id = 31, parent = 30, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 2 { id = 33, parent = 31, kind = scene.Box, x = 30, y = 30, w = 10, h = 10, color = WHITE }
  assert putin 2 { id = 32, parent = 31, kind = scene.Group, order = 1, flags = scene.NODE_OPACITY, color = nearly }
  store.mounts[2] = store.Mount { 1, 32 }
  placed 1 600
  var stay = 0
  var pictures = 0
  for q in 0..frame.scopen {
    if !frame.scopes[q].used && frame.scopes[q].forced then stay = stay + 1
    if frame.scopes[q].used then pictures = pictures + 1
  }
  var hidden = 0
  for r in 0..frame.rows.len {
    if frame.rows[r].slot == 2 && frame.rows[r].tree.node.kind == scene.Box && frame.rows[r].fade == 1 then hidden = hidden + 1
  }
  assert hidden == 1 && pictures == 8 && stay == 20 && frame.scopen == 28 && store.lacked & 4 == 0
  store.mounts[0] = store.Mount { }
  store.mounts[5] = store.Mount { }
  store.mounts[6] = store.Mount { }
  cleared ()
  print "scene_scopes: 64 groups open at once, through a tile, over eight pictures and nineteen rounded groups and tiles in which nothing shows each had its scope, the most a frame needs, and the one at no opacity hid its box\n"
}

-- In scene 1 two rounded groups, one in the other, and in them a
-- group that clips at round corners and takes input, the third such
-- clip, and a group at opacity 0 that has no size: that one around the
-- other when outside, else in it. Under both a box that takes input.
fn rounded outside bool = {
  use std.scene
  assert putin 1 { id = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  assert putin 1 { id = 2, parent = 1, kind = scene.Group, w = 100, h = 100, radii = scene.round 2 }
  if outside then assert putin 1 { id = 5, parent = 2, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 3, parent = (if outside then 5 else 2), kind = scene.Group, x = 10, y = 10, w = 80, h = 80, radii = scene.round 30, flags = scene.NODE_INPUT }
  if !outside then assert putin 1 { id = 5, parent = 3, kind = scene.Group, flags = scene.NODE_OPACITY }
  assert putin 1 { id = 4, parent = (if outside then 3 else 5), kind = scene.Box, w = 80, h = 80, color = WHITE, flags = scene.NODE_INPUT }
}

-- In scene k a group at a half over two groups at a half that do not
-- overlap each other: the first a box under a group at a half whose
-- two boxes overlap, a picture in a picture, and the second two boxes
-- that overlap, the picture after it.
fn nested k int = {
  use std.scene
  assert putin k { id = 1, kind = scene.Group, x = 4, y = 4, flags = scene.NODE_OPACITY, color = HALF }
  assert putin k { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin k { id = 3, parent = 2, kind = scene.Box, w = 20, h = 20, color = WHITE }
  assert putin k { id = 4, parent = 2, kind = scene.Group, order = 1, flags = scene.NODE_OPACITY, color = HALF }
  assert putin k { id = 5, parent = 4, kind = scene.Box, w = 10, h = 10, color = WHITE }
  assert putin k { id = 6, parent = 4, kind = scene.Box, order = 1, x = 5, w = 10, h = 10, color = WHITE }
  assert putin k { id = 7, parent = 1, kind = scene.Group, order = 1, x = 50, flags = scene.NODE_OPACITY, color = HALF }
  assert putin k { id = 8, parent = 7, kind = scene.Box, w = 10, h = 10, color = WHITE }
  assert putin k { id = 9, parent = 7, kind = scene.Box, order = 1, x = 5, w = 10, h = 10, color = WHITE }
}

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
  if !paint.sdr.capture g target px[0..65536] then panic "scene_scopes: FAILED: the frame was not read back\n"
}

-- The frames the test shows, one after another: main draws each from
-- one place, since what draws a frame is compiled into every place
-- that calls it, and is large.
const STEPS int = 25

-- How many pixels the run of steps 14 and 15 inked in the first.
global inked int = 0

-- The alpha of each pixel of the frame before, for steps 18, 20 and
-- 22.
global kept arr 8192 float

-- Scene 0 with two rounded groups, one in the other, a third in them
-- when deep, and in the innermost a CELL node with round corners that
-- shows scene 2: the third or the fourth rounded clip, so a picture.
-- In scene 2 a group at a half over two boxes that overlap, at the
-- node's corner, and pictures - 1 small groups of the same kind beside
-- it. A frame has eight pictures: with eight in scene 2 the node has
-- none, and a deep one's group has none with seven. The group at the
-- node's corner clips at round corners of its own when own: its rows
-- name its corners and the node's, which a frame that has no picture
-- for the node cuts its picture by.
fn tiled pictures int, deep bool, own bool = {
  use std.scene std.scene.store
  cleared ()
  for id in 1..30 { let _ = store.delete 0 (u32 id) }
  assert put { id = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
  assert put { id = 2, parent = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
  if deep then assert put { id = 3, parent = 2, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
  assert put { id = 4, parent = (if deep then 3 else 2), kind = scene.Cell, x = 10, y = 4, w = 100, h = 56, radii = scene.round 20, cell = 12 }
  store.mounts[2] = store.Mount { 0, 4 }
  if own then assert putin 2 { id = 1, kind = scene.Group, w = 50, h = 40, radii = scene.round 12, flags = scene.NODE_OPACITY, color = HALF } else assert putin 2 { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
  assert putin 2 { id = 2, parent = 1, kind = scene.Box, w = 40, h = 40, color = WHITE }
  assert putin 2 { id = 3, parent = 1, kind = scene.Box, order = 1, x = 10, w = 40, h = 40, color = WHITE }
  for q in 0..pictures - 1 {
    let g = u32 (10 + q * 3)
    assert putin 2 { id = g, kind = scene.Group, order = u32 (q + 1), x = f32 (40 + q * 8), y = 48, flags = scene.NODE_OPACITY, color = HALF }
    assert putin 2 { id = g + 1, parent = g, kind = scene.Box, w = 4, h = 4, color = WHITE }
    assert putin 2 { id = g + 2, parent = g, kind = scene.Box, order = 1, x = 2, w = 4, h = 4, color = WHITE }
  }
}

-- The most alpha where steps 14 and 15 have their run, and how many
-- pixels there have any.
fn ink -> float, int = {
  var most = float 0
  var count = 0
  for y in 20..60 {
    for x in 40..80 {
      let a = alpha x y
      if a > most then most = a
      if a > 0.01 then count = count + 1
    }
  }
  most, count
}

-- The display's tick of frame step, and its pixels a unit.
fn tick step int -> u64 = if step < 5 then u64 (step + 1) else match step {
  5 => 100
  6 => 130
  7 => 162
  8 => 192
  _ => 224
}

fn scale step int -> f32 = if step == 3 then 2 else 1

-- What is put before frame step is shown.
fn before step int = {
  use std.scene std.scene.store
  match step {
    0 => {
      assert put { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = HALF | RED }
      assert put { id = 3, parent = 1, kind = scene.Box, order = 1, x = 16, y = 16, w = 24, h = 24, color = HALF | BLUE }
      assert put { id = 4, kind = scene.Group, x = 64, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 5, parent = 4, kind = scene.Box, x = 4, y = 4, w = 10, h = 10, color = OPAQUE | RED }
      assert put { id = 6, parent = 4, kind = scene.Box, x = 20, y = 4, w = 10, h = 10, color = OPAQUE | BLUE }
    }
    1 => {
      assert put { id = 7, kind = scene.Group, y = 40, w = 20, h = 20, radii = scene.round 1000 }
      assert put { id = 8, parent = 7, kind = scene.Box, w = 20, h = 20, color = WHITE, flags = scene.NODE_INPUT }
      assert put { id = 9, kind = scene.Group, x = 32, y = 40, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 10, parent = 9, kind = scene.Group, y = 4, w = 12, h = 12, radii = scene.round 3 }
      assert put { id = 11, parent = 10, kind = scene.Box, w = 12, h = 12, color = WHITE, flags = scene.NODE_INPUT }
      assert put { id = 12, kind = scene.Group, x = 64, y = 40, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 13, parent = 12, kind = scene.Group, w = 20, h = 20, radii = scene.round 9 }
      assert put { id = 14, parent = 13, kind = scene.Group, y = 4, w = 12, h = 12, radii = scene.round 3 }
      assert put { id = 15, parent = 14, kind = scene.Box, w = 12, h = 12, color = WHITE, flags = scene.NODE_INPUT }
    }
    2 => {
      for id in 1..16 { let _ = store.delete 0 (u32 id) }
      assert put { id = 2, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = HALF | RED }
    }
    3 => {
      let _ = store.delete 0 2
      assert put { id = 1, kind = scene.Group, x = 10, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 12, h = 12, color = HALF | RED }
      assert put { id = 3, parent = 1, kind = scene.Box, order = 1, x = 10, y = 10, w = 12, h = 12, color = HALF | BLUE }
    }
    4 => {
      for id in 1..4 { let _ = store.delete 0 (u32 id) }
      assert put { id = 1, kind = scene.Group, x = 8.5, y = 8.5, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 2, parent = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 3, parent = 2, kind = scene.Box, w = 20, h = 20, color = WHITE }
      assert put { id = 4, parent = 2, kind = scene.Box, order = 1, x = 4, y = 4, w = 12, h = 12, color = WHITE }
      assert put { id = 5, kind = scene.Group, x = 48.5, y = 8.5, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 6, parent = 5, kind = scene.Box, w = 20, h = 20, color = HALF | WHITE & 0x0000FFFFFFFFFFFF }
      assert put { id = 7, kind = scene.Group, x = 8.5, y = 36.5, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 8, parent = 7, kind = scene.Group, w = 20, h = 20, radii = scene.round 6, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 9, parent = 8, kind = scene.Box, w = 20, h = 20, color = WHITE }
      assert put { id = 10, parent = 8, kind = scene.Box, order = 1, x = 4, y = 4, w = 12, h = 12, color = WHITE }
      assert put { id = 11, kind = scene.Group, x = 48.5, y = 36.5, w = 20, h = 20, radii = scene.round 10 }
      assert put { id = 12, parent = 11, kind = scene.Group, w = 20, h = 20, radii = scene.round 6 }
      assert put { id = 13, parent = 12, kind = scene.Box, w = 20, h = 20, color = HALF | WHITE & 0x0000FFFFFFFFFFFF }
    }
    5 => {
      for id in 1..14 { let _ = store.delete 0 (u32 id) }
      assert put { id = 1, kind = scene.Group }
      assert put { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 24, h = 24, color = OPAQUE | RED }
      assert put { id = 3, parent = 1, kind = scene.Box, order = 1, x = 16, y = 16, w = 24, h = 24, color = OPAQUE | BLUE }
    }
    6 => {
      assert put { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF, curve = scene.Linear, duration = 1000 }
      store.advance 0 101
    }
    8 => {
      assert put { id = 1, kind = scene.Group, curve = scene.Linear, duration = 1000 }
      store.advance 0 163
    }
    10 => { assert put { id = 1, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF } }
    11 => {
      assert put { id = 2, parent = 1, kind = scene.Box, x = 4, y = 4, w = 90, h = 24, color = OPAQUE | RED }
    }
    12 => {
      assert put { id = 4, parent = 1, kind = scene.Group, order = 2, x = 50, y = 30, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 5, parent = 4, kind = scene.Box, w = 12, h = 12, color = WHITE }
      assert put { id = 6, parent = 4, kind = scene.Box, order = 1, x = 8, y = 8, w = 12, h = 12, color = WHITE }
    }
    13 => {
      for id in 1..7 { let _ = store.delete 0 (u32 id) }
      for q in 0..9 {
        let g = u32 (q * 3 + 1)
        assert put { id = g, kind = scene.Group, order = u32 q, x = f32 (2 + q * 12), y = 4, flags = scene.NODE_OPACITY, color = HALF }
        assert put { id = g + 1, parent = g, kind = scene.Box, w = 6, h = 6, color = OPAQUE | RED }
        assert put { id = g + 2, parent = g, kind = scene.Box, order = 1, x = 2, y = 2, w = 6, h = 6, color = OPAQUE | RED }
      }
    }
    14 => {
      use std.text
      for id in 1..28 { let _ = store.delete 0 (u32 id) }
      text.fontinit ()
      let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 "H"[0])
      var places = buffer 64 byte
      for i in 0..2 {
        let one = encode scene.Placement { u32 glyph, i32 (i * 2 * 64), i32 (32 * 64) }
        for b in one { push places b }
      }
      assert put { id = 1, kind = scene.Group, x = 40, y = 20, flags = scene.NODE_OPACITY, color = HALF }
      assert store.put 0 { id = 2, parent = 1, kind = scene.GlyphRun, w = 60, h = 40, color = WHITE, em = 32, weight = u32 (text.variation.coord 400 + text.variation.ONE), resource = text.fontname, textsize = u32 places.len } places[0..places.len] 0 scene.NoReason == scene.NoReason
    }
    15 => {
      assert put { id = 3, parent = 1, kind = scene.Box, order = 1, x = 56, y = 36, w = 4, h = 4, color = WHITE }
    }
    16 => {
      for id in 1..4 { let _ = store.delete 0 (u32 id) }
      nested 0
    }
    _ => if step >= 17 && step < 23 then tiled (7 + (step - 17) % 2) (step == 19 || step == 20) (step >= 21) else if step == 23 then {
      cleared ()
      for id in 1..30 { let _ = store.delete 0 (u32 id) }
      assert put { id = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
      assert put { id = 2, parent = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
      assert put { id = 3, parent = 2, kind = scene.Group, x = 4, y = 4, w = 30, h = 30, radii = scene.round 10, flags = scene.NODE_OPACITY }
      assert put { id = 4, parent = 3, kind = scene.Box, w = 30, h = 30, color = WHITE }
      assert put { id = 5, parent = 2, kind = scene.Group, order = 1, x = 40, y = 4, flags = scene.NODE_OPACITY, color = HALF }
      assert put { id = 6, parent = 5, kind = scene.Box, w = 20, h = 20, color = WHITE }
      assert put { id = 7, parent = 5, kind = scene.Box, order = 1, x = 10, w = 20, h = 20, color = WHITE }
      assert put { id = 8, parent = 2, kind = scene.Group, order = 2, x = 80, y = 4, w = 30, h = 30, radii = scene.round 10 }
      assert put { id = 9, parent = 8, kind = scene.Box, w = 30, h = 30, color = OPAQUE | RED }
      assert put { id = 12, parent = 8, kind = scene.Group, order = 1, w = 30, h = 30, radii = scene.round 2 }
      assert put { id = 10, parent = 12, kind = scene.Group, w = 30, h = 30, radii = scene.round 4, flags = scene.NODE_OPACITY }
      assert put { id = 11, parent = 10, kind = scene.Box, w = 30, h = 30, color = OPAQUE | BLUE }
    } else if step == 24 then {
      cleared ()
      for id in 1..30 { let _ = store.delete 0 (u32 id) }
      assert put { id = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
      assert put { id = 2, parent = 1, kind = scene.Group, w = 120, h = 64, radii = scene.round 2 }
      for q in 0..8 {
        let g = u32 (3 + q * 3)
        assert put { id = g, parent = 2, kind = scene.Group, order = u32 q, x = f32 (4 + q * 12), y = 4, flags = scene.NODE_OPACITY, color = HALF }
        assert put { id = g + 1, parent = g, kind = scene.Box, w = 6, h = 6, color = WHITE }
        assert put { id = g + 2, parent = g, kind = scene.Box, order = 1, x = 3, w = 6, h = 6, color = WHITE }
      }
      assert put { id = 27, parent = 2, kind = scene.Group, order = 8, x = 4, y = 30, w = 30, h = 30, radii = scene.round 10, flags = scene.NODE_OPACITY | scene.NODE_INPUT }
      assert put { id = 28, parent = 27, kind = scene.Box, w = 30, h = 30, color = WHITE, flags = scene.NODE_INPUT }
    }
  }
}

-- What frame step must have shown.
fn after step int = {
  use std.scene.store std.scene
  match step {
    0 => {
      assert frame.scopen == 1 && frame.scopes[0].used && store.targets[0].w == 64 && store.targets[0].h == 64 && store.targets[1].w == 0
      assert pixel 8 8 == 0x3400000000003400 && pixel 20 20 == 0x3600340000003000 && pixel 34 34 == 0x3400340000000000 && pixel 50 50 == 0
      assert pixel 72 8 == 0x3800000000003800 && pixel 88 8 == 0x3800380000000000
      print "scene_scopes: two half-opaque boxes that overlap under a half-opaque group were one picture at half, and two that do not were each drawn at half with no picture\n"
    }
    1 => {
      assert frame.scopen == 2 && frame.scopes[1].forced && frame.scopes[1].used && store.targets[1].w == 64 && frame.grouprounds == 6
      assert pixel 0 40 == 0 && pixel 10 50 == WHITE && alpha 1 45 > 0 && alpha 1 45 < 1
      assert store.pick frame 10.5 50.5 (-1) >= 0 && store.pick frame 0.5 40.5 (-1) < 0 && frame.rounds[store.SCENES].radii[0] == 10
      assert alpha 32 46 < 0.5 && alpha 43 44 < 0.5 && pixel 37 50 == WHITE
      assert alpha 64 46 < 0.5 && alpha 75 44 < 0.5 && pixel 69 50 == WHITE
      assert store.pick frame 37.5 50.5 (-1) >= 0 && store.pick frame 43.5 44.5 (-1) < 0 && store.pick frame 32.5 46.5 (-1) < 0
      assert store.pick frame 69.5 50.5 (-1) >= 0 && store.pick frame 65.5 44.5 (-1) < 0 && alpha 65 44 < 0.5
      print "scene_scopes: a group's rounded clip cut its corners, its radii of 1000 cut to half its side, one inside another cut what the other left, and one inside two was a picture that all three cut, for the pointer too\n"
    }
    2 => {
      assert frame.scopen == 0 && store.targets[0].w == 0 && store.targets[1].w == 0 && pixel 8 8 == 0x3800000000003800
      assert !put { id = 3, kind = scene.Box, w = 4, h = 4, flags = scene.NODE_OPACITY, color = HALF }
      assert !put { id = 3, kind = scene.Group, flags = scene.NODE_OPACITY, color = HALF | RED }
      assert !put { id = 3, kind = scene.Group, color = HALF }
      assert !put { id = 3, kind = scene.GlyphRun, radii = scene.round 2 }
      assert !put { id = 3, kind = scene.Group, w = 20, radii = scene.round 2 } && !put { id = 3, kind = scene.Group, radii = scene.round 2 }
      print "scene_scopes: a frame with no such group made no target, and an opacity on a box, a group's color beyond its alpha and the radii of a group that does not clip were refused\n"
    }
    3 => {
      assert frame.scopen == 1 && frame.scopes[0].used && frame.scopes[0].px == 28 && frame.scopes[0].py == 8 && frame.scopes[0].pw == 36 && frame.scopes[0].ph == 36
      assert pixel 27 10 == 0 && pixel 28 8 == 0x3400000000003400 && pixel 45 25 == 0x3600340000003000 && pixel 63 43 == 0x3400340000000000 && pixel 64 43 == 0 && pixel 70 50 == 0
      print "scene_scopes: at two pixels a unit the group's picture began at its own pixel and was drawn where the group is\n"
    }
    4 => {
      assert frame.scopen == 2 && frame.scopes[0].used && !frame.scopes[0].forced && frame.scopes[1].used && !frame.scopes[1].forced && frame.grouprounds == 6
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
      print "scene_scopes: a group at a half with a box over another, inside a rounded clip, and one that clips to its own corners too, were cut by each clip once: every pixel within " (int (worst * 10000)) " ten-thousandths of a box at a half there, " edge " of them on an edge\n"
    }
    5 => { assert frame.scopen == 0 && pixel 8 8 == OPAQUE | RED }
    6 | 8 => { assert frame.scopen == 1 && alpha 8 8 > 0.74 && alpha 8 8 < 0.76 }
    7 => {
      assert frame.scopen == 1 && pixel 8 8 == 0x3800000000003800 && pixel 20 20 == 0x3800380000000000
    }
    9 => {
      assert frame.scopen == 0 && store.targets[0].w == 0 && pixel 8 8 == OPAQUE | RED
      print "scene_scopes: an opacity a put gave a group by a curve came from none by way of three quarters to a half, and one a put took went back the same way\n"
    }
    10 => {
      assert frame.scopen == 1 && store.targets[0].w == 64 && pixel 8 8 == 0x3800000000003800
    }
    11 => {
      assert frame.scopen == 1 && frame.scopes[0].pw == 90 && store.targets[0].w == 128 && store.targets[0].h == 64 && pixel 90 8 == 0x3800000000003800 && pixel 20 20 == 0x3800380000000000 && pixel 95 8 == 0
    }
    12 => {
      assert frame.scopen == 2 && frame.scopes[0].used && frame.scopes[1].used && store.targets[1].w == 64
      assert pixel 52 32 == 0x3400340034003400 && pixel 60 40 == 0x3400340034003400 && pixel 68 48 == 0x3400340034003400 && pixel 90 8 == 0x3800000000003800 && pixel 72 45 == 0
    }
    14 => {
      let most, count = ink ()
      assert frame.scopen == 0 && frame.rows[1].fade == 0.5 && most > 0.74 && most < 0.76 && count > 100
      inked = count
    }
    15 => {
      let most, count = ink ()
      assert frame.scopen == 1 && frame.scopes[0].used && frame.rows[1].fade == 0 && most > 0.49 && most < 0.51 && count == inked
      print "scene_scopes: a run of two glyphs that overlap under a group at a half was drawn at a half with no picture, three quarters where they overlap, and with a box beside them in a picture, the same " inked " pixels inked and none past a half\n"
    }
    16 => {
      assert frame.scopen == 3 && frame.scopes[2].used && frame.scopes[2].fade == 0.75
      assert alpha 61 9 == 0.25 && alpha 56 9 == 0.25 && alpha 66 9 == 0.25 && pixel 52 9 == 0 && pixel 70 9 == 0
      assert alpha 11 9 == 0.25 && alpha 20 20 == 0.25 && pixel 30 9 == 0
      print "scene_scopes: a picture after a picture in a picture, all under a group at a half that has none, was drawn as a picture, a quarter where its two boxes overlap and where they do not\n"
    }
    17 | 19 | 21 => {
      var used = 0
      for q in 0..frame.scopen { if frame.scopes[q].used then used = used + 1 }
      assert used == 8 && alpha 40 20 == 0.5 && alpha 16 9 > 0.33 && alpha 16 9 < 0.4 && alpha 59 43 == (if step == 21 then 0 else 0.5)
      for q in 0..8192 { kept[q] = alpha (q % W) (q / W) }
    }
    18 | 20 | 22 => {
      var used = 0
      for q in 0..frame.scopen { if frame.scopes[q].used then used = used + 1 }
      assert used == 8 && frame.scopen == 8
      var most = float 0
      for y in 0..44 {
        for x in 0..62 {
          let d = alpha x y - kept[y * W + x]
          if d > most then most = d
          if -d > most then most = -d
        }
      }
      assert most < 0.004
      if step == 22 then print "scene_scopes: the picture of a group in a tile inside two rounded clips, and inside three, and of one there with round corners of its own, was the same pixels at the tile's round corner when the frame had no picture left for the tile as when it had one\n"
    }
    23 => {
      assert frame.scopen == 4 && !frame.scopes[0].used && frame.scopes[1].used && frame.scopes[2].used && !frame.scopes[3].used && frame.targetbytes == 65536
      assert store.targets[0].w == 64 && store.targets[1].w == 64 && store.targets[2].w == 0
      assert alpha 19 19 == 0 && alpha 45 10 == 0.5 && alpha 55 10 == 0.5 && alpha 65 10 == 0.5 && pixel 95 19 == OPAQUE | RED && pixel 80 4 == 0 && pixel 81 19 == OPAQUE | RED
      print "scene_scopes: a rounded group at no opacity inside two rounded clips took none of the frame's targets, the group at a half after it was drawn from the first, and one such group in a rounded group's picture left that picture as its box drew it\n"
    }
    24 => {
      var used = 0
      for q in 0..frame.scopen { if frame.scopes[q].used then used = used + 1 }
      assert frame.scopen == 9 && used == 8 && !frame.scopes[8].used && frame.scopes[8].forced && frame.targetbytes == 262144
      for q in 0..8 { assert alpha (5 + q * 12) 7 == 0.5 && alpha (9 + q * 12) 7 == 0.5 }
      assert alpha 19 45 == 0 && store.pick frame 5.5 31.5 (-1) < 0 && store.pick frame 19.5 45.5 (-1) >= 0
      print "scene_scopes: after eight pictures a rounded group at no opacity inside two rounded clips was a scope with none, which cut the pointer, and each of the eight was drawn from its own\n"
    }
    _ => {
      var used = 0
      for q in 0..frame.scopen { if frame.scopes[q].used then used = used + 1 }
      assert frame.scopen == 8 && used == 8 && store.targets[7].w == 64
      for q in 0..8 {
        assert pixel (5 + q * 12) 7 == 0x3800000000003800 && pixel (3 + q * 12) 5 == 0x3800000000003800
      }
      assert pixel 99 5 == 0x3800000000003800 && alpha 101 7 > 0.74 && alpha 101 7 < 0.76
      print "scene_scopes: a picture that grew past its target's side had a larger one, a group with a picture inside one with a picture was drawn at a quarter, and of nine groups that each need a picture the ninth was drawn with its opacity on each box\n"
    }
  }
}

-- Both layers have alpha 1/2. The source contains two overlapping
-- opaque boxes. Its fade applies once. Compare premultiplied RGBA16F
-- in encoded P3 with double-precision results rounded to half.
fn probe g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target, mode std.scene.Blend, want u64 = {
  assert put { id = 2, kind = std.scene.Group, order = 1, x = 6, y = 3, blend = mode, flags = std.scene.NODE_OPACITY, color = HALF }
  shows g fonts target (100 + int (u32 mode)) 100 2
  checkblend mode (pixel 19 12) want
  checkblend mode (pixel 6 6) 0x3800344C35E23238
}

fn checkblend mode std.scene.Blend, got u64, want u64 = {
  assert got >> 48 == want >> 48
  for i in 0..3 {
    let shift = u64 (i * 16)
    let d = std.scene.store.unhalf (got >> shift & 65535) - std.scene.store.unhalf (want >> shift & 65535)
    if d < -0.001 || d > 0.001 then {
      print "scene_scopes: blend " (u32 mode) " got " got " expected " want "\n"
      panic "scene_scopes: wrong blend pixel\n"
    }
  }
}

-- A Multiply inside an off-origin opacity picture reads the red
-- in that picture, not the blue on the final surface.
-- A unit disc covers pi/4 of each corner pixel. Plus Darker with
-- black must leave the uncovered fraction of the white backdrop.
fn blends g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, target std.paint.sdr.Target = {
  use std.scene
  scene.store.clearnodes 0
  assert put { id = 1, kind = scene.Box, x = 2, y = 2, w = 24, h = 16, color = 0x3800340038003000 }
  assert put { id = 2, kind = scene.Group }
  assert put { id = 3, parent = 2, kind = scene.Box, w = 10, h = 8, color = WHITE }
  assert put { id = 4, parent = 2, order = 1, kind = scene.Box, x = 1, w = 10, h = 8, color = 0x3C002C0034003A00 }
  var expected = arr 18 u64
  expected[int (u32 scene.Normal)] = 0x3A00345E373D384D
  expected[int (u32 scene.Darken)] = 0x3A00345E373D36A2
  expected[int (u32 scene.Multiply)] = 0x3A0033B536AB3672
  expected[int (u32 scene.PlusDarker)] = 0x3A003108362E3628
  expected[int (u32 scene.ColorBurn)] = 0x3A003284371E364D
  expected[int (u32 scene.Lighten)] = 0x3A0035683804384D
  expected[int (u32 scene.Screen)] = 0x3A0035EB384D3865
  expected[int (u32 scene.PlusLighter)] = 0x3C00368439173914
  expected[int (u32 scene.ColorDodge)] = 0x3A00363B388B388A
  expected[int (u32 scene.Overlay)] = 0x3A003495380E37D1
  expected[int (u32 scene.SoftLight)] = 0x3A00350F380B375B
  expected[int (u32 scene.HardLight)] = 0x3A003473380E383F
  expected[int (u32 scene.Difference)] = 0x3A00344C35E2370C
  expected[int (u32 scene.Exclusion)] = 0x3A0035533705376B
  expected[int (u32 scene.Hue)] = 0x3A0034ED375B3811
  expected[int (u32 scene.Saturation)] = 0x3A003531383435FA
  expected[int (u32 scene.Color)] = 0x3A00345C373B384C
  expected[int (u32 scene.Luminosity)] = 0x3A00356A380536A4
  for i in 0..expected.len {
    var bytes = arr 4 byte
    store bytes 0 (u32 i)
    probe g fonts target (try decode scene.Blend bytes) expected[i]
  }
  assert put { id = 2, kind = scene.Group, order = 1, blend = scene.PlusLighter }
  assert put { id = 4, parent = 2, order = 1, kind = scene.Box, w = 10, h = 8, color = WHITE }
  shows g fonts target 118 101 1
  checkblend scene.PlusLighter (pixel 4 4) 0x3C003D133D793CC7
  scene.store.clearnodes 0
  assert put { id = 1, kind = scene.Box, w = 64, h = 32, color = OPAQUE | BLUE }
  assert put { id = 2, kind = scene.Group, x = 14, y = 6, order = 1, flags = scene.NODE_OPACITY, color = HALF }
  assert put { id = 3, parent = 2, kind = scene.Box, w = 24, h = 16, color = OPAQUE | RED }
  assert put { id = 4, parent = 2, kind = scene.Group, order = 1, x = 8, y = 4, w = 8, h = 8, radii = scene.round 4, blend = scene.Multiply, flags = scene.NODE_OPACITY, color = HALF }
  assert put { id = 5, parent = 4, kind = scene.Box, w = 20, h = 20, color = OPAQUE | BLUE }
  shows g fonts target 119 102 2
  assert frame.scopen == 2 && frame.scopes[0].used && frame.scopes[1].used
  assert pixel 52 28 == 0x3C00380000003400
  assert pixel 44 20 == 0x3C00380000003800
  assert pixel 62 28 == 0x3C00380000003800
  scene.store.clearnodes 0
  assert put { id = 1, kind = scene.Box, w = 8, h = 8, color = WHITE }
  assert put { id = 2, kind = scene.Group, order = 1, blend = scene.PlusDarker }
  assert put { id = 3, parent = 2, kind = scene.Box, x = 1, y = 1, w = 2, h = 2, radii = scene.round 1, color = OPAQUE }
  shows g fonts target 120 103 1
  let edge = scene.store.unhalf (pixel 1 1 & 65535)
  assert edge > 0.213 && edge < 0.216 && pixel 0 0 == WHITE
  print "scene_scopes: 18 group blend modes, opacity and extended range addition passed\n"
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
    edges ()
    for step in 0..STEPS {
      before step
      shows g fonts target (step + 1) (tick step) (scale step)
      after step
    }
    blends g fonts target
  }
}
