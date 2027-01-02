-- FN_PARAMS_MAX in lang/check.h, the most cases of a select.
const SELECT_LIMIT int = 32

-- Bytes of the caller's frame for each case of a select, where the runtime
-- keeps the case until SELECT_WAIT ends. At least sizeof(struct offer) in
-- lang/native/coro.c. The retained seed compiles batch.main against this
-- checkout's runtime, so advance the pin before the runtime needs more.
const OFFER int = 48

-- A task's stored tuple result has one complete register per field.
-- The scheduler must know which words point to private stack storage
-- and which words own a handle if the task is discarded.
fn words t ref layout.Table, id int -> bool = {
  let r = t.types[id]
  if r.pack != layout.PACK || r.count < 2 || r.count > 8 || r.size != r.count * 8 then return false
  for i in 0..r.count {
    let field = t.fields[r.first + i]
    if field.offset != 8 * i then return false
    if field.ty != INT && field.ty != CAP && !layout.sequence t field.ty then return false
  }
  true
}

fn fixed_result t ref layout.Table, id int -> bool = {
  let item = t.types[id]
  if item.flat then return (item.kind == layout.VARIANT || item.kind == layout.RECORD) && item.size > 0
  var plan = Drops { }
  owners t id plan && plan.n > 0
}

type OwnerPath = rec
  next int,
  end int,
  base int,
  guard int

type Drop = rec offset int, skip int
type Drops = rec n int, items arr 64 Drop

-- A discarded result needs a drop for each handle. A tag skips its
-- whole subtree when absent, so no inactive payload is ever read.
fn owners t ref layout.Table, id int, plan ref Drops -> bool = {
  let item = t.types[id]
  if item.kind != layout.RECORD || item.shape != 1 || item.pack != 0 then return false
  var path = arr 64 OwnerPath
  if item.optional then plan.n = 1
  path[0] = OwnerPath { item.first, item.first + item.count, 0, plan.n }
  var depth = 1
  while depth > 0 {
    let d = depth - 1
    let i = path[d].next
    if i == path[d].end then {
      let tag = path[d].guard
      if tag > 0 then {
        if plan.n <= tag then return false
        plan.items[tag - 1].skip = plan.n - tag + 1
      }
      depth = d
      continue
    }
    path[d].next = i + 1
    let field = t.fields[i]
    let child = t.types[field.ty]
    if child.flat then continue
    let offset = path[d].base + field.offset
    if offset % 8 != 0 || offset + child.size > item.size || plan.n == plan.items.len then return false
    if field.ty == CAP || child.optional then {
      plan.items[plan.n].offset = offset
      plan.n = plan.n + 1
      if field.ty == CAP then continue
    }
    if child.kind != layout.RECORD || child.shape != 1 || child.pack != 0 || depth == path.len then return false
    path[depth] = OwnerPath { child.first, child.first + child.count, offset, (if child.optional then plan.n else 0) }
    depth = depth + 1
  }
  true
}

type FieldPath = rec next int, end int, base int

