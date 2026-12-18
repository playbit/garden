-- Serialize the validated part of the layout used to walk slice fields
-- at run time. Only type IDs, offsets and element sizes enter the binary.
fn prepare obj ref arm64.object.File, p ref input.Program, pool ref ssa.Pool -> bool = {
  use arm64.object
  var count = layout.FIRST
  var needed = p.builtin[input.SEND_SIZED] != 0 || p.builtin[input.SELECT_SIZED] != 0
  for i in layout.FIRST..p.table.types.len {
    let t = p.table.types[i]
    if t.kind != 0 then count = i + 1
    if layout.held p.table i || t.choice > 0 || t.kind == layout.RECORD && t.shape >= 3 then needed = true
  }
  for i in 1..p.ng + 1 {
    let g = p.globals[i]
    if g.schema > 0 && layout.slice p.table g.ty then needed = true
  }
  if !needed then return true
  p.place = object.symbol obj "app_place"
  p.assign = object.symbol obj "app_assign"
  p.unpack = object.symbol obj "app_unpack"
  p.keep = object.symbol obj "app_keep"
  p.borrow = object.symbol obj "app_borrow"
  p.range = object.symbol obj "app_range"
  p.split = object.symbol obj "app_split_room"
  p.reset = object.symbol obj "app_split_trim"
  let start = layout.round pool.n 4
  let parts = start + count * 16
  let tag_start = parts + p.table.used * 8
  let end = tag_start + p.table.tags * 24
  ssa.extend pool (end - pool.n)
  pool.n = end
  p.desc = start
  for i in 0..count {
    let t = p.table.types[i]
    let pos = start + i * 16
    var kind = 0
    var first = 0
    var n = 0
    if layout.slice p.table i then {
      kind = 3
      first = p.table.types[layout.element p.table i].size
    } else if t.shape == 2 then {
      if t.kind == layout.RECORD then {
        kind = 1
        first = count * 4 + t.first * 2
        n = t.count
      } else {
        kind = 2
        first = p.table.fields[t.first].ty
        n = p.table.fields[t.first].offset
      }
    } else if layout.held p.table i then {
      kind = 4
      first = p.table.fields[t.first].ty
    } else if t.choice > 0 then {
      let variant = p.table.types[t.choice]
      kind = 6
      first = tag_start - start + variant.start * 24
      n = variant.cases
      if t.choice == i then {
        for j in variant.start..variant.start + variant.cases {
          let c = p.table.cases[j]
          let index = tag_start + j * 24
          store pool.bytes index c.tag
          store pool.bytes (index + 8) (u32 c.extent)
          store pool.bytes (index + 12) (u32 c.tail)
          store pool.bytes (index + 16) (u32 variant.clear)
          store pool.bytes (index + 20) (u32 p.table.types[p.table.fields[variant.first].ty].size)
        }
      }
    } else if t.shape >= 3 then {
      kind = 5
      first = if t.kind == layout.RECORD then t.stride else p.table.types[p.table.fields[t.first].ty].size
    }
    store pool.bytes pos (u32 t.size)
    store pool.bytes (pos + 4) (u32 first)
    store pool.bytes (pos + 8) (u32 n)
    store pool.bytes (pos + 12) (u32 kind)
  }
  for i in 0..p.table.used {
    let part = p.table.fields[i]
    store pool.bytes (parts + i * 8) (u32 part.ty)
    store pool.bytes (parts + i * 8 + 4) (u32 part.offset)
  }
  true
}
