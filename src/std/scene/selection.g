-- A selection is owned by one shown, noninteractive group and its lifetime.
-- Source offsets are prefix sums of that group's indexed runs in drawing order.
-- Omitted separators advance the stream without adding a caret to the row.

type Stop = rec offset int, x f32, drawn float

type Line = rec
  packet int,
  row u32,
  parent u32,
  first int,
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

fn clear = {
  owner = -1
  cached = -1
  sourcelen = -1
  dragging = false
  anchor = 0
  head = 0
}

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
      if empty then push stops Stop { base, r.tree.x, r.x }
      for g in 0..count {
        let offset = base + int r.tree.text[count * PLACEMENT + g]
        if stops.len == l.first || stops[stops.len - 1].offset != offset then {
          let dx = load i32 r.tree.text (g * PLACEMENT + 4)
          push stops Stop { offset, r.tree.x + f32 dx / 64, r.x + float dx / 64 }
        }
      }
      l.end = stops.len
      l.drawright = r.x + float n.w
      if r.y < l.drawtop then l.drawtop = r.y
      if r.y + float n.h > l.drawbottom then l.drawbottom = r.y + float n.h
      l.right = r.tree.x + n.w
      if r.tree.y < l.top then l.top = r.tree.y
      if r.tree.y + n.h > l.bottom then l.bottom = r.tree.y + n.h
    }
    if !empty && lines.len > 0 && (count > 0 || n.rowfirst != 0 && lines[lines.len - 1].row == row && lines[lines.len - 1].parent == n.parent) then lines[lines.len - 1].after = size
  }
  if changed || sourcelen >= 0 && size != sourcelen then trim lines
  if lines.len == 0 then return false
  if sourcelen < 0 then sourcelen = size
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

fn offset x f32, y f32 -> int = {
  let py = if y < top then top else if y > bottom then bottom else y
  if py < lines[0].top then return 0
  if py > lines[lines.len - 1].bottom then return sourcelen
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
  var best = l.after
  var dx = if x < l.right then l.right - x else x - l.right
  for i in l.first..l.end {
    let q = stops[i]
    let d = if x < q.x then q.x - x else x - q.x
    if d < dx then {
      dx = d
      best = q.offset
    }
  }
  best
}

fn start f ref store.Frame, j int, x f32, y f32 -> bool = {
  clear ()
  if j < 0 then return false
  let r = ref f.rows[j]
  if r.input || r.tree.node.kind != Group || r.tree.node.flags & NODE_SELECTABLE == 0 then return false
  owner = r.slot
  node = r.tree.node.id
  lifetime = r.lifetime
  if !index f then {
    clear ()
    return false
  }
  anchor = offset x y
  head = anchor
  dragging = true
  true
}

fn move f ref store.Frame, x f32, y f32 = { if dragging && index f then head = offset x y }

-- The drawing loop maintains its own line cursor through each scope pass.
fn paintline i int, cursor ref int, k paint.Clip, dim u32, scale f32 = {
  var line = copy cursor
  while line < lines.len && lines[line].packet < i { line = line + 1 }
  cursor = line
  if line >= lines.len || lines[line].packet != i then return
  let l = lines[line]
  cursor = line + 1
  let lo = if anchor < head then anchor else head
  let hi = if anchor > head then anchor else head
  let left, right = span line lo hi
  if right > left then {
    let edges = paint.Edges { f32 (store.pixel left scale), f32 (store.pixel l.drawtop scale), f32 (store.pixel right scale), f32 (store.pixel l.drawbottom scale) }
    paint.box k { x = edges.left / scale, y = edges.top / scale, w = (edges.right - edges.left) / scale, h = (edges.bottom - edges.top) / scale, pixels = Some edges } 0x3C003B0039003500 dim
  }
}

-- A selected hard break occupies the same four-unit stub as a field's newline.
fn span line int, lo int, hi int -> float, float = {
  let l = lines[line]
  let end = if line + 1 < lines.len then stops[lines[line + 1].first].offset else sourcelen
  if hi <= stops[l.first].offset || lo >= end then return 0, 0
  var newline = false
  if end > l.after && hi > l.after then {
    let begin, after = text.linebreak.paragraph source[l.after..end] 0
    newline = after > begin && l.after + begin < hi && l.after + after > lo
  }
  var left = if lo >= l.after then l.drawright else stops[l.first].drawn
  var right = l.drawright
  for s in l.first..l.end {
    let q = stops[s]
    if lo < l.after && q.offset <= lo then left = q.drawn
    if q.offset >= hi then {
      right = q.drawn
      break
    }
  }
  left, if newline then l.drawright + 4 else right
}

fn bytes -> str = {
  let lo = if anchor < head then anchor else head
  let hi = if anchor > head then anchor else head
  source[lo..hi]
}
