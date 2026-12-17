-- Only fixed word messages and task results in this increment.
fn valid s ref Check, t ref layout.Table, x Op -> bool = {
  if x.id == YIELD_TASK then return x.ty == UNIT && x.imm == 0
  if x.id == SEND_WORD then return x.ty == BOOL && x.imm == 2 && pop s INT && pop s CAP
  if x.imm != 1 || !layout.valid t x.ty then return false
  if x.id == WAIT_TASK && x.ty == BOOL then return pop s CAP
  let item = t.types[x.ty]
  if item.kind != layout.RECORD || item.size != 16 || item.count != 2 then return false
  let a = t.fields[item.first].ty
  let b = t.fields[item.first + 1].ty
  if x.id == CHANNEL_PAIR then return a == CAP && b == CAP && pop s INT
  (x.id == WAIT_TASK || x.id == RECV_WORD) && a == BOOL && b == INT && pop s CAP
}
