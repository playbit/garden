-- The kit's proportional face, sized in logical units. Shaping stays in
-- font units through wrapping. Only the scene boundary quantizes to 26.6.
const SIZE int = 14

const HEIGHT int = 18
const BASELINE int = 14

fn fixed v int -> int = (v * SIZE * 64 + (if v < 0 then -std.text.face.units / 2 else std.text.face.units / 2)) / std.text.face.units
fn pixel v int -> int = (fixed v + 32) / 64

type Cached = rec
  key u64,
  stamp int,
  scroll int,
  run std.text.Run

global generation int
global usedlines int
global lines buffer Cached

-- Each admitted node carries at most 256 bytes until reconciliation.
global placements arr 1048576 byte

global placed int
global shapes int
global emoji std.text.noto.Face

fn begin = {
  if usedlines < lines.len then {
    var live = buffer Cached
    for j in 0..lines.len { if lines[j].stamp == generation then push live lines[j] }
    lines = live
  }
  usedlines = 0
  generation = generation + 1
}

fn identical s str, t str -> bool = {
  if s.len != t.len then return false
  for j in 0..s.len { if s[j] != t[j] then return false }
  true
}

fn shaperun s str, coord int -> std.text.Run = if emoji.cmap.len > 0 then std.text.mixed s coord (ref emoji) else std.text.shape s coord

fn line s str, ink u64, limit int, coord int -> int = {
  let i = add LatinElement
  if i < 0 then return i
  let k = els[i].key
  var slot = -1
  if usedlines < lines.len && lines[usedlines].key == k && lines[usedlines].run.coord == coord && identical s lines[usedlines].run.source then slot = usedlines else {
    for j in 0..lines.len {
      if lines[j].key == k && lines[j].run.coord == coord && identical s lines[j].run.source then {
        slot = j
        break
      }
    }
  }
  if slot < 0 then {
    slot = lines.len
    let run = shaperun s coord
    push lines Cached { key = k, run = run }
    shapes = shapes + 1
  }
  if lines[slot].stamp != generation then usedlines = usedlines + 1
  lines[slot].stamp = generation
  els[i].off = slot
  let r = ref lines[els[i].off].run
  els[i].b.w = min limit ((fixed r.advance + 63) / 64)
  els[i].wrap = limit != NOWRAP
  els[i].color = ink
  i
}

fn paragraph s str, ink u64, limit int, coord int = {
  var start = 0
  for j in 0..s.len + 1 {
    if j == s.len || s[j] == 10 then {
      if j == start then rect Box { h = HEIGHT } else { line s[start..j] ink limit coord }
      start = j + 1
    }
  }
}

-- A row can break where both a shaping cluster and an editing grapheme
-- end. A ligature may span graphemes, or a base and its following
-- non-joiner may have distinct shaping clusters inside one grapheme.
fn wrap r ref std.text.Run, first int, width int -> int, int = {
  var space = -1
  var i = first
  if i >= r.glyphs.len then return i, i
  var stop = r.glyphs[first].cluster
  while i < r.glyphs.len {
    let g = r.glyphs[i]
    var j = i + 1
    while j < r.glyphs.len {
      let offset = r.glyphs[j].cluster
      while stop < offset { stop = std.text.nextstop r.source stop }
      if offset != g.cluster && stop == offset then break
      j = j + 1
    }
    let right = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
    if j == i + 1 && r.source[g.cluster] == 32 && i > first then space = i
    if (right - r.glyphs[first].pen) * SIZE > width * std.text.face.units then {
      if space >= 0 then return space, space + 1
      if i == first then return j, j
      return i, i
    }
    i = j
  }
  i, i
}

fn height i int -> int = {
  if !els[i].wrap then return HEIGHT
  let r = ref lines[els[i].off].run
  var s = 0
  var h = 0
  while s < r.glyphs.len {
    let _, next = wrap r s els[i].w
    h = h + HEIGHT
    s = next
  }
  max HEIGHT h
}

fn floor64 v int -> int = if v >= 0 then v / 64 else (v - 63) / 64

-- The union of the pinned COLRv1 clip boxes, in the line's Inter units.
fn glyphbounds id int, coord int, color bool -> int, int, int, int = {
  if color then return -256, -832, 2752, 2048
  std.text.bounds id coord
}

