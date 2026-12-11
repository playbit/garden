-- OpenType gvar packed point numbers and deltas. The four trailing
-- phantom points share the numbering. HVAR supplies horizontal advances.
fn points d str, pos ref int, count int -> opt buffer 516 int = {
  var p = copy pos
  if p >= d.len then return None
  var n = int d[p]
  p = p + 1
  var ids = buffer 516 int
  if n == 0 then {
    for i in 0..count { push ids i }
  } else {
    if n >= 128 then {
      if p >= d.len then return None
      n = (n - 128) * 256 + int d[p]
      p = p + 1
    }
    if n > count then return None
    var id = 0
    while ids.len < n {
      if p >= d.len then return None
      let flag = int d[p]
      p = p + 1
      let size = if flag >= 128 then 2 else 1
      let len = flag % 128 + 1
      if ids.len + len > n || p + size * len > d.len then return None
      for _ in 0..len {
        id = id + (if size == 2 then opentype.word d p else int d[p])
        if id >= count || ids.len > 0 && id == ids[ids.len - 1] then return None
        push ids id
        p = p + size
      }
    }
  }
  pos = p
  Some ids
}

fn unpack d str, pos ref int, ids slice int, values view f32 -> bool = {
  var p = copy pos
  var i = 0
  while i < ids.len {
    if p >= d.len then return false
    let flag = int d[p]
    p = p + 1
    let len = flag % 64 + 1
    if i + len > ids.len || flag >= 192 then return false
    if flag < 128 then {
      let size = if flag >= 64 then 2 else 1
      if p + len * size > d.len then return false
      for j in i..i + len {
        values[ids[j]] = f32 (if size == 2 then variation.sword d p else truetype.signed (int d[p]) 1)
        p = p + size
      }
    }
    i = i + len
  }
  pos = p
  true
}

fn between x f32, a f32, b f32, da f32, db f32 -> f32 = {
  if a == b then return if da == db then da else 0
  if x <= outline.low a b then return if a < b then da else db
  if x >= outline.high a b then return if a < b then db else da
  da + (db - da) * (x - a) / (b - a)
}

-- Interpolate unmentioned points in original outline coordinates,
-- independently in x and y, wrapping around each closed contour.
fn infer vs slice truetype.Vertex, set slice bool, xs view f32, ys view f32 = {
  var begin = 0
  for last in 0..vs.len {
    if !vs[last].last then continue
    var first = begin
    while first <= last && !set[first] { first = first + 1 }
    if first <= last then {
      var a = first
      loop {
        var b = a
        loop {
          b = if b == last then begin else b + 1
          if set[b] then break
        }
        var j = a
        loop {
          j = if j == last then begin else j + 1
          if j == b then break
          xs[j] = between vs[j].p.x vs[a].p.x vs[b].p.x xs[a] xs[b]
          ys[j] = between vs[j].p.y vs[a].p.y vs[b].p.y ys[a] ys[b]
        }
        a = b
        if a == first then break
      }
    }
    begin = last + 1
  }
}

-- Decode the active tuple into separate x/y displacements. Interpolation
-- reads the unmodified points before any displacement is applied.
fn displace data str, ids slice int, start int, scalar f32, vs view truetype.Vertex -> bool = {
  var q = start
  var xs = arr 516 f32
  var ys = arr 516 f32
  if !unpack data q ids xs || !unpack data q ids ys || q != data.len then return false
  if ids.len < vs.len + 4 then {
    var set = arr 516 bool
    for j in ids { set[j] = true }
    infer vs set xs ys
  }
  for j in 0..vs.len {
    vs[j].p.x = vs[j].p.x + scalar * xs[j]
    vs[j].p.y = vs[j].p.y + scalar * ys[j]
  }
  true
}

-- Inter and Noto CJK have one weight axis with at most one shared peak
-- at each endpoint. At a nondefault coordinate at most one tuple contributes.
fn apply d str, id int, coord int, vs view truetype.Vertex -> bool = {
  if d.len < 20 || opentype.longword d 0 != 65536 || opentype.word d 4 != 1 || opentype.word d 14 > 1 then return false
  let glyphs = opentype.word d 12
  let wide = opentype.word d 14 != 0
  let width = if wide then 4 else 2
  if id < 0 || id >= glyphs || 20 + width * (glyphs + 1) > d.len then return false
  let peaks = opentype.longword d 8
  let count = opentype.word d 6
  if count < 1 || count > 2 || peaks + 2 * count > d.len then return false
  let first = variation.sword d peaks
  if first != variation.ONE && first != -variation.ONE || count == 2 && variation.sword d (peaks + 2) != -first then return false
  let base = opentype.longword d 16
  let factor = if wide then 1 else 2
  let index = 20 + id * width
  let lo = base + factor * truetype.be d index width
  let hi = base + factor * truetype.be d (index + width) width
  if hi < lo || hi > d.len then return false
  if lo == hi then return true
  let block = d[lo..hi]
  if block.len < 4 then return false
  let tuples = opentype.word block 0
  var p = opentype.word block 2
  let n = tuples % 4096
  if tuples / 4096 != 8 || n > count || p < 4 + 4 * n || p >= block.len then return false
  if let shared = points block p (vs.len + 4) then {
    var active = 0
    var length = 0
    var privateids = false
    var previous = -1
    for i in 0..n {
      let h = 4 + 4 * i
      let size = opentype.word block h
      let flags = opentype.word block (h + 2)
      let idx = flags % 4096
      if flags / 4096 != 0 && flags / 4096 != 2 || idx >= count || idx == previous || p + size > block.len then return false
      previous = idx
      let peak = if idx == 0 then first else -first
      if peak * coord > 0 then {
        active = p
        length = size
        privateids = flags >= 8192
      }
      p = p + size
    }
    if active == 0 then return true
    let data = block[active..active + length]
    let scalar = f32 (if coord < 0 then -coord else coord) / f32 variation.ONE
    if !privateids then return displace data shared 0 scalar vs
    var q = 0
    if let ids = points data q (vs.len + 4) then return displace data ids q scalar vs
  }
  false
}
