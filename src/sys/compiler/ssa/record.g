-- The C runtime borrows a pointer and byte length for every str.
-- Materialize short inline strings before handing them to the runtime.
-- SYS_COMMIT_SYNC in cell/sys.h. Publish alone is asynchronous.
-- Grant writes the size and returns a capability. Map writes a
-- pointer and returns its length. On error return (code, zero).
-- A Mailbox offer returns the same optional handle as a grant,
-- but its first result is zero on success and needs no out pointer.
fn lower f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  var size = 0
  var offset = 0
  var payload = 8
  if op.ty != INT then {
    let item = p.table.types[op.ty]
    size = item.size
    let field = p.table.fields[item.first + 1]
    offset = field.offset
    if op.id == input.RECORD_GRANT || op.id == input.CACHE_READ || op.id == input.MAIL_OFFER then payload = p.table.fields[p.table.types[field.ty].first + 1].offset
  }
  access f s p.builtin[op.id] op.id op.imm p.unpack p.clear p.move size offset payload
}

fn access f ref Func, s ref Builder, fnid int, id int, n int, unpack bool, clear int, move int, size int, field int, payload int -> bool = {
  if id == input.RECORD_WRITE || id == input.RECORD_EDIT || id == input.RECORD_FINISH || id == input.RECORD_PUBLISH || id == input.RECORD_DROP || id == input.RECORD_GRANT || id == input.MAIL_OFFER then {
    if !holder.unpack_with f s unpack (s.count - 1) then return false
  } else if id == input.RECORD_READ || id == input.RECORD_HASH || id == input.RECORD_HASH_STEP then {
    let index = s.count - n + (if id == input.RECORD_HASH_STEP then 1 else 0)
    if !holder.unpack_with f s unpack index then return false
  }
  if id == input.RECORD_FINISH || id == input.RECORD_PUBLISH then {
    put s (aggregate.literal f s (if id == input.RECORD_FINISH then 1 else 0))
    return invoke f s fnid 2 INT
  }
  if size == 0 then return invoke f s fnid n INT
  let dst = aggregate.slot f s size
  let out = aggregate.address f s dst field
  if !aggregate.transfer_bytes f s dst 0 size clear move then return false
  if id == input.RECORD_HASH then {
    put s out
    if !invoke f s fnid (n + 1) INT then return false
    aggregate.store_value f s dst (take s)
  } else {
    let offer = id == input.MAIL_OFFER
    let grant = id == input.RECORD_GRANT || id == input.CACHE_READ || offer
    if !offer then put s (if grant then dst else out)
    if !invoke f s fnid (if offer then n else n + 1) INT then return false
    let code = take s
    let zero = aggregate.literal f s 0
    let ok = emit f s { op = (if grant then GT else GE), ty = BOOL, a = code, b = zero }
    put s ok
    var frame = Frame { }
    branch f s (ref frame) input.UNIT
    if grant then aggregate.store_value f s out ok
    aggregate.store_value f s (aggregate.address f s out payload) code
    other f s (ref frame)
    aggregate.store_value f s dst code
    join f s (ref frame)
  }
  put s dst
  true
}

-- The first operand is a borrowed string except for publish, which
-- takes a port, generation and string. Usage and root return their
-- second word through an out pointer.
fn replica_op id int -> bool = id >= input.REPLICA_LIMITS && id <= input.REPLICA_ROOT || id >= input.REPLICA_ADAPT && id <= input.REPLICA_UNWATCH

fn replica f ref Func, s ref Builder, symbol int, id int, count int, unpack bool -> bool = {
  if id == input.REPLICA_FLUSH then return invoke f s symbol 0 INT
  if id != input.REPLICA_PUBLISH && !holder.unpack_with f s unpack (s.count - count) then return false
  if id == input.REPLICA_WRITE || id == input.REPLICA_PUBLISH then {
    if !holder.unpack_with f s unpack (s.count - 1) then return false
  }
  if id != input.REPLICA_USAGE && id != input.REPLICA_ROOT then return invoke f s symbol count INT
  let dst = aggregate.slot f s 16
  put s (aggregate.address f s dst 8)
  if !invoke f s symbol (count + 1) INT then return false
  aggregate.store_value f s dst (take s)
  put s dst
  true
}

-- The first result comes back in a register. The second is
-- written directly into the caller's cleared tuple or option.
fn pair f ref Func, s ref Builder, symbol int, first int, size int, offset int, clear int, move int -> bool = {
  let dst = aggregate.slot f s size
  if !aggregate.transfer_bytes f s dst 0 size clear move then return false
  put s (aggregate.address f s dst offset)
  if !invoke f s symbol 2 first then return false
  aggregate.store_value f s dst (take s)
  put s dst
  true
}

fn inventory_op id int -> bool = id >= input.KVTS_RESET && id <= input.KVTS_FEED || id == input.KVTS_CANCEL

fn inventory f ref Func, s ref Builder, symbol int, id int, count int, unpack bool, clear int, move int -> bool = {
  if id == input.KVTS_CANCEL then return invoke f s symbol 0 input.UNIT
  if id == input.KVTS_NEXT then return pair f s symbol INT 16 8 clear move
  if id == input.KVTS_SELECTED then {
    let base = s.count - count
    s.stack[base] = aggregate.read f s s.stack[base] input.CAP
    if !holder.unpack_with f s unpack (base + 1) then return false
  } else if id != input.KVTS_BEGIN && !holder.unpack_with f s unpack (s.count - count) then return false
  invoke f s symbol count INT
}

fn session f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let id = op.id
  let symbol = p.builtin[id]
  if inventory_op id then return inventory f s symbol id op.imm p.unpack p.clear p.move
  if id == input.REPLICA_UNWATCH then return invoke f s symbol 0 input.UNIT
  if id == input.REPLICA_ADAPT then return invoke f s symbol 1 input.CAP
  if id == input.REPLICA_IDENTIFY || id == input.REPLICA_RESTRICT then {
    let item = p.table.types[op.ty]
    return pair f s symbol BOOL item.size p.table.fields[item.first + 1].offset p.clear p.move
  }
  if id == input.REPLICA_SELECTED then {
    let base = s.count - op.imm
    s.stack[base] = aggregate.read f s s.stack[base] input.CAP
  } else if !holder.unpack f s p (s.count - op.imm) then return false
  invoke f s symbol op.imm INT
}
