-- Pixel slices change order at an interior intersection as well as at a
-- vertex. Find those points once, on the same 16-bit grid the shader reads.
type P = rec x float, y float

type Edge = rec a P, b P, c P

fn unpack w u32 -> P = P { float (w & 65535), float (w >> 16) }
fn sub a P, b P -> P = P { a.x - b.x, a.y - b.y }
fn cross a P, b P -> float = a.x * b.y - a.y * b.x
fn lo a float, b float -> float = if a < b then a else b
fn hi a float, b float -> float = if a > b then a else b

-- Q(t) = a + t*linear + t*t*quadratic.
fn linear e Edge -> P = P { 2 * (e.b.x - e.a.x), 2 * (e.b.y - e.a.y) }

fn quadratic e Edge -> P = P { e.a.x - 2 * e.b.x + e.c.x, e.a.y - 2 * e.b.y + e.c.y }

fn value p ref arr 5 float, degree int, t float -> float = {
  var v = p[degree]
  var i = degree
  while i > 0 {
    i = i - 1
    v = v * t + p[i]
  }
  v
}

-- Isolate each crossing root in (0,1). Roots of the derivative partition
-- a polynomial into monotone intervals. Start at its linear derivative and
-- work back up to the original degree, bisecting each sign-changing interval.
-- Even-multiplicity contact preserves order and needs no cut.
fn roots p arr 5 float -> buffer 4 float = {
  var points = buffer 4 float
  var top = 4
  while top > 0 && p[top] == 0 { top = top - 1 }
  for degree in 1..top + 1 {
    var q = p
    var order = top
    while order > degree {
      for i in 0..order { q[i] = q[i + 1] * float (i + 1) }
      order = order - 1
    }
    var next = buffer 4 float
    var a = 0.0
    var va = value q degree a
    for i in 0..points.len + 1 {
      let b = if i == points.len then 1.0 else points[i]
      let vb = value q degree b
      if va != 0 && vb != 0 && va < 0 != (vb < 0) then {
        var left = a
        var right = b
        for step in 0..36 {
          let mid = (left + right) * 0.5
          if value q degree mid < 0 == (va < 0) then left = mid else right = mid
        }
        push next ((left + right) * 0.5)
      }
      if vb == 0 && b < 1 then push next b
      a = b
      va = vb
    }
    points = next
  }
  points
}

-- For Q(u)=q+e*u+f*u² and V=P(t)-q, cross(V,f)=cross(e,f)*u
-- and cross(e,V)=cross(e,f)*u². Eliminating u yields a quartic in t.
-- A straight Q instead uses its line equation directly. Monotone endpoint
-- bounds exclude disjoint arcs and intersections on the extension of a line.
fn pair p Edge, q Edge, marks ref buffer 255 u32 -> bool = {
  if hi (lo p.a.y p.c.y) (lo q.a.y q.c.y) >= lo (hi p.a.y p.c.y) (hi q.a.y q.c.y) then return true
  if hi (lo p.a.x p.c.x) (lo q.a.x q.c.x) > lo (hi p.a.x p.c.x) (hi q.a.x q.c.x) then return true
  let v = sub p.a q.a
  let b = linear p
  let c = quadratic p
  let e = linear q
  let f = quadratic q
  let g = cross e f
  var poly = arr 5 float
  if g == 0 then {
    let dir = sub q.c q.a
    poly[0] = cross v dir
    poly[1] = cross b dir
    poly[2] = cross c dir
  } else {
    let x = cross v f
    let y = cross b f
    let z = cross c f
    poly[0] = x * x - g * cross e v
    poly[1] = 2 * x * y - g * cross e b
    poly[2] = y * y + 2 * x * z - g * cross e c
    poly[3] = 2 * y * z
    poly[4] = z * z
  }
  for t in roots poly {
    let pt = P { p.a.x + t * (b.x + t * c.x), p.a.y + t * (b.y + t * c.y) }
    if pt.y <= lo q.a.y q.c.y || pt.y >= hi q.a.y q.c.y then continue
    if g != 0 then {
      let u = cross (sub pt q.a) f / g
      if u <= 0 || u >= 1 then continue
    }
    let word = u32 (trunc (pt.x + 0.5)) | u32 (trunc (pt.y + 0.5)) << 16
    var found = false
    for mark in marks {
      if mark == word then {
        found = true
        break
      }
    }
    if !found then {
      if marks.len == 255 then return false
      push marks word
    }
  }
  true
}

fn find segments ref buffer 256 Curve, bounds Bounds, marks ref buffer 255 u32 -> bool = {
  var edges = buffer 256 Edge
  for c in segments {
    let e = Edge { unpack (pointword c.a bounds), unpack (pointword c.b bounds), unpack (pointword c.c bounds) }
    for other in edges { if !pair e other marks then return false }
    push edges e
  }
  true
}
