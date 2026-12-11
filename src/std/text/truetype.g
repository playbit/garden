-- Read the outlines and nominal advances of a TrueType sfnt.
-- Offsets stay relative to their owning table or individual glyph.
type Span = rec off int, len int

type Face = rec
  cmap Span,
  loca Span,
  glyf Span,
  variations Span,
  metrics Span,
  glyphs int,
  nh int,
  long bool,
  units int

fn be data str, off int, n int -> int = {
  if off < 0 || off > data.len - n then return -1
  var value = 0
  for i in 0..n { value = value * 256 + int data[off + i] }
  value
}

fn signed n int, bytes int -> int = {
  let range = if bytes == 1 then 256 else 65536
  if n >= range / 2 then n - range else n
}

-- Check every sfnt record once, including layout or variation tables that
-- this reader does not interpret. A span may not escape the font or name
-- part of its own directory as table data.
fn directory data str -> bool = {
  let n = be data 4 2
  let end = 12 + 16 * n
  if n <= 0 || end > data.len then return false
  for i in 0..n {
    let p = 12 + 16 * i
    let off = be data (p + 8) 4
    let size = be data (p + 12) 4
    if off > data.len - size || size > 0 && off < end then return false
  }
  true
}

fn table data str, tag int -> opt Span = {
  let n = be data 4 2
  for i in 0..n {
    let p = 12 + 16 * i
    if be data p 4 == tag then return Some Span { be data (p + 8) 4, be data (p + 12) 4 }
  }
  None
}

-- The bundled Latin repertoire uses Unicode cmap format 4.
fn cmap4 bytes str, cm Span -> opt Span = {
  let data = bytes[cm.off..cm.off + cm.len]
  let n = be data 2 2
  if be data 0 2 != 0 || n < 0 || 4 + 8 * n > data.len then return None
  for i in 0..n {
    let p = 4 + i * 8
    let platform = be data p 2
    let encoding = be data (p + 2) 2
    if platform != 0 && !(platform == 3 && encoding == 1) then continue
    let off = be data (p + 4) 4
    if be data off 2 != 4 then continue
    let size = be data (off + 2) 2
    let seg2 = be data (off + 6) 2
    if seg2 < 2 || seg2 % 2 != 0 || size < 16 + 4 * seg2 || off > data.len - size then return None
    let sub = data[off..off + size]
    let array = 16 + 4 * seg2
    var previous = -1
    for j in 0..seg2 / 2 {
      let hi = be sub (14 + 2 * j) 2
      let lo = be sub (16 + seg2 + 2 * j) 2
      if lo <= previous || lo > hi then return None
      previous = hi
      let entry = 16 + 3 * seg2 + 2 * j
      let offset = be sub entry 2
      if offset == 0 then continue
      let first = entry + offset
      if offset % 2 != 0 || first < array || first + 2 * (hi - lo + 1) > size then return None
    }
    if previous != 65535 then return None
    return Some Span { cm.off + off, size }
  }
  None
}

fn outlines bytes str -> opt Face = {
  if be bytes 0 4 != 65536 || !directory bytes then return None
  var f = Face { }
  if let head = table bytes 0x68656164 then {
    if head.len < 54 then return None
    f.units = be bytes (head.off + 18) 2
    let format = be bytes (head.off + 50) 2
    if f.units < 16 || f.units > 16384 || format > 1 then return None
    f.long = format == 1
  } else return None
  if let maxp = table bytes 0x6D617870 then {
    if maxp.len < 6 then return None
    f.glyphs = be bytes (maxp.off + 4) 2
  } else return None
  if let hhea = table bytes 0x68686561 then {
    if hhea.len < 36 then return None
    f.nh = be bytes (hhea.off + 34) 2
  } else return None
  if f.nh <= 0 || f.nh > f.glyphs then return None
  if let m = table bytes 0x686D7478 then f.metrics = m else return None
  if f.metrics.len < 4 * f.nh + 2 * (f.glyphs - f.nh) then return None
  if let l = table bytes 0x6C6F6361 then f.loca = l else return None
  if let g = table bytes 0x676C7966 then f.glyf = g else return None
  let width = if f.long then 4 else 2
  if f.loca.len < (f.glyphs + 1) * width then return None
  var prev = 0
  for i in 0..f.glyphs + 1 {
    let off = be bytes (f.loca.off + i * width) width * (if f.long then 1 else 2)
    if off < prev || off > f.glyf.len then return None
    prev = off
  }
  if let v = table bytes 0x67766172 then f.variations = v
  Some f
}

