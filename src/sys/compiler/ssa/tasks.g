-- Read-only pairs of byte offset and skip distance follow the count.
-- A zero distance marks a handle. The scheduler never needs type data.
fn drop_data table ref layout.Table, pool ref Pool, result int -> int = {
  var list = input.tasks.Drops { }
  let item = table.types[result]
  if result == input.CAP then list.n = 1 else if item.pack == layout.PACK then {
    for i in 0..item.count {
      let field = table.fields[item.first + i]
      if field.ty == input.CAP then {
        list.items[list.n].offset = field.offset
        list.n = list.n + 1
      }
    }
  } else if !item.flat && item.kind == layout.RECORD && item.shape == 1 then {
    if !input.tasks.owners table result list then return -1
  }
  if list.n == 0 then return 0
  let pos = layout.round pool.n 4
  let end = pos + 4 + list.n * 8
  extend pool (end - pool.n)
  store pool.bytes pos (u32 list.n)
  for i in 0..list.n {
    store pool.bytes (pos + 4 + i * 8) (u32 list.items[i].offset)
    store pool.bytes (pos + 8 + i * 8) (u32 list.items[i].skip)
  }
  pool.n = end
  pos + 1
}

fn drops f ref Func, s ref Builder, data int -> int = {
  if data < 0 then return 0
  if data == 0 then return aggregate.literal f s 0
  emit f s { op = DATA, ty = PTR, imm = data - 1 }
}

-- Spawn copies the register arguments into the new context. Its
-- entry address is a relocation against the actual private function.
-- A result header has a hidden result pointer in the next free argument
-- register. A positive stride identifies a variable-size result.
-- Only literals can outlive the spawning task without a copy.
-- A single register argument fits in the last free argument
-- register of the spawn helper. Other arguments need separate
-- binding, including any copy into the new task's stack.
fn start f ref Func, s ref Builder, p ref input.Program, pool ref Pool, op input.Op -> bool = {
  let sig = ref p.functions[op.id]
  let result = sig.result
  var slots = sig.n
  for i in 0..sig.n { if sig.params[i] == input.STR then slots = slots + 1 }
  let owners = drops f s (drop_data p.table pool result)
  if owners == 0 then return false
  var stride = 0
  if p.table.types[result].kind == layout.SIZED then stride = p.table.types[layout.element p.table result].size
  if layout.aggregate p.table result then stride = -(slots + 1)
  let direct = sig.n == 1 && slots == 1 && !layout.dynamic p.table sig.params[0] && !layout.aggregate p.table sig.params[0]
  let first = if direct then take s else aggregate.literal f s 0
  let header = p.table.types[result]
  let task = launch f s p.newtask op.id first owners stride header.size sig.stack_size
  if task == 0 then return false
  if header.shape == 2 || header.shape == 3 && header.kind != layout.SIZED then {
    put s task
    holder.descriptor f s p result
    if !invoke f s p.taskholder 3 input.UNIT then return false
  }
  if header.parts > 0 then for i in 0..header.count {
    let ty = p.table.fields[header.first + i].ty
    if !layout.sequence p.table ty then continue
    put s task
    put s (aggregate.literal f s i)
    put s (aggregate.literal f s p.table.types[layout.element p.table ty].size)
    if !invoke f s p.taskpart 3 input.UNIT then return false
  }
  if !direct then for i in 0..sig.n {
    let j = sig.n - i - 1
    let value = take s
    let ty = sig.params[j]
    let array = p.table.types[ty].kind == layout.SIZED
    if ty == input.STR then {
      if f.values[value].op != DATA then return false
      let length = s.extra[s.count]
      slots = slots - 1
      if !bind_word f s p.taskarg task slots length 0 then return false
    }
    slots = slots - 1
    if !array && layout.dynamic p.table ty then {
      if !bind_record f s p.taskrecord task slots value p.desc ty then return false
      continue
    }
    let width = if array then p.table.types[layout.element p.table ty].size else if layout.aggregate p.table ty then -p.table.types[ty].size else 0
    if !bind_word f s p.taskarg task slots value width then return false
  }
  put s task
  true
}

