-- Compile the static paints used by Noto into the compositor's existing
-- brush and ordered-composite records. Unsupported formats fail the glyph.
type Op = rec value int, masked bool, area Box

type Node = rec
  pos int,
  m Matrix,
  level int,
  layer int,
  count int,
  marker int

type Saved = rec glyph int, m Matrix, mask geometry.Mask

global ops buffer 4096 Op
global masks buffer 2048 Saved

fn emit value int, masked bool, area Box -> bool = {
  if ops.len == 4096 then return false
  push ops Op { value, masked, area }
  true
}

fn rgba pal str, f ref Face, entry int, alpha int, pos int -> bool = {
  if entry >= f.entries then return false
  let a = f.colors + 4 * entry
  let value = u32 pal[a + 2] | u32 pal[a + 1] << 8 | u32 pal[a] << 16 | u32 pal[a + 3] << 24
  store paints (4 * pos) value
  let opacity = if alpha < 0 then 0 else if alpha > 16384 then 16384 else alpha
  number (pos + 1) (f32 opacity / 16384.0)
  true
}

fn fixed16 v int -> f32 = f32 v / 65536.0

-- Compute the determinant from signed 16.16 coefficients before rounding.
-- Determinants multiply, so a collapsed axis survives later rotations.
fn transformed d str, pos int, m Matrix -> opt Matrix = {
  var t = identity ()
  let kind = d[pos]
  match kind {
    12 => {
      if pos > d.len - 7 then return None
      let p = pos + u d (pos + 4) 3
      if p > d.len - 24 then return None
      var v = arr 6 int
      for i in 0..6 {
        let bits = u d (p + 4 * i) 4
        v[i] = if bits >= 2147483648 then bits - 4294967296 else bits
      }
      let det = v[0] * v[3] - v[1] * v[2]
      t = Matrix { fixed16 v[0], fixed16 v[1], fixed16 v[2], fixed16 v[3], fixed16 v[4], fixed16 v[5], float det / 4294967296.0 }
    }
    14 => {
      if pos > d.len - 8 then return None
      t.x = f32 (short d (pos + 4))
      t.y = f32 (short d (pos + 6))
    }
    16 | 18 | 20 | 22 => {
      let uniform = kind == 20 || kind == 22
      let center = kind == 18 || kind == 22
      let off = if uniform then 6 else 8
      if pos + off + (if center then 4 else 0) > d.len then return None
      t.a = f32 (short d (pos + 4)) / 16384.0
      t.d = if uniform then t.a else f32 (short d (pos + 6)) / 16384.0
      t.det = float t.a * float t.d
      if center then {
        t.x = f32 (short d (pos + off)) * (1.0 - t.a)
        t.y = f32 (short d (pos + off + 2)) * (1.0 - t.d)
      }
    }
    _ => return None
  }
  let result = product m t
  if !(result.a > -65536 && result.a < 65536 && result.b > -65536 && result.b < 65536 && result.c > -65536 && result.c < 65536 && result.d > -65536 && result.d < 65536 && result.x > -16777216 && result.x < 16777216 && result.y > -16777216 && result.y < 16777216) then return None
  Some result
}

