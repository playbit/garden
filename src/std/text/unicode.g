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

-- ASCII line classes occupy the first 128 bytes. Each following
-- record holds a range's first scalar and its properties as two u32s.
fn properties cp u32 -> u32 = {
  let d = data.RANGES
  if cp < 128 then {
    let control = if cp < 32 || cp == 127 then CONTROL << 10 else u32 0
    return control | u32 d[int cp] << 18
  }
  var lo = 0
  var hi = (d.len - 128) / 8
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if cp < load u32 d (128 + mid * 8) then hi = mid else lo = mid
  }
  load u32 d (128 + lo * 8 + 4)
}

-- OpenType script of a scalar for the Japanese face. Zero leaves the
-- script to the neighboring text. Hiragana and Katakana share 'kana'.
fn cjkscript cp u32 -> int = {
  let d = data.CJK_SCRIPTS
  var lo = 0
  var hi = d.len / 5
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if cp < load u32 d (mid * 5) then hi = mid else lo = mid
  }
  int d[lo * 5 + 4]
}
