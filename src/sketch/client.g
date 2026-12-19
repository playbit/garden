fn run window std.ui.Window, d ref drawing.Drawing, framed bool = {
  var w = window
  mounted = framed
  if framed then ink = 0
  begin d
  loop {
    if std.ui.due () then {
      if dirty then publish (ref w)
      std.ui.frame (ref w) { if framed then sheet () else screen (u64 SOFT) { } }
    }
    select {
      recv w.inbox msg => if let m = msg then handle d m else return
      recv d.updates batch => if let b = batch then update b else return
    }
  }
}

fn begin d ref drawing.Drawing = {
  for i in 0..pixels.len { pixels[i] = 255 }
  while apply (try recv d.updates) == drawing.BATCH { }
}

fn update batch arr drawing.Stroke = {
  let _ = apply batch
  std.ui.again ()
}

-- Handle every delivered pen sample and palette press in arrival order.
-- The kit can combine multiple pointer moves in one frame.
fn handle d ref drawing.Drawing, m std.scene.Msg = {
  use std.scene std.ui
  if try scene.kind m == scene.MsgPointer then {
    let p = try decode scene.Pointer m
    if int p.node < ui.sent.len then {
      let owner = ui.sent[int p.node].owner
      if owner == canvas then {
        point d p
        return
      }
      if p.what == scene.PointerDown && p.button == scene.BUTTON_LEFT then pick owner
    }
  }
  ui.handle m
}

fn apply batch arr drawing.Stroke -> int = {
  for i in 0..batch.len { paint batch[i] }
  lines = lines + batch.len
  dirty = true
  batch.len
}

global lines int = 0
global canvas u64 = 0
global side int = 0
global pen bool = false
global x int = 0
global y int = 0
global mounted bool
global ink int = 1
global size int = 1

-- A grab keeps delivering moves outside the paper. Lift the pen there
-- and start a fresh segment on reentry, without drawing along the edge.
fn point d ref drawing.Drawing, p std.scene.Pointer = {
  use std.scene
  let down = p.what == scene.PointerDown && p.button == scene.BUTTON_LEFT
  if !down && !(p.what == scene.PointerMove && pen && p.buttons & u32 1 << scene.BUTTON_LEFT != 0) then {
    if pen && (p.what == scene.PointerUp && p.button == scene.BUTTON_LEFT || p.what == scene.PointerLeave) then {
      pen = false
      let _ = send d.edit drawing.Lift
    }
    return
  }
  if lines >= drawing.LIMIT then return
  if down then pen = true
  if p.x < 0 || p.y < 0 || p.x >= f32 side || p.y >= f32 side then {
    x = -1
    return
  }
  let a = coordinate p.x
  let b = coordinate p.y
  if down || x < 0 then {
    x = a
    y = b
  } else if a == x && b == y then return
  let stroke = drawing.Stroke { u16 x, u16 y, u16 a, u16 b, byte (radius size), byte ink }
  if !send d.edit drawing.Line { stroke } then pen = false
  x = a
  y = b
}

fn coordinate v f32 -> int = clamp (int (v * f32 drawing.SIDE / f32 side))
fn clamp v int -> int = std.ui.min (drawing.SIDE - 1) (std.ui.max 0 v)

const BYTES int = drawing.SIDE * drawing.SIDE * 4

global pixels arr BYTES byte = arr BYTES byte
global image std.ui.image.Image
global dirty bool = true

-- Stamp a disc along the longer axis, including both ends.
fn paint s drawing.Stroke = {
  use std.ui
  let dx = int s.x1 - int s.x
  let dy = int s.y1 - int s.y
  let n = ui.max (ui.max dx (-dx)) (ui.max dy (-dy))
  let steps = ui.max 1 n
  let r = int s.radius
  let color = (swatch (int s.ink)).pixel
  for t in 0..n + 1 {
    let a = int s.x + dx * t / steps
    let b = int s.y + dy * t / steps
    for j in clamp (b - r)..clamp (b + r) + 1 {
      for i in clamp (a - r)..clamp (a + r) + 1 {
        if (i - a) * (i - a) + (j - b) * (j - b) <= r * r then store pixels ((j * drawing.SIDE + i) * 4) color
      }
    }
  }
}