-- Color stops may be unordered. Preserve file order at equal offsets.
fn brush d str, pal str, f ref Face, pos int, transform Matrix -> opt int = {
  var p = pos
  var m = transform
  for _ in 0..48 {
    if p < 0 || p >= d.len then return None
    let k = d[p]
    if k == 2 then {
      if p > d.len - 5 then return None
      var dst = 0
      if let address = alloc 3 then dst = address else return None
      word dst 0
      if !rgba pal f (u d (p + 1) 2) (short d (p + 3)) (dst + 1) then return None
      return Some dst
    }
    if k == 4 || k == 6 then {
      if p > d.len - 16 then return None
      let line = p + u d (p + 1) 3
      if line > d.len - 3 || d[line] != 0 then return None
      let n = u d (line + 1) 2
      if n > 256 || line + 3 + n * 6 > d.len then return None
      if k == 6 && m.det == 0 then return Some 0
      if n == 0 then {
        var dst = 0
        if let address = alloc 3 then dst = address else return None
        word dst 0
        word (dst + 1) 0
        number (dst + 2) 0
        return Some dst
      }
      let header = if k == 4 then 11 else 13
      var dst = 0
      if let address = alloc (header + 3 * n) then dst = address else return None
      if m.det == 0 then return None
      word dst (if k == 4 then 1 else 2)
      word (dst + 1) n
      number (dst + 2) (f32 (float m.d / m.det))
      number (dst + 3) (f32 (-float m.b / m.det))
      number (dst + 4) (f32 (-float m.c / m.det))
      number (dst + 5) (f32 (float m.a / m.det))
      number (dst + 6) (f32 ((float m.c * float m.y - float m.d * float m.x) / m.det))
      number (dst + 7) (f32 ((float m.b * float m.x - float m.a * float m.y) / m.det))
      let x = f32 (short d (p + 4))
      let y = f32 (short d (p + 6))
      if k == 4 then {
        let a = f32 (short d (p + 14)) - y
        let b = x - f32 (short d (p + 12))
        let div = a * (f32 (short d (p + 8)) - x) + b * (f32 (short d (p + 10)) - y)
        if div == 0 then {
          word dst 0
          word (dst + 1) 0
          number (dst + 2) 0
          return Some dst
        }
        number (dst + 8) (a / div)
        number (dst + 9) (b / div)
        number (dst + 10) (-(a * x + b * y) / div)
      } else {
        let dx = f32 (short d (p + 10)) - x
        let dy = f32 (short d (p + 12)) - y
        let r = f32 (u d (p + 14) 2)
        let v = r * r - dx * dx - dy * dy
        if dx == 0 && dy == 0 && u d (p + 8) 2 == u d (p + 14) 2 then {
          word dst 0
          word (dst + 1) 0
          number (dst + 2) 0
          return Some dst
        }
        if u d (p + 8) 2 != 0 || v <= 0 then return None
        number (dst + 8) x
        number (dst + 9) y
        number (dst + 10) dx
        number (dst + 11) dy
        number (dst + 12) v
      }
      var stops = arr 256 int
      for j in 0..n {
        let stop = line + 3 + 6 * j
        let t = short d stop
        var i = j
        while i > 0 && short d stops[i - 1] > t {
          stops[i] = stops[i - 1]
          i = i - 1
        }
        stops[i] = stop
      }
      for j in 0..n {
        let stop = stops[j]
        let t = short d stop
        let out = dst + header + 3 * j
        number out (f32 t / 16384.0)
        if !rgba pal f (u d (stop + 2) 2) (short d (stop + 4)) (out + 1) then return None
      }
      return Some dst
    }
    if let t = transformed d p m then m = t else return None
    p = p + u d (p + 1) 3
  }
  None
}

fn samematrix a Matrix, b Matrix -> bool = a.a == b.a && a.b == b.b && a.c == b.c && a.d == b.d && a.x == b.x && a.y == b.y

fn outlineof bytes str, f ref Face, gid int, m Matrix -> opt geometry.Mask = {
  for saved in masks { if saved.glyph == gid && samematrix saved.m m then return Some saved.mask }
  if masks.len == 2048 then return None
  if let mask = geometry.mask bytes f gid m then {
    push masks Saved { gid, m, mask }
    return Some mask
  }
  None
}

-- An unmasked radial collapsed to a line paints no area.
fn walk bytes str, f ref Face, start int, measure bool -> bool = {
  let d = bytes[f.colr.off..f.colr.off + f.colr.len]
  let pal = bytes[f.palette.off..f.palette.off + f.palette.len]
  var stack = arr 128 Node
  var pending = 1
  var level = 0
  stack[0] = Node { pos = start, m = identity () }
  while pending > 0 {
    visits = visits + 1
    if visits > 32768 || pending > 124 then return false
    pending = pending - 1
    let job = stack[pending]
    if job.marker != 0 then {
      level = level + (if job.marker == 1 then 1 else -2)
      if level < 0 || level > 8 || !emit job.marker false Box { } then return false
      continue
    }
    let p = job.pos
    if job.level >= 48 || p < 0 || p >= d.len then return false
    if job.count > 0 then {
      if job.count > 1 then {
        stack[pending] = Node { pos = p, m = job.m, level = job.level, layer = job.layer + 1, count = job.count - 1 }
        pending = pending + 1
      }
      let child = f.layers + u d (f.layers + 4 + job.layer * 4) 4
      stack[pending] = Node { pos = child, m = job.m, level = job.level + 1 }
      pending = pending + 1
      continue
    }
    let k = d[p]
    if k == 1 then {
      if p > d.len - 6 || f.layers == 0 then return false
      let first = u d (p + 2) 4
      let count = int d[p + 1]
      if first + count > u d f.layers 4 then return false
      if count > 0 then {
        stack[pending] = Node { pos = p, m = job.m, level = job.level, layer = first, count = count }
        pending = pending + 1
      }
    } else if k == 32 then {
      if p > d.len - 8 then return false
      let mode = d[p + 4]
      if mode != 3 && mode != 5 && mode != 20 then return false
      if mode != 3 then {
        stack[pending] = Node { marker = (if mode == 5 then 2 else 3) }
        pending = pending + 1
      }
      stack[pending] = Node { pos = p + u d (p + 1) 3, m = job.m, level = job.level + 1 }
      pending = pending + 1
      if mode != 3 then {
        stack[pending] = Node { marker = 1 }
        pending = pending + 1
      }
      stack[pending] = Node { pos = p + u d (p + 5) 3, m = job.m, level = job.level + 1 }
      pending = pending + 1
      if mode != 3 then {
        stack[pending] = Node { marker = 1 }
        pending = pending + 1
      }
    } else if k == 10 || k == 2 || k == 4 || k == 6 then {
      if measure then {
        if k == 6 && job.m.det == 0 then continue
        var area = Box { }
        if k == 10 then {
          if p > d.len - 6 then return false
          if let b = geometry.envelope bytes f (u d (p + 4) 2) job.m then area = b else return false
        }
        if !emit 4 (k == 10) area then return false
        continue
      }
      var mask = geometry.Mask { }
      var child = p
      if k == 10 then {
        if p > d.len - 6 then return false
        if let v = outlineof bytes f (u d (p + 4) 2) job.m then mask = v else return false
        if mask.box.right <= mask.box.left || mask.box.top <= mask.box.bottom then continue
        child = p + u d (p + 1) 3
      }
      if let fill = brush d pal f child job.m then {
        if fill == 0 then continue
        if let command = alloc 2 then {
          word command mask.first
          word (command + 1) fill
          if !emit command (k == 10) mask.box then return false
        } else return false
      } else return false
    } else {
      if let m = transformed d p job.m then {
        stack[pending] = Node { pos = p + u d (p + 1) 3, m = m, level = job.level + 1 }
        pending = pending + 1
      } else return false
    }
  }
  level == 0
}

