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
const TUPLE int = 10
const PACK int = 11
const OPTIONAL_PACK int = 12
const OWNED_OPT int = 13
const FIRST int = 16

-- Home drawing review reaches 1,309 aggregate layouts plus 16 reserved IDs.
const TYPES int = 1536

-- Home with project tests and hosted workers has 4,139 fields.
const FIELDS int = 5120

type Field = rec ty int, offset int, alignment int

type Type = rec
  kind int,
  first int,
  count int,
  size int,
  alignment int,
  plain bool,
  flat bool,
  movable bool,
  shape int,
  borrowed bool,
  optional bool,
  pack int,
  parts int,
  stride int,
  start int,
  cases int,
  source int,
  choice int,
  clear int

type Case = rec
  tag int,
  first int,
  count int,
  extent int,
  tail int

type Table = rec
  cases arr 1024 Case,
  tags int,
  types arr TYPES Type,
  fields arr FIELDS Field,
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
-- A tuple is the transient return pack for its results. Its slice
-- fields retain the checked borrow instead of owning a data stack.
-- A task can take ownership of embedded handles. A byte copy into
-- another task may never leave pointers into the spawning frame.
-- An 'in' view follows its Memory owner. The checker confirms
-- the exact binding and rejects any externally rooted argument.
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
  var parts = 0
  if item.kind == VARIANT && item.shape >= 3 then return resolve_cases t id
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
      if item.pack != 0 then {
        if ty.alignment == 0 then return 0
        if dynamic t field.ty then {
          if held t field.ty || ty.choice != 0 then return -1
          n = round n 8
          if field.offset != n then return -1
          n = n + 8
          a = 8
          parts = parts + 1
          continue
        }
        parts = parts + ty.parts
      }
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
  if item.pack != 0 then {
    if parts < 1 || parts > input.STACKS then return -1
    if item.pack == OPTIONAL_PACK && (item.count != 2 || t.fields[item.first].ty != input.BOOL || t.types[t.fields[item.first + 1].ty].parts == 0) then return -1
    item.parts = parts
  }
  if item.optional && (item.shape != 1 || item.count != 2 || t.fields[item.first].ty != input.BOOL || t.fields[item.first + 1].offset != 8) then return -1
  if item.size != (if item.shape >= 3 then n else round n a) then return -1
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
    item.choice = tail.choice
    if item.choice == 0 && item.stride <= 0 then return -1
  }
  item.alignment = a
  item.plain = item.size > 0 && (item.kind == RECORD && item.count > 0 || item.kind == ARRAY)
  var owned = false
  item.flat = item.plain || item.kind == VARIANT || item.kind == BUFFER || item.kind == RECORD
  item.movable = item.flat && item.shape == 1
  var owner = false
  for i in item.first..item.first + item.count {
    let child = t.types[t.fields[i].ty]
    if item.borrowed && child.shape >= 2 then return -1
    if (item.kind == RECORD || item.kind == ARRAY) && (slice t t.fields[i].ty || child.shape == 2) then owned = true
    if !child.plain then item.plain = false
    if !child.flat then item.flat = false
    if item.kind == RECORD && t.fields[i].ty == input.CAP then owner = true
    if !child.movable && !(owner && child.kind == VIEW) then item.movable = false
  }
  if item.pack == 0 && owned != (item.shape == 2 || item.borrowed) then return -1
  if item.shape >= 2 then {
    item.plain = false
    item.flat = false
  }
  1
}

fn primitives t ref Table = {
  for i in 1..FIRST {
    if input.wordvalue i then {
      let n = input.width i / 8
      t.types[i] = Type { size = n, alignment = n, plain = input.numeric i, flat = input.scalar i, movable = true }
    }
  }
  t.types[input.STR] = Type { size = 16, alignment = 8 }
}