fn bind_record f ref Func, s ref Builder, symbol int, task int, slot int, value int, desc int, ty int -> bool = {
  put s task
  put s (aggregate.literal f s slot)
  put s value
  put s (emit f s { op = DATA, ty = PTR, imm = desc })
  put s (aggregate.literal f s ty)
  aggregate.claim f s symbol 5 input.UNIT
}

fn bind_word f ref Func, s ref Builder, symbol int, task int, slot int, value int, width int -> bool = {
  put s task
  put s (aggregate.literal f s slot)
  put s value
  put s (aggregate.literal f s width)
  if width > 0 then aggregate.claim f s symbol 4 input.UNIT else invoke f s symbol 4 input.UNIT
}

fn launch f ref Func, s ref Builder, symbol int, target int, first int, owners int, stride int, width int, stack_size int -> int = {
  put s (emit f s { op = ENTRY, ty = PTR, imm = target })
  put s (aggregate.literal f s stride)
  put s owners
  put s (aggregate.literal f s (if stride < 0 then width else 0))
  let size = emit f s { op = DATA, ty = PTR, imm = stack_size }
  put s (aggregate.read f s size INT)
  put s first
  if !invoke f s symbol 6 input.CAP then return 0
  take s
}

-- Read the cell's own table first, then just the namespaces named by
-- this entry. The last read ends its snapshot before READY.
fn roots f ref Func, s ref Builder, p ref input.Program, boot int, id int -> bool = {
  if p.rootread == 0 then return true
  let reads = p.functions[id].reads
  for j in 1..p.ng + 1 {
    let g = p.globals[j]
    let left = if j == p.last_root && reads > 1 then -1 else p.last_root - j
    if g.schema != 0 && g.space == 0 && !aggregate.root f s p j true left then return false
  }
  if reads <= 1 then return true
  var last = 0
  for j in 1..p.ng + 1 {
    let space = p.globals[j].space
    if space != 0 && reads & u32 1 << u32 space != 0 then last = j
  }
  if last == 0 then return false
  put s boot
  if !invoke f s p.snapshot 1 input.UNIT then return false
  for j in 1..last + 1 {
    let space = p.globals[j].space
    if space != 0 && reads & u32 1 << u32 space != 0 && !aggregate.root f s p j true (last - j) then return false
  }
  invoke f s p.release_snapshot 0 input.UNIT
}

fn dispatch f ref Func, s ref Builder, symbol int, boot int, id int, sig ref input.Signature, width int, slots ref arr input.MESSAGE_FIELDS int -> bool = {
  put s boot
  put s (aggregate.literal f s id)
  put s (aggregate.literal f s (sig.child - 1))
  put s (emit f s { op = ENTRY, ty = PTR, imm = id })
  put s (emit f s { op = DATA, ty = PTR, imm = sig.child_name })
  if sig.arg_len == 0 then {
    let zero = aggregate.literal f s 0
    putwide s zero zero
    put s zero
  } else {
    putwide s (emit f s { op = DATA, ty = PTR, imm = sig.arg_shape }) (aggregate.literal f s sig.arg_len)
    put s (aggregate.literal f s width)
  }
  attachments f s slots
  put s (aggregate.literal f s (object_kinds slots))
  invoke f s symbol 10 input.BOOL
}

-- Select only an entry supplied by a relocation. A matching child
-- loads its own roots, then takes the ordinary global initializer path.
-- READY invokes the selected function instead of entering main.
fn children f ref Func, s ref Builder, p ref input.Program, boot int -> bool = {
  for id in 2..p.count + 1 {
    let sig = ref p.functions[id]
    if sig.child == 0 then continue
    var slots = arr input.MESSAGE_FIELDS int
    if !child_fields p sig slots then return false
    let width = if sig.arg_len == 0 then 0 else p.table.types[sig.arg_type].size
    if !dispatch f s p.start boot id sig width slots then return false
    if sig.child > input.CHILD_NAMED && p.rootread != 0 then {
      var frame = Frame { }
      branch f s (ref frame) input.UNIT
      if !roots f s p boot id then return false
      other f s (ref frame)
      join f s (ref frame)
    } else {
      let _ = take s
    }
  }
  if p.rootread == 0 then return true
  put s boot
  if !invoke f s p.is_root 1 input.BOOL then return false
  var outer = Frame { }
  branch f s (ref outer) input.UNIT
  if !roots f s p boot 1 then return false
  other f s (ref outer)
  join f s (ref outer)
  true
}