-- Derive every attachment position from a validated record layout.
-- Each role takes two bits, writer, reader or opaque capability.
-- Add a third bit only for an optional handle after its tag.
-- A bool beside a required handle has the same layout as an option.
-- Only the checked optional type makes that bool a presence tag.
fn fields t ref layout.Table, x Op, slots ref arr MESSAGE_FIELDS int -> bool = {
  if x.imm <= 0 || x.imm >= TYPE_RADIX * 0x100000 then return false
  let ty = x.imm % TYPE_RADIX
  if !layout.valid t ty then return false
  if ty == CAP then {
    slots[0] = x.imm / TYPE_RADIX
    return (x.id == POST_RECORD || x.id == SEND_RECORD || x.id == RECV_RECORD || x.id == SELECT_EXPECT) && slots[0] >= 1 && slots[0] <= 3
  }
  let item = t.types[ty]
  if item.kind != layout.RECORD || item.size <= 0 || item.size > 4000 then return false
  let packed = x.id == SEND_PACKED || (x.id == SELECT_RECORD || x.id == SELECT_EXPECT) && layout.dynamic t ty
  if packed then {
    if item.shape == 3 then {
      if item.count == 0 || item.size > 4000 - 8 then return false
      let tail = t.types[t.fields[item.first + item.count - 1].ty]
      if tail.kind != layout.SIZED || !t.types[t.fields[tail.first].ty].flat then return false
    } else if item.shape != 2 then return false
  } else if layout.dynamic t ty then return false
  var shape = x.imm / TYPE_RADIX
  if shape >= 5 && shape <= 7 && item.optional && t.fields[item.first + 1].ty == CAP then {
    slots[0] = 8 + shape
    return true
  }
  var n = 0
  var path = arr 64 FieldPath
  path[0] = FieldPath { item.first, item.first + item.count, 0 }
  var depth = 1
  while depth > 0 {
    let d = depth - 1
    let i = path[d].next
    if i == path[d].end then {
      depth = d
      continue
    }
    path[d].next = i + 1
    let f = t.fields[i]
    let child = t.types[f.ty]
    if child.plain then continue
    var offset = path[d].base + f.offset
    var kind = shape % 4
    if f.ty != CAP then {
      if child.optional && t.fields[child.first + 1].ty == CAP then {
        offset = offset + 8
        kind = kind + 4
      } else if child.kind == layout.RECORD && !child.flat && (!layout.dynamic t f.ty || packed && child.shape == 2) then {
        if depth == path.len || offset + child.size > item.size then return false
        path[depth] = FieldPath { child.first, child.first + child.count, offset }
        depth = depth + 1
        continue
      } else {
        if x.id == RECV_RECORD || !child.flat && !packed then return false
        continue
      }
    }
    if n == slots.len || shape % 4 == 0 then return false
    shape = shape / 4
    if offset % 8 != 0 || offset + 8 > item.size then return false
    slots[n] = offset + kind
    n = n + 1
  }
  shape == 0
}

-- Bits 4..23 hold the transfer roles. Each following bit marks a
-- Program instead of Memory at the corresponding opaque grant.
const PROGRAM_BITS int = 0x1000000

fn grants t ref layout.Table, ty int, direction int, slots ref arr MESSAGE_FIELDS int -> bool = {
  if direction < 4 || direction >= PROGRAM_BITS * 1024 || direction % 16 != 4 then return false
  if ty == CAP then {
    slots[0] = 3
    return direction == PROGRAM_BITS + 3 * 16 + 4
  }
  if t.types[ty].kind == layout.SIZED then return direction == 4 && layout.element t ty == BYTE
  let operation = if layout.held t ty then SEND_PACKED else RECV_TYPED
  if !fields t { id = operation, imm = ty + TYPE_RADIX * (direction % PROGRAM_BITS / 16) } slots then return false
  var programs = direction / PROGRAM_BITS
  for slot in slots {
    if programs % 2 != 0 && slot % 4 != 3 then return false
    programs = programs / 2
  }
  true
}

