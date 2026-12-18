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

fn optional_cap t ref layout.Table, id int -> bool = {
  if !layout.valid t id then return false
  let r = t.types[id]
  r.kind == layout.RECORD && r.count == 2 && r.size == 16 && t.fields[r.first].ty == BOOL && t.fields[r.first + 1].ty == CAP
}

-- A start borrows all options until Bedrock admits the child. The
-- option payload and the structural boot digest are checked separately.
fn start s ref Check, t ref layout.Table, op Op -> bool = {
  let r = t.types[op.ty]
  if r.kind != layout.RECORD || r.count != 3 || r.size != 32 || t.fields[r.first].ty != INT || t.fields[r.first + 1].ty != U64 || !optional_cap t t.fields[r.first + 2].ty then return false
  if !pop s STR || s.height - s.scopes[s.depth].height < 8 then return false
  if op.imm != 0 then {
    let ty = op.imm % TYPE_RADIX
    if !layout.valid t s.stack[s.height - 1] then return false
    let item = t.types[s.stack[s.height - 1]]
    if !layout.valid t ty || item.kind != layout.RECORD || item.count != 2 || t.fields[item.first].ty != BOOL then return false
    let field = t.fields[item.first + 1]
    if field.offset != 8 || field.ty != ty then return false
    s.height = s.height - 1
    let arg = t.types[ty]
    if arg.kind == layout.SIZED then {
      if op.imm != ty || layout.element t ty != BYTE then return false
    } else {
      var slots = arr MESSAGE_FIELDS int
      if !tasks.fields t { id = (if arg.shape == 2 then SEND_PACKED else SEND_RECORD), imm = op.imm } slots then return false
    }
  }
  if s.height - s.scopes[s.depth].height < 8 then return false
  for _ in 0..2 {
    if !optional_cap t s.stack[s.height - 1] then return false
    s.height = s.height - 1
  }
  if !pop s INT || !optional_cap t s.stack[s.height - 1] then return false
  s.height = s.height - 1
  pop s INT && pop s CAP && pop s STR && pop s CAP
}

-- Trust the device payload only as a plain value of its ABI size.
fn device s ref Check, table ref layout.Table, op Op -> bool = {
  if !layout.valid table op.ty then return false
  if op.id == INPUT_WRITE then return op.ty == INT && op.imm == 2 && pop s STR && pop s CAP
  if op.id == INSTANCE_IDENTITY then {
    let data = table.types[op.ty]
    return op.imm == 0 && data.kind == layout.ARRAY && data.size == 16 && layout.element table op.ty == BYTE
  }
  if op.id == SPACE_READ || op.id == SPACE_WRITE then {
    if op.ty != INT || op.imm != 3 then return false
    if op.id == SPACE_READ then {
      if !bytes.writable s table then return false
    } else if !pop s STR then return false
    return pop s INT && pop s CAP
  }
  if op.id == CACHE_ASSETS then {
    if op.ty != INT || op.imm != 4 || !pop s INT || !pop s UNIT || !optional_cap table s.stack[s.height] then return false
    return pop s INT && pop s CAP
  }
  if op.id == CACHE_READ then {
    let r = table.types[op.ty]
    if r.kind != layout.RECORD || r.count != 2 || r.size != 24 || table.fields[r.first].ty != INT || !optional_cap table table.fields[r.first + 1].ty then return false
    if op.imm != 1 || !pop s UNIT then return false
    let id = s.stack[s.height]
    return layout.valid table id && table.types[id].kind == layout.ARRAY && table.types[id].size == 32 && layout.element table id == BYTE
  }
  if op.id == INSTANCE_START then return start s table op
  if op.id == INSTANCE_STOP then return op.ty == INT && op.imm == 3 && pop s U64 && pop s INT && pop s CAP
  if op.id == INSTANCE_SPACES then {
    let r = table.types[op.ty]
    if r.kind != layout.RECORD || r.count != 3 || r.size != 40 || table.fields[r.first].ty != INT then return false
    if !optional_cap table table.fields[r.first + 1].ty || !optional_cap table table.fields[r.first + 2].ty then return false
    return op.imm == 2 && pop s STR && pop s CAP
  }
  if op.id == INSTANCE_PUBLISH then {
    if op.ty != INT || op.imm != 7 || s.height - s.scopes[s.depth].height < 7 || !optional_cap table s.stack[s.height - 1] then return false
    s.height = s.height - 1
    for _ in 0..3 {
      let id = s.stack[s.height - 1]
      if !layout.valid table id then return false
      let hash = table.types[id]
      if hash.kind != layout.ARRAY || hash.size != 32 || layout.element table id != BYTE then return false
      s.height = s.height - 1
    }
    return pop s INT && pop s CAP && pop s CAP
  }
  if op.id == INSTANCE_INSPECT then {
    if op.ty != INT || op.imm != 5 || !bytes.writable s table then return false
    return pop s U64 && pop s U64 && pop s U32 && pop s CAP
  }
  if op.id == INPUT_CARET then {
    if op.ty != BOOL || op.imm != 7 then return false
    for _ in 0..4 { if !pop s F32 then return false }
    return pop s U32 && pop s U32 && pop s CAP
  }
  if op.id == DISPLAY_FRAMES || op.id == INPUT_EVENTS then {
    if op.ty != CAP || !layout.valid table op.imm then return false
    let elem = table.types[op.imm]
    return elem.kind == layout.RECORD && elem.flat && elem.size == (if op.id == DISPLAY_FRAMES then 24 else 240)
  }
  if op.id != DISPLAY_INFO && !pop s INT then return false
  if !pop s CAP then return false
  let item = table.types[op.ty]
  if op.id == DISPLAY_MAP then return op.imm == 2 && item.kind == layout.VIEW && layout.element table op.ty == BYTE
  if item.kind != layout.RECORD || item.count != 2 || table.fields[item.first].ty != BOOL then return false
  let payload = table.fields[item.first + 1].ty
  if op.id == DISPLAY_PRESENT then return op.imm == 2 && payload == INT
  let mode = table.types[payload]
  op.imm == 1 && mode.kind == layout.RECORD && mode.plain && mode.size == 40
}

fn owner s ref Check, p ref Program, root int -> bool = {
  if root < 1 || root > p.ng || p.globals[root].schema == 0 || p.globals[root].space != 0 then return false
  if !pop s UNIT then return false
  let ty = s.stack[s.height]
  if !layout.valid p.table ty then return false
  let item = p.table.types[ty]
  item.kind == layout.ARRAY && item.size == 16 && layout.element p.table ty == U64
}

fn child s ref Check, p ref Program, op Op -> bool = {
  if op.id == OBJ_REF then return op.imm == 1 && layout.valid p.table op.ty && p.table.types[op.ty].kind == layout.REF && pop s CAP
  if op.imm < 0 then return false
  let root = op.imm / TYPE_RADIX
  let ty = op.imm % TYPE_RADIX
  if op.id == OBJ_MOVE then return op.ty == UNIT && owner s p ty && owner s p root
  if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != codec.MARKER then return false
  s.height = s.height - 1
  if !layout.valid p.table ty || ty == CAP then return false
  let item = p.table.types[ty]
  if !item.plain && item.shape < 3 || layout.held p.table ty || item.choice != 0 then return false
  if op.id == OBJ_NEW then return op.ty == UNIT && pop s ty && owner s p root
  optional_cap p.table op.ty && owner s p root
}