-- The target precedes the metadata and the single evaluated
-- argument. Pass exactly one selector, even across suspension.
-- A single Program has the same zero placeholder as a field.
fn forkcell f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let dst = aggregate.slot f s 16
  if op.op == input.SPAWN_PROG || op.op == input.SPAWN_PREPARED then {
    var slots = arr input.MESSAGE_FIELDS int
    if op.id != 0 && !input.tasks.grants p.table op.id op.imm slots then return false
    if op.imm == 0 then put s (aggregate.literal f s 0)
    if s.count < 3 then return false
    if op.id == input.CAP then {
      let addr = aggregate.slot f s 8
      aggregate.store_value f s addr (take s)
      put s addr
    }
    let i = s.count - 3
    let zero = aggregate.literal f s 0
    if op.op == input.SPAWN_PREPARED then {
      s.extra[i] = s.stack[i]
      s.stack[i] = zero
    } else s.extra[i] = zero
    put s (aggregate.literal f s op.imm)
    boot_layout f s p op.id slots
    if !invoke f s p.spawnprog 9 input.STR then return false
  } else {
    let sig = ref p.functions[op.id]
    let width = if sig.arg_len == 0 then 0 else p.table.types[sig.arg_type].size
    var slots = arr input.MESSAGE_FIELDS int
    if !child_fields p sig slots then return false
    return fork f s p.forkcell op dst sig width slots
  }
  finish_fork f s dst
}

fn fork f ref Func, s ref Builder, symbol int, op input.Op, dst int, sig ref input.Signature, width int, slots ref arr input.MESSAGE_FIELDS int -> bool = {
  let mask = int (sig.reads & 0xfffffffe)
  let n = op.imm % 16
  let args = aggregate.slot f s 64
  for i in 0..n {
    let arg = take s
    aggregate.store_value f s (aggregate.address f s args ((n - i - 1) * 8)) arg
  }
  let word = if op.imm >= input.CHILD_NAMED then take s else aggregate.literal f s 0
  let size = if op.imm >= input.CHILD_NAMED then s.extra[s.count] else aggregate.literal f s 0
  put s (aggregate.literal f s op.id)
  put s (aggregate.literal f s op.imm)
  put s (aggregate.literal f s mask)
  put s args
  putwide s word size
  put s (emit f s { op = DATA, ty = PTR, imm = sig.child_name })
  put s (aggregate.literal f s width)
  attachments f s slots
  put s (aggregate.literal f s (object_kinds slots))
  if !invoke f s symbol 10 input.STR then return false
  finish_fork f s dst
}

fn finish_fork f ref Func, s ref Builder, dst int -> bool = {
  let ok = take s
  aggregate.store_value f s dst ok
  aggregate.store_value f s (aggregate.address f s dst 8) s.extra[s.count]
  put s dst
  true
}

fn child_fields p ref input.Program, sig ref input.Signature, slots ref arr input.MESSAGE_FIELDS int -> bool = {
  if sig.arg_roles != 0 && !input.tasks.fields p.table { id = input.RECV_TYPED, imm = sig.arg_type + sig.arg_roles * input.TYPE_RADIX } slots then return false
  true
}

-- A slot of a handle that is no channel end has its kind above the offset.
fn object_kinds slots ref arr input.MESSAGE_FIELDS int -> int = {
  var kinds = 0
  for i in 0..slots.len { kinds = kinds + slots[i] / 4096 * int (u64 1 << u64 (4 * i)) }
  kinds
}

-- Five 12-bit entries per word, zero terminated unless full.
-- The checked offset fits 4,000 bytes with three low bits free.
fn attachments f ref Func, s ref Builder, slots ref arr input.MESSAGE_FIELDS int = {
  for i in 0..2 {
    var word = 0
    for j in 0..5 { word = word * 4096 + slots[i * 5 + 4 - j] % 4096 }
    put s (aggregate.literal f s word)
  }
}

