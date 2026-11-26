-- A fixed-cell face in a horizontal RGBA8 atlas. IDs are local to the face.
-- Coordinates grow downwards. A wire face can use cellh for its baseline
-- because scene nodes specify the top of the cell.
type Face = rec
  cellw int,
  cellh int,
  baseline int,
  first u32,
  count u32

fn bundled -> Face = Face { departure.CELLW, departure.CELLH, departure.BASELINE, 32, 95 }

type Glyph = rec
  id u32,
  x int,
  y int,
  offset int

type Line = rec
  count int,
  advance int,
  left int,
  top int,
  right int,
  bottom int

-- The code point at byte b of text, UTF-8, and how many bytes it
-- took; a byte that starts no sequence, or a sequence cut short, is one
-- byte of the glyph the font lacks.
fn codepoint text str, b int -> u32, int = {
  let size = text.len
  let c = text[b]
  let n = if c < 0x80 then 1 else if c & 0xE0 == 0xC0 then 2 else if c & 0xF0 == 0xE0 then 3 else if c & 0xF8 == 0xF0 then 4 else 0
  if n == 0 || b + n > size then return 0xFFFFFFFF, 1
  var cp = if n == 1 then u32 c else if n == 2 then u32 (c & 0x1F) else if n == 3 then u32 (c & 0x0F) else u32 (c & 0x07)
  for j in 1..n {
    let t = text[b + j]
    if t & 0xC0 != 0x80 then return 0xFFFFFFFF, 1
    cp = cp << 6 | u32 (t & 0x3F)
  }
  if n == 2 && cp < 0x80 || n == 3 && cp < 0x800 || n == 4 && cp < 0x10000 then return 0xFFFFFFFF, 1
  if cp >= 0xD800 && cp <= 0xDFFF || cp > 0x10FFFF then return 0xFFFFFFFF, 1
  cp, n
}

-- Position one glyph at the given pen and return the next byte offset.
fn place face Face, text str, offset int, pen int -> Glyph, int = {
  let cp, n = codepoint text offset
  let id = if cp >= face.first && cp - face.first < face.count then cp - face.first else face.count - 1
  Glyph { id, pen, -face.baseline, offset }, offset + n
}

-- Write the selected cell's alpha into caller storage, tightly packed rows.
fn mask face Face, atlas slice byte, id u32, out view byte = {
  assert id < face.count && out.len >= face.cellw * face.cellh
  for y in 0..face.cellh {
    let row = (y * int face.count + int id) * face.cellw
    for x in 0..face.cellw { out[y * face.cellw + x] = atlas[(row + x) * 4 + 3] }
  }
}

-- Place a line, with an output slot per source byte sufficient even for
-- malformed input. Ink bounds are half open, all zero for an inkless line.
fn layout face Face, atlas slice byte, text str, out view Glyph -> Line = {
  var line = Line { }
  var offset = 0
  var ink = false
  while offset < text.len {
    let glyph, next = place face text offset line.advance
    out[line.count] = glyph
    for y in 0..face.cellh {
      let row = (y * int face.count + int glyph.id) * face.cellw
      for x in 0..face.cellw {
        if atlas[4 * (row + x) + 3] != 0 then {
          let gx = glyph.x + x
          let gy = glyph.y + y
          if !ink || gx < line.left then line.left = gx
          if !ink || gy < line.top then line.top = gy
          if !ink || gx >= line.right then line.right = gx + 1
          if !ink || gy >= line.bottom then line.bottom = gy + 1
          ink = true
        }
      }
    }
    offset = next
    line.count = line.count + 1
    line.advance = line.advance + face.cellw
  }
  line
}
