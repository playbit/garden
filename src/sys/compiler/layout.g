-- Check constant sizes and offsets from placement before any function
-- may use them. A field names its type by ID, including forward references.
const RECORD int = 1

const ARRAY int = 2
const SIZED int = 3
const BUFFER int = 4
const GROW int = 5
const VIEW int = 6
const SLICE int = 7
const REF int = 8
const VARIANT int = 9
const FIRST int = 16

type Field = rec ty int, offset int, alignment int

type Type = rec
  kind int,
  first int,
  count int,
  size int,
  alignment int,
  plain bool,
  flat bool,
  shape int,
  stride int

type Table = rec
  types arr 256 Type,
  fields arr 1024 Field,
  used int,
  end int

fn valid t ref Table, id int -> bool = id > 0 && id < t.types.len && t.types[id].alignment > 0

fn element t ref Table, id int -> int = {
  if id == 0 || id == input.STR then return input.BYTE
  if !valid t id then return 0
  let item = t.types[id]
  if item.kind < ARRAY || item.kind > SLICE then return 0
  t.fields[item.first].ty
}

fn wide t ref Table, id int -> bool = id == input.STR || t.types[id].kind == VIEW || t.types[id].kind == SLICE
fn dynamic t ref Table, id int -> bool = t.types[id].shape >= 2
fn sequence t ref Table, id int -> bool = t.types[id].kind == SIZED || t.types[id].kind == GROW
fn slice t ref Table, id int -> bool = id == input.STR || t.types[id].kind == SLICE

fn held t ref Table, id int -> bool = {
  let item = t.types[id]
  if item.shape == 2 then return true
  if item.kind != GROW || item.count != 1 then return false
  let elem = t.fields[item.first].ty
  slice t elem || t.types[elem].shape == 2
}

fn aggregate t ref Table, id int -> bool = id >= FIRST && !dynamic t id && !wide t id && t.types[id].kind != REF
fn round n int, a int -> int = (n + a - 1) / a * a

