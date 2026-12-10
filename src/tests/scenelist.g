-- tests.scenelist: a canvas's display list (cell/scene.h, "Display
-- lists"), in this program's own cell: lists given to canvases of
-- scene 0 of std.scene.store, which checks each and keeps it; a frame
-- of them drawn with std.paint onto a target of binary16, whose pixels
-- are read back as they are; the same list drawn by this program
-- through std.scene.list, for the same pixels; and the same draws put
-- as nodes under a group with the canvas's box, for the same pixels.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/scenelist.g.bin
-- run: scenelist: a list for no node and for a box, of half a draw, past a list's size, of a group, a canvas, a draw with an id, a parent, an order, a flag or a curve, an image, a scroll, a number and a color that are none, a box with text, a run cut short of its placements, and a run of another face, of no size, of no glyph, of a glyph the face has not and one that says something, was refused, and the canvas kept its two draws; a canvas with a color was no node
-- run: scenelist: four canvases had 1365 draws each once another's list went, a fifth had room for one draw and not for two, and the lists were whole after 12000 lists of one draw beside the four packed them eight times; a canvas put as a box had none, one put elsewhere kept its own, and a scene that ended left the next its room
-- run: scenelist: a canvas showed its list cut to its box, <n> pixels inked, the list drawn by std.paint in this program was the same pixels, and so were its draws put as nodes under a group with that box
-- run: scenelist: a canvas put elsewhere showed the list it had there, pixel for pixel
-- run: scenelist: a canvas of two draws that overlap under a group at a half was one picture at a half, and one of a single draw under a canvas with no list was drawn at a half with no picture
-- run: scenelist: three canvases of 1365 draws each were drawn in two parts, and the first was picked where its list draws nothing
-- run: scenelist: a frame drawn after its canvas went drew nothing of the canvas that took its id
-- run: scenelist: 1000 boxes as a canvas's list were checked and kept in <n> us and their frame placed and drawn in <n> us; as nodes they were put in <n> us and their frame placed and drawn in <n> us
global frame std.scene.store.Frame

const W int = 128
const H int = 64

-- The target's pixels as read back, and those of the frame before.
global px arr 65536 byte

global kept arr 65536 byte

const HALF u64 = 0x3800000000000000
const RED u64 = 0x3C00
const BLUE u64 = 0x3C0000000000
const OPAQUE u64 = 0x3C00000000000000
const WHITE u64 = 0x3C003C003C003C00

-- The longest list of whole draws with no placements: 1365 draws.
const LONGEST int = 262080

-- A list this program writes, with room for one that is too long, and
-- where it ends.
global draws arr 262336 byte

global end int = 0

-- Pixel x, y as the target has it: red, green, blue and alpha, each a
-- binary16's bits, premultiplied; and as the frame before had it.
fn pixel x int, y int -> u64 = load u64 px[0..65536] (y * 1024 + x * 8)

fn before x int, y int -> u64 = load u64 kept[0..65536] (y * 1024 + x * 8)
fn alpha x int, y int -> float = std.scene.store.unhalf (pixel x y >> 48)
fn near a float, b float -> bool = a > b - 0.01 && a < b + 0.01
fn put n std.scene.Node -> bool = std.scene.store.put 0 n "" 0 std.scene.NoReason == std.scene.NoReason

-- The f32 whose binary32 bits are v: a NaN, which no literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scenelist: FAILED: no f32 of bits\n"

-- A draw onto the end of the list.
fn add n std.scene.Node, placements str = {
  let to = std.scene.list.add draws[0..262336] end n placements
  assert to > end
  end = to
}

-- The list given to canvas id.
fn give id u32 -> std.scene.RefusalReason = std.scene.store.list 0 id draws[0..262336] 0 end

-- Why the store refuses a list of draw n alone for canvas 1.
fn alone n std.scene.Node, placements str -> std.scene.RefusalReason = {
  end = 0
  add n placements
  give 1
}

-- A list of n boxes of one unit, w wide, forty a row.
fn dots n int, w f32 = {
  end = 0
  for i in 0..n {
    add std.scene.Node { kind = std.scene.Box, x = f32 (i % 40), y = f32 (i / 40), w = w, h = 1, color = WHITE } ""
  }
}