-- The expected type of a mailbox packet, as in lang/native/coro.c.
const PACKET int = 0xffffffff

-- Tell the select what the arm just offered will demand of a message
-- from another cell. A schema or table of zero is absent. The slot
-- stays in the frame, so it outlives the wait.
fn expect f ref Func, s ref Builder, symbol int, size int, slots ref arr input.MESSAGE_FIELDS int, schema int, length int, table int, ty int -> bool = {
  put s (aggregate.slot f s 48)
  put s (aggregate.literal f s size)
  attachments f s slots
  if schema != 0 then putwide s schema length else {
    put s (aggregate.literal f s 0)
    put s (aggregate.literal f s 0)
  }
  put s (if table != 0 then table else aggregate.literal f s 0)
  put s (aggregate.literal f s ty)
  invoke f s symbol (if schema != 0 then 7 else 8) input.UNIT
}

-- Pack the checked arguments into the fixed twelve-word admission
-- block. The callee may clear options in place, but only on success.
-- Program admission borrows the selector. Only a raw start has a
-- size and an address for the optional asset table.
fn admit f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let prepared = op.id == input.INSTANCE_START_PROGRAM
  let n = if prepared then 7 else if op.imm == 0 then 8 else 9
  let ty = op.imm % input.TYPE_RADIX
  let item = p.table.types[ty]
  var size = 0
  var slots = arr input.MESSAGE_FIELDS int
  if item.kind == layout.SIZED then size = -1 else if ty != 0 then {
    size = item.size
    if !input.tasks.fields p.table { id = (if item.shape == 2 then input.SEND_PACKED else input.SEND_RECORD), imm = op.imm } slots then return false
  }
  admission f s p.builtin[op.id] p.unpack prepared n size slots p.desc (if item.shape == 2 then ty else 0)
}

fn admission f ref Func, s ref Builder, symbol int, unpack int, prepared bool, n int, size int, slots ref arr input.MESSAGE_FIELDS int, desc int, ty int -> bool = {
  let hash = take s
  let bytes = s.extra[s.count]
  let base = s.count - n
  if !holder.unpack_with f s unpack (base + 1) then return false
  let args = aggregate.slot f s 96
  aggregate.store_value f s args s.stack[base]
  aggregate.store_value f s (aggregate.address f s args 8) s.stack[base + 1]
  aggregate.store_value f s (aggregate.address f s args 16) s.extra[base + 1]
  let zero = aggregate.literal f s 0
  aggregate.store_value f s (aggregate.address f s args 24) s.stack[base + 2]
  if prepared then {
    aggregate.store_value f s (aggregate.address f s args 32) zero
    aggregate.store_value f s (aggregate.address f s args 40) zero
  }
  for j in 3..n {
    let offset = if prepared then j + 3 else j + 1
    aggregate.store_value f s (aggregate.address f s args (offset * 8)) s.stack[base + j]
  }
  if n == 8 then aggregate.store_value f s (aggregate.address f s args 72) zero
  aggregate.store_value f s (aggregate.address f s args 80) hash
  aggregate.store_value f s (aggregate.address f s args 88) bytes
  s.count = base
  let dst = aggregate.slot f s 32
  put s args
  put s dst
  put s (aggregate.literal f s size)
  attachments f s slots
  if ty != 0 then {
    put s (emit f s { op = DATA, ty = PTR, imm = desc })
    put s (aggregate.literal f s ty)
  } else {
    put s zero
    put s zero
  }
  if !invoke f s symbol 7 input.UNIT then return false
  put s dst
  true
}

fn boot_layout f ref Func, s ref Builder, p ref input.Program, ty int, slots ref arr input.MESSAGE_FIELDS int = {
  put s (aggregate.literal f s p.table.types[ty].size)
  attachments f s slots
  if layout.held p.table ty then holder.descriptor f s p ty else {
    put s (aggregate.literal f s 0)
    put s (aggregate.literal f s 0)
  }
}

