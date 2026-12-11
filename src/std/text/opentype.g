-- The bundled face is immutable and verified by the asset generator. All
-- offsets below are relative to the table that owns them (OpenType ch. 2).
fn word d str, p int -> int = {
  assert p >= 0 && p + 2 <= d.len
  int d[p] * 256 + int d[p + 1]
}

fn longword d str, p int -> int = word d p * 65536 + word d (p + 2)
fn rel d str, p int, field int -> int = p + word d (p + field)

fn item d str, p int, i int -> int = {
  assert i >= 0 && i < word d p
  rel d p (2 + 2 * i)
}

-- Return the coverage index, or -1. Class zero is implicit in both
-- class-definition formats. Range records are sorted by last glyph ID.
fn rangeindex d str, p int, n int, stride int, key int, last int -> int = {
  var lo = 0
  var hi = n
  while lo < hi {
    let mid = (lo + hi) / 2
    if word d (p + stride * mid + last) < key then lo = mid + 1 else hi = mid
  }
  if lo == n then -1 else p + stride * lo
}

fn coverage d str, p int, id int -> int = {
  let format = word d p
  let n = word d (p + 2)
  if format == 1 then {
    let q = rangeindex d (p + 4) n 2 id 0
    return if q >= 0 && word d q == id then (q - p - 4) / 2 else -1
  }
  assert format == 2
  let q = rangeindex d (p + 4) n 6 id 2
  if q < 0 || word d q > id then -1 else word d (q + 4) + id - word d q
}

fn classof d str, p int, id int -> int = {
  if p == 0 then return 0
  if word d p == 1 then {
    let i = id - word d (p + 2)
    return if i >= 0 && i < word d (p + 4) then word d (p + 6 + i * 2) else 0
  }
  assert word d p == 2
  let q = rangeindex d (p + 4) (word d (p + 2)) 6 id 2
  if q < 0 || word d q > id then 0 else word d (q + 4)
}

fn tagged d str, base int, offset int, tag int -> int = {
  for i in 0..word d (base + offset) {
    let q = base + offset + 2 + i * 6
    if longword d q == tag then return base + word d (q + 4)
  }
  0
}

-- English uses the default Latin language system in Inter. Deduplicate
-- selected lookups, then visit them in LookupList order.
type Plan = rec list int, lookups buffer 64 int

fn plan d str, scripttag int, language int, features slice int -> Plan = {
  let script = tagged d (word d 4) 0 scripttag
  assert script != 0
  var lang = tagged d script 2 language
  if lang == 0 then lang = rel d script 0
  let req = word d (lang + 2)
  let featurelist = word d 6
  var out = Plan { list = word d 8 }
  var selected = arr 64 bool
  let count = word d out.list
  assert count <= selected.len
  for i in 0..word d (lang + 4) + 1 {
    let idx = if i == 0 then req else word d (lang + 4 + 2 * i)
    if idx == 65535 then continue
    assert idx < word d featurelist
    let p = featurelist + 2 + idx * 6
    let tag = longword d p
    var enabled = idx == req
    for f in features { if tag == f then enabled = true }
    if !enabled then continue
    let recp = featurelist + word d (p + 4)
    for k in 0..word d (recp + 2) {
      let j = word d (recp + 4 + 2 * k)
      assert j < count
      selected[j] = true
    }
  }
  for j in 0..count { if selected[j] then push out.lookups (item d out.list j) }
  out
}

-- LookupFlag filtering uses the glyph class, mark attachment class and
-- mark filtering set from GDEF. An unclassified glyph is never ignored.
fn eligible defs str, d str, lookup int, id int -> bool = {
  let flags = u32 (word d (lookup + 2))
  if flags == 0 then return true
  let cls = classof defs (word defs 4) id
  if cls >= 1 && cls <= 3 && flags & u32 1 << u32 cls != 0 then return false
  if cls != 3 then return true
  if flags & 16 != 0 then {
    let set = word d (lookup + 6 + 2 * word d (lookup + 4))
    let sets = word defs 12
    assert set < word defs (sets + 2)
    return coverage defs (sets + longword defs (sets + 4 + 4 * set)) id >= 0
  }
  flags >> 8 == 0 || classof defs (word defs 10) id == int (flags >> 8)
}