-- Draw i of the list node id has, as the store keeps it.
fn drawof id u32, i int -> std.scene.Node = {
  use std.scene.store std.scene
  let c = store.nodeof 0 id
  let off = store.nodes[c].listat + i * scene.NODE_BYTES
  assert i < store.nodes[c].listn
  try decode scene.Node store.lists[0].bytes[off..off + scene.NODE_BYTES]
}

-- What the store refuses of a list (cell/scene.h, "Display lists"),
-- each refusal leaving the canvas the list it had: one for no node or
-- for a node that is no canvas; one that is not whole draws, or longer
-- than a list is; and a draw that is no box of a color and no run of
-- the bundled face, that has what only a node has, or that a put of
-- that node would refuse. A canvas has no color of its own.
fn refusals = {
  use std.scene std.scene.store std.text
  assert put scene.Node { id = 1, kind = scene.Canvas, x = 8, y = 8, w = 40, h = 30 }
  assert put scene.Node { id = 2, kind = scene.Box, order = 1, x = 100, w = 4, h = 4, color = WHITE }
  let box = scene.Node { kind = scene.Box, w = 10, h = 10, color = WHITE }
  end = 0
  add box ""
  add box ""
  assert give 9 == scene.BadId && give 2 == scene.BadKind && give 1 == scene.NoReason
  assert !put scene.Node { id = 3, kind = scene.Canvas, w = 4, h = 4, color = WHITE }
  let c = store.nodeof 0 1
  assert store.nodes[c].listn == 2 && store.lists[0].live == 384
  assert store.list 0 1 draws[0..262336] 0 (end - 16) == scene.BadText
  assert store.list 0 1 draws[0..262336] 0 (scene.LIST_MAX + 192) == scene.BadText
  assert alone scene.Node { kind = scene.Group } "" == scene.BadKind
  assert alone scene.Node { kind = scene.Canvas, w = 4, h = 4 } "" == scene.BadKind
  var bad = box
  bad.id = 3
  assert alone bad "" == scene.BadKind
  bad = box
  bad.parent = 1
  assert alone bad "" == scene.BadKind
  bad = box
  bad.order = 1
  assert alone bad "" == scene.BadKind
  bad = box
  bad.flags = scene.NODE_INPUT
  assert alone bad "" == scene.BadKind
  bad = box
  bad.curve = scene.EaseOut
  bad.duration = 100
  assert alone bad "" == scene.BadKind
  bad = box
  bad.paint = scene.ImagePaint
  bad.color = 0
  assert alone bad "" == scene.BadKind
  bad = box
  bad.scrollx = 1
  assert alone bad "" == scene.BadKind
  bad = box
  bad.x = bits 0x7FC00000
  assert alone bad "" == scene.BadNumber
  bad = box
  bad.w = -1
  assert alone bad "" == scene.BadNumber
  bad = box
  bad.color = OPAQUE | 0x7C00
  assert alone bad "" == scene.BadColor
  assert alone box "twelve bytes" == scene.BadText
  text.fontinit ()
  let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 "H"[0])
  let run = scene.Node { kind = scene.GlyphRun, w = 30, h = 30, color = WHITE, em = 32, weight = u32 (text.variation.coord 400 + text.variation.ONE), resource = text.fontname }
  var places = buffer 16 byte
  let one = encode scene.Placement { u32 glyph, 0, i32 (24 * 64) }
  for b in one { push places b }
  assert alone run places[0..places.len] == scene.NoReason && store.nodes[c].listn == 1
  assert end == 208 && store.list 0 1 draws[0..262336] 0 192 == scene.BadText && store.nodes[c].listn == 1
  end = 0
  add box ""
  add box ""
  assert give 1 == scene.NoReason
  bad = run
  bad.resource = arr 32 byte
  assert alone bad places[0..places.len] == scene.BadResource
  bad = run
  bad.em = 0
  assert alone bad places[0..places.len] == scene.BadSource
  assert alone run "" == scene.BadText
  assert alone run "thirteen byte" == scene.BadText
  var past = buffer 16 byte
  let none = encode scene.Placement { u32 text.inter.GLYPHS, 0, 0 }
  for b in none { push past b }
  assert alone run past[0..past.len] == scene.BadSource
  var saying = buffer 32 byte
  for b in one { push saying b }
  for b in one { push saying b }
  assert alone run saying[0..saying.len] == scene.NoReason && store.nodes[c].listn == 1
  bad = run
  bad.saidsize = 12
  assert alone bad saying[0..saying.len] == scene.BadText
  end = 0
  add box ""
  add box ""
  assert give 1 == scene.NoReason
  assert store.nodes[c].listn == 2 && store.lists[0].live == 384 && (drawof 1 1).w == 10
  print "scenelist: a list for no node and for a box, of half a draw, past a list's size, of a group, a canvas, a draw with an id, a parent, an order, a flag or a curve, an image, a scroll, a number and a color that are none, a box with text, a run cut short of its placements, and a run of another face, of no size, of no glyph, of a glyph the face has not and one that says something, was refused, and the canvas kept its two draws; a canvas with a color was no node\n"
}

