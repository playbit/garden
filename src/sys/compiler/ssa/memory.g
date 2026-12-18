fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let id = op.id
  if id == input.INPUT_CARET then return invoke f s p.builtin[id] 7 BOOL
  if id == input.DISPLAY_MAP then return invoke f s p.builtin[id] 2 input.STR
  if id == input.DISPLAY_FRAMES || id == input.INPUT_EVENTS then {
    put s (aggregate.literal f s 0)
    return invoke f s p.builtin[id] 1 input.CAP
  }
  if id == input.DISPLAY_INFO || id == input.DISPLAY_PRESENT then {
    let opt = p.table.types[op.ty]
    let dst = aggregate.slot f s opt.size
    if !aggregate.transfer f s p op.ty dst 0 then return false
    put s (aggregate.address f s dst p.table.fields[opt.first + 1].offset)
    if !invoke f s p.builtin[id] (op.imm + 1) BOOL then return false
    aggregate.store_value f s dst (take s)
    put s dst
    return true
  }
  if id == input.TRY_CREATE || id == input.TRY_MAP then {
    let ok = take s
    guard f s ok true (if id == input.TRY_MAP then 46 else id)
    return true
  }
  if id == input.MEM_CREATE || id == input.CAP_CLONE then {
    if !invoke f s p.builtin[id] 1 input.CAP then return false
    let handle = take s
    let zero = emit f s { op = CONST, ty = input.CAP }
    let ok = emit f s { op = NE, ty = BOOL, a = handle, b = zero }
    if id == input.CAP_CLONE then {
      guard f s ok true id
      put s handle
    } else {
      let opt = p.table.types[op.ty]
      let dst = aggregate.slot f s opt.size
      aggregate.store_value f s dst ok
      aggregate.store_value f s (aggregate.address f s dst p.table.fields[opt.first + 1].offset) handle
      put s dst
    }
    return true
  }
  if id >= input.MEM_MAP && id <= input.MAP_SLICE then {
    let stride = p.table.types[layout.element p.table op.ty].size
    put s (aggregate.literal f s stride)
    put s (aggregate.literal f s (id - input.MEM_MAP))
    return invoke f s p.builtin[input.MEM_MAP] 3 input.STR
  }
  if id == input.CAP_DROP then {
    if !invoke f s p.builtin[id] 1 BOOL then return false
    let ok = take s
    guard f s ok true id
    return true
  }
  invoke f s p.builtin[id] op.imm op.ty
}
