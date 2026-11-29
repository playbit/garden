-- tests.uiassets: the kit's font and icons on screen (docs/home.md 5).
-- A compositor client that sends std.ui.font and std.ui.icons as resources
-- and draws every glyph, white on the dark background and dark on a light
-- panel, and all of the icons in a grid, black on a light panel and white
-- on the dark background, each at its size. It presents once and stays
-- until its instance is halted, redrawing the background when its tile
-- changes size.
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=2
-- _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/gpu.bin,
-- then _build/garden load _build/tests/uiassets.g.bin client, garden shot
-- and garden halt.
-- run: uiassets: on screen

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "UI assets", about = "The kit's font and icons on screen", main = prog main }

-- Exercise an outline's complete lifetime through the kit and compositor.
fn main = {
  var w = std.ui.window ()
  assets (clone w.out)
  for stage in 0..4 {
    std.ui.frame (ref w) {
      std.ui.open std.ui.Box { w = 8, h = 16, clip = true }
      if stage != 3 then std.ui.vector.draw (if stage == 2 then labelname else glassname) 16 16 LIGHT
      std.ui.close ()
    }
    while std.ui.inflight { std.ui.handle (try recv w.inbox) }
    if stage == 0 then {
      assert std.ui.puts == 3 && std.ui.outs[2].n.parent == std.ui.outs[1].id
      assert std.ui.outs[1].n.w == 8 && std.ui.outs[2].n.w == 16
    }
    if stage == 1 then assert std.ui.records == 0
    if stage == 2 then assert std.ui.puts == 1 && std.ui.deletes == 0
    if stage == 3 then assert std.ui.puts == 0 && std.ui.deletes == 1
  }
  print "uiassets: clipped outline, unchanged frame, replaced resource and omitted child passed\n"
  std.ui.again ()
  loop {
    if std.ui.due () then {
      std.ui.frame (ref w) { screen () }
      print "uiassets: on screen\n"
    } else std.ui.handle (try recv w.inbox)
  }
}

const BACKGROUND u64 = 0x3C002556247D23B0
const PANEL u64 = 0x3C003B4E3B4E3B4E
const LIGHT u64 = 0x3C003A753A753A75
const INK u64 = 0x3C002556247D23B0
const COLUMNS int = 17
const SENTENCE str = "The quick brown fox jumps over the lazy dog: 0123456789."

global glassname arr 32 byte
global labelname arr 32 byte
global labelw int
global labelh int

fn screen = {
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, pad = 16, color = BACKGROUND }
  std.ui.box std.ui.Box { h = 8 }
  lines 0 LIGHT
  std.ui.box std.ui.Box { h = 6 }
  lines PANEL INK
  std.ui.box std.ui.Box { h = 30 }
  std.ui.open std.ui.Box { row = true, gap = 24 }
  grid false
  grid true
  std.ui.close ()
  std.ui.open std.ui.Box { row = true, padx = 8, pady = 10, across = std.ui.Center, gap = 4 }
  std.ui.vector.draw glassname 16 16 LIGHT
  std.ui.vector.draw labelname labelw labelh LIGHT
  std.ui.box std.ui.Box { w = 36 }
  std.ui.vector.draw glassname 64 64 0x3C003A0039003400
  std.ui.close ()
  std.ui.close ()
}

fn lines panel u64, ink u64 = {
  std.ui.open std.ui.Box { padx = 8, pady = (if panel == 0 then 0 else 8), gap = 4, color = panel }
  line 32 80 ink
  line 80 127 ink
  std.ui.text SENTENCE ink
  std.ui.close ()
}

fn line lo int, hi int, ink u64 = {
  var t = buffer 64 byte
  for c in lo..hi { push t (byte c) }
  std.ui.text t[0..t.len] ink
}

fn grid white bool = {
  std.ui.open std.ui.Box { pad = 8, gap = 8, color = (if white then 0 else PANEL) }
  for row in 0..(std.ui.icons.COUNT + COLUMNS - 1) / COLUMNS {
    std.ui.open std.ui.Box { row = true, gap = 8 }
    for col in 0..COLUMNS {
      let id = row * COLUMNS + col
      if id == std.ui.icons.COUNT then break
      std.ui.icon (try decode std.ui.icons.Icon (encode (u32 id))) white
    }
    std.ui.close ()
  }
  std.ui.close ()
}

-- The icon has one resource at two sizes and in two inks. The label uses
-- the default face's nominal advances at Home's 11-unit design size.
fn assets ch wchan std.scene.Msg = {
  var glass = std.ui.vector.magnifier ()
  let icon, box = std.ui.vector.send (clone ch) glass
  glassname = icon
  var font = arr std.text.inter.SIZE byte
  std.text.inter.bytes font
  let face = try std.text.truetype.open font
  var label = std.outline.Path { }
  var pen = 0
  for cp in "Open" {
    let id = try std.text.truetype.glyph font face (u32 cp)
    let glyph = try std.text.truetype.path font face id 0
    for c in glyph.curves {
      var placed = c
      placed.a.x = placed.a.x + f32 pen
      placed.b.x = placed.b.x + f32 pen
      placed.c.x = placed.c.x + f32 pen
      push label.curves placed
    }
    pen = pen + std.text.truetype.advance font face id
  }
  let name, b = std.ui.vector.send ch label
  let scale = 11.0 / f32 face.units
  let w = trunc (float (b.w * scale + 0.5))
  let h = trunc (float (b.h * scale + 0.5))
  labelname = name
  labelw = w
  labelh = h
}
