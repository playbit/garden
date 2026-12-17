-- Serialize the validated part of the layout used to walk slice fields
-- at run time. Only type IDs, offsets and element sizes enter the binary.
fn prepare obj ref arm64.object.File, p ref input.Program, pool ref ssa.Pool -> bool = {
  use arm64.object
  var count = layout.FIRST
  var needed = false
  for i in layout.FIRST..p.table.types.len {
    let t = p.table.types[i]
    if t.kind != 0 then count = i + 1
    if layout.held p.table i || t.kind == layout.RECORD && t.shape >= 3 then needed = true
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
  let end = parts + p.table.used * 8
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