-- The room a scene's lists have (cell/scene.h, SCENE_LISTS_SIZE):
-- with canvas 1's two draws kept, three canvases have the longest
-- list and the fourth is refused; with canvas 1 gone it is taken. The
-- bytes of a list that went stay until the room is wanted: the 1,584 of
-- the five lists canvas 1 was given. The room is a list's more than
-- the lists may be, so the lists are packed once for a list's bytes
-- put: 12,000 lists of one draw for a canvas beside four that have
-- the longest pack them eight times, not 12,000, and each list is
-- whole after. A canvas put as another kind has no list; one put
-- again as a canvas has the one it had; a scene with no canvas has no
-- byte of a list; and a scene that ended leaves its room whole to the
-- next.
fn rooms = {
  use std.scene.store std.scene
  for q in 0..5 {
    assert put scene.Node { id = u32 (10 + q), kind = scene.Canvas, order = u32 (2 + q), w = 40, h = 35 }
  }
  for q in 0..4 {
    dots 1365 (f32 (q + 1))
    let over = scene.list.add draws[0..262336] end scene.Node { kind = scene.Box } ""
    assert end == LONGEST && over < 0
    if q < 3 then assert give (u32 (10 + q)) == scene.NoReason
  }
  assert give 13 == scene.BadFull && store.nodes[store.nodeof 0 13].listn == 0
  assert store.delete 0 1 && store.lists[0].live == 3 * LONGEST && store.lists[0].end == 3 * LONGEST + 1584
  assert give 13 == scene.NoReason && store.lists[0].end == 4 * LONGEST + 1584 && store.lists[0].live == 4 * LONGEST
  assert (drawof 10 0).w == 1 && (drawof 12 700).w == 3 && (drawof 12 700).x == 20 && (drawof 12 700).y == 17 && (drawof 13 1364).w == 4
  dots 2 9
  assert give 14 == scene.BadFull
  dots 1 9
  assert give 14 == scene.NoReason && store.lists[0].end == 4 * LONGEST + 1584 + 192
  var packs = 0
  var last = store.lists[0].end
  for _ in 0..12000 {
    assert give 14 == scene.NoReason
    if store.lists[0].end < last then packs = packs + 1
    last = store.lists[0].end
  }
  if packs != 8 then {
    print "scenelist: 12000 lists of one draw beside four of the longest packed the scene's lists " packs " times\n"
    panic "scenelist: FAILED: a scene's lists were not packed once for a list's bytes put\n"
  }
  assert store.lists[0].live == 4 * LONGEST + 192
  assert give 10 == scene.NoReason && store.lists[0].live == 3 * LONGEST + 384
  assert (drawof 10 0).w == 9 && (drawof 11 0).w == 2 && (drawof 11 1364).x == 4 && (drawof 12 700).w == 3 && (drawof 13 1364).w == 4 && (drawof 14 0).w == 9
  assert put scene.Node { id = 11, kind = scene.Box, order = 3, w = 40, h = 35 }
  assert store.nodes[store.nodeof 0 11].listlen == 0 && store.lists[0].live == 2 * LONGEST + 384
  assert put scene.Node { id = 12, kind = scene.Canvas, order = 4, x = 50, w = 40, h = 35 }
  assert store.nodes[store.nodeof 0 12].listn == 1365 && (drawof 12 700).w == 3
  for id in 2..15 { let _ = store.delete 0 (u32 id) }
  assert store.lists[0].live == 0
  assert put scene.Node { id = 2, kind = scene.Canvas, w = 40, h = 35 }
  dots 1365 1
  assert give 2 == scene.NoReason && store.lists[0].live == LONGEST
  store.clearnodes 0
  assert store.lists[0].live == 0 && store.lists[0].end == 0
  for q in 0..4 {
    assert put scene.Node { id = u32 (2 + q), kind = scene.Canvas, order = u32 q, w = 40, h = 35 }
    assert give (u32 (2 + q)) == scene.NoReason
  }
  assert store.lists[0].live == 4 * LONGEST && store.lists[0].end == 4 * LONGEST
  store.clearnodes 0
  print "scenelist: four canvases had 1365 draws each once another's list went, a fifth had room for one draw and not for two, and the lists were whole after 12000 lists of one draw beside the four packed them eight times; a canvas put as a box had none, one put elsewhere kept its own, and a scene that ended left the next its room\n"
}

