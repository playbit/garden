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

-- Source placement omits the inline size of a dynamic record.
-- The runtime wants the prefix up to its counted tail, plus the
-- stride of a single tail element. Keep the descriptor format
-- shared with the checked backend.
fn from_source obj ref arm64.object.File, pool ref ssa.Pool, catalog ref ssa.source.Catalog, t ref types.Table, tree ref types.Source, fields slice u32, imports ref ssa.source.Imports -> bool = {
  var p = input.Program { }
  layout.primitives p.table
  var i = layout.FIRST
  while i < catalog.count {
    let id = int catalog.order[i]
    let item = t.items[id]
    let row = ref p.table.types[i]
    row.first = p.table.used
    row.shape = 1
    if item.kind == types.Named then {
      if tree.nodes[int tree.nodes[int item.a].a].kind != parse.Record || id >= t.layouts.len then return false
      let info = t.layouts[id]
      if info.state < placement.COMPLETE || info.flags & placement.NONPLAIN - 1 != 0 || item.count == 0 then return false
      row.kind = layout.RECORD
      row.shape = int info.shape + 1
      row.count = int item.count
      if row.count > p.table.fields.len - p.table.used then return false
      for j in 0..row.count {
        let field = fields[int item.first + j]
        let child = instance.outer t field
        let ty = ssa.source.remember catalog t field
        if ty == 0 || int child.plain >= t.layouts.len then return false
        let part = t.layouts[int child.plain]
        let width = if instance.stack_sequence child.kind then 8 else int part.alignment
        if width == 0 then return false
        let offset = layout.round row.size width
        p.table.fields[p.table.used] = layout.Field { ty, offset, width }
        p.table.used = p.table.used + 1
        row.size = offset + int part.size
      }
      if info.shape == placement.FIXED then row.size = int info.size
    } else {
      if p.table.used == p.table.fields.len then return false
      row.count = 1
      let ty = ssa.source.remember catalog t item.a
      if ty == 0 then return false
      let child = instance.outer t item.a
      let width = if ty < layout.FIRST then p.table.types[ty].alignment else if instance.stack_sequence child.kind || ssa.source.tail_record t child then 8 else if int child.plain < t.layouts.len then int t.layouts[int child.plain].alignment else 0
      var count = 0
      match item.kind {
        types.Ref => {
          row.kind = layout.REF
          row.size = 8
        }
        types.View => {
          row.kind = layout.VIEW
          row.size = 16
        }
        types.Array | types.Buffer => {
          row.kind = if item.kind == types.Array then layout.SIZED else layout.GROW
          row.shape = if item.kind == types.Array then 3 else 4
        }
        types.Fixed | types.Bound => {
          row.kind = if item.kind == types.Fixed then layout.ARRAY else layout.BUFFER
          row.size = ssa.source.inline_size imports tree t item
          count = int item.b
        }
        _ => return false
      }
      p.table.fields[p.table.used] = layout.Field { ty, count, width }
      p.table.used = p.table.used + 1
    }
    i = i + 1
  }
  if !layout.finish p.table (catalog.count - layout.FIRST) then return false
  if !prepare obj p pool then return false
  imports.desc = p.desc
  imports.place = p.place
  imports.unpack = p.unpack
  imports.range = p.range
  p.place != 0
}
