-- These signatures refer to the resolved layout IDs. Check both the
-- element and mutability of every view passed to a writable operation.
fn writable s ref Check, table ref layout.Table -> bool = {
  if !pop s UNIT then return false
  let ty = s.stack[s.height]
  table.types[ty].kind == layout.VIEW && layout.element table ty == BYTE
}

-- For stores and compare-and-swap the result type doesn't identify
-- the value's type, so those operations carry its ID in imm.
fn valid s ref Check, table ref layout.Table, op Op -> bool = {
  let id = op.id
  let t = op.ty
  let n = op.imm
  if t != UNIT && !layout.valid table t then return false
  if id == WALLTIME then return t == INT && n == 0
  if id == RANDOM || id == ERASE then return t == (if id == ERASE then UNIT else BOOL) && n == 1 && writable s table
  if id == BLIT then return t == UNIT && n == 2 && pop s STR && writable s table
  if id >= SHA && id <= GHASH then {
    if table.types[t].kind != layout.ARRAY then return false
    let field = table.fields[table.types[t].first]
    if id == GHASH then return field.ty == U64 && field.offset == 2 && n == 4 && pop s U64 && pop s U64 && pop s U64 && pop s U64
    if field.ty != BYTE || !pop s STR then return false
    if id == SHA then return field.offset == 32 && n == 1
    return field.offset == 16 && n == 2 && pop s STR
  }
  if id == FENCE then return t == UNIT && n == 0
  if id == READ_BYTES || id == ATOMIC_LOAD then return n == 2 && (integer t || id == READ_BYTES && floating t) && pop s STR && pop s INT
  if !writable s table then return false
  if id == ATOMIC_ADD || id == ATOMIC_SWAP then return n == 3 && integer t && pop s t && pop s INT
  if id == ATOMIC_CAS then return t == BOOL && integer n && pop s n && pop s n && pop s INT
  if id == ATOMIC_STORE then return t == UNIT && integer n && pop s n && pop s INT
  id == WRITE_BYTES && t == UNIT && layout.valid table n && (scalar n || layout.aggregate table n) && pop s n && pop s INT
}
