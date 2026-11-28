-- Unicode 16.0.0 properties for Latin text. EXTEND means no editing
-- break before Extend, SpacingMark or ZWJ (UAX #29 GB9 and GB9a).
-- MARK is the general category used for shaping clusters. The low byte
-- is the canonical combining class used for ordering and composition.
const EXTEND u32 = 0x100

const MARK u32 = 0x200
const CONTROL u32 = 0x400
const IGNORABLE u32 = 0x800

-- Each sorted range stores its first scalar in four base-64 digits and
-- its properties in two. The printable digits start at ASCII 48.
fn properties cp u32 -> u32 = {
  if cp < 127 then return if cp < 32 then CONTROL else 0
  let d = data.ranges cp
  var lo = 0
  var hi = d.len / 6
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    let p = mid * 6
    var start = u32 0
    for j in p..p + 4 { start = start * 64 + u32 d[j] - 48 }
    if cp < start then hi = mid else lo = mid
  }
  let p = lo * 6 + 4
  u32 d[p] - 48 << 6 | u32 d[p + 1] - 48
}
