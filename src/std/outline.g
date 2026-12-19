-- Closed paths in local coordinates, with y increasing down the page.
type Point = rec x f32, y f32

type Curve = rec a Point, b Point, c Point

-- A glyph or icon has at most this many segments, including closing edges.
const CURVES int = 256

type Path = rec
  curves buffer 256 Curve,
  start Point,
  pen Point,
  open bool

fn move path ref Path, p Point -> bool = {
  if path.open then return false
  path.start = p
  path.pen = p
  path.open = true
  true
}

fn quad path ref Path, b Point, c Point -> bool = {
  if !path.open || path.curves.len >= CURVES then return false
  push path.curves Curve { path.pen, b, c }
  path.pen = c
  true
}

fn midpoint a Point, b Point -> Point = Point { (a.x + b.x) * 0.5, (a.y + b.y) * 0.5 }
fn line path ref Path, c Point -> bool = quad path (midpoint path.pen c) c

fn close path ref Path -> bool = {
  if !path.open then return false
  if path.pen.x != path.start.x || path.pen.y != path.start.y then {
    if !line path path.start then return false
  }
  path.open = false
  true
}

type Bounds = rec
  x f32,
  y f32,
  w f32,
  h f32

type Prepared = rec bounds Bounds, first int, end int

-- The texture holds one little-endian word per linear RGBA8 texel. At
-- first are eight horizontal band headers then eight vertical headers.
-- A header packs its relative list offset and nine-bit count. Each list
-- entry addresses three consecutive control points relative to first.
-- A horizontal entry with bit 31 set is an ordering event, not an index.
-- Its low 16 bits are x; bits 16..28 are y within the band (13 bits).
-- At most 255 such points can share a band with all 256 curves.
const EVENTS int = 255

const WIDTH int = 256

-- Sixteen headers, three points and at most sixteen list entries per
-- curve, and one horizontal list entry per interior crossing point.
const MAX_WORDS int = 16 + 19 * CURVES + EVENTS

const MAX_ROWS int = (MAX_WORDS + WIDTH - 1) / WIDTH
const MAX_ROWS_BYTES int = MAX_ROWS * WIDTH * 4

-- One directory word per shape and a final exclusive end. Only the
-- collection as a whole rounds up to a texture row.
const MAX_SHAPES int = 256

const COLLECTION_ROWS int = (MAX_SHAPES + 1 + MAX_SHAPES * MAX_WORDS + WIDTH - 1) / WIDTH

fn low a f32, b f32 -> f32 = if a < b then a else b
fn high a f32, b f32 -> f32 = if a > b then a else b
fn lerp a Point, b Point, t f32 -> Point = Point { a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t }

fn split c Curve, t f32 -> Curve, Curve = {
  let a = lerp c.a c.b t
  let b = lerp c.b c.c t
  let m = lerp a b t
  Curve { c.a, a, m }, Curve { m, b, c.c }
}

fn extremum a f32, b f32, c f32 -> f32 = {
  if b < low a c || b > high a c then (a - b) / (a - b + c - b) else 0
}

-- Split at horizontal and vertical extrema. A monotone segment intersects
-- a ray exactly once when its endpoints straddle it, even at a shared vertex.
fn monotone path ref Path, out ref buffer 256 Curve -> bool = {
  for c in path.curves {
    var parts = buffer 2 Curve
    let tx = extremum c.a.x c.b.x c.c.x
    if tx > 0 && tx < 1 then {
      let a, b = split c tx
      push parts a
      push parts b
    } else push parts c
    for part in parts {
      let ty = extremum part.a.y part.b.y part.c.y
      if ty > 0 && ty < 1 then {
        if out.len > CURVES - 2 then return false
        let a, b = split part ty
        push out a
        push out b
      } else {
        if out.len == CURVES then return false
        push out part
      }
    }
  }
  true
}

fn pointword p Point, b Bounds -> u32 = {
  let x = u32 ((p.x - b.x) / b.w * 65535.0 + 0.5)
  let y = u32 ((p.y - b.y) / b.h * 65535.0 + 0.5)
  x | y << 16
}

-- Padding on each side as a fraction of the longer ink dimension.
const PAD f32 = 0.125

