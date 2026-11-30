-- Closed contours split at axis extrema so clipping a quadratic to a
-- half-plane has at most one crossing. Closing the cut preserves winding.
type Edge = rec curve outline.Curve, last bool

fn add edges ref buffer Edge, c outline.Curve = {
  let tx = outline.extremum c.a.x c.b.x c.c.x
  var parts = buffer 2 outline.Curve
  if tx > 0 && tx < 1 then {
    let a, b = outline.split c tx
    push parts a
    push parts b
  } else push parts c
  for part in parts {
    let ty = outline.extremum part.a.y part.b.y part.c.y
    if ty > 0 && ty < 1 then {
      let a, b = outline.split part ty
      push edges Edge { curve = a }
      push edges Edge { curve = b }
    } else push edges Edge { curve = part }
  }
}

fn same a outline.Point, b outline.Point -> bool = a.x == b.x && a.y == b.y
fn line a outline.Point, b outline.Point -> outline.Curve = outline.Curve { a, outline.midpoint a b, b }

fn contour vertices slice truetype.Vertex, m Matrix, edges ref buffer Edge = {
  let n = vertices.len
  let begin = edges.len
  var start = point m vertices[0].p
  var i = 1
  var limit = n
  if !vertices[0].on then {
    i = 0
    let last = point m vertices[n - 1].p
    if vertices[n - 1].on then {
      start = last
      limit = n - 1
    } else start = outline.midpoint start last
  }
  var pen = start
  while i < limit {
    let p = point m vertices[i].p
    let on = vertices[i].on
    i = i + 1
    if on then {
      if !same pen p then add edges (line pen p)
      pen = p
    } else {
      var target = start
      if i < limit then {
        let next = point m vertices[i].p
        if vertices[i].on then {
          target = next
          i = i + 1
        } else target = outline.midpoint p next
      }
      add edges outline.Curve { pen, p, target }
      pen = target
    }
  }
  if !same pen start then add edges (line pen start)
  if edges.len > begin then edges[edges.len - 1].last = true
}

fn axis p outline.Point, vertical bool -> f32 = if vertical then p.y else p.x

fn half edges slice Edge, vertical bool, cut f32, lower bool, out ref buffer Edge = {
  var begin = out.len
  for edge in edges {
    var c = edge.curve
    let a = axis c.a vertical
    let b = axis c.c vertical
    let inside = a < cut == lower
    let ends = b < cut == lower
    if inside || ends then {
      if inside != ends then {
        var lo = f32 0
        var hi = f32 1
        for _ in 0..25 {
          let t = (lo + hi) * 0.5
          let left, _ = outline.split c t
          if axis left.c vertical < cut == (a < cut) then lo = t else hi = t
        }
        let left, right = outline.split c ((lo + hi) * 0.5)
        c = if inside then left else right
      }
      if out.len > begin && !same out[out.len - 1].curve.c c.a then {
        let join = line out[out.len - 1].curve.c c.a
        push out Edge { curve = join }
      }
      push out Edge { curve = c }
    }
    if edge.last && out.len > begin then {
      let tail = out[out.len - 1].curve.c
      let head = out[begin].curve.a
      if !same tail head then push out Edge { curve = line tail head }
      out[out.len - 1].last = true
      begin = out.len
    }
  }
}

fn extent edges slice Edge -> Box = {
  let p = edges[0].curve.a
  var b = Box { p.x, p.y, p.x, p.y }
  for e in edges {
    b.left = outline.low b.left (outline.low e.curve.a.x e.curve.c.x)
    b.right = outline.high b.right (outline.high e.curve.a.x e.curve.c.x)
    b.bottom = outline.low b.bottom (outline.low e.curve.a.y e.curve.c.y)
    b.top = outline.high b.top (outline.high e.curve.a.y e.curve.c.y)
  }
  b
}

type Work = rec first int, count int, depth int

