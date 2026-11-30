-- The bundled Inter sfnt has one fvar axis and an avar segment map.
-- Coordinates shared by layout and paint are signed F2DOT14.
const ONE int = 16384

const MIN int = 100
const DEFAULT int = 400
const MAX int = 900

global avar truetype.Span
global hvar truetype.Span

fn init = {
  let axis = try truetype.table inter.FONT 0x66766172
  let d = inter.FONT[axis.off..axis.off + axis.len]
  let p = opentype.word d 4
  assert opentype.word d 8 == 1 && opentype.longword d p == 0x77676874
  assert opentype.longword d (p + 4) == MIN * 65536 && opentype.longword d (p + 8) == DEFAULT * 65536 && opentype.longword d (p + 12) == MAX * 65536
  avar = try truetype.table inter.FONT 0x61766172
  hvar = try truetype.table inter.FONT 0x48564152
}

fn sword d str, p int -> int = truetype.signed (opentype.word d p) 2

-- Normalize and map in 16.16 before the OpenType F2DOT14 rounding.
fn coord weight int -> int = {
  fontinit ()
  assert weight >= MIN && weight <= MAX
  let range = if weight < DEFAULT then DEFAULT - MIN else MAX - DEFAULT
  let linear = ((weight - DEFAULT) * 65536 + (if weight < DEFAULT then -range / 2 else range / 2)) / range
  let d = inter.FONT[avar.off..avar.off + avar.len]
  var x = 4 * sword d 10
  var y = 4 * sword d 12
  for i in 1..opentype.word d 8 {
    let next = 4 * sword d (10 + 4 * i)
    let target = 4 * sword d (12 + 4 * i)
    if linear <= next then {
      let mapped = y + ((linear - x) * (target - y) + (next - x) / 2) / (next - x)
      return (mapped + 65536 + 2) / 4 - ONE
    }
    x = next
    y = target
  }
  ONE
}

-- Inter's one-axis ItemVariationStores use byte and word deltas. Every
-- region peaks at one endpoint, falling linearly to zero at the default.
-- 0xFFFFFFFF is the OpenType no-variation index.
fn delta d str, store int, outer int, inner int, coord int -> int = {
  if coord == 0 || outer == 65535 && inner == 65535 then return 0
  assert opentype.word d store == 1 && outer < opentype.word d (store + 6)
  let regions = store + opentype.longword d (store + 2)
  let data = store + opentype.longword d (store + 8 + outer * 4)
  let words = opentype.word d (data + 2)
  let n = opentype.word d (data + 4)
  assert words <= n && inner < opentype.word d data && opentype.word d regions == 1
  var p = data + 6 + 2 * n + inner * (n + words)
  var sum = 0
  for i in 0..n {
    let idx = opentype.word d (data + 6 + i * 2)
    assert idx < opentype.word d (regions + 2)
    let peak = sword d (regions + 6 + idx * 6)
    assert peak == ONE || peak == -ONE
    let v = if i < words then sword d p else truetype.signed (int d[p]) 1
    p = p + (if i < words then 2 else 1)
    if peak * coord > 0 then sum = sum + v * (if coord < 0 then -coord else coord)
  }
  sum
}

-- Round to nearest, ties toward positive infinity. Integer division
-- truncates toward zero, so -22.5 needs one fewer unit of negative bias.
fn round v int -> int = (v + (if v < 0 then 1 - ONE / 2 else ONE / 2)) / ONE

fn advance id int, coord int -> int = {
  let nominal = truetype.advance inter.FONT face id
  if coord == 0 then return nominal
  let d = inter.FONT[hvar.off..hvar.off + hvar.len]
  let map = opentype.longword d 8
  assert d[map] == 0 && id < opentype.word d (map + 2)
  let format = int d[map + 1]
  let bytes = 1 + format / 16
  let split = int (u32 1 << u32 (1 + format % 16))
  let index = truetype.be d (map + 4 + id * bytes) bytes
  assert index >= 0
  round (nominal * ONE + delta d (opentype.longword d 4) (index / split) (index % split) coord)
}

fn adjustment defs str, d str, base int, field int, coord int -> int = {
  if coord == 0 then return 0
  let off = opentype.word d field
  if off == 0 then return 0
  let index = base + off
  assert opentype.word d (index + 4) == 0x8000
  delta defs (opentype.longword defs 14) (opentype.word d index) (opentype.word d (index + 2)) coord
}
