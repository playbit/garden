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
-- its properties in three. The printable digits start at ASCII 48.
fn properties cp u32 -> u32 = {
  if cp < 127 then return if cp < 32 then CONTROL << 10 else 0
  let d = data.ranges cp
  var lo = 0
  var hi = d.len / 7
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    let p = mid * 7
    var start = u32 0
    for j in p..p + 4 { start = start * 64 + u32 d[j] - 48 }
    if cp < start then hi = mid else lo = mid
  }
  let p = lo * 7 + 4
  u32 d[p] - 48 << 12 | u32 d[p + 1] - 48 << 6 | u32 d[p + 2] - 48
}