-- Prefer the full Unicode repertoire when the font has both a BMP
-- subtable and a format 12 mapping. Validate group order and glyph
-- bounds once so lookups can binary-search the groups.
fn unicodecmap bytes str, cm Span, glyphs int -> opt Span = {
  let d = bytes[cm.off..cm.off + cm.len]
  let count = be d 2 2
  if be d 0 2 != 0 || count < 0 || 4 + 8 * count > d.len then return None
  for i in 0..count {
    let p = 4 + i * 8
    let platform = be d p 2
    if platform != 0 && !(platform == 3 && be d (p + 2) 2 == 10) then continue
    let off = be d (p + 4) 4
    if be d off 2 != 12 then continue
    let length = be d (off + 4) 4
    let groups = be d (off + 12) 4
    if be d (off + 2) 2 != 0 || groups < 0 || length != 16 + 12 * groups || length > d.len - off then return None
    var previous = -1
    for j in 0..groups {
      let q = off + 16 + 12 * j
      let first = be d q 4
      let last = be d (q + 4) 4
      let id = be d (q + 8) 4
      if first <= previous || last < first || last > 0x10FFFF || id + (last - first) >= glyphs then return None
      previous = last
    }
    return Some Span { cm.off + off, length }
  }
  cmap4 bytes cm
}

fn glyph12 cm str, cp u32 -> int = {
  var lo = 0
  var hi = opentype.longword cm 12
  while lo < hi {
    let mid = (lo + hi) / 2
    let p = 16 + 12 * mid
    let first = opentype.longword cm p
    if int cp < first then hi = mid else if int cp > opentype.longword cm (p + 4) then lo = mid + 1 else return opentype.longword cm (p + 8) + int cp - first
  }
  0
}

fn open bytes str -> opt Face = {
  var f = Face { }
  if let outline = outlines bytes then f = outline else return None
  if let cm = table bytes 0x636D6170 then {
    if let sub = unicodecmap bytes cm f.glyphs then f.cmap = sub else return None
  } else return None
  Some f
}

fn glyph bytes str, f Face, cp u32 -> opt int = {
  let s = bytes[f.cmap.off..f.cmap.off + f.cmap.len]
  if be s 0 2 == 12 then return Some (glyph12 s cp)
  if cp > 65535 then return Some 0
  let seg2 = be s 6 2
  for i in 0..seg2 / 2 {
    let hi = be s (14 + 2 * i) 2
    if hi < int cp then continue
    let lo = be s (16 + seg2 + 2 * i) 2
    if lo > int cp then return Some 0
    let delta = be s (16 + 2 * seg2 + 2 * i) 2
    let entry = 16 + 3 * seg2 + 2 * i
    let off = be s entry 2
    var code = int cp
    if off != 0 then {
      code = be s (entry + off + 2 * (int cp - lo)) 2
      if code < 0 then return None
      if code == 0 then return Some 0
    }
    let id = (code + delta) % 65536
    if id >= f.glyphs then return None
    return Some id
  }
  Some 0
}

fn advance bytes str, f Face, id int -> int = {
  assert id >= 0 && id < f.glyphs
  let metric = if id < f.nh then id else f.nh - 1
  be bytes (f.metrics.off + 4 * metric) 2
}

type Vertex = rec p outline.Point, on bool, last bool
type Vertices = rec points buffer 512 Vertex

fn coord data str, pos ref int, flag byte, short byte, same byte -> int = {
  if flag & short == 0 && flag & same != 0 then return 0
  let n = if flag & short != 0 then 1 else 2
  let v = be data (copy pos) n
  if v < 0 then {
    pos = -1
    return 0
  }
  pos = copy pos + n
  if n == 2 then signed v 2 else if flag & same != 0 then v else -v
}

