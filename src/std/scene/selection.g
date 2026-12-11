-- A selection is owned by one shown, noninteractive group and its lifetime.
-- Source offsets are prefix sums of that group's indexed runs in drawing order.
-- Omitted separators advance the stream without adding a caret to the row.

type Stop = rec
  offset int,
  x f32,
  after i32,
  drawn float

type Line = rec
  packet int,
  row u32,
  parent u32,
  first int,
  sourcefirst int,
  end int,
  after int,
  right f32,
  top f32,
  bottom f32,
  drawright float,
  drawtop float,
  drawbottom float

global stops buffer 77824 Stop
global lines buffer 4096 Line

-- At most 4096 nodes of one scene, each carrying at most 256 source bytes.
const SOURCE int = store.NODES * store.TEXT_MAX

global source arr SOURCE byte
global sourcelen int
global owner int = -1
global node u32
global lifetime u64
global surfacepacket int
global cached int = -1
global top f32
global bottom f32
global anchor int
global head int
global dragging bool
global clicks int
global presstime u64
global pressx f32
global pressy f32
global presslo int
global presshi int

fn clear = {
  owner = -1
  cached = -1
  sourcelen = -1
  dragging = false
  clicks = 0
  anchor = 0
  head = 0
}

-- Logical byte intervals travel with their stops. Most rows are already
-- in physical order. Heap-sort a reordered row in place with bounded work.
fn visual l ref Line = {
  l.sourcefirst = stops[l.first].offset
  var ordered = true
  for i in l.first..l.end {
    let end = if i + 1 < l.end then stops[i + 1].offset else l.after
    stops[i].after = i32 end
    if i > l.first && stops[i].drawn < stops[i - 1].drawn then ordered = false
  }
  if ordered then return
  var count = l.end - l.first
  var root = count / 2
  while count > 1 {
    if root > 0 then root = root - 1 else {
      count = count - 1
      let tmp = stops[l.first]
      stops[l.first] = stops[l.first + count]
      stops[l.first + count] = tmp
    }
    var parent = root
    let held = stops[l.first + parent]
    while parent * 2 + 1 < count {
      var child = parent * 2 + 1
      if child + 1 < count && later stops[l.first + child + 1] stops[l.first + child] then child = child + 1
      if !later stops[l.first + child] held then break
      stops[l.first + parent] = stops[l.first + child]
      parent = child
    }
    stops[l.first + parent] = held
  }
}

fn later a Stop, b Stop -> bool = a.drawn > b.drawn || a.drawn == b.drawn && a.offset > b.offset

