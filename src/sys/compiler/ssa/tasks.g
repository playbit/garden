-- Spawn copies the register arguments into the new context. Its
-- entry address is a relocation against the actual private function.
fn start f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  var args = arr 4 int
  for i in 0..op.imm { args[op.imm - i - 1] = take s }
  put s (emit f s { op = ENTRY, ty = PTR, imm = op.id })
  for a in args { put s (if a == 0 then aggregate.literal f s 0 else a) }
  invoke f s p.newtask 5 input.CAP
}

fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let symbol = p.builtin[op.id]
  if op.id >= input.SELECT_START && op.id <= input.SELECT_WAIT then return invoke f s symbol op.imm op.ty
  if op.id == input.YIELD_TASK || op.id == input.SEND_WORD then return invoke f s symbol op.imm op.ty
  if op.ty == BOOL then {
    put s (aggregate.literal f s 0)
    return invoke f s symbol (op.imm + 1) BOOL
  }
  let dst = aggregate.slot f s 16
  let payload = aggregate.address f s dst 8
  if op.id == input.CHANNEL_PAIR then {
    if !invoke f s symbol 1 input.STR then return false
    let tx = take s
    aggregate.store_value f s dst tx
    aggregate.store_value f s payload s.extra[s.count]
  } else {
    aggregate.store_value f s payload (aggregate.literal f s 0)
    put s payload
    if !invoke f s symbol (op.imm + 1) BOOL then return false
    aggregate.store_value f s dst (take s)
  }
  put s dst
  true
}