-- The list of the first frames: a red box with round corners, a white
-- one with a blue border over its corner, a shadow, an H, and a box
-- that is half past the canvas's right edge and its lower one.
fn mixed = {
  use std.scene std.text
  end = 0
  add scene.Node { kind = scene.Box, x = 2, y = 2, w = 12, h = 12, radii = scene.round 4, color = OPAQUE | RED } ""
  add scene.Node { kind = scene.Box, x = 8, y = 8, w = 12, h = 12, color = WHITE, bordercolor = OPAQUE | BLUE, border = 2 } ""
  add scene.Node { kind = scene.Box, x = 24, y = 4, w = 8, h = 8, radii = scene.round 2, color = HALF, blur = 2 } ""
  let glyph = try text.truetype.glyph text.inter.FONT text.face (u32 "H"[0])
  var places = buffer 16 byte
  let one = encode scene.Placement { u32 glyph, 0, i32 (14 * 64) }
  for b in one { push places b }
  add scene.Node { kind = scene.GlyphRun, x = 2.5, y = 15, w = 16, h = 15, color = WHITE, em = 16, weight = u32 (text.variation.coord 400 + text.variation.ONE), resource = text.fontname } places[0..places.len]
  add scene.Node { kind = scene.Box, x = 30, y = 20, w = 20, h = 20, color = WHITE } ""
}

-- What frame step shows is made: the scene's nodes and their lists.
fn makes step int = {
  use std.scene std.scene.store
  match step {
    0 => {
      assert put scene.Node { id = 1, kind = scene.Canvas, x = 8, y = 8, w = 40, h = 30 }
      mixed ()
      assert give 1 == scene.NoReason
    }
    2 => {
      assert put scene.Node { id = 1, kind = scene.Canvas, x = -100, y = 8, w = 40, h = 30 }
      assert put scene.Node { id = 20, kind = scene.Group, order = 1, x = 8, y = 8, w = 40, h = 30 }
      var off = 0
      var q = 0
      while off < end {
        var n = try decode scene.Node draws[off..off + scene.NODE_BYTES]
        n.id = u32 (21 + q)
        n.parent = 20
        n.order = u32 q
        assert store.put 0 n draws[0..262336] (off + scene.NODE_BYTES) scene.NoReason == scene.NoReason
        off = off + (scene.NODE_BYTES + int n.textsize + 15) / 16 * 16
        q = q + 1
      }
      assert q == 5
    }
    3 => {
      assert store.delete 0 20
      assert put scene.Node { id = 1, kind = scene.Canvas, x = 60, y = 20, w = 40, h = 30 }
    }
    4 => {
      assert store.delete 0 1
      assert put scene.Node { id = 1, kind = scene.Group, x = 8, y = 8, flags = scene.NODE_OPACITY, color = HALF }
      assert put scene.Node { id = 2, parent = 1, kind = scene.Canvas, w = 40, h = 30 }
      end = 0
      add scene.Node { kind = scene.Box, w = 20, h = 20, color = WHITE } ""
      add scene.Node { kind = scene.Box, x = 10, w = 20, h = 20, color = WHITE } ""
      assert give 2 == scene.NoReason
    }
    5 => {
      end = 0
      add scene.Node { kind = scene.Box, w = 20, h = 20, color = WHITE } ""
      assert give 2 == scene.NoReason
      assert put scene.Node { id = 3, parent = 1, kind = scene.Canvas, order = 1, w = 40, h = 30 }
    }
    6 => {
      assert store.delete 0 1
      dots 1365 1
      for q in 0..3 {
        assert put scene.Node { id = u32 (1 + q), kind = scene.Canvas, order = u32 q, x = f32 (q * 40), w = 40, h = 35, flags = (if q == 0 then scene.NODE_INPUT else 0) }
        assert give (u32 (1 + q)) == scene.NoReason
      }
    }
    7 => {
      for q in 0..3 { assert store.delete 0 (u32 (1 + q)) }
      assert put scene.Node { id = 1, kind = scene.Canvas, x = 8, y = 8, w = 40, h = 30 }
      mixed ()
      assert give 1 == scene.NoReason
    }
    _ => { }
  }
}

