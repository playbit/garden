-- Shaping tables of the pinned Noto COLRv1 face. Its 4,012 color glyphs
-- have one advance, 1,275 design units in a 1,024-unit em.
const UNITS int = 1024

const ADVANCE int = 1275
const FIRST int = 13
const LAST int = 4024
const FONT str = blob "CqKRnqi19A7QwsSDtzjNF9cCb6XswPJ1U2eieYH1LP6R"

type Face = rec
  cmap truetype.Span,
  ligatures truetype.Span,
  substitution int,
  unknown int

fn open font str -> Face = {
  assert truetype.directory font
  let cm = try truetype.table font 0x636D6170
  let sub = try truetype.table font 0x47535542
  tables font[cm.off..cm.off + cm.len] font[sub.off..sub.off + sub.len] cm.off sub
}

-- The pinned face maps Unicode through cmap 12. Its ccmp feature's first
-- lookup contains the complete emoji ligatures, including subdivision flags.
-- The contextual fallback replaces an unrecognized RI pair with one flag.
fn tables cm str, sub str, offset int, lookupspan truetype.Span -> Face = {
  var map = 0
  for i in 0..opentype.word cm 2 {
    let p = 4 + i * 8
    if opentype.word cm p == 3 && opentype.word cm (p + 2) == 10 then map = opentype.longword cm (p + 4)
  }
  assert map > 0 && opentype.word cm map == 12
  let list = opentype.word sub 8
  let lookup = opentype.item sub list 0
  assert opentype.word sub lookup == 4 && opentype.word sub (lookup + 4) == 1
  let p = opentype.rel sub lookup 6
  assert opentype.word sub p == 1
  let fallback = opentype.item sub list 2
  assert opentype.word sub fallback == 1
  let rep = opentype.rel sub fallback 6
  assert opentype.word sub rep == 2
  Face { truetype.Span { offset + map, opentype.longword cm (map + 4) }, lookupspan, p, opentype.word sub (rep + 6) }
}

fn ligature f ref Face, d str, ids slice int -> int = {
  let p = f.substitution
  let i = opentype.coverage d (opentype.rel d p 2) ids[0]
  if i < 0 then return 0
  let set = opentype.rel d p (6 + i * 2)
  for k in 0..opentype.word d set {
    let e = opentype.item d set k
    if opentype.word d (e + 2) != ids.len then continue
    var j = 1
    while j < ids.len && opentype.word d (e + 2 + 2 * j) == ids[j] { j = j + 1 }
    if j == ids.len then return opentype.word d e
  }
  0
}

-- Match one entire extended grapheme. A text selector requests Inter.
-- Unqualified singletons use Unicode's default presentation. A keycap,
-- modifier or joiner sequence selects color when the font ligates it.
fn glyph f ref Face, data str, s str -> int = {
  if s.len == 0 || s.len == 1 && s[0] < 128 then return 0
  var ids = buffer 9 int
  var b = 0
  var emoji = false
  var regional = 0
  while b < s.len {
    let cp, n = codepoint s b
    b = b + n
    if cp == 0xFE0E then return 0
    if cp == 0xFE0F then {
      if ids.len == 0 then return 0
      emoji = true
      continue
    }
    let id = truetype.glyph12 data[f.cmap.off..f.cmap.off + f.cmap.len] cp
    if id == 0 || ids.len == 9 then return 0
    if ids.len == 0 then emoji = unicode.properties cp & unicode.EMOJI_PRESENTATION != 0
    if cp >= 0x1F1E6 && cp <= 0x1F1FF then regional = regional + 1
    push ids id
  }
  if ids.len == 1 then return if emoji && ids[0] >= FIRST && ids[0] <= LAST then ids[0] else 0
  if ids.len == 0 then return 0
  let id = ligature f data[f.ligatures.off..f.ligatures.off + f.ligatures.len] ids[0..ids.len]
  if id == 0 && regional == 2 && ids.len == 2 then return f.unknown
  id
}

fn name -> arr 32 byte = {
  var hash = arr 32 byte
  store hash 0 (u64 0x9E2FB88DA65EE2B8)
  store hash 8 (u64 0xBE20441F92EE0A4D)
  store hash 16 (u64 0x3A895CBD8798E32B)
  store hash 24 (u64 0x0C9D1F531087D92A)
  hash
}

-- A color presentation or sequence for which consulting the emoji cmap can
-- change the choice. Plain text should not open the range mapping.
fn candidate s str -> bool = {
  let cp, n = codepoint s 0
  let props = unicode.properties cp
  if n == s.len then return props & unicode.EMOJI_PRESENTATION != 0
  if props & (unicode.PICTOGRAPH | unicode.EMOJI_PRESENTATION) == 0 && !(cp == 35 || cp == 42 || cp >= 48 && cp <= 57) then return false
  var b = n
  while b < s.len {
    let selector, count = codepoint s b
    if selector == 0xFE0E then return false
    b = b + count
  }
  true
}