fn grants f ref Func, s ref Builder, p ref input.Program, boot int -> bool = {
  let sig = ref p.functions[1]
  let ty = sig.params[0]
  let item = p.table.types[ty]
  var slots = arr input.MESSAGE_FIELDS int
  if !input.tasks.grants p.table ty p.direction slots then return false
  if layout.dynamic p.table ty then {
    if !aggregate.stack f s p ty sig.message_home (-1) then return false
    s.path.slots[1] = take s
  } else s.path.slots[1] = aggregate.slot f s item.size
  put s boot
  put s s.path.slots[1]
  put s (emit f s { op = DATA, ty = PTR, imm = sig.arg_shape })
  put s (aggregate.literal f s sig.arg_len)
  boot_layout f s p ty slots
  put s (aggregate.literal f s (p.direction / input.tasks.PROGRAM_BITS))
  if !invoke f s p.argument 10 input.UNIT then return false
  if ty == input.CAP then s.path.slots[1] = aggregate.read f s s.path.slots[1] input.CAP
  true
}

fn offer_array f ref Func, s ref Builder, symbol int, stride int, selecting bool -> bool = {
  let schema = take s
  let length = s.extra[s.count]
  put s (aggregate.literal f s stride)
  putwide s schema length
  if selecting then put s (aggregate.slot f s 16)
  if !invoke f s symbol (if selecting then 5 else 4) INT then return false
  let status = take s
  let zero = aggregate.literal f s 0
  guard f s (emit f s { op = GE, ty = BOOL, a = status, b = zero }) true 102
  if !selecting then put s (emit f s { op = NE, ty = BOOL, a = status, b = zero })
  true
}

-- A select may have filled the array's place from a deep private
-- channel, so a receive activates it without clearing.
fn transfer f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let ty = op.imm % input.TYPE_RADIX
  if op.id == input.SEND_ARRAY || op.id == input.SELECT_ARRAY then {
    return offer_array f s p.builtin[op.id] p.table.types[layout.element p.table ty].size (op.id == input.SELECT_ARRAY)
  }
  let schema = take s
  let length = s.extra[s.count]
  let home = op.imm / input.TYPE_RADIX % input.TYPE_RADIX
  if op.id == input.RECV_ARRAY then {
    put s (aggregate.home f s (home - 1))
    if !aggregate.claim f s p.stack 1 op.ty then return false
  } else if !aggregate.stack f s p op.ty home (-1) then return false
  let dst = take s
  let result = p.table.types[op.ty]
  let direct = op.ty == ty
  put s (if direct then dst else aggregate.address f s dst p.table.fields[result.first + 1].offset)
  let packed = op.id == input.RECV_PACKED
  if packed then {
    var slots = arr input.MESSAGE_FIELDS int
    let roles = op.imm / input.TYPE_RADIX / input.TYPE_RADIX
    if !input.tasks.fields p.table { id = input.SEND_PACKED, imm = roles * input.TYPE_RADIX + ty } slots then return false
    attachments f s slots
  } else put s (aggregate.literal f s p.table.types[layout.element p.table ty].size)
  putwide s schema length
  if packed then holder.descriptor f s p ty
  if !invoke f s p.builtin[op.id] (if packed then 7 else 4) BOOL then return false
  if direct then guard f s (take s) true input.TRY_RECV else aggregate.store_value f s dst (take s)
  put s dst
  true
}

