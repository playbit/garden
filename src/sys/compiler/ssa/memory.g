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

fn device f ref Func, s ref Builder, symbol int, id int, count int, size int, offset int, clear int, move int -> bool = {
  if id == input.INPUT_CARET then return invoke f s symbol 7 BOOL
  if id == input.DISPLAY_MAP then return invoke f s symbol 2 input.STR
  if id == input.DISPLAY_FRAMES || id == input.INPUT_EVENTS then {
    put s (aggregate.literal f s 0)
    return invoke f s symbol 1 input.CAP
  }
  if size == 0 || offset == 0 then return false
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst 0 size clear move then return false
  put s (aggregate.address f s dst offset)
  if !invoke f s symbol (count + 1) BOOL then return false
  aggregate.store_value f s dst (take s)
  put s dst
  true
}

fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let id = op.id
  if id >= input.DISPLAY_INFO && id <= input.INPUT_CARET then {
    var size = 0
    var offset = 0
    if id == input.DISPLAY_INFO || id == input.DISPLAY_PRESENT then {
      let opt = p.table.types[op.ty]
      size = opt.size
      offset = p.table.fields[opt.first + 1].offset
    }
    return device f s p.builtin[id] id op.imm size offset p.clear p.move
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
  var stride = 0
  if op.id == input.OBJ_NEW || op.id == input.OBJ_OPEN then {
    let ty = op.imm % input.TYPE_RADIX
    stride = if layout.sequence p.table ty then p.table.types[layout.element p.table ty].size else p.table.types[ty].stride
  }
  child_with f s p.builtin[op.id] op stride
}

fn child_with f ref Func, s ref Builder, fnid int, op input.Op, stride int -> bool = {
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
  put s (aggregate.literal f s stride)
  if fresh then put s value else {
    value = aggregate.slot f s 16
    put s value
  }
  if !invoke f s fnid 6 input.UNIT then return false
  if !fresh then put s value
  true
}

-- Create the receiving endpoints once before the application can
-- ask for a stream. Subsequent calls with zero retrieve its handle.
fn startup f ref Func, s ref Builder, builtin ref arr input.BUILTINS int -> str = {
  for id in input.DISPLAY_FRAMES..input.INPUT_EVENTS + 1 {
    if builtin[id] != 0 then {
      put s (aggregate.literal f s 1)
      if !invoke f s builtin[id] 1 input.UNIT then return "device startup"
    }
  }
  if builtin[input.INSTANCE_CHANGES] != 0 then {
    put s (aggregate.literal f s 1)
    if !invoke f s builtin[input.INSTANCE_CHANGES] 1 input.UNIT then return "instance changes startup"
  }
  ""
}

fn management id int -> bool = id >= input.INPUT_WRITE && id <= input.INSTANCE_SPACES || id >= input.INSTANCE_CHANGES && id <= input.SPACE_WRITE

fn manage f ref Func, s ref Builder, symbol int, id int, unpack bool -> bool = {
  if id == input.INSTANCE_CHANGES then {
    put s (aggregate.literal f s 0)
    return invoke f s symbol 1 input.CAP
  }
  if id == input.SPACE_WRITE || id == input.INSTANCE_SPACES then {
    if !holder.unpack_with f s unpack (s.count - 1) then return false
  }
  if id == input.INSTANCE_IDENTITY || id == input.INSTANCE_SPACES then {
    let identity = id == input.INSTANCE_IDENTITY
    let dst = aggregate.slot f s (if identity then 16 else 40)
    put s dst
    if !invoke f s symbol (if identity then 1 else 3) input.UNIT then return false
    put s dst
    return true
  }
  let count = if id == input.INSTANCE_INSPECT then 5 else if id == input.INPUT_WRITE then 2 else 3
  invoke f s symbol count INT
}
