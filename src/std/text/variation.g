-- The bundled Inter sfnt has one fvar axis and an avar segment map.
-- Coordinates shared by layout and paint are signed F2DOT14.
const ONE int = 16384

const MIN int = 100
const MAX int = 900

type Axis = rec
  minimum int,
  normal int,
  maximum int,
  avar truetype.Span,
  hvar truetype.Span

global interaxis Axis

-- Both bundled outline faces carry a weight axis, an avar map and HVAR.
fn open bytes str -> opt Axis = {
  let axis = try truetype.table bytes 0x66766172
  let d = bytes[axis.off..axis.off + axis.len]
  let p = truetype.be d 4 2
  if truetype.be d 8 2 != 1 || p < 0 || p + 20 > d.len || truetype.be d p 4 != 0x77676874 then return None
  let low = truetype.be d (p + 4) 4
  let regular = truetype.be d (p + 8) 4
  let high = truetype.be d (p + 12) 4
  if low % 65536 != 0 || regular % 65536 != 0 || high % 65536 != 0 || regular < low || regular > high || low >= high then return None
  let a = try truetype.table bytes 0x61766172
  let h = try truetype.table bytes 0x48564152
  if a.len < 10 || h.len < 20 then return None
  let count = truetype.be bytes (a.off + 8) 2
  if count < 3 || a.len < 10 + 4 * count then return None
  Some Axis { low / 65536, regular / 65536, high / 65536, a, h }
}

fn sword d str, p int -> int = truetype.signed (opentype.word d p) 2

-- Normalize and map in 16.16 before the OpenType F2DOT14 rounding.
fn coord weight int -> int = {
  fontinit ()
  normalized inter.FONT interaxis weight
}

fn normalized bytes str, axis Axis, weight int -> int = {
  assert weight >= axis.minimum && weight <= axis.maximum
  if weight == axis.normal then return 0
  let range = if weight < axis.normal then axis.normal - axis.minimum else axis.maximum - axis.normal
  let linear = ((weight - axis.normal) * 65536 + (if weight < axis.normal then -range / 2 else range / 2)) / range
  let d = bytes[axis.avar.off..axis.avar.off + axis.avar.len]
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

fn advance bytes str, f truetype.Face, axis Axis, id int, coord int -> int = {
  let nominal = truetype.advance bytes f id
  if coord == 0 then return nominal
  let d = bytes[axis.hvar.off..axis.hvar.off + axis.hvar.len]
  let map = opentype.longword d 8
  if map == 0 then return round (nominal * ONE + delta d (opentype.longword d 4) 0 id coord)
  assert d[map] == 0
  let format = int d[map + 1]
  let width = 1 + format / 16
  let split = int (u32 1 << u32 (1 + format % 16))
  let count = opentype.word d (map + 2)
  assert count > 0
  let entry = if id < count then id else count - 1
  let index = truetype.be d (map + 4 + entry * width) width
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

-- The kit stores its Inter coordinate. Recover the requested design weight
-- before mapping it through another face's own fvar and avar.
fn weight coord int -> int = designweight inter.FONT interaxis coord

fn designweight bytes str, axis Axis, coord int -> int = {
  if coord == 0 then return axis.normal
  var lo = axis.minimum
  var hi = axis.maximum
  while lo < hi {
    let mid = (lo + hi) / 2
    if normalized bytes axis mid < coord then lo = mid + 1 else hi = mid
  }
  lo
}

-- Shared by the painter and the kit sizing a packet for the heaviest
-- outline it may have to contain after a change of display scale.
fn darkened kind FontKind, coord int, strength float -> int = {
  let bytes = if kind == Cjk then cjk.bytes () else inter.FONT
  let axis = if kind == Cjk then cjk.family.axis else interaxis
  let base = designweight bytes axis coord
  let dark = float base * 0.8167 + 208.50
  let result = math.nearest (float base + (dark - float base) * strength)
  if result <= base then return coord
  normalized bytes axis (if result > axis.maximum then axis.maximum else result)
}