-- Identical pixels name one resource. Releasing the old name after
-- erasing blank paper would also release the new image.
fn publish w ref std.ui.Window = {
  dirty = false
  let memory = try memcreate BYTES
  let bytes = try map memory
  std.blit bytes[0..BYTES] pixels[0..BYTES]
  let next = std.ui.image.send (clone w.out) (clone memory) bytes drawing.SIDE drawing.SIDE
  if image.w != 0 && !std.scene.samename next.name image.name then std.ui.image.release (clone w.out) image
  image = next
}

-- Display P3 in RGBA8 for the paper and linear half floats for the kit.
type Color = rec pixel u32, chip u64

const INK u64 = 0x3C002C4427DD24BC
const WHITE u64 = 0x3C003C003C003C00
const RULE u64 = 0x3C003A8539D8399C
const SOFT u64 = 0x3C003BA63AE83AB6
const BLUE u64 = 0x3C0039E730572CC0

fn swatch i int -> Color = {
  if mounted then match i {
    0 => Color { 0xFF38430A, 0x3C0029102B2F1A37 }
    1 => Color { 0xFF678616, 0x3C00305733A1201C }
    2 => Color { 0xFFDEDE93, 0x3C0039D839D834AB }
    3 => Color { 0xFF0BB2FF, 0x3C001ADB37203C00 }
    4 => Color { 0xFF1846F2, 0x3C0020AD2BD73B1A }
    5 => Color { 0xFF21BFB9, 0x3C0023C9382B37C3 }
    6 => Color { 0xFF977908, 0x3C0034F4321E18F9 }
    _ => Color { 0xFFFFFFFF, WHITE }
  } else match i {
    0 => Color { 0xFF493125, INK }
    1 => Color { 0xFFDF674D, BLUE }
    2 => Color { 0xFF8BA618, 0x3C003422361A20AD }
    3 => Color { 0xFF44B8F9, 0x3C002B6637AB3B94 }
    4 => Color { 0xFF4C6AF1, 0x3C002CA0309D3B09 }
    5 => Color { 0xFFA779EB, 0x3C00362F321E3AA5 }
    6 => Color { 0xFFCC6390, 0x3C0038D52FFC3476 }
    _ => Color { 0xFFFFFFFF, WHITE }
  }
}

fn radius i int -> int = if i == 0 then 1 else if i == 1 then 3 else drawing.THICK

fn paperbox = {
  use std.ui
  let _ = ui.press 4 { w = side, h = side, watch = true, color = WHITE } { _ =>
    canvas = ui.els[ui.current].key
    ui.image.draw image side side
  }
}

-- Home supplies the title and application menu. Leave a 16 point mat
-- and a single tool strip below the square, even on a narrow sheet.
fn sheet = {
  use std.ui
  let mat = if ui.winw >= 360 && ui.winh >= 360 then 16 else 6
  side = ui.max 1 (ui.min (ui.winw - 2 * mat) (ui.winh - mat - 55))
  ui.box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = 0x3C003B3D3BCA3C00 } {
    ui.rect { h = mat }
    paperbox ()
    if lines == drawing.LIMIT then ui.box { h = 55, along = ui.Center } {
      ui.label "Page full" INK 11 true
    } else ui.box { row = true, w = side, h = 55, across = ui.Center } {
      let width = ui.min 32 (ui.max 12 ((side - 12) / TOOLS))
      ui.box { row = true, radius = 4, pad = 2, color = 0x3C003A063A853AB6 } {
        for i in 0..3 {
          let d = ui.min (width - 6) (2 * radius i + 2)
          let _ = ui.press (10 + COLORS + i) { w = ui.min 22 width, h = 22, across = ui.Center, along = ui.Center, radius = 3, color = (if size == i then WHITE else 0x3C003A063A853AB6), hover = SOFT } { _ =>
            tools[COLORS + i] = ui.els[ui.current].key
            ui.rect { w = d, h = d, radius = d / 2, color = INK }
          }
        }
      }
      ui.rect { w = 8 }
      if side >= 440 then ui.box { w = 96 } {
        var label = buffer 16 byte
        for c in "Radius " { push label c }
        let r = radius size
        if r >= 10 then push label (byte (48 + r / 10))
        push label (byte (48 + r % 10))
        ui.label label INK 11 false
      }
      swatchbutton drawing.ERASER width
      for i in 0..drawing.ERASER { swatchbutton i width }
    }
  }
}