fn readpoints data str, contours int, points view Vertex -> bool = {
  if contours == 0 then return true
  if contours > points.len || 12 + contours * 2 > data.len then return false
  let count = be data (8 + 2 * contours) 2 + 1
  if count != points.len then return false
  var pos = 12 + 2 * contours + be data (10 + 2 * contours) 2
  if pos > data.len then return false
  var flags = buffer byte
  while flags.len < count {
    if pos >= data.len then return false
    let flag = data[pos]
    pos = pos + 1
    var n = 1
    if flag & 8 != 0 then {
      if pos >= data.len then return false
      n = 1 + int data[pos]
      pos = pos + 1
    }
    if n > count - flags.len then return false
    for _ in 0..n { push flags flag }
  }
  var x = 0
  for i in 0..count {
    let flag = flags[i]
    x = x + coord data pos flag 2 16
    if pos < 0 || x < -32768 || x > 32767 then return false
    points[i] = Vertex { p = outline.Point { x = f32 x }, on = flag & 1 != 0 }
  }
  var y = 0
  for i in 0..count {
    y = y + coord data pos flags[i] 4 32
    if pos < 0 || y < -32768 || y > 32767 then return false
    points[i].p.y = f32 y
  }
  var prev = -1
  for i in 0..contours {
    let end = be data (10 + 2 * i) 2
    if end <= prev || end >= count then return false
    points[end].last = true
    prev = end
  }
  prev == count - 1
}

fn simple data str, contours int, vertices ref Vertices -> bool = {
  if contours == 0 then return true
  let base = vertices.points.len
  let count = be data (8 + contours * 2) 2 + 1
  if count <= 0 || count > 512 - base then return false
  for _ in 0..count { push vertices.points Vertex { } }
  readpoints data contours vertices.points[base..base + count]
}

type Component = rec
  id int,
  pos int,
  base int,
  flags u32,
  shift int,
  delta outline.Point,
  a int,
  b int,
  xx f32,
  xy f32,
  yx f32,
  yy f32

-- Decode one child transform and its XY offset or pair of point indices.
fn component data str, pos ref int -> opt Component = {
  var p = copy pos
  if p > data.len - 4 then return None
  var c = Component { id = be data (p + 2) 2, flags = u32 (be data p 2), xx = 1, yy = 1 }
  p = p + 4
  let flags = c.flags
  let n = if flags & 1 != 0 then 2 else 1
  if p > data.len - 2 * n || flags & 0x1800 == 0x1800 then return None
  c.a = be data p n
  c.b = be data (p + n) n
  if flags & 2 != 0 then {
    c.a = signed c.a n
    c.b = signed c.b n
  }
  p = p + 2 * n
  let mode = flags & 0xC8
  if mode != 0 then {
    let count = match mode {
      8 => 1
      64 => 2
      128 => 4
      _ => 0
    }
    if count == 0 || p > data.len - count * 2 then return None
    c.xx = f32 (signed (be data p 2) 2) / 16384.0
    c.yy = if count == 1 then c.xx else f32 (signed (be data (p + 2 * count - 2) 2) 2) / 16384.0
    if count == 4 then {
      c.xy = f32 (signed (be data (p + 2) 2) 2) / 16384.0
      c.yx = f32 (signed (be data (p + 4) 2) 2) / 16384.0
    }
    p = p + count * 2
  }
  pos = p
  Some c
}

fn transform c Component, p outline.Point -> outline.Point = outline.Point { c.xx * p.x + c.yx * p.y, c.xy * p.x + c.yy * p.y }

fn attach vertices ref Vertices, parent int, c Component -> bool = {
  var offset = outline.Point { f32 c.a, f32 c.b }
  if c.flags & 2 == 0 then {
    if parent + c.a >= c.base || c.base + c.b >= vertices.points.len then return false
    let a = vertices.points[parent + c.a].p
    let b = transform c vertices.points[c.base + c.b].p
    offset = outline.Point { a.x - b.x, a.y - b.y }
  } else {
    offset = outline.Point { offset.x + c.delta.x, offset.y + c.delta.y }
    if c.flags & 0x800 != 0 then offset = transform c offset
  }
  for j in c.base..vertices.points.len {
    let p = transform c vertices.points[j].p
    vertices.points[j].p = outline.Point { p.x + offset.x, p.y + offset.y }
  }
  true
}