-- The source and carets of the selected group in this exact frame. Never
-- include text in an embedded scene, a press target or a nested selection.
fn index f ref store.Frame -> bool = {
  if owner < 0 then return false
  if cached == f.id then return lines.len > 0
  var group = -1
  for i in 0..f.drawn {
    let r = ref f.rows[i]
    if r.slot == owner && r.lifetime == lifetime && r.tree.node.id == node && r.tree.node.kind == Group && r.tree.node.flags & NODE_SELECTABLE != 0 && !r.input then {
      group = i
      break
    }
  }
  trim lines
  trim stops
  cached = f.id
  if group < 0 then return false
  surfacepacket = -1
  if group >= f.above then {
    var s = group
    while s >= f.above && f.rows[s].tree.node.kind != Surface { s = s - 1 }
    if s >= f.above then surfacepacket = s
  }
  var size = 0
  var changed = false
  top = f.rows[group].tree.visy
  bottom = top + f.rows[group].tree.vish
  let depth = f.rows[group].tree.depth
  var skip = u32 0
  for i in group + 1..f.drawn {
    let r = ref f.rows[i]
    let d = r.tree.depth
    if d <= depth then break
    if skip != 0 && d > skip then continue
    skip = 0
    let n = r.tree.node
    if r.slot != owner || r.input || n.kind == Cell || n.kind == Surface || n.kind == Group && n.flags & NODE_SELECTABLE != 0 then {
      skip = d
      continue
    }
    if n.kind != GlyphRun || n.flags & NODE_SELECTABLE == 0 then continue
    let base = size
    let count = glyphcount n
    for b in int (n.textsize - n.saidsize)..int n.textsize {
      let v = r.tree.text[b]
      if sourcelen < 0 then source[size] = v else if size >= sourcelen || source[size] != v then changed = true
      size = size + 1
    }
    let row = if n.rowfirst == 0 then n.id else n.rowfirst
    let empty = count == 0 && n.rowfirst == n.id
    if count > 0 || empty then {
      if lines.len == 0 || lines[lines.len - 1].row != row || lines[lines.len - 1].parent != n.parent then {
        push lines Line { packet = i, row = row, parent = n.parent, first = stops.len, after = base, top = r.tree.y, bottom = r.tree.y + n.h, drawtop = r.y, drawbottom = r.y + float n.h }
      }
      let l = ref lines[lines.len - 1]
      let basefirst = stops.len
      if empty then push stops Stop { offset = base, x = r.tree.x, drawn = r.x }
      for g in 0..count {
        let offset = base + int r.tree.text[count * PLACEMENT + g]
        if stops.len == l.first || stops[stops.len - 1].offset != offset then {
          let dx = load i32 r.tree.text (g * PLACEMENT + 4)
          push stops Stop { offset = offset, x = r.tree.x + f32 dx / 64, drawn = r.x + float dx / 64 }
        }
      }
      l.end = stops.len
      if l.first == basefirst || r.x + float n.w > l.drawright then l.drawright = r.x + float n.w
      if r.y < l.drawtop then l.drawtop = r.y
      if r.y + float n.h > l.drawbottom then l.drawbottom = r.y + float n.h
      if l.first == basefirst || r.tree.x + n.w > l.right then l.right = r.tree.x + n.w
      if r.tree.y < l.top then l.top = r.tree.y
      if r.tree.y + n.h > l.bottom then l.bottom = r.tree.y + n.h
    }
    if !empty && lines.len > 0 && (count > 0 || n.rowfirst != 0 && lines[lines.len - 1].row == row && lines[lines.len - 1].parent == n.parent) then lines[lines.len - 1].after = size
  }
  if changed || sourcelen >= 0 && size != sourcelen then trim lines
  if lines.len == 0 then return false
  if sourcelen < 0 then sourcelen = size
  for i in 0..lines.len { visual (ref lines[i]) }
  true
}

-- A frame still in flight can prepare its geometry but cannot retire the shown range.
fn displayed f ref store.Frame = { if owner >= 0 && !index f then clear () }

-- The selected group's containing surface must still be open, even when another
-- surface is keeping the chain alive. Tiles may take the chord when there is no chain.
fn permitted f ref store.Frame, chain bool -> bool = {
  if anchor == head || !index f then return false
  if surfacepacket >= 0 then return store.openrow f.rows[surfacepacket]
  !chain
}

-- Return the nearest caret and the cluster under the pointer. A word
-- press on the right half of its final glyph still belongs to that word.
fn hit x f32, y f32 -> int, int = {
  let py = if y < top then top else if y > bottom then bottom else y
  if py < lines[0].top then return 0, 0
  if py > lines[lines.len - 1].bottom then return sourcelen, sourcelen
  var line = 0
  var distance = f32 1000000000000
  for i in 0..lines.len {
    let l = lines[i]
    let dy = if py < l.top then l.top - py else if py > l.bottom then py - l.bottom else f32 0
    if dy < distance then {
      distance = dy
      line = i
    }
  }
  let l = lines[line]
  var under = stops[l.first].offset
  var best = int stops[l.end - 1].after
  var dx = if x < l.right then l.right - x else x - l.right
  for i in l.first..l.end {
    let q = stops[i]
    if q.x <= x then under = q.offset
    let d = if x < q.x then q.x - x else x - q.x
    if d < dx then {
      dx = d
      best = q.offset
    }
  }
  best, under
}

