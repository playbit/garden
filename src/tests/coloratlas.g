-- A scene client for comparing Display P3 with sRGB and viewing EDR highlights.
-- Build with tools/build-app.sh tests.coloratlas.main, then run in a window:
-- _build/garden boot -n coloratlas display=960x540 compositor=0 gateway=1 gpu=2 _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/gpu.bin _build/tests/coloratlas.g.bin
const APP App = App { name = "Color atlas", about = "Compare wide-gamut swatches and highlights up to four times SDR white", main = prog main }

const PAPER u64 = 0x3C00209C209C209C
const INK u64 = 0x3C003A3D3A3D3A3D
const MUTED u64 = 0x3C00363D363D363D
const LINE u64 = 0x3C002DE32DE32DE3
const BUTTON u64 = 0x3C002B0A2B0A2B0A
const WHITE u64 = 0x3C003C003C003C00

global preview bool = false

fn main = {
  use std.ui
  var w = ui.window ()
  loop { if ui.due () then ui.frame (ref w) { page () } else ui.handle (try recv w.inbox) }
}

fn page = {
  use std.ui
  let wide = ui.winw >= 740
  let pad = if wide then 32 else 16
  let h = if wide then ui.clamp ((ui.winh - 226) / 5) 36 100 else 40
  ui.box ui.Box { w = ui.FILL, h = ui.FILL, pad = pad, gap = 18, scroll = true, color = PAPER } {
    ui.box ui.Box { row = true, w = ui.FILL, across = ui.Center } {
      ui.cut "Color atlas" INK ui.Start
      ui.press 101 ui.Box { padx = 14, h = 32, along = ui.Center, color = BUTTON, watch = true } { p =>
        if p.hovered || p.held then ui.paint LINE
        if p.clicked then {
          preview = !preview
          ui.again ()
        }
        ui.text (if preview then "Restore P3 + EDR" else "Preview in SDR") INK
      }
    }
    ui.rule LINE
    ui.box ui.Box { row = wide, w = ui.FILL, gap = 32 } {
      gamut h
      brightness h
    }
  }
}

-- Linear P3 RGB, in row order: (1, 3/16, 0), (1, 0, 1/4),
-- (7/16, 0, 1), (1/8, 1, 0), (0, 1, 9/16). For the second swatch,
-- convert to linear sRGB, clip each channel to [0, 1] and convert back
-- to linear P3. Both columns use the scene's opaque RGBA16Float words.
fn gamut h int = {
  std.ui.box std.ui.Box { w = std.ui.FILL, gap = 6 } {
    heading "Wide gamut" (if preview then "SDR preview clips both columns to sRGB." else "Compare each P3 color with its sRGB clip.") "Display P3" "sRGB clip"
    pair "Orange" h 0x3C00000032003C00 0x3C00273731CE3ACC
    pair "Pink" h 0x3C00340000003C00 0x3C0033F928403A94
    pair "Violet" h 0x3C003C0000003700 0x3C003B5B248E370D
    pair "Lime" h 0x3C0000003C003000 0x3C002CA23BBC31AE
    pair "Mint" h 0x3C0038803C000000 0x3C0038823BBC31AE
  }
}

fn pair name str, h int, p3 u64, clipped u64 = swatches name h (if preview then clipped else p3) clipped

-- White starts at linear P3 (1, 1, 1), amber at (1, 0.375, 0.0625).
-- Multiply all three channels by the row's gain, leaving alpha at 1.
fn brightness h int = {
  std.ui.box std.ui.Box { w = std.ui.FILL, gap = 6 } {
    heading "Extended brightness" "1x is SDR white. Peak varies by display." "White" "Amber"
    level "1x" h WHITE 0x3C002C0036003C00 0x3C002BB135ED3B13
    level "1.5x" h 0x3C003E003E003E00 0x3C002E0038803E00 0x3C002D3938503B53
    level "2x" h 0x3C00400040004000 0x3C0030003A004000 0x3C002E9939A93B92
    level "3x" h 0x3C00420042004200 0x3C0032003C804200 0x3C0030923C003C00
    level "4x" h 0x3C00440044004400 0x3C0034003E004400 0x3C0031233C003C00
  }
}

fn level gain str, h int, white u64, amber u64, clippedamber u64 = swatches gain h (if preview then WHITE else white) (if preview then clippedamber else amber)

fn heading title str, caption str, a str, b str = {
  use std.ui
  ui.text title INK
  ui.para caption MUTED
  ui.rect ui.Box { h = 6 }
  ui.box ui.Box { row = true, w = ui.FILL } {
    ui.rect ui.Box { w = 56 }
    ui.cut a MUTED ui.Start
    ui.cut b MUTED ui.Start
  }
}

fn swatches label str, h int, a u64, b u64 = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = h, across = ui.Center } {
    ui.box ui.Box { w = 56 } { ui.text label INK }
    ui.rect ui.Box { w = ui.FILL, h = ui.FILL, color = a }
    ui.rect ui.Box { w = ui.FILL, h = ui.FILL, color = b }
  }
}
