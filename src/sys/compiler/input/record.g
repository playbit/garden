-- Record operations use the runtime's fixed signatures. Three return
-- tuples, whose second field doubles as an output buffer at the call.
fn valid s ref Check, table ref layout.Table, op Op -> bool = {
  let id = op.id
  let t = op.ty
  let n = op.imm
  if !layout.valid table t then return false
  if id == RECORD_HASH || id == RECORD_GRANT || id == RECORD_MAP || id == MAIL_OFFER then {
    let item = table.types[t]
    if item.kind != layout.RECORD || item.count != 2 || table.fields[item.first].ty != INT then return false
    let part = table.fields[item.first + 1].ty
    if id == RECORD_MAP then return part == STR && n == 2 && pop s INT && pop s CAP
    let payload = table.types[part]
    if id == RECORD_HASH then {
      if payload.kind != layout.ARRAY || table.fields[payload.first].ty != BYTE || table.fields[payload.first].offset != 32 then return false
      return n == 3 && pop s INT && pop s INT && pop s STR
    }
    if payload.kind != layout.RECORD || payload.count != 2 || table.fields[payload.first].ty != BOOL || table.fields[payload.first + 1].ty != CAP then return false
    if id == MAIL_OFFER then return n == 2 && pop s STR && pop s CAP
    return n == 1 && pop s STR
  }
  if t != INT then return false
  if id == RECORD_MOUNT then return n == 1 && pop s CAP
  if id == RECORD_STAGE || id == RECORD_RETRY then return n == 1 && pop s INT
  if id == RECORD_EDIT then return n == 3 && pop s STR && pop s INT && pop s INT
  if id == RECORD_EDIT_READ then return n == 3 && bytes.writable s table && pop s INT && pop s INT
  if id == RECORD_ADOPT then return n == 2 && pop s INT && pop s INT
  if id == RECORD_WRITE then return n == 2 && pop s STR && pop s INT
  if id == RECORD_READ then return n == 3 && bytes.writable s table && pop s INT && pop s STR
  if id == RECORD_HASH_STEP then return n == 5 && bytes.writable s table && pop s INT && pop s INT && pop s STR && pop s INT
  (id == RECORD_FINISH || id == RECORD_PUBLISH || id == RECORD_DROP) && n == 1 && pop s STR
}