-- The offer lives across every retry. Private packed channels
-- additionally need a length and up to 4000 bytes of payload.
fn message f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  var slots = arr input.MESSAGE_FIELDS int
  let flat = op.id == input.RECV_FLAT
  let typed = op.id == input.RECV_TYPED
  var schema = 0
  var length = 0
  if flat || typed then {
    schema = take s
    length = s.extra[s.count]
  }
  if !p.table.types[op.imm % input.TYPE_RADIX].flat && !input.tasks.fields p.table op slots then return false
  var dst = 0
  if (op.id == input.POST_RECORD || op.id == input.SELECT_RECORD || op.id == input.SEND_RECORD) && input.wordvalue (op.imm % input.TYPE_RADIX) then {
    let value = take s
    let tmp = aggregate.slot f s p.table.types[op.imm % input.TYPE_RADIX].size
    aggregate.store_value f s tmp value
    put s tmp
  }
  if flat || typed || op.id == input.RECV_RECORD then {
    let result = p.table.types[op.ty]
    dst = aggregate.slot f s result.size
    if !aggregate.transfer f s p op.ty dst 0 then return false
    put s (aggregate.address f s dst p.table.fields[result.first + 1].offset)
  }
  put s (aggregate.literal f s p.table.types[op.imm % input.TYPE_RADIX].size)
  if !flat then attachments f s slots
  if flat || typed then putwide s schema length
  let payload = op.imm % input.TYPE_RADIX
  if op.id == input.SEND_PACKED || op.id == input.SELECT_RECORD && layout.dynamic p.table payload then holder.descriptor f s p payload else if op.id == input.SELECT_RECORD then {
    put s (aggregate.literal f s 0)
    put s (aggregate.literal f s 0)
  }
  if op.id == input.SELECT_RECORD then put s (aggregate.slot f s (if p.table.types[payload].shape == 2 then 4056 else 32))
  if op.id == input.SEND_PACKED || op.id == input.SEND_RECORD then put s (aggregate.literal f s 0)
  let count = if flat then 4 else if typed || op.id == input.SEND_RECORD then 6 else if op.id == input.SEND_PACKED || op.id == input.SELECT_RECORD then 8 else 5
  if !invoke f s p.builtin[op.id] count (if op.id == input.SELECT_RECORD then input.UNIT else BOOL) then return false
  if dst != 0 then {
    aggregate.store_value f s dst (take s)
    put s dst
  }
  true
}

-- A selected receive has already filled the payload, so activate
-- without zeroing. A closed receive clears the empty payload.
-- Keep the data pointer and length alive until SELECT_WAIT.
fn sized f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let symbol = p.builtin[op.id]
  if op.id == input.SEND_SIZED || op.id == input.SELECT_SIZED then {
    holder.descriptor f s p op.imm
    if op.id == input.SEND_SIZED then return invoke f s symbol 4 BOOL
    put s (aggregate.slot f s 16)
    return invoke f s symbol 5 input.UNIT
  }
  put s (aggregate.home f s (op.imm / input.TYPE_RADIX - 1))
  if !aggregate.claim f s p.stack 1 op.ty then return false
  let dst = take s
  let elem = op.imm % input.TYPE_RADIX
  let direct = op.ty == elem
  put s (if direct then dst else aggregate.address f s dst 8)
  put s (aggregate.literal f s (layout.zero_size p.table elem))
  if !invoke f s symbol 3 BOOL then return false
  if direct then guard f s (take s) true input.TRY_RECV else aggregate.store_value f s dst (take s)
  put s dst
  true
}

fn wire_bytes f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let symbol = p.builtin[op.id]
  if op.id == input.SEND_BYTES then {
    put s (aggregate.literal f s 0)
    return invoke f s symbol 3 BOOL
  }
  if op.id == input.SEND_RAW then return send_raw f s symbol p.unpack (op.imm / input.TYPE_RADIX)
  let result = p.table.types[op.ty]
  let offset = if result.kind == layout.SIZED then 0 else p.table.fields[result.first + 1].offset
  receive_bytes f s symbol p.stack op.imm offset
}

-- A direct receive traps on failure. An optional receive places
-- the same payload behind the tag, then saves the status there.
fn receive_bytes f ref Func, s ref Builder, symbol int, stack int, home int, offset int -> bool = {
  if home != 0 then {
    put s (aggregate.home f s (home - 1))
    if !aggregate.claim f s stack 1 layout.FIRST then return false
  }
  let dst = take s
  put s (aggregate.address f s dst offset)
  if !invoke f s symbol 2 BOOL then return false
  if offset == 0 then guard f s (take s) true input.TRY_RECV else aggregate.store_value f s dst (take s)
  put s dst
  true
}

-- A mailbox submission borrows the byte payload for the call.
-- A short string from a record may still be packed into two words.
fn mailbox f ref Func, s ref Builder, symbol int, unpack int, op int -> bool = {
  if op == input.MAIL_VALID then return invoke f s symbol 1 BOOL
  if op == input.MAIL_PREFETCH then return invoke f s symbol 2 BOOL
  let count = if op == input.MAIL_MANY then 4 else if op == input.MAIL_SHARE then 3 else 2
  if !holder.unpack_with f s unpack (s.count - count + 1) then return false
  invoke f s symbol count (if op == input.MAIL_MANY then BOOL else INT)
}