-- A sized byte array carries its length on the data stack. Its
-- wire representation omits that word. A raw gift is either an
-- optional Memory or a checked writer, evaluated before the slice.
fn wire_bytes s ref Check, t ref layout.Table, x Op -> bool = {
  if x.id == SEND_BYTES then {
    return x.ty == BOOL && layout.element t x.imm == BYTE && t.types[x.imm].kind == layout.SIZED && pop s x.imm && pop s CAP
  }
  if x.id == RECV_BYTES then {
    if x.imm == 0 then {
      if !layout.valid t x.ty || t.types[x.ty].kind != layout.SIZED || layout.element t x.ty != BYTE || !pop s UNIT then return false
      let addr = s.stack[s.height]
      return layout.valid t addr && reference t addr x.ty && pop s CAP
    }
    if x.imm < 1 || x.imm > STACKS || !layout.valid t x.ty then return false
    let item = t.types[x.ty]
    if item.kind == layout.SIZED then return layout.element t x.ty == BYTE && pop s CAP
    if item.kind != layout.RECORD || item.count != 2 || t.fields[item.first].ty != BOOL then return false
    let ty = t.fields[item.first + 1].ty
    return layout.element t ty == BYTE && t.types[ty].kind == layout.SIZED && pop s CAP
  }
  if x.id != SEND_RAW || x.imm < 0 || x.imm >= 3 * TYPE_RADIX || x.ty != BOOL then return false
  let ty = x.imm % TYPE_RADIX
  if !layout.valid t ty then return false
  if x.imm / TYPE_RADIX == 2 then {
    if ty != CAP then return false
  } else {
    let opt = t.types[ty]
    if opt.kind != layout.RECORD || opt.count != 2 || opt.size != 16 then return false
    if t.fields[opt.first].ty != BOOL || t.fields[opt.first + 1].ty != CAP then return false
  }
  pop s STR && pop s ty && pop s CAP
}

-- Each variable child is a bare array of transferable elements.
-- A variant may have different array tails in different arms.
fn sized t ref layout.Table, ty int -> bool = {
  if !layout.valid t ty then return false
  let item = t.types[ty]
  if item.shape != 3 || item.kind != layout.RECORD && item.kind != layout.VARIANT then return false
  for i in item.first..item.first + item.count {
    let child = t.types[t.fields[i].ty]
    if child.flat then continue
    if child.kind != layout.SIZED || !t.types[t.fields[child.first].ty].flat then return false
  }
  true
}

-- A local buffer uses the same length and payload as a record with
-- a zero-byte prefix. It remains in the cell's private channel arena.
fn local_size t ref layout.Table, ty int -> bool = {
  if !layout.valid t ty then return false
  if t.types[ty].kind != layout.GROW then return sized t ty
  let elem = t.types[layout.element t ty]
  elem.flat && elem.size > 0 && elem.size <= 4000
}

fn packed t ref layout.Table, ty int -> bool = {
  var slots = arr MESSAGE_FIELDS int
  return layout.valid t ty && t.types[ty].shape == 2 && fields t { id = SEND_PACKED, imm = ty } slots
}

fn sized_call s ref Check, t ref layout.Table, x Op -> bool = {
  if x.id == SEND_SIZED then return x.ty == BOOL && local_size t x.imm && pop s x.imm && pop s CAP
  let ty = x.imm % TYPE_RADIX
  let dest = if x.id == RECV_PACKED then x.imm / TYPE_RADIX % TYPE_RADIX else x.imm / TYPE_RADIX
  if x.id == SEND_ARRAY || x.id == SELECT_ARRAY || x.id == RECV_ARRAY then {
    if !layout.valid t ty || t.types[ty].kind != layout.SIZED then return false
    let item = t.types[layout.element t ty]
    if !item.flat || item.size < 1 || item.size > 4000 then return false
    if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != codec.MARKER then return false
    s.height = s.height - 1
    if x.id == SEND_ARRAY || x.id == SELECT_ARRAY then return x.imm == ty && x.ty == (if x.id == SELECT_ARRAY then UNIT else BOOL) && pop s ty && pop s CAP
  }
  if dest < 1 || dest > STACKS || !layout.valid t x.ty then return false
  if x.id == RECV_ARRAY then {
    if t.types[x.ty].kind != layout.SIZED && t.types[x.ty].kind != layout.RECORD then return false
  } else if x.id == WAIT_TASK then {
    if !packed t ty && !sized t ty then return false
  } else if x.id == RECV_PACKED then {
    var slots = arr MESSAGE_FIELDS int
    let roles = x.imm / TYPE_RADIX / TYPE_RADIX
    if !fields t { id = SEND_PACKED, imm = roles * TYPE_RADIX + ty } slots then return false
    if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != codec.MARKER then return false
    s.height = s.height - 1
  } else if !local_size t ty then return false
  if x.ty != ty then {
    let result = t.types[x.ty]
    if result.kind != layout.RECORD || result.count != 2 || t.fields[result.first].ty != BOOL then return false
    if t.fields[result.first + 1].ty != ty || t.fields[result.first + 1].offset != 8 then return false
  }
  pop s CAP
}