-- Choose a padded quad so fragments just outside the ink receive coverage.
-- Reject an unfinished contour and an inkless path before touching the output.
-- Include both adjacent bands at a quantized boundary.
fn prepare path ref Path, words view byte, first int -> opt Prepared = {
  var segments = buffer 256 Curve
  if !monotone path segments then return None
  let n = segments.len
  if path.open || n == 0 || first < 0 || first > words.len / 4 then return None
  var xmin = segments[0].a.x
  var xmax = xmin
  var ymin = segments[0].a.y
  var ymax = ymin
  for c in segments {
    xmin = low xmin (low c.a.x (low c.b.x c.c.x))
    xmax = high xmax (high c.a.x (high c.b.x c.c.x))
    ymin = low ymin (low c.a.y (low c.b.y c.c.y))
    ymax = high ymax (high c.a.y (high c.b.y c.c.y))
  }
  let w = xmax - xmin
  let h = ymax - ymin
  if !(w > 0 && h > 0 && w < 1000000000000.0 && h < 1000000000000.0) then return None
  let pad = high w h * PAD
  let b = Bounds { xmin - pad, ymin - pad, w + 2 * pad, h + 2 * pad }
  var marks = buffer 255 u32
  if !crossings.find segments b (ref marks) then return None
  var end = 16 + 3 * n
  let capacity = words.len / 4 - first
  if end > capacity then return None
  for i in 0..n {
    let c = segments[i]
    let off = (first + 16 + 3 * i) * 4
    store words off (pointword c.a b)
    store words (off + 4) (pointword c.b b)
    store words (off + 8) (pointword c.c b)
  }
  for band in 0..16 {
    let list = end
    let vertical = band >= 8
    let axis = if vertical then b.x else b.y
    let size = if vertical then b.w else b.h
    let lo = axis + size * (f32 (band % 8) / 8.0 - 1.0 / 65535.0)
    let hi = axis + size * (f32 (band % 8 + 1) / 8.0 + 1.0 / 65535.0)
    for i in 0..n {
      let c = segments[i]
      let a = if vertical then c.a.x else c.a.y
      let k = if vertical then c.b.x else c.b.y
      let z = if vertical then c.c.x else c.c.y
      if high a (high k z) >= lo && low a (low k z) <= hi then {
        if end >= capacity then return None
        store words ((first + end) * 4) (u32 (16 + 3 * i))
        end = end + 1
      }
    }
    if !vertical then {
      for mark in marks {
        if int (mark >> 29) != band then continue
        if end >= capacity then return None
        store words ((first + end) * 4) (0x80000000 | mark & 0x1FFFFFFF)
        end = end + 1
      }
    }
    store words ((first + band) * 4) (u32 list << 9 | u32 (end - list))
  }
  Some Prepared { b, first, first + end }
}

-- A singleton starts with a band header (at least 19 << 9), with
-- its first word implicitly at zero. Two or more drawings start with
-- absolute offsets. The first offset is also the directory length.
fn firstword data str -> int = {
  let prefix = load u32 data 0
  if prefix >> 9 >= 19 then 0 else int prefix
}

fn validcollection data str -> bool = {
  if data.len < WIDTH * 4 || data.len > COLLECTION_ROWS * WIDTH * 4 || data.len % (WIDTH * 4) != 0 then return false
  let words = data.len / 4
  let directory = firstword data
  if directory == 0 then return valid data
  if directory < 3 || directory > MAX_SHAPES + 1 || directory > words then return false
  var first = directory
  for i in 1..directory {
    let end = int (load u32 data (i * 4))
    if end <= first || end > words || !bands data[first * 4..end * 4] false then return false
    first = end
  }
  if words - first >= WIDTH then return false
  for i in first..words { if load u32 data (i * 4) != 0 then return false }
  true
}

-- An individual drawing occupies whole rows. Within an explicit
-- directory each slice contains exactly the words prepare wrote.
fn valid data str -> bool = data.len % (WIDTH * 4) == 0 && bands data true

fn bands data str, padded bool -> bool = {
  if data.len < 19 * 4 || data.len > MAX_ROWS_BYTES then return false
  let words = data.len / 4
  let curvesend = int (load u32 data 0 >> 9)
  if curvesend < 19 || curvesend > 16 + 3 * CURVES || (curvesend - 16) % 3 != 0 then return false
  var next = curvesend
  var marks = 0
  for band in 0..16 {
    let header = load u32 data (band * 4)
    let n = int (header & 511)
    if int (header >> 9) != next || next + n > words then return false
    var curves = 0
    for i in 0..n {
      let index = int (load u32 data ((next + i) * 4))
      if index >= 0x80000000 then {
        if band >= 8 || u32 index & 0x60000000 != 0 then return false
        marks = marks + 1
        if marks > EVENTS then return false
      } else {
        if index < 16 || index > curvesend - 3 || (index - 16) % 3 != 0 then return false
        curves = curves + 1
      }
    }
    if curves > (curvesend - 16) / 3 then return false
    next = next + n
  }
  if padded then (next + WIDTH - 1) / WIDTH * WIDTH == words else next == words
}