fn swatchbutton i int, width int = {
  use std.ui
  let d = ui.min 23 (width - 6)
  let _ = ui.press (10 + i) { w = width, h = width, across = ui.Center, along = ui.Center, radius = width / 2, border = (if ink == i then 1.5 else 0), bordercolor = INK, hover = SOFT } { _ =>
    tools[i] = ui.els[ui.current].key
    ui.rect { w = d, h = d, radius = d / 2, color = (swatch i).chip, border = (if i == drawing.ERASER then 1 else 0), bordercolor = INK }
  }
}

fn screen background u64, header (fn) = {
  use std.ui
  side = ui.max 1 (ui.min drawing.SIDE (ui.min (ui.winw - 48) (ui.winh - 180)))
  ui.box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, gap = 20, color = background } {
    ui.box { w = side, row = true, across = ui.Center, gap = 10, h = 36 } {
      ui.box { row = true, gap = 3, across = ui.Center } {
        for i in 0..3 {
          ui.rect { w = 6, h = (if i == 1 then 24 else 15), radius = 3, color = (swatch (i + 1)).chip }
        }
      }
      ui.title "Sketch" INK
      header ()
    }
    ui.box { pad = 8, radius = 18, color = WHITE, shadow = 14, shadowy = 4, shadowcolor = 0x2E002C4427DD24BC } {
      paperbox ()
    }
    ui.box { row = true, across = ui.Center, along = ui.Center, gap = (if side >= 480 then 5 else 1), pad = 10, color = WHITE, radius = 30 } {
      for i in 0..COLORS { choice i (swatch i).chip 26 (ink == i) }
      ui.rect { w = 1, h = 22, color = RULE }
      for i in 0..3 { choice (COLORS + i) INK (2 * radius i + 2) (size == i) }
    }
    if lines == drawing.LIMIT then ui.title "Page full" INK
  }
}

-- Palette presses and strokes must take effect in pointer order, even
-- when the next stroke starts before the kit describes another frame.
const COLORS int = drawing.ERASER + 1

const TOOLS int = COLORS + 3

global tools arr TOOLS u64 = arr TOOLS u64

fn pick owner u64 = {
  for i in 0..TOOLS {
    if tools[i] == owner then {
      if i < COLORS then ink = i else size = i - COLORS
      std.ui.again ()
      return
    }
  }
}

fn choice i int, color u64, d int, active bool = {
  use std.ui
  let width = ui.min 38 (ui.max 12 ((side - 8) / 11))
  let dot = ui.min d (width - 6)
  let _ = ui.press (10 + i) { w = width, h = width, along = ui.Center, across = ui.Center, radius = width / 2, border = (if active then 2 else 0), bordercolor = INK, color = WHITE, hover = SOFT } { _ =>
    tools[i] = ui.els[ui.current].key
    ui.rect { w = dot, h = dot, radius = dot / 2, color = color, border = (if color == WHITE then 1 else 0), bordercolor = RULE }
  }
}