fn packet t ref layout.Table, x Op -> bool = {
  if !layout.valid t x.ty || !layout.valid t x.imm then return false
  let opt = t.types[x.ty]
  if opt.kind != layout.RECORD || opt.count != 2 || t.fields[opt.first].ty != BOOL || t.fields[opt.first + 1].ty != x.imm then return false
  packet_record t x.imm
}

fn packet_record t ref layout.Table, ty int -> bool = {
  let msg = t.types[ty]
  if msg.kind != layout.RECORD || msg.size != 4024 || msg.count != 3 || t.fields[msg.first].ty != INT then return false
  let gift = t.types[t.fields[msg.first + 1].ty]
  if gift.kind != layout.RECORD || gift.count != 2 || t.fields[gift.first].ty != BOOL || t.fields[gift.first + 1].ty != CAP then return false
  let bytes = t.fields[msg.first + 2].ty
  t.types[bytes].kind == layout.ARRAY && layout.element t bytes == BYTE && t.types[bytes].size == 4000
}

-- A select checks a message before its arm receives it. The two must
-- describe the same type, but nothing here compares them. The receive
-- stays safe without that, as it checks each message itself. An arm with
-- a wrong or missing description loses messages, or is chosen for one
-- that its receive refuses. The slots are checked with the roles.
-- A larger record needs no schema, since no message has its size.
fn expected s ref Check, t ref layout.Table, x Op -> bool = {
  let ty = x.imm % TYPE_RADIX
  let form = x.imm / TYPE_RADIX % TYPE_RADIX
  let roles = x.imm / TYPE_RADIX / TYPE_RADIX
  if x.ty != UNIT || x.imm <= 0 || form > 2 || !layout.valid t ty then return false
  if form == 2 then return roles == 0 && packet_record t ty
  if form == 1 then {
    if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != codec.MARKER then return false
    s.height = s.height - 1
  }
  let item = t.types[ty]
  if item.kind == layout.SIZED then {
    let elem = t.types[layout.element t ty]
    return roles == 0 && elem.flat && elem.size >= 1 && elem.size <= 4000 && (form == 1 || layout.element t ty == BYTE)
  }
  if roles == 0 && item.flat && !layout.dynamic t ty then return (layout.aggregate t ty || scalar ty) && item.size >= 1 && item.size <= 65536 - 8 && form == 1 == (item.size <= 4000)
  if item.shape == 2 && form == 0 then return false
  var slots = arr MESSAGE_FIELDS int
  fields t { id = SELECT_EXPECT, imm = roles * TYPE_RADIX + ty } slots
}

