fn run window std.ui.Window, d ref drawing.Drawing = {
  var w = window
  begin d
  loop {
    if std.ui.due () then {
      if dirty then publish (ref w)
      std.ui.frame (ref w) { screen (u64 SOFT) { } }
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

fn swatch i int -> Color = match i {
  0 => Color { 0xFF493125, INK }
  1 => Color { 0xFFDF674D, BLUE }
  2 => Color { 0xFF8BA618, 0x3C003422361A20AD }
  3 => Color { 0xFF44B8F9, 0x3C002B6637AB3B94 }
  4 => Color { 0xFF4C6AF1, 0x3C002CA0309D3B09 }
  5 => Color { 0xFFA779EB, 0x3C00362F321E3AA5 }
  6 => Color { 0xFFCC6390, 0x3C0038D52FFC3476 }
  _ => Color { 0xFFFFFFFF, WHITE }
}

fn radius i int -> int = if i == 0 then 1 else if i == 1 then 3 else drawing.THICK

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
      let _ = ui.press 4 { w = side, h = side, watch = true, color = WHITE } { _ =>
        canvas = ui.els[ui.current].key
        ui.image.draw image side side
      }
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