-- Each packet carries already placed glyph origins relative to its own
-- bounds. Keep the line's original pen even across packet boundaries.
fn packet i int, parent u32, x i32, y i32, r ref std.text.Run, pen int, start int, end int = {
  let id = claim (mix els[i].key (u64 (16 + start))) els[i].key
  if id == 0 || nout == NODES then return
  let first = r.glyphs[start]
  var left = fixed (first.pen - pen)
  var right = fixed (r.glyphs[end - 1].pen + r.glyphs[end - 1].advance - pen)
  var top = 0
  var bottom = HEIGHT * 64
  for j in start..end {
    let g = r.glyphs[j]
    let xmin, ymin, xmax, ymax = glyphbounds g.id r.coord first.emoji
    let origin = g.pen + g.dx - pen
    left = min left (fixed (origin + xmin))
    right = max right (fixed (origin + xmax))
    top = min top (BASELINE * 64 - fixed (g.dy + ymax))
    bottom = max bottom (BASELINE * 64 - fixed (g.dy + ymin))
  }
  let l = floor64 left
  let t = floor64 top
  let off = placed
  for j in start..end {
    let g = r.glyphs[j]
    let p = scene.Placement { u32 g.id, i32 (fixed (g.pen + g.dx - pen) - l * 64), i32 ((BASELINE - t) * 64 - fixed g.dy) }
    store placements placed p
    placed = placed + scene.PLACEMENT
  }
  let node = scene.Node { kind = scene.GlyphRun, parent = parent, x = f32 (x + i32 l), y = f32 (y + i32 t), w = f32 (-floor64 (-right) - l), h = f32 (-floor64 (-bottom) - t), em = f32 SIZE, weight = (if first.emoji then 0 else u32 (r.coord + std.text.variation.ONE)), color = els[i].color, resource = (if first.emoji then std.text.noto.name () else std.text.fontname) }
  let _ = queue id node off (placed - off)
}

-- A scene packet holds placements of one face, up to the wire payload limit.
fn packetend r ref std.text.Run, start int, end int -> int = {
  var last = start + 1
  let limit = min end (start + scene.store.TEXT_MAX / scene.PLACEMENT)
  while last < limit && r.glyphs[last].emoji == r.glyphs[start].emoji { last = last + 1 }
  last
}

fn emit i int, parent u32, x0 i32, y i32 = {
  let r = ref lines[els[i].off].run
  let me = els[i].key
  var x = x0
  var caret = 0
  lines[els[i].off].scroll = 0
  if els[i].caret > 0 then {
    caret = pixel (std.text.caretx r (els[i].caret - 1))
    let p = els[i].parent
    let room = els[p].w - 2 * padw p
    lines[els[i].off].scroll = max 0 (caret + 1 - room)
    x = x - i32 lines[els[i].off].scroll
    let anchor = pixel (std.text.caretx r els[i].anchor)
    if anchor != caret then {
      let lo = min anchor caret
      let n = scene.Node { kind = scene.Box, parent = parent, x = f32 (x + i32 lo), y = f32 y, w = f32 (max caret anchor - lo), h = f32 HEIGHT, color = 0x3C003B0039003500 }
      let _ = queue (claim (mix me 2) me) n 0 0
    }
  }
  var s = 0
  var row = 0
  while s < r.glyphs.len {
    var end = r.glyphs.len
    var next = end
    if els[i].wrap then {
      let stop, after = wrap r s els[i].w
      end = stop
      next = after
    }
    var j = s
    while j < end {
      let last = packetend r j end
      packet i parent x (y + i32 (HEIGHT * row)) r r.glyphs[s].pen j last
      j = last
    }
    row = row + 1
    s = next
  }
  if els[i].caret > 0 then {
    let n = scene.Node { kind = scene.Box, parent = parent, x = f32 (x + i32 caret), y = f32 y, w = 1, h = f32 HEIGHT, color = els[i].color }
    let _ = queue (claim (mix me 3) me) n 0 0
  }
}

type Field = rec
  text arr 256 byte,
  len int,
  caret int,
  anchor int