fn valid s ref Check, t ref layout.Table, x Op -> bool = {
  if x.id == MAIL_PREFETCH then return x.ty == BOOL && x.imm == 2 && pop s INT && pop s CAP
  if x.id == MAIL_SUBMIT then return x.ty == INT && x.imm == 2 && pop s STR && pop s CAP
  if x.id == MAIL_SHARE then return x.ty == INT && x.imm == 3 && pop s CAP && pop s STR && pop s CAP
  if x.id == MAIL_MANY then {
    if x.ty != BOOL || x.imm != 4 || !pop s UNIT then return false
    let ty = s.stack[s.height]
    if t.types[ty].kind != layout.VIEW || layout.element t ty != INT then return false
    return pop s INT && pop s STR && pop s CAP
  }
  if x.id == RECV_PACKET then return packet t x && pop s CAP
  if x.id == MAIL_VALID then return x.ty == BOOL && x.imm == 1 && pop s CAP
  if x.id == LEND || x.id == WAIT_LOAN then return x.imm == 1 && x.ty == (if x.id == LEND then CAP else UNIT) && pop s CAP
  if x.id == SELECT_SIZED then return x.ty == UNIT && local_size t x.imm && pop s x.imm && pop s CAP
  if x.id == SEND_ARRAY || x.id == SELECT_ARRAY || x.id == RECV_ARRAY || x.id == RECV_PACKED || x.id == SEND_SIZED || x.id == RECV_SIZED then return sized_call s t x
  if x.id >= SEND_BYTES && x.id <= SEND_RAW then return wire_bytes s t x
  if x.id == FIXED_CHANNEL || x.id == ARRAY_CHANNEL || x.id == SIZED_CHANNEL || x.id == PACKED_CHANNEL then {
    let ty = x.imm % TYPE_RADIX
    if !layout.valid t ty || !layout.valid t x.ty then return false
    let elem = t.types[ty]
    if x.imm != ty then {
      if x.id != FIXED_CHANNEL || elem.kind != layout.RECORD then return false
      var slots = arr MESSAGE_FIELDS int
      if !fields t x slots then return false
    } else if x.id == PACKED_CHANNEL then {
      if !packed t x.imm then return false
    } else if x.id == SIZED_CHANNEL then {
      if !local_size t x.imm then return false
    } else if x.id == ARRAY_CHANNEL then {
      if elem.kind != layout.SIZED then return false
      let entry = t.types[layout.element t x.imm]
      if !entry.flat || entry.size < 1 || entry.size > 4000 then return false
    } else if !elem.flat || elem.size < 1 || elem.size > 65536 - 8 || x.imm == INT then return false
    let pair = t.types[x.ty]
    return pair.kind == layout.RECORD && pair.count == 2 && t.fields[pair.first].ty == CAP && t.fields[pair.first + 1].ty == CAP && pop s INT
  }
  if x.id == POST_RECORD || x.id == SEND_RECORD || x.id == RECV_RECORD || x.id == SELECT_RECORD || x.id >= RECV_FLAT && x.id <= SEND_PACKED then {
    let ty = x.imm % TYPE_RADIX
    if !layout.valid t ty then return false
    let payload = t.types[ty]
    if x.id == SELECT_RECORD && ty != BOOL && ty != U32 && payload.kind != layout.RECORD && payload.kind != layout.VARIANT && payload.kind != layout.ARRAY then return false
    if payload.flat && payload.size > 4000 then {
      if x.imm != ty || layout.dynamic t ty || !layout.aggregate t ty || payload.size > 65536 - 8 then return false
      if x.id != SEND_RECORD && x.id != RECV_RECORD then return false
    } else if payload.flat && (x.id == POST_RECORD || x.id == SEND_RECORD || x.id == RECV_FLAT || x.id == SELECT_RECORD) then {
      if x.imm != ty || layout.dynamic t ty || !layout.aggregate t ty && !scalar ty || payload.size < 1 || payload.size > 4000 then return false
    } else {
      var slots = arr MESSAGE_FIELDS int
      if x.id == RECV_FLAT || !fields t x slots then return false
    }
    if x.id == SELECT_RECORD then return x.ty == UNIT && pop s ty && pop s CAP
    if x.id == POST_RECORD || x.id == SEND_RECORD || x.id == SEND_PACKED then return x.ty == BOOL && pop s ty && pop s CAP
    if x.id == RECV_FLAT || x.id == RECV_TYPED then {
      if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != codec.MARKER then return false
      s.height = s.height - 1
    }
    let result = t.types[x.ty]
    return result.kind == layout.RECORD && result.count == 2 && t.fields[result.first].ty == BOOL && t.fields[result.first + 1].ty == ty && pop s CAP
  }
  if x.id == WAIT_TASK && layout.valid t x.ty && t.types[x.ty].shape >= 2 && x.imm >= TYPE_RADIX then return sized_call s t x
  if x.id == WAIT_TASK && layout.valid t x.ty && t.types[x.ty].shape >= 3 then {
    let result = t.types[x.ty]
    if x.imm < 1 || x.imm > STACKS then return false
    if result.kind == layout.SIZED then return pop s CAP
    if result.kind != layout.RECORD || result.count != 2 then return false
    let field = t.fields[result.first + 1]
    return t.fields[result.first].ty == BOOL && t.types[field.ty].kind == layout.SIZED && pop s CAP
  }
  if x.id == YIELD_TASK then return x.ty == UNIT && x.imm == 0
  if x.id == SEND_WORD then return x.ty == BOOL && x.imm == 2 && pop s INT && pop s CAP
  if x.id == SELECT_START then return x.ty == UNIT && x.imm == 2 && pop s BOOL && pop s INT
  if x.id == SELECT_END then return x.ty == UNIT && x.imm >= 1 && x.imm <= 3 && pop s CAP && pop s CAP
  if x.id == SELECT_EXPECT then return expected s t x
  if x.id == SELECT_TYPED then return x.ty == UNIT && x.imm >= 1 && x.imm <= 1 + STACKS && pop s CAP
  if x.id == SELECT_RECV || x.id == SELECT_CELL || x.id == SELECT_CAP then return x.ty == UNIT && x.imm == 1 && pop s CAP
  if x.id == SELECT_SEND then return x.ty == UNIT && x.imm == 2 && pop s INT && pop s CAP
  if x.id == SELECT_UNTIL then return x.ty == UNIT && x.imm == 2 && pop s INT && pop s BOOL
  if x.id == SELECT_WAIT then return x.ty == INT && x.imm == 0
  if x.id == SELECT_SENT then return x.ty == BOOL && x.imm == 0
  if x.imm != (if x.id == SELECT_RECEIVED then 0 else 1) || !layout.valid t x.ty then return false
  if x.id == WAIT_TASK && x.ty == BOOL then return pop s CAP
  let item = t.types[x.ty]
  if item.kind != layout.RECORD || item.count != 2 then return false
  if x.id == WAIT_TASK && t.fields[item.first].ty == BOOL && fixed_result t t.fields[item.first + 1].ty then return pop s CAP
  if x.id == WAIT_TASK && item.size == 2 then return t.fields[item.first].ty == BOOL && t.fields[item.first + 1].ty == BOOL && pop s CAP
  if item.size != 16 then return false
  let a = t.fields[item.first].ty
  let b = t.fields[item.first + 1].ty
  if x.id == SPLIT_MAILBOX then return a == CAP && b == CAP && pop s CAP
  if x.id == CHANNEL_PAIR || x.id == WIRE_CHANNEL then return a == CAP && b == CAP && pop s INT
  if x.id == SELECT_RECEIVED then return a == BOOL && b == INT
  if x.id == WAIT_TASK && a == BOOL && b == CAP then return pop s CAP
  (x.id == WAIT_CELL || x.id == WAIT_TASK || x.id == RECV_WORD) && a == BOOL && b == INT && pop s CAP
}