-- Return 0 for an unresolved component, -1 for an invalid layout.
-- The first field is the tag. Alternatives share the payload,
-- so an individual field may overlap one in another alternative.
-- Mapping arbitrary bytes is stricter than storing a checked value.
-- For example, bool has an invalid representation, and a capability
-- may never be manufactured from bytes or exported as a number.
fn resolve t ref Table, id int -> int = {
  let item = ref t.types[id]
  if sequence t id then {
    if item.count != 1 || item.size != 0 || t.fields[item.first].offset != 0 || t.types[t.fields[item.first].ty].shape >= 3 then return -1
    let elem = t.fields[item.first].ty
    if item.kind == SIZED && (slice t elem || t.types[elem].shape == 2) then return -1
    item.alignment = 8
    return 1
  }
  var a = 1
  var n = 0
  if item.kind == VARIANT then {
    if item.count == 0 then return -1
    let tag = t.fields[item.first]
    if tag.offset != 0 || !input.integer tag.ty then return -1
    let width = t.types[tag.ty].size
    n = width
    a = width
    for i in item.first + 1..item.first + item.count {
      let field = t.fields[i]
      let ty = t.types[field.ty]
      if ty.alignment == 0 then return 0
      if dynamic t field.ty || slice t field.ty || field.offset < width || field.offset > item.size - ty.size || field.offset % ty.alignment != 0 then return -1
      if ty.alignment > a then a = ty.alignment
      if field.offset + ty.size > n then n = field.offset + ty.size
    }
  } else if item.kind == RECORD then {
    if item.count == 0 then n = 1
    for i in item.first..item.first + item.count {
      let field = t.fields[i]
      let ty = t.types[field.ty]
      if ty.shape >= 3 && held t field.ty then return -1
      if ty.shape >= 3 && (i + 1 != item.first + item.count || ty.shape != item.shape) then return -1
      if ty.alignment == 0 then return 0
      n = round n ty.alignment
      if field.offset != n then return -1
      if ty.alignment > a then a = ty.alignment
      n = n + ty.size
    }
  } else {
    if item.count != 1 then return -1
    let field = t.fields[item.first]
    let elem = t.types[field.ty]
    if item.kind == ARRAY || item.kind == BUFFER then {
      if elem.shape >= 3 || item.kind == BUFFER && (slice t field.ty || elem.shape == 2) then return -1
      if elem.alignment == 0 then return 0
      if field.offset < 0 || field.offset > 4294967295 || elem.size != 0 && field.offset > 4294967295 / elem.size then return -1
      n = field.offset * elem.size
      a = elem.alignment
      if item.kind == BUFFER then {
        n = n + 8
        a = 8
      }
    } else {
      if field.offset != 0 then return -1
      a = 8
      n = if item.kind == REF then 8 else 16
    }
  }
  if item.size != round n a then return -1
  if item.shape >= 3 then {
    if item.kind != RECORD || item.count == 0 then return -1
    let last = t.fields[item.first + item.count - 1].ty
    let tail = t.types[last]
    if tail.shape != item.shape then return -1
    if sequence t last then {
      let elem = t.types[t.fields[tail.first].ty]
      if elem.alignment == 0 then return 0
      item.stride = elem.size
    } else item.stride = tail.stride
    if item.stride <= 0 then return -1
  }
  item.alignment = a
  item.plain = item.size > 0 && (item.kind == RECORD && item.count > 0 || item.kind == ARRAY)
  var owned = false
  item.flat = item.plain || item.kind == VARIANT || item.kind == BUFFER || item.kind == RECORD
  for i in item.first..item.first + item.count {
    let child = t.types[t.fields[i].ty]
    if (item.kind == RECORD || item.kind == ARRAY) && (slice t t.fields[i].ty || child.shape == 2) then owned = true
    if !child.plain then item.plain = false
    if !child.flat then item.flat = false
  }
  if owned != (item.shape == 2) then return -1
  if item.shape >= 2 then {
    item.plain = false
    item.flat = false
  }
  1
}

fn read t ref Table, data str -> bool = {
  for i in 1..FIRST {
    if input.wordvalue i then {
      let n = input.width i / 8
      t.types[i] = Type { size = n, alignment = n, plain = input.numeric i, flat = input.scalar i }
    }
  }
  t.types[input.STR] = Type { size = 16, alignment = 8 }
  var last = 0
  var left = 0
  for i in 0..input.count data {
    let x = input.read data i
    if x.op == input.TYPE then {
      let k = x.id
      if x.ty < FIRST || t.types[x.ty].kind != 0 || x.site < 1 || x.site > 4 || x.imm < 0 || x.imm > 4294967295 then return false
      if k != RECORD && k != ARRAY && k != GROW && k != SIZED && k != BUFFER && k != VIEW && k != SLICE && k != REF && k != VARIANT then return false
      last = x.ty
      if k != RECORD && x.site != (if k == GROW then 4 else if k == SIZED then 3 else if k == ARRAY && x.site == 2 then 2 else 1) then return false
      t.types[last] = Type { kind = k, first = t.used, size = x.imm, shape = x.site }
      left = left + 1
    } else if x.op == input.PART then {
      if last == 0 || x.ty == 0 || t.used == t.fields.len || x.id != t.types[last].count + 1 then return false
      t.fields[t.used] = Field { x.ty, x.imm, x.site }
      t.types[last].count = x.id
      t.used = t.used + 1
    } else break
    t.end = i + 1
  }
  while left > 0 {
    let before = left
    for i in FIRST..t.types.len {
      if t.types[i].kind == 0 || valid t i then continue
      let done = resolve t i
      if done < 0 then return false
      left = left - done
    }
    if left == before then return false
  }
  for i in 0..t.used {
    let field = t.fields[i]
    if !valid t field.ty || field.alignment != t.types[field.ty].alignment then return false
  }
  true
}