-- Replace the selected range atomically. A paste must fit, be valid UTF-8
-- and be a single line. Keys and paste keep both endpoints on graphemes.
-- An insertion or deletion may join a new base to a following mark.
fn insert f ref Field, s str -> bool = {
  let lo = min f.anchor f.caret
  let hi = max f.anchor f.caret
  let length = f.len - (hi - lo) + s.len
  if length > f.text.len then return false
  var b = 0
  while b < s.len {
    let cp, n = std.text.codepoint s b
    if cp == 0xFFFFFFFF || cp < 32 || cp == 127 || cp == 0x85 || cp == 0x2028 || cp == 0x2029 then return false
    b = b + n
  }
  if length > f.len then {
    var j = f.len
    while j > hi {
      j = j - 1
      f.text[j + length - f.len] = f.text[j]
    }
  } else for j in hi..f.len {
    f.text[j + length - f.len] = f.text[j]
  }
  for j in 0..s.len { f.text[lo + j] = s[j] }
  f.len = length
  f.caret = 0
  while f.caret < lo + s.len { f.caret = std.text.nextstop f.text[0..f.len] f.caret }
  f.anchor = f.caret
  true
}

-- The keys that came, applied to f up to an Enter, as std.ui.edit: true
-- there, and the keys after it wait for f's next description.
fn edit f ref Field, paste (fn u32) -> bool = {
  for q in 0..keyn {
    let code = keycodes[q]
    let mods = keymods[q]
    if code == KEY_ESC then {
      used (q + 1)
      letgo ()
      if keyn > 0 then again ()
      return false
    }
    if code == KEY_ENTER then {
      used (q + 1)
      waiting = keyn > 0
      return true
    }
    if mods == scene.MOD_META && code == 47 then paste keygestures[q] else if code == KEY_BACKSPACE || code == KEY_DELETE then {
      if f.anchor == f.caret then f.anchor = if code == KEY_BACKSPACE then std.text.prevstop f.text[0..f.len] f.caret else std.text.nextstop f.text[0..f.len] f.caret
      assert insert f ""
    } else if code == KEY_LEFT || code == KEY_RIGHT || code == KEY_HOME || code == KEY_END then {
      let extend = mods & scene.MOD_SHIFT != 0
      if code == KEY_HOME then f.caret = 0 else if code == KEY_END then f.caret = f.len else if !extend && f.anchor != f.caret then {
        f.caret = if code == KEY_LEFT then min f.anchor f.caret else max f.anchor f.caret
      } else if code == KEY_LEFT then f.caret = std.text.prevstop f.text[0..f.len] f.caret else f.caret = std.text.nextstop f.text[0..f.len] f.caret
      if !extend then f.anchor = f.caret
    } else {
      let c = character code mods
      if c != 0 then { let _ = insert f (encode c) }
    }
  }
  keyn = 0
  false
}

global pressed u64
global pressx int

-- How far the line of the press owner was scrolled to reveal its caret
-- when it was last shown, which a press on it adds to its x as it comes
-- (std.ui.pointer): a press read after another moved the caret, and the
-- scroll with it, still lands on the character the person saw.
fn scrolled owner u64 -> int = {
  for j in 0..lines.len {
    if lines[j].stamp == generation && lines[j].key == mix owner 1 then return lines[j].scroll
  }
  0
}

-- Hit-test the last displayed run at pressx, box-local and with the
-- horizontal scroll the field had when it was pressed (scrolled).
fn field k int, f ref Field, boxstyle Box, color u64, hint str, hintcolor u64, coord int, paste (fn u32) -> bool = {
  var bb = boxstyle
  bb.clip = true
  let p = ui.pressed k bb
  if sunk > 0 then {
    leave ()
    return false
  }
  let owner = els[current].key
  if grabbing || p.held || p.clicked then {
    focus = owner
    grabbing = false
  }
  if pressed == owner then {
    for j in 0..lines.len {
      let old = ref lines[j]
      if old.stamp != generation - 1 || old.key != mix owner 1 || !identical old.run.source f.text[0..f.len] then continue
      f.caret = std.text.hitbyte old.run ((pressx - padw current) * std.text.face.units / SIZE)
      f.anchor = f.caret
      break
    }
    pressed = 0
  }
  let mine = focus == owner
  var submitted = false
  if mine then submitted = edit f { ticket => paste ticket }
  let i = if f.len == 0 then line hint hintcolor NOWRAP coord else line f.text[0..f.len] color NOWRAP coord
  if mine && i >= 0 then {
    els[i].caret = f.caret + 1
    els[i].anchor = f.anchor
  }
  leave ()
  submitted
}