fn pieces input slice Edge, blocks ref buffer outline.Prepared -> bool = {
  var pool = buffer Edge
  for e in input { push pool e }
  var jobs = arr 26 Work
  jobs[0] = Work { 0, input.len, 0 }
  var pending = 1
  while pending > 0 {
    pending = pending - 1
    let job = jobs[pending]
    if job.count == 0 then continue
    if blocks.len >= 2048 || visits >= 32768 then return false
    visits = visits + 1
    var edges = buffer Edge
    for i in job.first..job.first + job.count { push edges pool[i] }
    let b = extent edges[0..edges.len]
    if b.left >= b.right || b.bottom >= b.top then continue
    if edges.len <= outline.CURVES then {
      var path = outline.Path { }
      for e in edges { push path.curves e.curve }
      if let prepared = outline.prepare path words end then {
        push blocks prepared
        end = prepared.end
        continue
      }
    }
    if job.depth >= 24 || end >= ATLAS_BYTES / 4 - 16 || pool.len > 131072 then return false
    let vertical = b.top - b.bottom > b.right - b.left
    let cut = if vertical then (b.top + b.bottom) * 0.5 else (b.left + b.right) * 0.5
    var first = job.first
    for i in 0..2 {
      var child = buffer Edge
      half edges[0..edges.len] vertical cut (i == 1) child
      jobs[pending] = Work { first, child.len, job.depth + 1 }
      pending = pending + 1
      for e in child {
        if first < pool.len then pool[first] = e else push pool e
        first = first + 1
      }
    }
  }
  true
}

type Mask = rec first int, box Box

-- TrueType contours start at their first horizontal phantom point.
fn placement bytes str, f ref Face, glyph int, data str, transform Matrix -> Matrix = {
  let n = f.tt.nh
  let off = if glyph < n then 4 * glyph + 2 else 4 * n + 2 * (glyph - n)
  let dx = f32 (short bytes (f.tt.metrics.off + off) - short data 2)
  var m = transform
  m.x = m.x + m.a * dx
  m.y = m.y + m.b * dx
  m
}

-- A glyf header encloses every contour in the glyph, including components.
fn envelope bytes str, f ref Face, glyph int, transform Matrix -> opt Box = {
  if glyph >= f.tt.glyphs then return None
  let d = truetype.glyphdata bytes f.tt glyph
  if d.len == 0 then return Some Box { }
  if d.len < 10 then return None
  let b = box d 2
  let m = placement bytes f glyph d transform
  let p = point m outline.Point { b.left, b.bottom }
  var out = Box { p.x, p.y, p.x, p.y }
  for i in 1..4 {
    let q = point m outline.Point { (if i % 2 == 1 then b.right else b.left), (if i >= 2 then b.top else b.bottom) }
    out.left = outline.low out.left q.x
    out.right = outline.high out.right q.x
    out.bottom = outline.low out.bottom q.y
    out.top = outline.high out.top q.y
  }
  Some out
}

fn mask bytes str, face ref Face, glyph int, transform Matrix -> opt Mask = {
  if glyph >= face.tt.glyphs then return None
  let data = truetype.glyphdata bytes face.tt glyph
  let m = if data.len >= 10 then placement bytes face glyph data transform else transform
  var edges = buffer Edge
  let contours = if data.len >= 10 then short data 0 else 0
  if contours > 0 then {
    let count = u data (8 + contours * 2) 2 + 1
    if count <= 0 || count > 16384 then return None
    var vs = buffer truetype.Vertex
    for _ in 0..count { push vs truetype.Vertex { } }
    if !truetype.readpoints data contours vs[0..count] then return None
    var begin = 0
    for i in 0..count {
      if vs[i].last then {
        contour vs[begin..i + 1] m edges
        begin = i + 1
      }
    }
  } else if contours == -1 then {
    var vs = truetype.Vertices { }
    if !truetype.flatten bytes face.tt glyph 0 vs then return None
    var begin = 0
    for i in 0..vs.points.len {
      if vs.points[i].last then {
        contour vs.points[begin..i + 1] m edges
        begin = i + 1
      }
    }
  } else if contours != 0 || data.len > 0 && data.len < 10 then return None
  var blocks = buffer outline.Prepared
  if !pieces edges[0..edges.len] blocks then return None
  var pos = 0
  if let dst = alloc (1 + 5 * blocks.len) then pos = dst else return None
  word pos blocks.len
  for i in 0..blocks.len {
    let p = blocks[i]
    let k = pos + 1 + 5 * i
    word k p.first
    number (k + 1) p.bounds.x
    number (k + 2) p.bounds.y
    number (k + 3) p.bounds.w
    number (k + 4) p.bounds.h
  }
  Some Mask { pos, (if edges.len == 0 then Box { } else extent edges[0..edges.len]) }
}