fn read t ref Table, data str -> bool = {
  primitives t
  var last = 0
  var left = 0
  for i in 0..input.count data {
    let x = input.read data i
    if x.ty >= TYPES then return false
    if x.op == input.TYPE then {
      let k = x.id
      if x.ty < FIRST || t.types[x.ty].kind != 0 || x.site < 1 || x.site > 4 || x.imm < 0 || x.imm > 4294967295 then return false
      if k != RECORD && k != ARRAY && k != GROW && k != SIZED && k != BUFFER && k != VIEW && k != SLICE && k != REF && k != VARIANT && k != TUPLE && k != PACK && k != OPTIONAL_PACK && k != OWNED_OPT then return false
      last = x.ty
      if k != RECORD && !(k == VARIANT && x.site >= 3) && x.site != (if k == GROW then 4 else if k == SIZED then 3 else if k == ARRAY && x.site == 2 then 2 else 1) then return false
      t.types[last] = Type { kind = (if k >= TUPLE then RECORD else k), borrowed = k == TUPLE, optional = k == OWNED_OPT, pack = (if k == PACK || k == OPTIONAL_PACK then k else 0), first = t.used, size = x.imm, shape = x.site }
      if k == VARIANT && x.site >= 3 then {
        if x.imm >= t.types.len then return false
        t.types[last].source = x.imm
        t.types[last].size = 0
        t.types[last].start = t.tags
      }
      left = left + 1
    } else if x.op == input.VARIANT_TAG then {
      let item = ref t.types[last]
      if x.ty != last || item.kind != VARIANT || item.shape < 3 || x.site == 0 || x.id != item.count + 1 || t.tags == t.cases.len then return false
      t.cases[t.tags] = Case { tag = x.imm, first = t.used, count = x.site - 1 }
      t.tags = t.tags + 1
      item.cases = item.cases + 1
    } else if x.op == input.PART then {
      if last == 0 || x.ty == 0 || t.used == t.fields.len || x.id != t.types[last].count + 1 then return false
      t.fields[t.used] = Field { x.ty, x.imm, x.site }
      t.types[last].count = x.id
      t.used = t.used + 1
    } else break
    t.end = i + 1
  }
  finish t left
}

fn finish t ref Table, count int -> bool = {
  var left = count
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

-- Each sized variant starts a new field range. Recheck the checked
-- offsets at the union alignment, and compute the extent to copy for
-- each tag. A final dynamic child contributes its own live extent.
fn resolve_cases table ref Table, id int -> int = {
  let t = ref table.types[id]
  if t.count == 0 || t.cases == 0 then return -1
  let tag = table.fields[t.first]
  if !input.unsigned tag.ty || tag.offset != 0 then return -1
  let width = table.types[tag.ty].size
  var boundary = 8
  if t.source != 0 then {
    let source = table.types[t.source]
    if source.kind != VARIANT || source.shape != 1 || source.count != t.count then return -1
    if source.alignment == 0 then return 0
    boundary = source.alignment
    for i in 0..t.count {
      let field = table.fields[t.first + i]
      let original = table.fields[source.first + i]
      if field.ty != original.ty || field.offset != original.offset then return -1
    }
  }
  var end = t.first + 1
  var size = width
  var tail = false
  for i in t.start..t.start + t.cases {
    let c = ref table.cases[i]
    if c.first != end || c.first + c.count > t.first + t.count || !input.fits tag.ty c.tag then return -1
    for prev in t.start..i { if table.cases[prev].tag == c.tag then return -1 }
    end = c.first + c.count
    var off = if c.count == 0 then width else boundary
    var a = 1
    for j in c.first..end {
      let field = table.fields[j]
      let ty = table.types[field.ty]
      if ty.alignment == 0 then return 0
      if ty.alignment > a then a = ty.alignment
      off = round off ty.alignment
      if field.offset != off || ty.shape == 2 || slice table field.ty then return -1
      if ty.shape >= 3 then {
        if j + 1 != end || t.source != 0 then return -1
        c.tail = field.ty
        tail = true
      } else off = off + ty.size
    }
    c.extent = round off a
    let occupied = c.extent + (if c.tail == 0 then 0 else zero_size table c.tail)
    if occupied > size then size = occupied
    if size > 4294967295 then return -1
  }
  if end != t.first + t.count || t.source == 0 && !tail then return -1
  t.clear = round size boundary
  if t.clear > 4294967295 then return -1
  if t.source == 0 then {
    for i in t.start..t.start + t.cases {
      if table.cases[i].tail == 0 then table.cases[i].extent = t.clear
    }
  }
  t.choice = id
  t.alignment = boundary
  1
}

fn zero_size table ref Table, id int -> int = {
  let t = table.types[id]
  t.size + (if t.choice > 0 then table.types[t.choice].clear else if t.shape >= 3 then 8 else 0)
}