-- Only compiler-discovered child entries may be selected at boot.
-- The low nibble counts argument words. Successive nibbles encode
-- int (0), u32 (12), byte (11), bool (14), or Bedrock's entry kind for each attachment.
-- One argument (15) can be a fixed byte array or a record with endpoints.
-- Store the shape plus one so a zero-argument entry is still marked.
fn child s ref Check, p ref Program, x Op -> bool = {
  let item = p.table.types[x.ty]
  if item.kind != layout.RECORD || item.size != 16 || item.count != 2 then return false
  if p.table.fields[item.first].ty != BOOL || p.table.fields[item.first + 1].ty != CAP then return false
  if x.op == SPAWN_PROG || x.op == SPAWN_PREPARED then {
    if x.id == UNIT then {
      if x.imm != 0 && (x.imm != 1 && x.imm != 2 || !pop s CAP) then return false
    } else {
      var slots = arr MESSAGE_FIELDS int
      if !layout.valid p.table x.id || !grants p.table x.id x.imm slots || !pop s x.id then return false
    }
    if !pop s STR then return false
    if x.op == SPAWN_PREPARED then return pop s CAP
    if !pop s UNIT then return false
    let digest = p.table.types[s.stack[s.height]]
    return digest.kind == layout.ARRAY && digest.size == 32 && p.table.fields[digest.first].ty == BYTE
  }
  if x.id <= 1 || x.id > p.count then return false
  let sig = ref p.functions[x.id]
  if sig.result != UNIT || sig.n > 8 || x.imm < 0 || x.imm >= 2 * CHILD_NAMED || x.imm % 16 != sig.n then return false
  if sig.child != 0 && sig.child != x.imm + 1 then return false
  var shape = x.imm % CHILD_NAMED / 16
  var aggregate = false
  for i in 0..sig.n {
    let kind = shape % 16
    if kind == 15 then {
      let member = p.table.types[sig.params[i]]
      if aggregate || sig.params[i] != sig.arg_type || member.size <= 0 || member.size > 4000 - (sig.n - 1) * 8 then return false
      aggregate = true
      if member.kind == layout.ARRAY then {
        if layout.element p.table sig.arg_type != BYTE || sig.arg_roles != 0 then return false
      } else {
        var slots = arr MESSAGE_FIELDS int
        if !fields p.table { id = RECV_TYPED, imm = sig.arg_type + sig.arg_roles * TYPE_RADIX } slots then return false
        for slot in slots { if slot % 4 == 3 then return false }
      }
    } else if kind == 0 || kind == 12 || kind == 11 || kind == 14 then {
      if sig.params[i] != (if kind == 0 then INT else if kind == 12 then U32 else if kind == 11 then BYTE else BOOL) then return false
    } else {
      if kind != 1 && kind != 2 && kind != 3 && kind != 7 && kind != 9 && kind != 10 && kind != 13 then return false
      if sig.params[i] != CAP then return false
    }
    if !pop s sig.params[sig.n - 1 - i] then return false
    shape = shape / 16
  }
  if aggregate != (sig.arg_shape != 0) || shape != 0 || x.imm >= CHILD_NAMED && !pop s STR then return false
  sig.child = x.imm + 1
  true
}