fn range x f32, y f32 -> int, int = {
  let caret, under = hit x y
  let s = source[0..sourcelen]
  if clicks == 2 then {
    let a, b = text.wordspan s under
    return a, b
  }
  if clicks >= 3 then {
    let a, b = text.paragraphspan s under
    return a, b
  }
  caret, caret
}

fn start f ref store.Frame, j int, x f32, y f32, time u64 -> bool = {
  if j < 0 then return false
  let r = ref f.rows[j]
  if r.input || r.tree.node.kind != Group || r.tree.node.flags & NODE_SELECTABLE == 0 then return false
  let same = owner == r.slot && node == r.tree.node.id && lifetime == r.lifetime
  let dx = x - pressx
  let dy = y - pressy
  let near = dx >= -CLICKNEAR && dx <= CLICKNEAR && dy >= -CLICKNEAR && dy <= CLICKNEAR
  let again = same && near && time >= presstime && time - presstime <= CLICKTIME
  let count = if !again then 1 else if clicks < 3 then clicks + 1 else 3
  clear ()
  clicks = count
  presstime = time
  pressx = x
  pressy = y
  owner = r.slot
  node = r.tree.node.id
  lifetime = r.lifetime
  if !index f then {
    clear ()
    return false
  }
  let a, b = range x y
  presslo = a
  presshi = b
  anchor = a
  head = b
  dragging = true
  true
}

fn move f ref store.Frame, x f32, y f32 = {
  if !dragging || !index f then return
  let a, b = range x y
  if a < presslo then {
    anchor = presshi
    head = a
  } else {
    anchor = presslo
    head = if b > presshi then b else presshi
  }
}

-- The drawing loop maintains its own line cursor through each scope pass.
fn paintline g ref wgpu.Gpu, onto wgpu.TextureView, i int, cursor ref int, k paint.Clip, dim u32, scale f32, target f32 = {
  var line = copy cursor
  while line < lines.len && lines[line].packet < i { line = line + 1 }
  cursor = line
  if line >= lines.len || lines[line].packet != i then return
  let l = lines[line]
  cursor = line + 1
  let lo = if anchor < head then anchor else head
  let hi = if anchor > head then anchor else head
  var stop = l.first
  while stop <= l.end {
    let left, right = span line lo hi (ref stop)
    if right <= left then continue
    let x = float (store.pixel left scale) / float scale
    let y = float (store.pixel l.drawtop scale) / float scale
    let x1 = float (store.pixel right scale) / float scale
    let y1 = float (store.pixel l.drawbottom scale) / float scale
    let edges = paint.Edges { f32 (x * float target), f32 (y * float target), f32 (x1 * float target), f32 (y1 * float target) }
    if !paint.room 1 then paint.part g onto
    paint.box k { x = f32 x, y = f32 y, w = f32 (x1 - x), h = f32 (y1 - y), pixels = Some edges } 0x3C003B0039003500 dim
  }
}

-- One continuous visual interval of the selected source, moving cursor
-- on to the next. The hard break has its own four-unit cell at the end.
fn span line int, lo int, hi int, cursor ref int -> float, float = {
  let l = lines[line]
  let end = if line + 1 < lines.len then lines[line + 1].sourcefirst else sourcelen
  if hi <= l.sourcefirst || lo >= end then {
    cursor = l.end + 1
    return 0, 0
  }
  var left = float 0
  var right = float 0
  var active = false
  while copy cursor < l.end {
    let i = copy cursor
    let q = stops[i]
    if int q.after > lo && q.offset < hi && int q.after > q.offset then {
      if !active then left = q.drawn
      active = true
      right = if i + 1 < l.end then stops[i + 1].drawn else l.drawright
    } else if active then return left, right
    cursor = i + 1
  }
  cursor = l.end + 1
  if end > l.after && hi > l.after then {
    let begin, after = text.line_break.paragraph source[l.after..end] 0
    if after > begin && l.after + begin < hi && l.after + after > lo then return (if active then left else l.drawright), l.drawright + 4
  }
  left, right
}

fn bytes -> str = {
  let lo = if anchor < head then anchor else head
  let hi = if anchor > head then anchor else head
  source[lo..hi]
}
