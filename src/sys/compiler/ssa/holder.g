-- Small slices stay in two words through phis, calls and returns. Give
-- operations needing a pointer a private snapshot in the current frame.
fn unpack f ref Func, s ref Builder, p ref input.Program, i int -> bool = {
  unpack_with f s p.unpack i
}

fn unpack_with f ref Func, s ref Builder, symbol int, i int -> bool = {
  if symbol == 0 then return true
  if i < 0 || i >= s.count || s.extra[i] == 0 then return false
  putwide s s.stack[i] s.extra[i]
  put s (aggregate.slot f s 16)
  if !invoke f s symbol 2 input.STR then return false
  let ptr = take s
  s.stack[i] = ptr
  s.extra[i] = s.extra[s.count]
  true
}

fn descriptor f ref Func, s ref Builder, p ref input.Program, ty int = {
  put s (emit f s { op = DATA, ty = PTR, imm = p.desc })
  put s (aggregate.literal f s ty)
}

fn place f ref Func, s ref Builder, p ref input.Program, ty int, dest int, src int -> bool = {
  if dest > input.STACKS then {
    let ptr = aggregate.mapped f s p dest
    if src == 0 then {
      if !clear f s p ptr ty then return false
    } else if !store_part f s p ptr ty src 0 then return false
    put s ptr
    return true
  }
  local f s p.desc p.place ty (dest - 1) src
}

fn local f ref Func, s ref Builder, desc int, symbol int, ty int, slot int, src int -> bool = {
  put s (emit f s { op = DATA, ty = PTR, imm = desc })
  put s (aggregate.literal f s ty)
  put s (aggregate.home f s slot)
  put s (if src == 0 then aggregate.literal f s 0 else src)
  aggregate.claim f s symbol 4 ty
}

-- Assignment through a reference preserves the destination stack.
fn assign_with f ref Func, s ref Builder, desc int, symbol int, ty int, addr int, src int -> bool = {
  put s (emit f s { op = DATA, ty = PTR, imm = desc })
  put s (aggregate.literal f s ty)
  put s addr
  put s src
  invoke f s symbol 4 input.UNIT
}

fn keep_slice f ref Func, s ref Builder, symbol int, addr int, first int, second int, stride int -> bool = {
  if second == 0 || stride == 0 then return false
  put s addr
  putwide s first second
  put s (aggregate.literal f s stride)
  invoke f s symbol 3 input.UNIT
}

fn store_part f ref Func, s ref Builder, p ref input.Program, addr int, ty int, first int, second int -> bool = {
  if layout.slice p.table ty then {
    return keep_slice f s p.keep addr first second p.table.types[layout.element p.table ty].size
  }
  if layout.dynamic p.table ty then { return assign_with f s p.desc p.assign ty addr first }
  aggregate.assign f s p addr ty first second
}

fn load_part f ref Func, s ref Builder, p ref input.Program, addr int, ty int -> bool = {
  if layout.slice p.table ty then {
    put s addr
    return invoke f s p.borrow 1 input.STR
  }
  aggregate.fetch f s p.table addr ty
  true
}

fn clear f ref Func, s ref Builder, p ref input.Program, ptr int, ty int -> bool = {
  put s ptr
  put s (aggregate.literal f s 0)
  put s (aggregate.literal f s (layout.zero_size p.table ty))
  invoke f s p.clear 3 input.UNIT
}

fn construct f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  if op.op == input.BEGIN_MAKE then {
    if op.id > 0 then {
      if !place f s p op.ty op.id 0 then return false
      s.ordinals[s.count - 1] = 0
    } else if op.imm == 0 then {
      if s.count == 0 || !clear f s p s.stack[s.count - 1] op.ty then return false
      s.ordinals[s.count - 1] = 1
    } else {
      if s.count == 0 then return false
      let index = s.count - 1
      let t = p.table.types[s.pending[index]]
      let field = p.table.fields[t.first + op.imm - 1]
      let dst = aggregate.address f s s.stack[index] field.offset
      if !clear f s p dst op.ty then return false
      put s dst
      s.ordinals[s.count - 1] = 1
    }
    s.pending[s.count - 1] = op.ty
    return true
  }
  if op.op == input.END_MAKE then {
    if s.count == 0 then return false
    if s.ordinals[s.count - 1] != 0 then { let _ = take s }
    return true
  }
  if s.count < 2 then return false
  let target = s.stack[s.count - 2]
  let field = p.table.fields[p.table.types[op.imm].first + op.id - 1]
  let addr = aggregate.address f s target field.offset
  if op.ty != field.ty && p.table.types[field.ty].source == op.ty then return store_part f s p addr field.ty (take s) 0
  if op.ty != field.ty then return copy_slice f s p addr field.ty
  let value = take s
  store_part f s p addr op.ty value s.extra[s.count]
}

fn copy_slice f ref Func, s ref Builder, p ref input.Program, addr int, ty int -> bool = {
  copy_tail f s p.unpack p.stackcopy addr p.table.types[layout.element p.table ty].size
}

fn copy_tail f ref Func, s ref Builder, unpack_symbol int, stackcopy int, addr int, stride int -> bool = {
  if stride <= 0 || !unpack_with f s unpack_symbol (s.count - 1) then return false
  let src = take s
  let n = s.extra[s.count]
  put s addr
  put s src
  put s n
  put s (aggregate.literal f s stride)
  put s (aggregate.literal f s 0)
  invoke f s stackcopy 5 input.UNIT
}

fn room f ref Func, s ref Builder, split int, header int, n int, stride int -> bool = {
  put s header
  put s n
  put s (aggregate.literal f s stride)
  if !invoke f s split 3 BOOL then return false
  let ok = take s
  guard f s ok true 48
  true
}

-- A holder's destination is selected before the value is built. A
-- nested call may grow the buffer, in which case the outer push fails.
fn push_op f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  if op.op == input.BEGIN_PUSH then {
    if !begin_push f s p.split p.clear p.table.types[op.ty].size (layout.zero_size p.table op.ty) then return false
    s.pending[s.count - 1] = op.ty
    return true
  }
  let src = if op.id == 1 then take s else 0
  let slot = take s
  let header = take s
  let old = s.extra[s.count]
  if src != 0 && !store_part f s p slot (layout.element p.table op.imm) src 0 then return false
  end_push f s header slot old
  true
}

fn begin_push f ref Func, s ref Builder, split int, clear_symbol int, stride int, size int -> bool = {
  let header = take s
  let n = aggregate.read f s header INT
  if !room f s split header n stride then return false
  let base = aggregate.address f s header 8
  let slot = emit f s { op = NEXT, ty = PTR, a = base, b = n, imm = stride }
  if size != 0 then {
    put s slot
    put s (aggregate.literal f s 0)
    put s (aggregate.literal f s size)
    if !invoke f s clear_symbol 3 input.UNIT then return false
  }
  putwide s header n
  put s slot
  true
}

fn end_push f ref Func, s ref Builder, header int, slot int, old int = {
  let n = aggregate.read f s header INT
  guard f s (emit f s { op = EQ, ty = BOOL, a = old, b = n }) true 47
  let next = sum f s n (aggregate.literal f s 1)
  aggregate.store_value f s header next
  put s slot
}