-- What happens to the scene between frame step's placing and its
-- drawing: at 7 its canvas goes and another takes its id, with the
-- list the first had.
fn between step int = {
  if step == 7 then {
    assert std.scene.store.delete 0 1
    assert put std.scene.Node { id = 1, kind = std.scene.Canvas, x = 8, y = 8, w = 40, h = 30 }
    assert give 1 == std.scene.NoReason
  }
}

-- How many of the target's pixels have something, and how many are
-- not what the frame before had there.
fn inked -> int = {
  var n = 0
  for y in 0..H { for x in 0..W { if pixel x y != 0 then n = n + 1 } }
  n
}

fn changed -> int = {
  var n = 0
  for y in 0..H { for x in 0..W { if pixel x y != before x y then n = n + 1 } }
  n
}

-- Frame step read: what the store drew of a list, cut to the canvas,
-- at 0; the same pixels from this program's own drawing of the list at
-- 1, and from the list's draws as nodes under a group with the
-- canvas's box, the canvas put aside, at 2; the list where its canvas
-- was put next, with no list given, at 3;
-- one picture for a canvas of two draws that overlap under a group at
-- a half at 4, and none for a canvas of one draw at 5, which is drawn
-- at a half; and three canvases of the longest list at 6, more draws
-- than a part of a frame holds, each whole, the first picked over all
-- its box and the others not; and at 7 nothing, the frame's canvas
-- gone before the frame was drawn (between).
fn reads step int = {
  match step {
    0 => {
      assert pixel 14 12 == OPAQUE | RED && pixel 10 10 == 0 && pixel 17 17 == OPAQUE | BLUE && pixel 22 22 == WHITE
      assert alpha 36 16 > 0.3 && alpha 36 16 < 0.55 && alpha 41 16 > 0.01 && alpha 41 16 < 0.3
      assert pixel 47 37 == WHITE && pixel 48 37 == 0 && pixel 47 38 == 0 && pixel 37 29 == 0
      assert alpha 12 29 > 0.9 && pixel 16 29 == 0 && alpha 16 30 > 0.4 && frame.scopen == 0
      print "scenelist: a canvas showed its list cut to its box, " (inked ()) " pixels inked, "
    }
    1 => assert changed () == 0 && inked () > 400
    2 => {
      assert changed () == 0 && inked () > 400
      print "the list drawn by std.paint in this program was the same pixels, and so were its draws put as nodes under a group with that box\n"
    }
    3 => {
      var moved = 0
      for y in 0..H {
        for x in 0..W {
          let inside = x >= 60 && x < 100 && y >= 20 && y < 50
          if pixel x y != (if inside then before (x - 52) (y - 12) else 0) then moved = moved + 1
        }
      }
      assert moved == 0 && inked () > 400
      print "scenelist: a canvas put elsewhere showed the list it had there, pixel for pixel\n"
    }
    4 => {
      assert frame.scopen == 1 && frame.scopes[0].used
      assert near (alpha 12 12) 0.5 && near (alpha 22 12) 0.5 && near (alpha 32 12) 0.5 && pixel 40 12 == 0
    }
    5 => {
      assert frame.scopen == 0 && frame.targetbytes == 0 && frame.rows[0].fade == 0.5
      assert near (alpha 12 12) 0.5 && pixel 30 12 == 0
      print "scenelist: a canvas of two draws that overlap under a group at a half was one picture at a half, and one of a single draw under a canvas with no list was drawn at a half with no picture\n"
    }
    6 => {
      use std.scene.store
      assert pixel 0 0 == WHITE && pixel 39 33 == WHITE && pixel 102 8 == WHITE && pixel 84 34 == WHITE && pixel 85 34 == 0 && inked () == 4095
      assert store.pick frame 39.5 34.5 (-1) == 0 && store.pick frame 45.5 5.5 (-1) < 0 && store.pick frame 39.5 35.5 (-1) < 0
      print "scenelist: three canvases of 1365 draws each were drawn in two parts, and the first was picked where its list draws nothing\n"
    }
    7 => {
      assert inked () == 0
      print "scenelist: a frame drawn after its canvas went drew nothing of the canvas that took its id\n"
    }
    _ => { }
  }
}