-- The immediate holds the payload, then 1 for a schema before it or 2
-- for a mailbox packet, then the attachments.
fn expected f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let ty = op.imm % input.TYPE_RADIX
  let roles = op.imm / input.TYPE_RADIX / input.TYPE_RADIX
  let item = p.table.types[ty]
  let form = op.imm / input.TYPE_RADIX % input.TYPE_RADIX
  var schema = 0
  var length = 0
  if form == 1 then {
    schema = take s
    length = s.extra[s.count]
  }
  var slots = arr input.MESSAGE_FIELDS int
  if roles != 0 && !input.tasks.fields p.table { id = input.SELECT_EXPECT, imm = roles * input.TYPE_RADIX + ty } slots then return false
  if item.kind == layout.SIZED then return expect f s p.builtin[op.id] 0 slots schema length 0 p.table.types[layout.element p.table ty].size
  if item.shape == 2 then return expect f s p.builtin[op.id] 0 slots schema length (emit f s { op = DATA, ty = PTR, imm = p.desc }) ty
  if form == 2 then return expect f s p.builtin[op.id] 0 slots 0 0 0 PACKET
  expect f s p.builtin[op.id] item.size slots schema length 0 0
}

fn receive_packet f ref Func, s ref Builder, symbol int, size int, offset int -> bool = {
  let packet = aggregate.slot f s size
  put s (aggregate.address f s packet offset)
  if !invoke f s symbol 2 BOOL then return false
  aggregate.store_value f s packet (take s)
  put s packet
  true
}

-- The count and whether there is a default are on the operand stack. The
-- cases lie in this frame, which outlives every wait and retry. A default
-- alone has none, and a frame has no empty slot.
fn choose f ref Func, s ref Builder, symbol int, count int -> bool = {
  put s (if count == 0 then aggregate.literal f s 0 else aggregate.slot f s (count * input.tasks.OFFER))
  invoke f s symbol 3 input.UNIT
}

