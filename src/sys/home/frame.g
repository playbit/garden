-- Garden 91:27305 and 91:41513. These measures belong to Home.
-- All positions are whole scene units except the centered title.
const FACE u64 = 0x3C0038D538D538D5

const SHADE u64 = 0x3C00351935193519
const PAPER u64 = 0x3C00397039703970
const BAR int = 22

type Hit = enum#u32 NoneHit#0 | Close#1 | Roll#2 | Select#3

-- The design's greys are encoded. The scene takes linear half floats.
fn grey n int -> u64 = {
  let c = f32 n / 255
  let v = std.ui.half (c * (c * (0.305306 * c + 0.682171) + 0.012523))
  look.BLACK | v << 32 | v << 16 | v
}

fn control key int, roll bool, active bool -> bool = {
  let p = std.ui.press key { w = 18, h = 18, watch = true } { b =>
    let lit = active || b.held
    let version = if b.held then 3 else if active then 2 else 1
    std.ui.canvas 1 18 18 (u64 version) {
      use std.ui.draw
      if lit then {
        draw.box 2 2 13 13 0 (grey 136)
        draw.box 3 3 13 13 0 look.WHITE
      }
      draw.box 3 3 12 12 0 (if lit then look.BLACK else grey 143)
      draw.box 4 4 10 10 0 FACE
      if lit then {
        draw.box 4 4 1 (if roll then 2 else 1) 0 look.WHITE
        draw.box 5 13 9 1 0 (grey 136)
        draw.box 13 5 1 9 0 (grey 136)
        for y in 0..8 {
          for x in 0..8 {
            let d = if b.held then 14 - x - y else x + y
            draw.box (f32 (5 + x)) (f32 (5 + y)) 1 1 0 (grey (157 + (94 * d + 7) / 14))
          }
        }
        if roll then draw.box 4 6 10 1 0 look.BLACK
      }
    }
  }
  p.clicked
}

-- A 2 by 2 embossed triangle every five pixels. An odd remainder
-- puts the second pattern halfway between two columns.
fn grip key int, w int, offset int, half bool = {
  std.ui.canvas key w 18 (u64 (2 * w + (if half then 1 else 0))) {
    for i in 0..(w - offset + 2) / 5 {
      let x = f32 (offset + 5 * i)
      for row in 0..3 {
        use std.ui.draw
        let y = f32 (3 + 5 * row)
        if half then {
          draw.box x y 1 1 0 (grey 230)
          draw.box (x + 1) y 1 1 0 (grey 240)
          draw.box (x + 2) y 1 1 0 (grey 185)
          draw.box x (y + 1) 1 1 0 (grey 215)
          draw.box (x + 1) (y + 1) 1 1 0 (grey 151)
          draw.box (x + 2) (y + 1) 1 1 0 (grey 170)
        } else {
          draw.box x y 2 2 0 (grey 195)
          draw.box x y 1 1 0 look.WHITE
          draw.box (x + 1) (y + 1) 1 1 0 (grey 136)
        }
      }
    }
  }
}

-- Inter Semibold metrics at 12 px with 2 percent tracking. Increase
-- the ink weight to match the darker edges of the reference on the
-- scene's linear-light renderer. Keep the kit's
-- normal truncation and fallback fonts for long or multilingual names.
fn caption name str, w int, active bool = {
  use std.ui std.text
  let ink = if active then look.BLACK else grey 102
  let weight = ui.latin.semibold ()
  let run = text.shape name weight
  let em = text.face.units
  let n = run.glyphs.len
  let width = (run.advance * 768 + em / 2) / em + 15 * n
  let span = (width + 63) / 64 + 12
  var plain = span <= w - 10
  for c in name { if c >= 128 then plain = false }
  if !plain then {
    ui.cuttitle name ink ui.Center
    return
  }
  let left = (w - span + 1) / 2
  let right = w - span - left
  let half = (w - span) % 2 == 0
  if active then grip 1 left 3 false else ui.rect { w = left }
  let stamp = u64 (ui.latin.fingerprint name weight) * 4 + (if active then 2 else 0) + (if half then 1 else 0)
  ui.canvas 2 span 18 stamp {
    var bytes = arr 240 byte
    let start = (span * 64 - width) / 2 + (if half then 32 else 0)
    var first = 0
    while first < n {
      let end = ui.min n (first + ui.draw.RUN)
      for j in first..end {
        let g = run.glyphs[j]
        let x = start + (g.pen + g.dx) * 768 / em + 15 * j
        store bytes ((j - first) * std.scene.PLACEMENT) std.scene.Placement { u32 g.id, i32 x, i32 (832 - g.dy * 768 / em) }
      }
      ui.draw.put { kind = std.scene.GlyphRun, w = f32 span, h = 18, em = 12, weight = u32 (text.variation.coord 745 + text.variation.ONE), color = ink, resource = text.fontname } bytes[0..(end - first) * std.scene.PLACEMENT]
      first = end
    }
  }
  if active then grip 3 right 0 half
}

fn bevel w int, h int, top u64, bottom u64, body (fn) = {
  use std.ui
  ui.rect { w = w - 1, h = 1, color = top }
  ui.box { row = true, w = w, h = h - 2 } {
    ui.rect { w = 1, h = ui.FILL, color = top }
    ui.box { w = w - 2, h = h - 2, color = FACE } { body () }
    ui.rect { w = 1, h = ui.FILL, color = bottom }
  }
  ui.box { w = w, h = 1, row = true } {
    ui.rect { w = 1 }
    ui.rect { w = w - 1, h = 1, color = bottom }
  }
}

fn window key int, name str, w int, height int, front bool, rolled bool, body (fn) -> Hit = {
  use std.ui
  let active = front && !rolled
  let h = if rolled then BAR else height
  let dx = if rolled then 1 else 3
  var hit = NoneHit
  ui.key key
  ui.box { w = w, h = h, gap = -h } {
    ui.box { row = true, w = w + dx, h = h } {
      ui.rect { w = dx }
      ui.rect { w = w, h = h, radius = 2, shadow = 1, shadowy = (if rolled then 2 else 8), shadowcolor = (if rolled then 0x3266000000000000 else 0x33AE000000000000) }
    }
    ui.box { w = w, h = h, pad = 1, radius = 2, color = look.BLACK } {
      bevel (w - 2) (h - 2) look.WHITE SHADE ({
        ui.box { w = w - 4, h = 18, row = true } {
          if control 1 false active then hit = Close
          let p = ui.press 2 { row = true, w = w - 40, h = 18, across = ui.Center } { _ =>
            caption name (w - 40) active
          }
          if p.clicked then hit = Select
          if control 3 true active then hit = Roll
        }
        if !rolled then ui.box { w = w - 4, h = h - 22, padx = 2 } {
          bevel (w - 8) (h - 24) SHADE look.WHITE ({
            ui.box { w = w - 10, h = h - 26, pad = 1, color = look.BLACK } {
              ui.box { w = w - 12, h = h - 28, color = PAPER, clip = true } { body () }
            }
          })
        }
      })
    }
  }
  hit
}