-- open validated the loca intervals against the glyf table.
fn glyphdata bytes str, f Face, id int -> str = {
  assert id >= 0 && id < f.glyphs
  let width = if f.long then 4 else 2
  let scale = if f.long then 1 else 2
  let p = f.loca.off + id * width
  let lo = f.glyf.off + be bytes p width * scale
  let hi = f.glyf.off + be bytes (p + width) width * scale
  bytes[lo..hi]
}

-- Default-instance control bounds in font units, including composite ink.
fn bounds bytes str, f Face, id int -> int, int, int, int = {
  let d = glyphdata bytes f id
  if d.len == 0 then return 0, 0, 0, 0
  assert d.len >= 10
  signed (be d 2 2) 2, signed (be d 4 2) 2, signed (be d 6 2) 2, signed (be d 8 2) 2
}

-- A composite tuple shifts component origins. Missing component
-- deltas are zero, so each origin is a one-point contour.
fn flatten bytes str, f Face, id int, coord int, out ref Vertices -> bool = {
  if coord < -variation.ONE || coord > variation.ONE then return false
  let variations = bytes[f.variations.off..f.variations.off + f.variations.len]
  var shifts = buffer 128 Vertex
  var stack = arr 16 Component
  var depth = 1
  var visits = 1
  stack[0] = Component { id = id }
  while depth > 0 {
    let top = ref stack[depth - 1]
    if top.id < 0 || top.id >= f.glyphs then return false
    let data = glyphdata bytes f top.id
    if data.len != 0 then {
      if data.len < 10 then return false
      let contours = signed (be data 0 2) 2
      if contours >= 0 then {
        if !simple data contours out then return false
        if coord != 0 && !gvar.apply variations top.id coord out.points[top.base..out.points.len] then return false
      } else {
        if contours != -1 then return false
        if top.pos == 0 then {
          top.pos = 10
          if coord != 0 then {
            top.shift = shifts.len
            var scan = 10
            loop {
              if let c = component data scan then {
                if shifts.len == 128 then return false
                push shifts Vertex { last = true }
                if c.flags & 32 == 0 then break
              } else return false
            }
            if !gvar.apply variations top.id coord shifts[top.shift..shifts.len] then return false
          }
        }
        if top.pos > 0 then {
          var pos = top.pos
          if let child = component data pos then {
            if depth == 16 || visits == 128 then return false
            for i in 0..depth { if stack[i].id == child.id then return false }
            top.pos = if child.flags & 32 != 0 then pos else -1
            if top.pos == -1 && child.flags & 256 != 0 then {
              let n = be data pos 2
              if n < 0 || pos + 2 + n > data.len then return false
            }
            stack[depth] = child
            if coord != 0 then {
              stack[depth].delta = shifts[top.shift].p
              top.shift = top.shift + 1
            }
            stack[depth].base = out.points.len
            visits = visits + 1
            depth = depth + 1
            continue
          } else return false
        }
      }
    }
    depth = depth - 1
    if depth > 0 && !attach out stack[depth - 1].base stack[depth] then return false
  }
  true
}

fn contour points slice Vertex, path ref outline.Path -> bool = {
  let n = points.len
  let first = points[0]
  let last = points[n - 1]
  var start = first.p
  var i = 1
  var end = n
  if !first.on then {
    i = 0
    if last.on then {
      start = last.p
      end = end - 1
    } else start = outline.midpoint last.p first.p
  }
  if !outline.move path start then return false
  while i < end {
    let v = points[i]
    i = i + 1
    if v.on then {
      if !outline.line path v.p then return false
    } else {
      var target = start
      if i < end then {
        let next = points[i]
        if next.on then {
          target = next.p
          i = i + 1
        } else target = outline.midpoint v.p next.p
      }
      if !outline.quad path v.p target then return false
    }
  }
  outline.close path
}

-- Expand all components before emitting any contours. The caller receives
-- either a complete path or None, including when expansion exceeds a limit.
fn path bytes str, f Face, id int, coord int -> opt outline.Path = {
  var vertices = Vertices { }
  if !flatten bytes f id coord vertices then return None
  var path = outline.Path { }
  var begin = 0
  for i in 0..vertices.points.len {
    vertices.points[i].p.y = -vertices.points[i].p.y
    if vertices.points[i].last then {
      if !contour vertices.points[begin..i + 1] path then return None
      begin = i + 1
    }
  }
  Some path
}
