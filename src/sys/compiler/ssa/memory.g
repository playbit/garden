fn acquire f ref Func, s ref Builder, callee int, id int, size int, offset int -> bool = {
  if !invoke f s callee 1 input.CAP then return false
  let handle = take s
  let zero = emit f s { op = CONST, ty = input.CAP }
  let ok = emit f s { op = NE, ty = BOOL, a = handle, b = zero }
  if id == input.CAP_CLONE then {
    guard f s ok true id
    put s handle
  } else {
    let dst = aggregate.slot f s size
    aggregate.store_value f s dst ok
    aggregate.store_value f s (aggregate.address f s dst offset) handle
    put s dst
  }
  return true
}

fn drop_handle f ref Func, s ref Builder, callee int -> bool = {
  if !invoke f s callee 1 BOOL then return false
  let ok = take s
  guard f s ok true input.CAP_DROP
  true
}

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
    let opt = p.table.types[op.ty]
    return acquire f s p.builtin[id] id opt.size (if id == input.CAP_CLONE then 0 else p.table.fields[opt.first + 1].offset)
  }
  if id >= input.MEM_MAP && id <= input.MAP_SLICE then {
    let stride = p.table.types[layout.element p.table op.ty].size
    put s (aggregate.literal f s stride)
    put s (aggregate.literal f s (id - input.MEM_MAP))
    return invoke f s p.builtin[input.MEM_MAP] 3 input.STR
  }
  if id == input.CAP_DROP then return drop_handle f s p.builtin[id]
  invoke f s p.builtin[id] op.imm op.ty
}

fn child f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let fnid = p.builtin[op.id]
  if op.id == input.OBJ_REF then return invoke f s fnid 1 op.ty
  let root = aggregate.literal f s (op.imm / input.TYPE_RADIX)
  let ty = op.imm % input.TYPE_RADIX
  if op.id == input.OBJ_MOVE then {
    let dst = take s
    let src = take s
    put s root
    put s src
    put s (aggregate.literal f s ty)
    put s dst
    return invoke f s fnid 4 input.UNIT
  }
  let schema = take s
  let len = s.extra[s.count]
  let fresh = op.id == input.OBJ_NEW
  var value = if fresh then take s else 0
  let field = take s
  if fresh && input.scalar ty then {
    let tmp = aggregate.slot f s 8
    aggregate.store_value f s tmp value
    value = tmp
  }
  put s root
  put s field
  putwide s schema len
  put s (aggregate.literal f s ty)
  let item = p.table.types[ty]
  let stride = if layout.sequence p.table ty then p.table.types[layout.element p.table ty].size else item.stride
  put s (aggregate.literal f s stride)
  if fresh then put s value else {
    value = aggregate.slot f s 16
    put s value
  }
  if !invoke f s fnid 6 input.UNIT then return false
  if !fresh then put s value
  true
}
