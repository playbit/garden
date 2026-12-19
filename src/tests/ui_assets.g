-- tests.ui_assets: the kit's text and icons on screen (docs/home.md 5).
-- A compositor client that sends std.ui.icons as a resource and draws
-- the printable ASCII characters in the kit's text, white on the dark
-- background and dark on a light
-- panel, and all of the icons in a grid, black on a light panel and white
-- on the dark background, each at its size. It presents once and stays
-- until its instance is halted, redrawing the background when its tile
-- changes size.
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=2
-- _build/apps/compositor.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin,
-- then _build/garden load _build/tests/ui_assets.g.bin client, garden shot
-- and garden halt.
-- run: ui_assets: on screen

-- Exercise an outline's complete lifetime through the kit and compositor.
-- A first icon after four frames, with the same description repeated.
-- Both inks and all passes share the image, even after it leaves the tree.
fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  assets (clone w.out)
  for stage in 0..4 {
    ui.frame (ref w) {
      ui.box { w = 8, h = 16, clip = true } {
        if stage != 3 then ui.vector.draw (if stage == 2 then labelname else glassname) 16 16 LIGHT
      }
    }
    while ui.inflight { ui.handle (try recv w.inbox) }
    if stage == 0 then {
      assert ui.puts == 3 && ui.outs[2].n.parent == ui.outs[1].id
      assert ui.outs[1].n.w == 8 && ui.outs[2].n.w == 16
    }
    if stage == 1 then assert ui.records == 0
    if stage == 2 then assert ui.puts == 1 && ui.deletes == 0
    if stage == 3 then assert ui.puts == 0 && ui.deletes == 1
  }
  assert ui.iconimage.w == 0 && ui.assets.len == 0
  for stage in 0..3 {
    var passes = 0
    ui.frame (ref w) {
      passes = passes + 1
      if stage != 1 then {
        ui.icon ui.icons.File false
        ui.icon ui.icons.File true
      }
      if passes < 4 then ui.again ()
    }
    assert passes == 4 && ui.assets.len == (if stage == 0 then 1 else 0)
    while ui.inflight { ui.handle (try recv w.inbox) }
    assert ui.assets.len == 0
  }
  print "ui_assets: clipped outline, unchanged frame, replaced resource and omitted child passed\n"
  ui.again ()
  loop {
    if ui.due () then {
      ui.frame (ref w) { screen () }
      print "ui_assets: on screen\n"
    } else ui.handle (try recv w.inbox)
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
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, pad = 16, color = BACKGROUND } {
    ui.rect { h = 8 }
    lines 0 LIGHT
    ui.rect { h = 6 }
    lines PANEL INK
    ui.rect { h = 30 }
    ui.box { row = true, gap = 24 } {
      grid false
      grid true
    }
    ui.box { row = true, padx = 8, pady = 10, across = ui.Center, gap = 4 } {
      ui.vector.draw glassname 16 16 LIGHT
      ui.vector.draw labelname labelw labelh LIGHT
      ui.rect { w = 36 }
      ui.vector.draw glassname 64 64 0x3C003A0039003400
    }
  }
}

fn lines panel u64, ink u64 = {
  std.ui.box { padx = 8, pady = (if panel == 0 then 0 else 8), gap = 4, color = panel } {
    line 32 80 ink
    line 80 127 ink
    std.ui.text SENTENCE ink
  }
}

fn line lo int, hi int, ink u64 = {
  var t = buffer 64 byte
  for c in lo..hi { push t (byte c) }
  std.ui.text t[0..t.len] ink
}

fn grid white bool = {
  use std.ui
  ui.box { pad = 8, gap = 8, color = (if white then 0 else PANEL) } {
    for row in 0..(ui.icons.COUNT + COLUMNS - 1) / COLUMNS {
      ui.box { row = true, gap = 8 } {
        for col in 0..COLUMNS {
          let id = row * COLUMNS + col
          if id == ui.icons.COUNT then break
          ui.icon (try decode ui.icons.Icon (encode (u32 id))) white
        }
      }
    }
  }
}

-- The icon has one resource at two sizes and in two inks. The label uses
-- the default face's nominal advances at 11 units.
fn assets ch wchan std.scene.Msg = {
  use std.text.truetype std.ui.vector
  var glass = vector.magnifier ()
  let icon, _ = vector.send (clone ch) glass
  glassname = icon
  let font = std.text.inter.FONT
  let face = try truetype.open font
  var label = std.outline.Path { }
  var pen = 0
  for cp in "Open" {
    let id = try truetype.glyph font face (u32 cp)
    let glyph = try truetype.path font face id 0
    for c in glyph.curves {
      var placed = c
      placed.a.x = placed.a.x + f32 pen
      placed.b.x = placed.b.x + f32 pen
      placed.c.x = placed.c.x + f32 pen
      push label.curves placed
    }
    pen = pen + truetype.advance font face id
  }
  let name, b = vector.send ch label
  let scale = 11.0 / f32 face.units
  let w = int (b.w * scale + 0.5)
  let h = int (b.h * scale + 0.5)
  labelname = name
  labelw = w
  labelh = h
}
