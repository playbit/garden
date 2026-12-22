-- The descriptor names the encoded value, separate from its arr byte
-- or optional result. A holder also carries its field-walk table.
-- An inline encode owns the last field of the pending constructor.
fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let ty = op.imm % input.TYPE_RADIX
  let dest = op.imm / input.TYPE_RADIX
  let item = p.table.types[ty]
  let decode = op.id == input.DECODE
  let schema = take s
  let length = s.extra[s.count]
  if decode && !holder.unpack f s p (s.count - 1) then return false
  let value = take s
  let second = s.extra[s.count]
  var result = 0
  if dest > 0 then {
    if !aggregate.stack f s p op.ty dest (-1) then return false
    result = take s
  } else if !decode then {
    let parent = p.table.types[s.pending[s.count - 1]]
    let tail = p.table.fields[parent.first + parent.count - 1]
    result = aggregate.address f s s.stack[s.count - 1] tail.offset
  } else {
    result = aggregate.slot f s p.table.types[op.ty].size
    if !aggregate.transfer f s p op.ty result 0 then return false
  }
  putwide s schema length
  if decode then {
    putwide s value second
    let field = p.table.fields[p.table.types[op.ty].first + 1]
    put s (aggregate.address f s result field.offset)
  } else {
    if input.scalar ty then {
      let tmp = aggregate.slot f s item.size
      aggregate.store_value f s tmp value
      put s tmp
    } else put s value
    put s result
    let size = if layout.sequence p.table ty then p.table.types[layout.element p.table ty].size else item.stride
    put s (aggregate.literal f s (if item.choice != 0 then 1 else size))
  }
  put s (aggregate.literal f s item.size)
  if item.shape == 2 || item.choice != 0 then holder.descriptor f s p ty else {
    let zero = aggregate.literal f s 0
    put s zero
    put s zero
  }
  finish f s p.builtin[op.id] decode result
}

fn finish f ref Func, s ref Builder, symbol int, decode bool, result int -> bool = {
  if !invoke f s symbol (if decode then 6 else 7) (if decode then BOOL else INT) then return false
  let ok = take s
  if decode then aggregate.store_value f s result ok else {
    let one = aggregate.literal f s 1
    guard f s (emit f s { op = GE, ty = BOOL, a = ok, b = one }) true 49
    guard f s (emit f s { op = LE, ty = BOOL, a = ok, b = one }) true 50
  }
  put s result
  true
}