-- The first 64 bytes fit the task header. Larger results use
-- the task stack, outside the -64-type range of held results.
fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let symbol = p.builtin[op.id]
  if input.mailbox_call op.id then return mailbox f s symbol p.unpack op.id
  if op.id == input.RECV_PACKET then {
    let result = p.table.types[op.ty]
    return receive_packet f s symbol result.size p.table.fields[result.first + 1].offset
  }
  if op.id == input.WAIT_TASK && p.table.types[op.ty].shape >= 2 && op.imm >= input.TYPE_RADIX then {
    let ty = op.imm % input.TYPE_RADIX
    if !aggregate.stack f s p op.ty (op.imm / input.TYPE_RADIX) (-1) then return false
    let dst = take s
    let direct = op.ty == ty
    put s (if direct then dst else aggregate.address f s dst 8)
    put s (aggregate.literal f s (0 - 64 - ty))
    if !invoke f s symbol 3 BOOL then return false
    if direct then guard f s (take s) true 10 else aggregate.store_value f s dst (take s)
    put s dst
    return true
  }
  if op.id == input.WAIT_TASK && p.table.types[op.ty].shape >= 3 then {
    if !aggregate.stack f s p op.ty op.imm (-1) then return false
    let dst = take s
    let result = p.table.types[op.ty]
    let direct = result.kind == layout.SIZED
    let array = if direct then op.ty else p.table.fields[result.first + 1].ty
    put s (if direct then dst else aggregate.address f s dst p.table.fields[result.first + 1].offset)
    put s (aggregate.literal f s p.table.types[layout.element p.table array].size)
    if !invoke f s symbol 3 BOOL then return false
    let ok = take s
    if direct then guard f s ok true 10 else aggregate.store_value f s dst ok
    put s dst
    return true
  }
  if op.id == input.SELECT_START then return choose f s symbol f.values[s.stack[s.count - 2]].imm
  if op.id == input.SELECT_END then {
    put s (aggregate.literal f s op.imm)
    return invoke f s symbol 3 input.UNIT
  }
  if op.id == input.SELECT_TYPED then {
    put s (if op.imm == 1 then aggregate.literal f s (-1) else aggregate.home f s (op.imm - 2))
    return aggregate.claim f s symbol 2 input.UNIT
  }
  if op.id == input.SELECT_EXPECT then return expected f s p op
  if op.id == input.SELECT_CELL || op.id == input.SELECT_CAP || op.id >= input.SELECT_START && op.id <= input.SELECT_WAIT then return invoke f s symbol op.imm op.ty
  if op.id == input.YIELD_TASK then return invoke f s symbol op.imm op.ty
  if op.id == input.SEND_WORD then {
    put s (aggregate.literal f s 0)
    return invoke f s symbol 3 BOOL
  }
  if op.ty == BOOL then {
    put s (aggregate.literal f s 0)
    if op.id == input.SELECT_SENT then return invoke f s symbol 1 BOOL
    put s (aggregate.literal f s 0)
    return invoke f s symbol 3 BOOL
  }
  if op.id == input.WAIT_TASK && p.table.types[op.ty].parts > 0 then {
    let size = p.table.types[op.ty].size
    let dst = aggregate.slot f s size
    if !aggregate.transfer f s p op.ty dst 0 then return false
    put s (aggregate.address f s dst 8)
    put s (aggregate.literal f s (8 - size))
    let slots = input.slots op.imm
    var first = 0
    while first < input.STACKS && slots >> u64 first & 1 == 0 { first = first + 1 }
    if first == input.STACKS then return false
    put s (aggregate.literal f s (int (slots >> u64 first)))
    put s (aggregate.home f s first)
    if !invoke f s p.awaitparts 5 BOOL then return false
    aggregate.store_value f s dst (take s)
    put s dst
    return true
  }
  let result = p.table.types[op.ty]
  if op.id == input.WAIT_TASK && layout.aggregate p.table p.table.fields[result.first + 1].ty then {
    let field = p.table.fields[result.first + 1]
    return wait_record f s symbol result.size field.offset p.clear p.move
  }
  let width = if op.id == input.FIXED_CHANNEL then p.table.types[op.imm % input.TYPE_RADIX].size else 0
  word_result f s symbol op.id op.imm width p.table.fields[result.first + 1].offset
}

fn wait_record f ref Func, s ref Builder, symbol int, size int, offset int, clear int, move int -> bool = {
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst 0 size clear move then return false
  put s (aggregate.address f s dst offset)
  let width = size - offset
  put s (aggregate.literal f s (if width > 64 then -8192 - width else -width))
  if !invoke f s symbol 3 BOOL then return false
  aggregate.store_value f s dst (take s)
  put s dst
  true
}

-- The runtime writes a whole word at the payload's offset. The bytes of a
-- narrower payload come first, and the rest fall in the slot past the option.
fn word_result f ref Func, s ref Builder, symbol int, id int, imm int, width int, offset int -> bool = {
  let dst = aggregate.slot f s 16
  let payload = aggregate.address f s dst offset
  if id == input.SPLIT_MAILBOX || id == input.CHANNEL_PAIR || id == input.WIRE_CHANNEL || id == input.PACKED_CHANNEL || id == input.SIZED_CHANNEL || id == input.ARRAY_CHANNEL || id == input.FIXED_CHANNEL then {
    if id == input.FIXED_CHANNEL then put s (aggregate.literal f s width)
    if !invoke f s symbol (if id == input.FIXED_CHANNEL then 2 else 1) input.STR then return false
    let tx = take s
    aggregate.store_value f s dst tx
    aggregate.store_value f s payload s.extra[s.count]
  } else {
    let zero = aggregate.literal f s 0
    aggregate.store_value f s payload zero
    put s payload
    if id == input.WAIT_TASK then put s zero
    if !invoke f s symbol (if id == input.WAIT_TASK then 3 else imm + 1) BOOL then return false
    aggregate.store_value f s dst (take s)
  }
  put s dst
  true
}

fn send_raw f ref Func, s ref Builder, symbol int, unpack int, how int -> bool = {
  if !holder.unpack_with f s unpack (s.count - 1) then return false
  put s (aggregate.literal f s how)
  invoke f s symbol 4 BOOL
}
