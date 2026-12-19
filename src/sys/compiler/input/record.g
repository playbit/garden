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

fn replica s ref Check, t ref layout.Table, x Op -> bool = {
  let id = x.id
  let n = x.imm
  if id == REPLICA_USAGE || id == REPLICA_ROOT then {
    let r = t.types[x.ty]
    if r.kind != layout.RECORD || r.size != 16 || r.count != 2 || t.fields[r.first].ty != INT then return false
    if id == REPLICA_ROOT then return t.fields[r.first + 1].ty == U64 && n == 2 && bytes.writable s t && pop s STR
    return t.fields[r.first + 1].ty == INT && n == 1 && pop s STR
  }
  if x.ty != INT then return false
  if id == REPLICA_FLUSH then return n == 0
  if id == REPLICA_LIMITS || id == REPLICA_RETIRE then return n == 1 && pop s STR
  if id == REPLICA_WRITE then return n == 2 && pop s STR && pop s STR
  if id == REPLICA_READ then return n == 2 && bytes.writable s t && pop s STR
  if id == REPLICA_OPEN then return n == 3 && pop s BOOL && bytes.writable s t && pop s STR
  id == REPLICA_PUBLISH && n == 3 && pop s STR && pop s U64 && pop s UNIT && reference t s.stack[s.height] CAP
}

fn session s ref Check, t ref layout.Table, x Op -> bool = {
  let id = x.id
  let n = x.imm
  if id == KVTS_CANCEL || id == REPLICA_UNWATCH then return x.ty == UNIT && n == 0
  if !layout.valid t x.ty then return false
  if id == REPLICA_ADAPT then return x.ty == CAP && n == 1 && pop s CAP
  if id == INSTANCE_CHANGES then return x.ty == CAP && n == 0
  let r = t.types[x.ty]
  if id == REPLICA_IDENTIFY then {
    if r.kind != layout.RECORD || r.count != 2 || t.fields[r.first].ty != BOOL then return false
    let ty = t.fields[r.first + 1].ty
    return t.types[ty].kind == layout.ARRAY && t.types[ty].size == 16 && layout.element t ty == BYTE && n == 1 && pop s CAP
  }
  if id == REPLICA_RESTRICT then return memory.optional_cap t x.ty && n == 1 && pop s CAP
  if id == KVTS_NEXT then {
    if r.kind != layout.RECORD || r.size != 16 || r.count != 2 || t.fields[r.first].ty != INT then return false
    return t.fields[r.first + 1].ty == INT && n == 1 && bytes.writable s t
  }
  if x.ty != INT then return false
  if id == KVTS_BEGIN then return n == 1 && pop s BOOL
  if id == KVTS_RESET || id == KVTS_INSERT || id == KVTS_PULL || id == KVTS_FEED then return n == 1 && pop s STR
  if id == KVTS_SNAPSHOT then return n == 2 && pop s BOOL && pop s STR
  if id == KVTS_SELECTED then return n == 3 && pop s BOOL && pop s STR && pop s UNIT && reference t s.stack[s.height] CAP
  id == REPLICA_SELECTED && n == 2 && bytes.writable s t && pop s UNIT && reference t s.stack[s.height] CAP
}
