-- Unicode 16.0.0. The low byte holds the canonical combining class.
const MARK u32 = 0x100

const IGNORABLE u32 = 0x200
const PICTOGRAPH u32 = 0x4000
const EMOJI_PRESENTATION u32 = 0x20000
const CONTROL u32 = 1
const EXTEND u32 = 2
const ZWJ u32 = 3
const SPACING u32 = 4
const PREPEND u32 = 5
const RI u32 = 6
const L u32 = 7
const V u32 = 8
const T u32 = 9
const LV u32 = 10
const LVT u32 = 11

fn grapheme cp u32, flags u32 -> u32 = {
  if cp >= 0xAC00 && cp <= 0xD7A3 then return if (cp - 0xAC00) % 28 == 0 then LV else LVT
  flags >> 10 & 15
}

-- Each sorted range stores its first scalar in four base-64 digits and
-- its properties in five. The printable digits start at ASCII 48.
fn properties cp u32 -> u32 = {
  if cp < 128 then {
    let control = if cp < 32 || cp == 127 then CONTROL << 10 else u32 0
    return control | u32 data.ASCII_CLASSES[int cp] - 48 << 18
  }
  let d = data.ranges cp
  var lo = 0
  var hi = d.len / 9
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    let p = mid * 9
    var start = u32 0
    for j in p..p + 4 { start = start * 64 + u32 d[j] - 48 }
    if cp < start then hi = mid else lo = mid
  }
  let p = lo * 9 + 4
  var flags = u32 0
  for j in p..p + 5 { flags = flags * 64 + u32 d[j] - 48 }
  flags
}

-- OpenType script of a scalar for the Japanese face. Zero leaves the
-- script to the neighboring text. Hiragana and Katakana share 'kana'.
fn cjkscript cp u32 -> int = {
  let d = data.CJK_SCRIPTS
  var lo = 0
  var hi = d.len / 5
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    var start = u32 0
    for i in mid * 5..mid * 5 + 4 { start = start * 64 + u32 d[i] - 48 }
    if cp < start then hi = mid else lo = mid
  }
  int d[lo * 5 + 4] - 48
}
