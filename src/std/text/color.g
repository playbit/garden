-- Static TrueType COLRv1 and CPAL (OpenType 1.9). All offsets in Face are
-- relative to the start of their own table. No face holds a borrow of the file.
type Box = rec
  left f32,
  bottom f32,
  right f32,
  top f32

type Face = rec
  tt truetype.Face,
  colr truetype.Span,
  palette truetype.Span,
  colors int,
  entries int,
  bases int,
  layers int,
  clips int

fn u data str, pos int, n int -> int = truetype.be data pos n
fn short data str, pos int -> int = truetype.signed (u data pos 2) 2
fn box data str, pos int -> Box = Box { f32 (short data pos), f32 (short data (pos + 2)), f32 (short data (pos + 4)), f32 (short data (pos + 6)) }

fn open bytes str -> opt Face = {
  var tt = truetype.Face { }
  if let result = truetype.outlines bytes then tt = result else return None
  var c = truetype.Span { }
  if let result = truetype.table bytes 0x434F4C52 then c = result else return None
  var p = truetype.Span { }
  if let result = truetype.table bytes 0x4350414C then p = result else return None
  let d = bytes[c.off..c.off + c.len]
  let pal = bytes[p.off..p.off + p.len]
  if d.len < 34 || u d 0 2 != 1 || pal.len < 14 || u pal 0 2 > 1 || u pal 4 2 == 0 then return None
  let colors = u pal 8 4
  let start = u pal 12 2
  let entries = u pal 2 2
  if entries == 0 || start + entries > u pal 6 2 || colors + (start + entries) * 4 > pal.len then return None
  let bases = u d 14 4
  let layers = u d 18 4
  let clips = u d 22 4
  if bases == 0 || bases > d.len - 4 then return None
  let n = u d bases 4
  if n < 1 || n > tt.glyphs || bases + 4 + n * 6 > d.len then return None
  if layers != 0 && (layers > d.len - 4 || layers + 4 + u d layers 4 * 4 > d.len) then return None
  if clips != 0 && (clips > d.len - 5 || d[clips] != 1 || clips + 5 + u d (clips + 1) 4 * 7 > d.len) then return None
  var previous = -1
  for i in 0..n {
    let pos = bases + 4 + 6 * i
    let id = u d pos 2
    let off = u d (pos + 2) 4
    if id <= previous || id >= tt.glyphs || off == 0 || bases + off >= d.len then return None
    previous = id
  }
  if clips != 0 then {
    previous = -1
    for i in 0..u d (clips + 1) 4 {
      let pos = clips + 5 + 7 * i
      let first = u d pos 2
      let last = u d (pos + 2) 2
      let off = clips + u d (pos + 4) 3
      if first <= previous || last < first || last >= tt.glyphs || off > d.len - 9 || d[off] != 1 then return None
      previous = last
    }
  }
  Some Face { tt, c, p, colors + start * 4, entries, bases, layers, clips }
}

fn root d str, f ref Face, glyph int -> int = {
  var lo = 0
  var hi = u d f.bases 4
  while lo < hi {
    let m = (lo + hi) / 2
    let p = f.bases + 4 + m * 6
    let id = u d p 2
    if id < glyph then lo = m + 1 else if id > glyph then hi = m else {
      let a = f.bases + u d (p + 2) 4
      return if a < d.len then a else -1
    }
  }
  -1
}

type Clip = rec explicit bool, box Box

fn bounds d str, f ref Face, glyph int -> Clip = {
  if f.clips == 0 then return Clip { }
  var lo = 0
  var hi = u d (f.clips + 1) 4
  while lo < hi {
    let m = (lo + hi) / 2
    let p = f.clips + 5 + 7 * m
    if u d p 2 > glyph then hi = m else if u d (p + 2) 2 < glyph then lo = m + 1 else {
      let a = f.clips + u d (p + 4) 3
      return Clip { true, box d (a + 1) }
    }
  }
  Clip { }
}

type Matrix = rec
  a f32,
  b f32,
  c f32,
  d f32,
  x f32,
  y f32,
  det float

fn identity -> Matrix = Matrix { a = 1, d = 1, det = 1 }
fn point m Matrix, p outline.Point -> outline.Point = outline.Point { m.a * p.x + m.c * p.y + m.x, m.b * p.x + m.d * p.y + m.y }
fn product m Matrix, n Matrix -> Matrix = Matrix { m.a * n.a + m.c * n.b, m.b * n.a + m.d * n.b, m.a * n.c + m.c * n.d, m.b * n.c + m.d * n.d, m.a * n.x + m.c * n.y + m.x, m.b * n.x + m.d * n.y + m.y, m.det * n.det }

-- Bounded scratch for preparing one glyph. Only the used ranges are uploaded.
const PAINT_BYTES int = 524288

const ATLAS_BYTES int = 2097152

global paints arr PAINT_BYTES byte
global words arr ATLAS_BYTES byte
global used int
global end int
global visits int

fn alloc n int -> opt int = {
  if n > PAINT_BYTES / 4 - used then return None
  let pos = used
  used = used + n
  Some pos
}

fn word pos int, v int = { store paints (pos * 4) (u32 v) }
fn number pos int, v f32 = { store paints (pos * 4) v }