-- The frames the test shows, one after another: main draws each from
-- one place, since what draws a frame is compiled into every place
-- that calls it, and is large.
const STEPS int = 8

-- What 1000 boxes cost the store as a canvas's list and as nodes
-- (docs/measurements/ui-canvas.md), the least of eight each: the
-- list checked and kept, or the nodes put, and a frame of them
-- placed and drawn, which is the instances written and the pass
-- sent, not the GPU's own time.
fn main = {
  use std.wgpu
  wgpu.run { g =>
    use std.scene.store std.scene std.paint std.paint.sdr
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = sdr.target g (u32 W) (u32 H)
    store.make 0
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    refusals ()
    rooms ()
    for step in 0..STEPS {
      for b in 0..65536 { kept[b] = px[b] }
      makes step
      if step == 1 then {
        paint.begin g paint.Screen { f32 W, f32 H, 1 } frame.rounds[0..0]
        scene.list.draw g (paint.clipto paint.Clip { 0, 0, f32 W, f32 H, 0 } 8 8 40 30) 8 8 draws[0..end] 0 target.view
      } else {
        store.open frame (step + 1) 1 1 1
        store.advance 0 (u64 step)
        store.place frame 0 paint.Clip { 0, 0, f32 W, f32 H, 0 } 0
        frame.drawn = frame.rows.len
        between step
        store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
      }
      paint.part g target.view
      if !sdr.capture g target px[0..65536] then panic "scenelist: FAILED: the frame was not read back\n"
      reads step
    }
    var took = arr 4 int
    for way in 0..2 {
      store.clearnodes 0
      dots 1000 1
      if way == 0 then assert put scene.Node { id = 1, kind = scene.Canvas, w = 40, h = 35 }
      for i in 0..16 {
        let t0 = cpuTicks ()
        if i < 8 && way == 0 then {
          assert give 1 == scene.NoReason
        } else if i < 8 then {
          for b in 0..1000 {
            assert put scene.Node { id = u32 (1 + b), kind = scene.Box, order = u32 b, x = f32 (b % 40), y = f32 (b / 40), w = 1, h = 1, color = WHITE }
          }
        } else {
          store.open frame (100 + way * 16 + i) 1 1 1
          store.advance 0 (u64 (100 + way * 16 + i))
          store.place frame 0 paint.Clip { 0, 0, f32 W, f32 H, 0 } 0
          frame.drawn = frame.rows.len
          store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
          paint.part g target.view
        }
        let us = (cpuTicks () - t0) * 1000000 / cpuHz ()
        let which = way * 2 + i / 8
        if i % 8 == 0 || us < took[which] then took[which] = us
      }
      assert frame.rows.len == (if way == 0 then 1 else 1000)
    }
    if !sdr.capture g target px[0..65536] then panic "scenelist: FAILED: the frame was not read back\n"
    assert inked () == 1000
    print "scenelist: 1000 boxes as a canvas's list were checked and kept in " took[0] " us and their frame placed and drawn in " took[1] " us; as nodes they were put in " took[2] " us and their frame placed and drawn in " took[3] " us\n"
  }
}
