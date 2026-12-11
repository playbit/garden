-- The Text page's two upright words are shaped from the kit's variable
-- Inter face. Its italic is a specimen of the matching Inter 4.1 italic
-- face (SIL OFL 1.1). tools/ui-assets/README.md gives the subset recipe.
const ITALIC str = blob "CeUiCckpx7CAin2d4h2YT3JyBqhMf7MUL73N4mTh23Wc"

global italicname arr 32 byte
global italicbounds std.outline.Bounds

-- Draw one of the two words at its own size and weight on the shared
-- baseline. Each fits in a single glyph command in the canvas.
fn word s str, x f32, em int, weight int, ink u64 -> f32 = {
  use std.text std.scene
  let coord = text.variation.coord weight
  let run = text.shape s coord
  let scale = f32 em / f32 text.face.units
  var bytes = arr 256 byte
  assert run.glyphs.len * scene.PLACEMENT <= bytes.len
  for i in 0..run.glyphs.len {
    let g = run.glyphs[i]
    let gx = f32 (g.pen + g.dx) * scale
    let gy = 35.0 - f32 g.dy * scale
    store bytes (i * scene.PLACEMENT) scene.Placement { u32 g.id, i32 (gx * 64.0 + 0.5), i32 (gy * 64.0 + 0.5) }
  }
  let advance = f32 run.advance * scale
  std.ui.draw.put { kind = scene.GlyphRun, x = x, rowfirst = 1, w = advance, h = 44, em = f32 em, weight = u32 (coord + text.variation.ONE), color = ink, resource = text.fontname } bytes[0..run.glyphs.len * scene.PLACEMENT]
  advance
}

-- The italic sample has no substitutions, kerning or mark offsets. Its
-- glyph origins are the successive advances from this static instance.
fn prepareitalic ch wchan std.scene.Msg = {
  use std.text.truetype
  let face = try truetype.open ITALIC
  var path = std.outline.Path { }
  var pen = 0
  for b in "In bloom" {
    let id = try truetype.glyph ITALIC face (u32 b)
    let glyph = try truetype.path ITALIC face id 0
    for curve in glyph.curves {
      var c = curve
      c.a.x = c.a.x + f32 pen
      c.b.x = c.b.x + f32 pen
      c.c.x = c.c.x + f32 pen
      push path.curves c
    }
    pen = pen + truetype.advance ITALIC face id
  }
  let name, bounds = std.ui.vector.send ch (ref path)
  italicname = name
  let scale = 24.0 / f32 face.units
  italicbounds = std.outline.Bounds { 0, 0, bounds.w * scale, bounds.h * scale }
}

-- The last glyph of “notes” reaches just past 151.
fn show ch wchan std.scene.Msg, available int, ink u64, caption u64 = {
  use std.ui
  if italicbounds.w == 0 then prepareitalic ch
  let italicwidth = int (italicbounds.w + 0.5)
  let uprightwidth = ui.min 156 available
  let beside = uprightwidth + 12 + italicwidth <= available
  ui.box { row = beside, gap = 12, across = (if beside then ui.End else ui.Start) } {
    ui.box { gap = 3 } {
      ui.canvas 731 uprightwidth 44 (u64 uprightwidth) {
        let advance = word "Field" 0 (ui.max 1 (36 * uprightwidth / 156)) 700 ink
        let _ = word "notes" (advance + f32 uprightwidth / 26.0) (ui.max 1 (24 * uprightwidth / 156)) 300 ink
      }
      ui.text (if uprightwidth == 156 then "36 bold · 24 light" else "Bold · light") caption
    }
    ui.box { gap = 3, across = ui.Center } {
      let drawn = ui.min available italicwidth
      ui.vector.draw italicname drawn (int (italicbounds.h * f32 drawn / f32 italicwidth + 0.5)) ink
      ui.text (if available >= italicwidth then "24 italic" else "Italic") caption
    }
  }
}