type Coverage = rec box Box, unbounded bool

fn combine a Coverage, b Coverage, intersect bool -> Coverage = {
  if a.unbounded then return if intersect then b else a
  if b.unbounded then return if intersect then a else b
  let x = a.box
  let y = b.box
  if intersect then {
    let overlap = Box { outline.high x.left y.left, outline.high x.bottom y.bottom, outline.low x.right y.right, outline.low x.top y.top }
    if overlap.left >= overlap.right || overlap.bottom >= overlap.top then return Coverage { }
    return Coverage { box = overlap }
  }
  if x.left >= x.right || x.bottom >= x.top then return b
  if y.left >= y.right || y.bottom >= y.top then return a
  Coverage { box = Box { outline.low x.left y.left, outline.low x.bottom y.bottom, outline.high x.right y.right, outline.high x.top y.top } }
}

-- Mirror the shader's isolated groups: SRC_IN intersects their coverage,
-- soft light unites it, and the result is drawn over its enclosing group.
fn extent -> opt Box = {
  var stack = arr 9 Coverage
  var depth = 0
  for op in ops {
    if op.value == 1 then {
      depth = depth + 1
      stack[depth] = Coverage { }
    } else if op.value == 2 || op.value == 3 then {
      let group = combine stack[depth] stack[depth - 1] (op.value == 2)
      depth = depth - 2
      stack[depth] = combine stack[depth] group false
    } else stack[depth] = combine stack[depth] Coverage { op.area, !op.masked } false
  }
  if stack[0].unbounded then None else Some stack[0].box
}

-- Walk glyph headers only when no declared clip or resident glyph supplies bounds.
fn envelope bytes str, f ref Face, id int -> opt Box = {
  let d = bytes[f.colr.off..f.colr.off + f.colr.len]
  let start = root d f id
  if start < 0 then return None
  trim ops
  visits = 0
  if !walk bytes f start true then return None
  extent ()
}

-- sample_paint selects its tiles at a footprint of 1024/24 design units.
fn compile bytes str, f ref Face, glyph int, clip Clip -> bool = {
  let d = bytes[f.colr.off..f.colr.off + f.colr.len]
  let start = root d f glyph
  if start < 0 then return false
  used = 4
  end = 0
  visits = 0
  trim ops
  trim masks
  if !walk bytes f start false then return false
  var bounds = clip.box
  if !clip.explicit then { if let b = extent () then bounds = b else return false }
  if bounds.left > bounds.right || bounds.bottom > bounds.top then return false
  if let dir = alloc 65 then {
    let pad = f32 1024 / 48.0
    for i in 0..64 {
      word (dir + i) used
      let x = (bounds.right - bounds.left) / 8.0
      let y = (bounds.top - bounds.bottom) / 8.0
      let lo = bounds.left + f32 (i % 8) * x
      let bot = bounds.bottom + f32 (i / 8) * y
      for op in ops {
        let b = op.area
        if !op.masked || b.left <= lo + x + pad && b.right >= lo - pad && b.bottom <= bot + y + pad && b.top >= bot - pad then {
          if let dst = alloc 1 then word dst op.value else return false
        }
      }
    }
    word (dir + 64) used
    let first = used
    for op in ops { if let dst = alloc 1 then word dst op.value else return false }
    let last = used
    if let header = alloc 8 then {
      word 0 header
      word header dir
      number (header + 1) bounds.left
      number (header + 2) bounds.bottom
      number (header + 3) bounds.right
      number (header + 4) bounds.top
      word (header + 5) first
      word (header + 6) last
      word (header + 7) (if clip.explicit then 1 else 0)
      return true
    }
  }
  false
}
