-- Serialize the validated part of the layout used to walk slice fields
-- at run time. Only type IDs, offsets and element sizes enter the binary,
-- and of a record's fields only those that lead to a slice.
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
        for j in t.first..t.first + t.count {
          let ty, offset = leads p.table j
          if ty == 0 then continue
          let index = parts + (t.first + n) * 8
          store pool.bytes index (u32 ty)
          store pool.bytes (index + 4) (u32 offset)
          n = n + 1
        }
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
  true
}

-- Where a field leads to slices, or type zero if it holds none. Go straight
-- to the only such field of a record in it, since the runtime walks this
-- for every element that it copies.
fn leads t ref layout.Table, field int -> int, int = {
  var id = field
  var offset = 0
  loop {
    let part = t.fields[id]
    offset = offset + part.offset
    if layout.slice t part.ty then return part.ty, offset
    let item = t.types[part.ty]
    if item.shape != 2 then return 0, 0
    if item.kind != layout.RECORD then return part.ty, offset
    var only = -1
    for i in item.first..item.first + item.count {
      let ty = t.fields[i].ty
      if !layout.slice t ty && t.types[ty].shape != 2 then continue
      if only >= 0 then return part.ty, offset
      only = i
    }
    if only < 0 then return 0, 0
    id = only
  }
}