-- Registration is contiguous. Only the optional endpoint projection
-- can branch. Every arm registers at the same depth, even a disabled one.
-- offers includes the final wait so zero always means outside the group.
-- What a message must satisfy directly follows the offer it belongs to.
fn sequence s ref Check, data str, i int, x Op -> bool = {
  let id = if x.op == BUILTIN then x.id else 0
  let offered = s.offered
  s.offered = id == SELECT_TYPED || id == SELECT_CAP || offered && x.op == MESSAGE_SCHEMA
  if id == SELECT_START then {
    if i < 2 || s.offers != 0 then return false
    let n = read data (i - 2)
    let d = read data (i - 1)
    if n.op != LITERAL || n.ty != INT || n.imm < 0 || n.imm > SELECT_LIMIT || d.op != LITERAL || d.ty != BOOL || n.imm == 0 && d.imm == 0 then return false
    s.offers = n.imm + 1
    s.level = s.depth
    s.selected = false
  } else if id == SELECT_RECORD || id == SELECT_SIZED || id == SELECT_ARRAY || id >= SELECT_CELL && id <= SELECT_CAP || id >= SELECT_RECV && id <= SELECT_WAIT || id == SELECT_TYPED then {
    if s.offers == 0 || s.level != s.depth || id == SELECT_WAIT != (s.offers == 1) then return false
    s.offers = s.offers - 1
    s.selected = s.offers == 0
  } else if id == SELECT_EXPECT then return offered && s.level == s.depth else if s.offers != 0 then {
    return x.op == MESSAGE_SCHEMA || x.op == LITERAL || x.op == LOCAL || x.op == FIELD || x.op == PRESENT || x.op == IF || s.depth > s.level && (x.op == ELSE || x.op == ENDIF)
  } else if id == SELECT_SENT || id == SELECT_RECEIVED then return s.selected
  true
}
