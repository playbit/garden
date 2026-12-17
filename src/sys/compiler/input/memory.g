-- A handle is an opaque scalar. Only the checker may introduce one
-- from a builtin result or a holder. Its sole literal is the moved state.
fn valid s ref Check, table ref layout.Table, op Op -> bool = {
  let t = op.ty
  let n = op.imm
  let id = op.id
  if t != UNIT && !layout.valid table t then return false
  if id == MEM_READ then return n == 3 && t == BOOL && bytes.writable s table && pop s INT && pop s CAP
  if id == MEM_WRITE then return n == 3 && t == BOOL && pop s STR && pop s INT && pop s CAP
  if n != 1 then return false
  if id == TRY_CREATE || id == TRY_MAP then return t == UNIT && pop s BOOL
  let item = table.types[t]
  if id == MEM_CREATE then {
    if item.kind != layout.RECORD || item.count != 2 || !pop s INT then return false
    return table.fields[item.first].ty == BOOL && table.fields[item.first + 1].ty == CAP
  }
  if !pop s CAP then return false
  if id == MEM_SIZE then return t == INT
  if id == CAP_CLONE then return t == CAP
  if id == CAP_DROP then return t == UNIT
  let elem = layout.element table t
  if !table.types[elem].plain then return false
  if id == MAP_SLICE then return t == STR || item.kind == layout.SLICE
  item.kind == layout.VIEW && (id == MAP_TYPED || id == MEM_MAP && elem == BYTE)
}
