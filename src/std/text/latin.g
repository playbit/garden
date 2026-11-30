-- Read a Unicode canonical mapping from the pairs for this repertoire.
fn pairvalue pairs str, scalar u32 -> u32 = {
  var i = 0
  while i < pairs.len {
    let key, k = codepoint pairs i
    let value, n = codepoint pairs (i + k)
    if key == scalar then return value
    i = i + k + n
  }
  0
}

type Mark = rec cp u32, order int

-- The cmap can cover a singleton canonical decomposition even when it
-- omits the equivalent scalar, for example U+0341 and U+0301.
fn alias cp u32 -> u32 = {
  if cp < 0x300 then return cp
  let mapped = pairvalue inter.ALIASES cp
  if mapped != 0 then mapped else cp
}

-- Stable canonical order within the cluster. Class zero starts a new
-- sequence. Equal classes keep their source order and block composition.
fn append marks ref buffer Mark, cp u32 = {
  let rank = int (unicode.properties cp & 255)
  var j = marks.len
  push marks Mark { cp, rank }
  if rank == 0 then return
  while j > 0 && marks[j - 1].order > rank {
    marks[j] = marks[j - 1]
    j = j - 1
  }
  marks[j] = Mark { cp, rank }
}

-- Map one source cluster at a time. Recompose a base with an unblocked
-- mark only when the face maps the precomposed scalar. Unmapped acute
-- composites can instead use the face's separate base and acute glyphs.
-- Ignorable scalars keep their place, including class-zero normalization
-- barriers. Lookup matching decides whether it may cross a join control.
fn nominal s str, out ref buffer Positioned = {
  let space = try truetype.glyph inter.FONT face 32
  var marks = buffer Mark
  var b = 0
  while b < s.len {
    let start = b
    let rawcp, n = codepoint s b
    let cp = alias rawcp
    let flags = unicode.properties cp
    b = b + n
    var base = cp
    var starter = -1
    if flags & unicode.IGNORABLE != 0 then {
      push out Positioned { id = space, cluster = start, invisible = cp }
    } else if flags & unicode.MARK != 0 then append marks cp else {
      if cp >= 0x100 && cp < 0x2000 then {
        let parent = pairvalue inter.ACUTEPARENTS cp
        if parent != 0 then {
          base = parent
          append marks 0x301
        }
      }
      starter = out.len
      let id = try truetype.glyph inter.FONT face (if base == 0xFFFFFFFF then 0xFFFD else base)
      push out Positioned { id = id, cluster = start }
    }
    while b < s.len && s[b] >= 128 {
      let mark, size = codepoint s b
      if unicode.properties mark & unicode.MARK == 0 && mark != 0x200D then break
      b = b + size
      append marks (alias mark)
    }
    var previous = 0
    for m in marks {
      if unicode.properties m.cp & unicode.IGNORABLE != 0 then {
        push out Positioned { id = space, cluster = start, invisible = m.cp }
        starter = -1
        previous = 0
        continue
      }
      if starter >= 0 && m.order > previous then {
        let composed = pairvalue (inter.pairs m.cp) base
        if composed != 0 then {
          base = composed
          out[starter].id = try truetype.glyph inter.FONT face base
          continue
        }
      }
      let id = try truetype.glyph inter.FONT face m.cp
      push out Positioned { id = id, cluster = start }
      previous = m.order
      if previous == 0 then starter = -1
    }
    if marks.len > 0 then trim marks
  }
}
