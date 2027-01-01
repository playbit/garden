-- Read-only byte arguments can use the packed slice representation.
-- Writable views already carry a data pointer and element count.
fn unpack_args f ref Func, s ref Builder, packed bool, id int -> bool = {
  if !packed then return true
  if id == input.READ_BYTES || id == input.ATOMIC_LOAD || id == input.BLIT || id == input.SHA || id == input.AES then {
    if !holder.unpack_with f s packed (s.count - 1) then return false
    if id == input.AES && !holder.unpack_with f s packed (s.count - 2) then return false
  }
  true
}

-- The final argument is the view. Its creation can depend on effects of
-- evaluating the offset and each stored operand, including buffer growth.
fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let id = op.id
  if !unpack_args f s p.unpack id then return false
  if id == input.BLIT then return blit f s p.move
  if id >= input.SHA && id <= input.GHASH then {
    return fixed_call f s p.builtin[id] id op.imm p.table.types[op.ty].size
  }
  if id == input.FENCE then {
    fence f s
    return true
  }
  let ty = if id == input.WRITE_BYTES || id == input.ATOMIC_STORE || id == input.ATOMIC_CAS then op.imm else op.ty
  let size = p.table.types[ty].size
  if id == input.WRITE_BYTES then {
    let ptr, value, _ = address f s id size
    fence f s
    return aggregate.assign f s p ptr ty value 0
  }
  access f s id ty op.ty size
  true
}

-- The runtime writes a fixed array at the final argument.
fn fixed_call f ref Func, s ref Builder, symbol int, id int, count int, size int -> bool = {
  let dst = aggregate.slot f s size
  put s dst
  let aes = id == input.AES
  if !invoke f s symbol (count + 1) (if aes then I32 else input.UNIT) then return false
  if aes then {
    let ok = take s
    let zero = emit f s { op = CONST, ty = I32 }
    guard f s (emit f s { op = NE, ty = BOOL, a = ok, b = zero }) true id
  }
  put s dst
  return true
}

fn blit f ref Func, s ref Builder, move int -> bool = {
  let src = take s
  let len = s.extra[s.count]
  let dst = take s
  let n = s.extra[s.count]
  guard f s (emit f s { op = EQ, ty = BOOL, a = n, b = len }) true input.BLIT
  put s dst
  put s src
  put s n
  invoke f s move 3 input.UNIT
}

fn address f ref Func, s ref Builder, id int, size int -> int, int, int = {
  let base = take s
  let len = s.extra[s.count]
  let next = if id == input.ATOMIC_CAS then take s else 0
  let value = if id == input.READ_BYTES || id == input.ATOMIC_LOAD then 0 else take s
  let off = take s
  guard f s (emit f s { op = FITS, ty = BOOL, a = off, b = len, imm = size }) true id
  let ptr = emit f s { op = BYTEADDR, ty = PTR, a = base, b = off, imm = size }
  return ptr, value, next
}

fn access f ref Func, s ref Builder, id int, ty int, output int, size int = {
  let ptr, value, next = address f s id size
  if id == input.READ_BYTES then {
    put s (aggregate.read f s ptr ty)
    return
  }
  if size > 1 then guard f s (emit f s { op = ALIGNED, ty = BOOL, a = ptr, imm = size }) true (id + 16)
  let result = emit f s { op = ALOAD + id - input.ATOMIC_LOAD, ty = (if output == input.UNIT then MEM else output), a = ptr, b = value, c = next, d = s.path.slots[0], imm = ty }
  if output == input.UNIT then s.path.slots[0] = result else {
    s.path.slots[0] = emit f s { op = MEMRESULT, ty = MEM, a = result }
    put s result
  }
}

fn fence f ref Func, s ref Builder = {
  s.path.slots[0] = emit f s { op = BARRIER, ty = MEM, d = s.path.slots[0] }
}

fn atomic op int -> bool = op >= ALOAD && op <= ACAS

fn valid f ref Func, v Value -> bool = {
  if f.entry != 0 || f.values[v.d].ty != MEM then return false
  if v.op == BARRIER then return v.ty == MEM && v.a == 0 && v.b == 0 && v.c == 0
  let ptr = f.values[v.a]
  if ptr.ty != PTR || !input.integer v.imm then return false
  if !f.proven && (ptr.op != BYTEADDR || ptr.imm != input.width v.imm / 8) then return false
  if v.op == ALOAD then return v.ty == v.imm && v.b == 0 && v.c == 0
  if f.values[v.b].ty != v.imm then return false
  if v.op == ACAS then return v.ty == BOOL && f.values[v.c].ty == v.imm
  v.c == 0 && v.ty == (if v.op == ASTORE then MEM else v.imm)
}