-- Source placement omits the inline size of a dynamic record.
-- The runtime wants the prefix up to its counted tail, plus the
-- stride of a single tail element. Keep the descriptor format
-- shared with the checked backend.
fn from_source obj ref arm64.object.File, pool ref ssa.Pool, catalog ref ssa.source.Catalog, t ref types.Table, tree ref types.Source, fields slice u32, imports ref ssa.source.Imports, plans view ssa.source.TaskPlan -> bool = {
  var p = input.Program { }
  layout.primitives p.table
  var i = layout.FIRST
  while i < catalog.count {
    use ssa.source
    let id = int catalog.order[i]
    let original = t.items[id]
    let packed = original.kind == types.Packed
    let item = if packed then instance.outer t original.a else original
    let row = ref p.table.types[i]
    if packed then row.source = source.remember catalog t original.a
    row.first = p.table.used
    row.shape = 1
    if item.kind == types.Named || item.kind == types.Tuple || item.kind == types.Optional then {
      if id >= t.layouts.len then return false
      let info = t.layouts[id]
      if info.state < placement.COMPLETE || info.parts != 0 && item.kind != types.Tuple && item.kind != types.Optional then return false
      let option = item.kind == types.Optional
      if info.flags & placement.HANDLE != 0 then {
        if info.shape != placement.FIXED && item.kind != types.Named && !(option && info.shape == placement.HELD) then return false
        row.optional = option && info.shape == placement.FIXED && info.parts == 0
      }
      let tag = if option then input.BOOL else source.enum_tag tree item
      let variant = !option && tag != 0
      let sized = variant && info.shape >= placement.SIZED
      if variant && !sized && info.shape != placement.FIXED then return false
      row.kind = if variant then layout.VARIANT else layout.RECORD
      if info.parts != 0 then row.pack = if option then layout.OPTIONAL_PACK else layout.PACK
      row.shape = int info.shape + 1
      row.count = if option then 1 else int item.count
      if tag != 0 then {
        if p.table.used == p.table.fields.len then return false
        p.table.fields[p.table.used] = layout.Field { tag, 0, p.table.types[tag].alignment }
        p.table.used = p.table.used + 1
        row.size = p.table.types[tag].size
      }
      if sized then {
        row.start = p.table.tags
        var arm = tree.nodes[int tree.nodes[int item.a].a].a
        var first = p.table.used
        while arm != 0 {
          if p.table.tags == p.table.cases.len then return false
          let v = tree.nodes[int arm]
          let count = int (boot.count tree v.a)
          p.table.cases[p.table.tags] = layout.Case { tag = source.variant_tag tree v, first = first, count = count }
          p.table.tags = p.table.tags + 1
          row.cases = row.cases + 1
          first = first + count
          arm = v.next
        }
      }
      if row.count > p.table.fields.len - p.table.used then return false
      for j in 0..row.count {
        let field = if option then item.a else fields[int item.first + j]
        let child = instance.outer t field
        let ty = source.remember catalog t field
        if ty == 0 || int child.plain >= t.layouts.len then return false
        let part = t.layouts[int child.plain]
        let width = if child.kind == types.Packed then int t.layouts[int (instance.outer t child.a).plain].alignment else if instance.stack_sequence child.kind || part.shape >= placement.SIZED then 8 else int part.alignment
        if width == 0 then return false
        var offset = layout.round row.size width
        if variant then {
          let size, pos, _ = source.field_layout imports tree t item (u32 j + 1)
          if size == 0 then return false
          offset = pos
        }
        if item.kind == types.Tuple && child.kind == types.Slice then row.borrowed = true
        p.table.fields[p.table.used] = layout.Field { ty, offset, width }
        p.table.used = p.table.used + 1
        if row.pack != 0 && part.shape != placement.FIXED then {
          if part.shape < placement.SIZED then return false
          row.size = offset + 8
          continue
        }
        row.size = offset + int part.size
        if part.shape >= placement.SIZED && source.optional_array t child then row.size = offset + 8
        if part.shape >= placement.SIZED && child.kind == types.Named then {
          let extent, _, _ = source.field_layout imports tree t child t.items[int child.plain].count
          if extent < 8 then return false
          row.size = if source.enum_tag tree child != 0 then offset else offset + extent - 8
        }
      }
      if tag != 0 then row.count = row.count + 1
      if row.pack != 0 then row.size = layout.round row.size 8 else if packed then row.size = 0 else if info.shape < placement.SIZED || sized then row.size = int info.size
    } else if item.kind == types.Object then {
      if p.table.used == p.table.fields.len then return false
      row.kind = layout.ARRAY
      row.count = 1
      row.size = 16
      p.table.fields[p.table.used] = layout.Field { input.U64, 2, 8 }
      p.table.used = p.table.used + 1
    } else if item.kind == types.Prog then {
      if p.table.used == p.table.fields.len then return false
      row.kind = layout.ARRAY
      row.count = 1
      row.size = 32
      p.table.fields[p.table.used] = layout.Field { input.BYTE, 32, 1 }
      p.table.used = p.table.used + 1
    } else {
      if p.table.used == p.table.fields.len then return false
      row.count = 1
      let ty = source.remember catalog t item.a
      if ty == 0 then return false
      let child = instance.outer t item.a
      let width = if ty < layout.FIRST then p.table.types[ty].alignment else if instance.stack_sequence child.kind || source.stack_record t child then 8 else if int child.plain < t.layouts.len then int t.layouts[int child.plain].alignment else 0
      var count = 0
      match item.kind {
        types.Ref => {
          row.kind = layout.REF
          row.size = 8
        }
        types.View | types.Slice => {
          row.kind = if item.kind == types.View then layout.VIEW else layout.SLICE
          row.size = 16
        }
        types.Array | types.Buffer => {
          row.kind = if item.kind == types.Array then layout.SIZED else layout.GROW
          row.shape = if item.kind == types.Array then 3 else 4
        }
        types.Fixed | types.Bound => {
          row.kind = if item.kind == types.Fixed then layout.ARRAY else layout.BUFFER
          if id >= t.layouts.len || t.layouts[id].state < placement.COMPLETE then return false
          row.size = int t.layouts[id].size
          row.shape = int t.layouts[id].shape + 1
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
  for j in 0..plans.len {
    if plans[j].owned_result == 0 then continue
    let data = ssa.tasks.drop_data p.table pool plans[j].owned_result
    if data <= 0 then return false
    plans[j].drops = data
  }
  if catalog.tuples then {
    imports.table = p.table
    imports.tuple_part = arm64.object.symbol obj "app_tuple_part"
  }
  if !catalog.needed then return true
  p.builtin[input.SEND_SIZED] = imports.builtin[input.SEND_SIZED]
  if !prepare obj p pool then return false
  imports.desc = p.desc
  imports.place = p.place
  imports.split = p.split
  imports.reset = p.reset
  imports.assign = p.assign
  imports.keep = p.keep
  imports.borrow = p.borrow
  imports.unpack = p.unpack
  imports.range = p.range
  p.place != 0
}
