-- IDs begin at 1. A block owns values[first..end] in evaluation order,
-- starting with its phis. Each phi pairs values a,b with edges p,q
-- using predecessor IDs c,d. A loop's second predecessor is its latch.
const BLOCKS int = 2048

const LABELS int = BLOCKS + 1
const WORDS int = (BLOCKS + 63) / 64
const VALUES int = 8192
const SLOTS int = VALUES + 1
const BOUNDS int = SLOTS + 1

-- counted holds the arguments that are the length of a view, which is
-- never packed.
type Func = rec
  entry int,
  separate bool,
  proven bool,
  result int,
  storage int,
  name int,
  length int,
  move int,
  clear int,
  counted u64,
  reasons arr LABELS int,
  origins arr LABELS int,
  lengths arr LABELS int,
  na int,
  args arr VALUES int,
  nb int,
  nv int,
  peak int,
  depth int,
  operands int,
  blocks arr LABELS Block,
  values buffer Value

type Block = rec
  term int,
  yes int,
  no int,
  ctrl int,
  mem int,
  p int,
  q int,
  first int,
  end int,
  site int

type Value = rec
  op int,
  ty int,
  a int,
  b int,
  c int,
  d int,
  imm int,
  block int,
  site int

const INT int = 1
const BYTE int = 2
const BOOL int = 3
const PTR int = 4
const MEM int = 5
const I32 int = 6
const JUMP int = 1
const BRANCH int = 2
const RETURN int = 3
const TRAP int = 4
const ARG int = 1
const CONST int = 2
const INIT int = 3
const PHI int = 4
const LOAD int = 5
const STORE int = 6
const EQ int = 7
const NE int = 8
const LT int = 9
const LE int = 10
const GT int = 11
const GE int = 12
const INBOUNDS int = 13
const ADD int = 14
const OVERFLOW int = 15
const DATA int = 16
const CALL int = 17
const MEMRESULT int = 18
const EXTEND int = 19
const SUB int = 20
const MUL int = 21
const DIV int = 22
const REM int = 23
const BITAND int = 24
const BITOR int = 25
const BITXOR int = 26
const SHL int = 27
const SHR int = 28
const NOT int = 29
const CONVERT int = 30
const SECOND int = 31
const FRAME int = 32
const OFFSET int = 33
const ELEMENT int = 34
const READ int = 35
const UPDATE int = 36
const SPAN int = 37
const NEXT int = 38
const RESOLVE int = 39
const DISTANCE int = 40
const FNEG int = 100
const FITS int = 101
const BYTEADDR int = 102
const ALIGNED int = 103
const BARRIER int = 104
const ALOAD int = 105
const ASTORE int = 106
const AADD int = 107
const ASWAP int = 108
const ACAS int = 109
const GLOBAL int = 41
const ENTRY int = 110

-- The address of a slice's elements and their number. A short slice is its
-- two words, which the first puts in a place of its own in the frame.
const ELEMENTS int = 42

const COUNT int = 43

-- Copy or clear a few bytes. imm packs the size with the offsets of the
-- destination and the source from their bases.
const MOVE int = 44

const WIPE int = 45
const PATHS int = 2 * input.LOCALS + 1

-- Slot zero is the current memory definition. Bindings that survive
-- a branch are the slots that were in scope before it.
-- A second component follows the scalar slots for each pair or string.
type Path = rec current int, slots arr PATHS int

type Frame = rec
  saved Path,
  left Path,
  breaks Path,
  continues Path,
  inlined bool,
  depth int,
  result int,
  second int,
  ty int,
  header int,
  index int,
  exit int,
  filled u64

-- An operand that is still to be evaluated and will own a value of this
-- type. It is ready when the source's steps are down to depth.
type Mark = rec depth int, ty u32

type Builder = rec
  globals int,
  places int,
  homes int,
  filled u64,
  path Path,
  site int,
  failed int,
  count int,
  stack arr 256 int,
  extra arr 256 int,
  ordinals arr 256 int,
  pending arr 256 int,
  origin arr 256 int,
  owner arr 256 u32,
  marks arr 256 Mark,
  marked int,
  top int,
  frames buffer Frame

fn reserve f ref Func, s ref Builder, p int, q int -> int = {
  if f.nb == BLOCKS then {
    s.failed = 1
    return 0
  }
  f.nb = f.nb + 1
  f.blocks[f.nb] = Block { p = p, q = q, site = s.site }
  f.nb
}

fn enter f ref Func, s ref Builder, b int = {
  s.path.current = b
  f.blocks[b].first = f.nv + 1
}

fn finish f ref Func, s ref Builder, term int, ctrl int, yes int, no int = {
  let b = ref f.blocks[s.path.current]
  b.end = f.nv + 1
  b.term = term
  b.ctrl = ctrl
  b.yes = yes
  b.no = no
  b.mem = s.path.slots[0]
  b.site = s.site
}

fn emit f ref Func, s ref Builder, v Value -> int = {
  if f.nv == VALUES then {
    s.failed = 2
    return 0
  }
  f.nv = f.nv + 1
  push f.values v
  f.values[f.nv].block = s.path.current
  f.values[f.nv].site = s.site
  f.nv
}

fn put s ref Builder, id int = {
  if s.count == s.stack.len then {
    s.failed = 3
    return
  }
  s.origin[s.count] = 0
  s.owner[s.count] = 0
  s.stack[s.count] = id
  s.extra[s.count] = 0
  s.count = s.count + 1
}

fn putwide s ref Builder, id int, extra int = {
  put s id
  if s.failed == 0 then s.extra[s.count - 1] = extra
}

fn take s ref Builder -> int = {
  if s.count == 0 then {
    s.failed = 4
    return 0
  }
  s.count = s.count - 1
  s.stack[s.count]
}

fn descend s ref Builder -> bool = {
  if s.top == s.frames.len then return false
  s.frames[s.top] = Frame { }
  s.top = s.top + 1
  true
}

fn guard f ref Func, s ref Builder, condition int, pass bool, reason int = {
  let p = s.path.current
  let failure = reserve f s p 0
  let next = reserve f s p 0
  if pass then finish f s BRANCH condition next failure else finish f s BRANCH condition failure next
  enter f s failure
  f.reasons[failure] = reason
  finish f s TRAP 0 0 0
  enter f s next
}

fn sum f ref Func, s ref Builder, a int, b int -> int = {
  let id = emit f s { op = ADD, ty = INT, a = a, b = b }
  let check = emit f s { op = OVERFLOW, ty = BOOL, a = id }
  guard f s check false 1
  id
}

fn phi f ref Func, s ref Builder, a int, b int -> int = {
  if a == b then return a
  let block = f.blocks[s.path.current]
  let ty = f.values[a].ty
  emit f s { op = PHI, ty = ty, a = a, b = b, c = block.p, d = block.q }
}

fn branch f ref Func, s ref Builder, frame ref Frame, ty int = {
  let cond = take s
  frame.saved = s.path
  frame.depth = s.count
  frame.ty = ty
  let yes = reserve f s s.path.current 0
  let no = reserve f s s.path.current 0
  finish f s BRANCH cond yes no
  enter f s yes
}

fn other f ref Func, s ref Builder, frame ref Frame = {
  if s.path.current != 0 && frame.ty != input.UNIT then {
    frame.result = take s
    frame.second = s.extra[s.count]
  }
  frame.left = s.path
  if s.path.current != 0 then f.blocks[s.path.current].end = f.nv + 1
  s.path = frame.saved
  s.count = frame.depth
  enter f s f.blocks[frame.saved.current].no
}

-- The else arm returned, but its instructions are already after
-- the then arm. Continue in a fresh block to keep ranges disjoint.
-- An empty else arm is already at the join position. Keep the
-- branch's false edge and use it as the second predecessor.
fn join f ref Func, s ref Builder, frame ref Frame = {
  let a = frame.left.current
  let b = s.path.current
  if a == 0 then return
  if b == 0 then {
    s.path = frame.left
    s.count = frame.depth
    let target = reserve f s a 0
    f.blocks[a].term = JUMP
    f.blocks[a].yes = target
    f.blocks[a].mem = frame.left.slots[0]
    enter f s target
    if frame.ty != input.UNIT then putwide s frame.result frame.second
    return
  }
  var target = b
  if f.entry == 0 && frame.ty == input.UNIT && b == f.blocks[frame.saved.current].no && f.blocks[b].first == f.nv + 1 then {
    f.blocks[b].p = a
    f.blocks[b].q = frame.saved.current
  } else {
    target = reserve f s a b
    finish f s JUMP 0 target 0
  }
  let left = ref f.blocks[a]
  left.term = JUMP
  left.yes = target
  left.mem = frame.left.slots[0]
  enter f s target
  for i in 0..s.path.slots.len {
    if frame.saved.slots[i] != 0 then s.path.slots[i] = phi f s frame.left.slots[i] s.path.slots[i] else s.path.slots[i] = 0
  }
  if frame.ty != input.UNIT then {
    let value = take s
    let extra = s.extra[s.count]
    let first = phi f s frame.result value
    putwide s first (if extra == 0 then 0 else phi f s frame.second extra)
  }
}

-- A binding cannot vary around the back edge if its final assignment
-- preceded the loop. Skip those phis while reserving the header. Memory
-- and a counted loop's induction variable always have a back edge.
-- A negative position means that only the live flag varies: an owner in a
-- fixed place, whose address stays the same.
fn loophead f ref Func, s ref Builder, frame ref Frame, index int, lastset ref arr input.BINDINGS int, start int = {
  let h = reserve f s s.path.current 0
  finish f s JUMP 0 h 0
  enter f s h
  frame.header = h
  frame.filled = s.filled
  frame.depth = s.count
  frame.index = index
  for i in 0..s.path.slots.len {
    if s.path.slots[i] == 0 then continue
    let local = if i > input.LOCALS then i - input.LOCALS else i
    let last = if i > input.LOCALS && lastset[local] < 0 then -lastset[local] else lastset[local]
    if i == 0 || i == index || last > start then s.path.slots[i] = phi f s s.path.slots[i] 0
  }
  frame.saved = s.path
}

-- A loop with no condition can reach its successor only by break.
-- A synthetic false edge would require a result after a total loop.
fn looptest f ref Func, s ref Builder, frame ref Frame, cond int = {
  frame.left = s.path
  let h = s.path.current
  let body = reserve f s h 0
  if f.entry == 0 && f.values[cond].op == CONST && f.values[cond].ty == BOOL && f.values[cond].imm == 1 then {
    finish f s JUMP 0 body 0
  } else {
    frame.exit = reserve f s h 0
    finish f s BRANCH cond body frame.exit
  }
  enter f s body
}

-- Fold multiple incoming exits into binary joins. A continue still
-- goes through the counted loop increment. A break bypasses it.
-- An exit can precede block cleanup. Drop its private slots
-- even when this is the only path reaching the successor.
fn incomingpath f ref Func, s ref Builder, saved ref Path, other ref Path = {
  let a = other.current
  if a == 0 then return
  let b = s.path.current
  let target = reserve f s a b
  f.blocks[a].yes = target
  if b == 0 then s.path = copy other else finish f s JUMP 0 target 0
  enter f s target
  for i in 0..saved.slots.len {
    if saved.slots[i] == 0 then s.path.slots[i] = 0 else if b != 0 then s.path.slots[i] = phi f s other.slots[i] s.path.slots[i]
  }
}

-- Merge each local return with earlier returns and the final fallthrough.
-- A result follows the same predecessor order as memory and the live slots.
fn inlinepath f ref Func, s ref Builder, frame ref Frame = {
  let current = s.path.current
  let both = frame.breaks.current != 0 && current != 0
  incomingpath f s frame.saved frame.breaks
  if current != 0 && frame.ty != input.UNIT then {
    let value = take s
    let extra = s.extra[s.count]
    frame.result = if both then phi f s frame.result value else value
    frame.second = if both && extra != 0 then phi f s frame.second extra else extra
  }
  s.count = frame.depth
}

fn escape f ref Func, s ref Builder, op int -> bool = {
  let leave = op != input.CONTINUE
  for i in 0..s.top {
    let frame = ref s.frames[s.top - 1 - i]
    if op == input.LEAVE then {
      if !frame.inlined then continue
    } else if frame.header == 0 then continue
    if op == input.LEAVE then inlinepath f s frame else if leave then incomingpath f s frame.saved frame.breaks else incomingpath f s frame.saved frame.continues
    finish f s JUMP 0 0 0
    if leave then frame.breaks = s.path else frame.continues = s.path
    s.path.current = 0
    return true
  }
  false
}

-- A receive condition may bind temporaries between the header
-- and its test. They are local to the loop, including break paths.
fn endfor f ref Func, s ref Builder, frame ref Frame = {
  s.count = frame.depth
  incomingpath f s frame.saved frame.continues
  if s.path.current != 0 then {
    if frame.index != 0 then {
      let one = emit f s { op = CONST, ty = INT, imm = 1 }
      s.path.slots[frame.index] = sum f s s.path.slots[frame.index] one
    }
    finish f s JUMP 0 frame.header 0
    f.blocks[frame.header].q = s.path.current
    for i in 0..s.path.slots.len {
      let id = frame.saved.slots[i]
      if id != 0 && f.values[id].block == frame.header then {
        f.values[id].b = s.path.slots[i]
        f.values[id].d = s.path.current
      }
    }
  }
  s.path = frame.left
  if frame.exit == 0 then s.path.current = 0 else enter f s frame.exit
  incomingpath f s frame.saved frame.breaks
  if frame.index != 0 then s.path.slots[frame.index] = 0
}

-- An invariant loop input can be a self-reference, or a chain of
-- phis through nested loops. Follow earlier substitutions until stable.
fn simplify f ref Func = {
  var alias = arr SLOTS int
  for id in 1..f.nv + 1 { alias[id] = id }
  for _ in 0..f.nv {
    var change = false
    for id in 1..f.nv + 1 {
      let v = f.values[id]
      if v.op == PHI && alias[id] == id then {
        let a = alias[v.a]
        let b = alias[v.b]
        if b == 0 || b == id || a == b then {
          alias[id] = a
          change = true
        }
      } else if alias[id] != alias[alias[id]] then {
        alias[id] = alias[alias[id]]
        change = true
      }
    }
    if !change then break
  }
  compact f alias[0..alias.len]
}

-- A zero alias discards a dead value, a different ID replaces all uses.
fn compact f ref Func, alias view int = {
  var before = arr BOUNDS int
  var n = 0
  for id in 1..f.nv + 1 {
    before[id] = n + 1
    if alias[id] == id then n = n + 1
  }
  before[f.nv + 1] = n + 1
  for id in 1..f.nv + 1 {
    if alias[id] != id then continue
    var v = f.values[id]
    if v.op != CALL then {
      v.a = before[alias[v.a]]
      v.b = before[alias[v.b]]
      if v.op != PHI then v.c = before[alias[v.c]]
    }
    if v.op != PHI then v.d = before[alias[v.d]]
    f.values[before[id]] = v
  }
  for i in 1..f.nb + 1 {
    let b = ref f.blocks[i]
    b.first = before[b.first]
    b.end = before[b.end]
    b.mem = before[alias[b.mem]]
    b.ctrl = before[alias[b.ctrl]]
    f.lengths[i] = before[alias[f.lengths[i]]]
  }
  for i in 0..f.na { f.args[i] = before[alias[f.args[i]]] }
  f.nv = n
}

-- The caller validated the whole checked stream. The wrapper arguments
-- are a pair of bases (or a base and a byte) followed by a single count.
fn build f ref Func, data str, entry int -> str = views f data entry false

-- Ordinary views can have independent lengths. Only the C runtime
-- wrapper gives both arguments the same count. Follow the first
-- incoming definition while constructing a loop. Verification below
-- rejects any ambiguous pointer left after removing invariant phis.
fn length f ref Func, base int, size int, other int -> int = {
  if !f.separate then return size
  var id = base
  for _ in 0..f.nv {
    let v = f.values[id]
    if v.op != PHI then return if v.imm == 1 then other else size
    id = v.a
  }
  0
}

fn views f ref Func, data str, entry int, separate bool -> str = {
  var p = input.runtime ()
  var pool = Pool { }
  lower f data p pool entry separate
}

type Pool = rec n int, oversized bool, bytes buffer byte

-- Distinguish a program that cannot fit a slot from other compiler limits.
fn fits pool ref Pool, size int -> bool = {
  if size <= linker.PROGRAM_MAX - pool.n then return true
  pool.oversized = true
  false
}

-- Keep a full word writable at the end for a partial final chunk.
fn extend pool ref Pool, n int = {
  for _ in pool.bytes.len..pool.n + n + 8 { push pool.bytes (byte 0) }
}

-- Pack borrowed arguments above the runtime's scrub boundary. The body
-- receives the pack in x0. Its frame and every transitive callee are
-- scrubbed by the runtime, then we erase the pack in the caller's frame.
fn scrub_call f ref Func, s ref Builder, wrapper int, erase int, target int, count int -> bool = {
  let first = s.count - count
  if first < 0 then return false
  let size = count * 16
  let frame = aggregate.slot f s size
  for j in 0..count {
    let i = first + j
    aggregate.store_value f s (aggregate.address f s frame (j * 16)) s.stack[i]
    if s.extra[i] != 0 then aggregate.store_value f s (aggregate.address f s frame (j * 16 + 8)) s.extra[i]
  }
  s.count = first
  put s (emit f s { op = ENTRY, ty = PTR, imm = target })
  put s frame
  if !invoke f s wrapper 2 input.BOOL then return false
  put s frame
  put s (aggregate.literal f s size)
  invoke f s erase 2 input.UNIT
}

-- CALL uses an argument range (a,b), a symbol (c) and incoming memory
-- (d). A non-void call produces both its value and a memory projection.
fn invoke f ref Func, s ref Builder, callee int, n int, ty int -> bool = {
  if n < 0 || n > s.count then return false
  let start = f.na
  for j in s.count - n..s.count {
    if f.na == f.args.len then return false
    f.args[f.na] = s.stack[j]
    f.na = f.na + 1
    if s.extra[j] != 0 then {
      if f.na == f.args.len then return false
      f.args[f.na] = s.extra[j]
      f.na = f.na + 1
    }
  }
  s.count = s.count - n
  let id = emit f s { op = CALL, ty = (if ty == input.UNIT then MEM else if ty >= layout.FIRST then PTR else ty), a = start, b = f.na - start, c = callee, d = s.path.slots[0] }
  if ty == input.UNIT then s.path.slots[0] = id else {
    s.path.slots[0] = emit f s { op = MEMRESULT, ty = MEM, a = id }
    if ty == input.STR then {
      let len = emit f s { op = SECOND, ty = INT, a = id }
      putwide s id len
    } else put s id
  }
  true
}

-- A global's initializer names the global, not the function that runs it.
-- One without an initializer has no name.
fn claims f ref Func, first int, origin int = {
  if origin == 0 then return
  for i in first..f.nv + 1 {
    if f.values[i].op == CALL && f.values[i].imm != 0 then f.values[i].imm = origin
  }
}

fn overflow f ref Func, s ref Builder, value int, reason int = {
  let check = emit f s { op = OVERFLOW, ty = BOOL, a = value }
  guard f s check false reason
}

-- Floating negation flips the sign bit, even for zero. A subtraction
-- from zero would lose the sign on positive zero.
fn arithmetic f ref Func, s ref Builder, op input.Op = {
  let b = take s
  if op.op == input.NOT then {
    put s (emit f s { op = NOT, ty = op.ty, a = b })
    return
  }
  if input.floating op.ty then {
    if op.op == input.NEG then put s (emit f s { op = FNEG, ty = op.ty, a = b }) else {
      let k = if op.op == input.ADD then ADD else SUB + op.op - input.SUB
      put s (emit f s { op = k, ty = op.ty, a = take s, b = b })
    }
    return
  }
  let neg = op.op == input.NEG
  let a = if neg then emit f s { op = CONST, ty = op.ty } else take s
  let k = if neg then SUB else if op.op == input.ADD then ADD else if op.op >= input.BITAND then BITAND + op.op - input.BITAND else SUB + op.op - input.SUB
  checked_integer f s k op.ty a b
}

fn checked_integer f ref Func, s ref Builder, k int, ty int, a int, b int = {
  if k == DIV || k == REM then {
    let zero = emit f s { op = CONST, ty = ty }
    let ok = emit f s { op = NE, ty = BOOL, a = b, b = zero }
    guard f s ok true 2
  } else if k == SHL || k == SHR then {
    let width = emit f s { op = CONST, ty = ty, imm = input.width ty }
    let ok = emit f s { op = LT, ty = BOOL, a = b, b = width }
    guard f s ok true 5
  }
  let v = emit f s { op = k, ty = ty, a = a, b = b }
  if k == ADD || k == SUB || k == MUL || (k == DIV || k == REM) && input.signed ty then overflow f s v 1
  put s v
}

fn convert f ref Func, s ref Builder, ty int, operand int = {
  let v = emit f s { op = CONVERT, ty = ty, a = operand }
  if input.integer ty then overflow f s v (4 + 256 * ty)
  put s v
}

fn builtin f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let id = op.id
  if id == input.CLIPBOARD_OPEN then {
    let dst = aggregate.slot f s 32
    put s dst
    if !invoke f s p.builtin[id] 2 input.UNIT then return false
    put s dst
    return true
  }
  if id >= input.MAIL_VALID && id <= input.MAIL_SHARE then return tasks.lower f s p op
  if memory.management id then return memory.manage f s p.builtin[id] id p.unpack
  if id >= input.KVTS_RESET && id <= input.KVTS_FEED || id >= input.KVTS_CANCEL && id < input.INSTANCE_CHANGES then return record.session f s p op
  if id >= input.OBJ_NEW && id <= input.OBJ_REF then return memory.child f s p op
  if id == input.CACHE_READ then return record.lower f s p op
  if id == input.CACHE_ASSETS then return invoke f s p.builtin[id] op.imm INT
  if id == input.INSTANCE_OPEN_BOOT then {
    if !holder.unpack f s p (s.count - 3) then return false
    return invoke f s p.builtin[id] op.imm INT
  }
  if id == input.INSTANCE_START || id == input.INSTANCE_START_PROGRAM then return tasks.admit f s p op
  if id >= input.RECORD_MOUNT && id <= input.MAIL_OFFER then return record.lower f s p op
  if id >= input.REPLICA_LIMITS && id <= input.REPLICA_ROOT then return record.replica f s p.builtin[id] id op.imm p.unpack
  if id == input.GET_BLOB then {
    put s (aggregate.literal f s op.imm)
    return invoke f s p.builtin[id] 1 input.STR
  }
  if id == input.SEND_ARRAY || id == input.SELECT_ARRAY || id == input.RECV_ARRAY || id == input.RECV_PACKED then return tasks.transfer f s p op
  if id == input.SELECT_SIZED || id == input.SEND_SIZED || id == input.RECV_SIZED then return tasks.sized f s p op
  if id >= input.SEND_BYTES && id <= input.SEND_RAW then return tasks.wire_bytes f s p op
  if id == input.POST_RECORD || id == input.SELECT_RECORD || id == input.SEND_RECORD || id == input.RECV_RECORD || id >= input.RECV_FLAT && id <= input.SEND_PACKED then return tasks.message f s p op
  if id >= input.SELECT_CELL && id <= input.SELECT_CAP || id == input.SELECT_EXPECT || id == input.SPLIT_MAILBOX || id == input.WAIT_CELL || id == input.PACKED_CHANNEL || id == input.SIZED_CHANNEL || id == input.ARRAY_CHANNEL || id == input.FIXED_CHANNEL || id == input.WIRE_CHANNEL || id >= input.YIELD_TASK && id <= input.RECV_WORD || id >= input.SELECT_START && id <= input.SELECT_TYPED then return tasks.lower f s p op
  if p.unpack then {
    let read = id == input.OUT || id == input.PANIC || id == input.PUSHWRITE || id == input.APPEND && op.imm == input.STR || id == input.MEM_WRITE
    if read && !holder.unpack f s p (s.count - 1) then return false
  }
  if id == input.CHECK_LINKS then {
    let payload = s.stack[s.count - 2]
    put s (aggregate.literal f s p.table.types[op.ty].size)
    if !invoke f s p.builtin[id] 3 BOOL then return false
    guard f s (take s) true (if op.imm > 1 then 104 else 102 + op.imm)
    put s payload
    return true
  }
  if id == input.ENCODE || id == input.DECODE then return codec.lower f s p op
  if id >= input.MEM_CREATE && id <= input.TRY_MAP || id >= input.DISPLAY_INFO && id <= input.INPUT_CARET then return memory.lower f s p op
  if id >= input.BLIT && id <= input.FENCE then return bytes.lower f s p op
  if id == input.TRY_SEND || id == input.TRY_RECV then {
    guard f s (take s) true id
    return true
  }
  if id == input.ASSERT || id == input.TRY then {
    let cond = take s
    guard f s cond true (if id == input.ASSERT then 3 else 10)
    return true
  }
  if id == input.PANIC then {
    if !invoke f s p.builtin[input.OUT] 1 input.UNIT then return false
    finish f s TRAP 0 0 0
    s.path.current = 0
    return true
  }
  if id == input.PRINT then {
    if op.imm > s.count then return false
    for i in 0..op.imm / 2 {
      let lo = s.count - op.imm + i
      let hi = s.count - i - 1
      let a = s.stack[lo]
      let b = s.extra[lo]
      s.stack[lo] = s.stack[hi]
      s.extra[lo] = s.extra[hi]
      s.stack[hi] = a
      s.extra[hi] = b
    }
    return true
  }
  let append = id == input.APPEND
  if append && op.imm == input.F32 then {
    let bits = take s
    put s (emit f s { op = CONVERT, ty = input.F64, a = bits })
  }
  let symbol = if append then p.printers[op.imm] else p.builtin[id]
  symbol > 0 && invoke f s symbol (if append then 1 else op.imm) op.ty
}

-- The runtime leaves use the C calling convention. One count
-- bounds both slices and a unit result returns the destination.
fn runtime_args f ref Func, s ref Builder, entry int -> int = {
  s.path.slots[1] = emit f s { op = ARG, ty = PTR, imm = 0 }
  s.path.slots[2] = emit f s { op = ARG, ty = (if entry == 3 then BYTE else PTR), imm = 1 }
  emit f s { op = ARG, ty = INT, imm = 2 }
}

fn byte_access f ref Func, s ref Builder, base int, idx int, length_limit int, writing bool = {
  let test = emit f s { op = INBOUNDS, ty = BOOL, a = idx, b = length_limit }
  guard f s test true 6
  if writing then {
    let v = take s
    s.path.slots[0] = emit f s { op = STORE, ty = MEM, a = base, b = idx, c = v, d = s.path.slots[0] }
  } else put s (emit f s { op = LOAD, ty = BYTE, a = base, b = idx, c = s.path.slots[0] })
}

-- Even if the initializer stops before storing, its earlier
-- checks still belong to this declaration.
-- Control-flow snapshots can be much larger than the function
-- itself. Keep them on a data stack, separate from the machine stack.
-- Only allocate snapshots for actual nesting. The checked stream
-- bounds the depth and guarantees a matching end for each branch.
-- transfer uses source 0 for a clear. A large fixed global can
-- exceed the entire task stack, so clear its final address.
-- The expression preceding INIT_GLOBAL executes before main.
-- Attribute its fault edges to the declaration that owns it.
-- A fresh constructor already owns its bytes.
fn lower f ref Func, data str, p ref input.Program, pool ref Pool, entry int, separate bool -> str = {
  if !p.general then {
    let error = input.validate data p
    if error.len != 0 then return error
  }
  if entry < 1 || entry > p.count || p.functions[entry].imported then return "invalid function"
  let app = p.general || p.output != 0
  f = Func { entry = (if app then 0 else entry), separate = separate, result = p.functions[entry].result, move = p.move, clear = p.clear }
  push f.values Value { }
  let n = input.count data
  var i = p.functions[entry].start
  while i < n {
    let op = input.read data i
    i = i + 1
    if op.op == input.FN && op.id == entry then break
  }
  var s = Builder { }
  var depth = 0
  var addressed = arr input.BINDINGS bool
  var lastset = arr input.BINDINGS int
  for j in i..n {
    let op = input.read data j
    if op.op == input.ENDFN then break
    if op.op == input.ADDR then addressed[op.id] = true
    if op.op == input.SET then lastset[op.id] = j
    if op.op == input.IF || op.op == input.FOR || op.op == input.LOOP || op.op == input.INLINE then {
      depth = depth + 1
      if depth > s.frames.len then push s.frames Frame { }
    }
    if op.op == input.ENDIF || op.op == input.ENDFOR || op.op == input.ENDLOOP || op.op == input.ENDINLINE then depth = depth - 1
  }
  for g in p.globals[1..p.ng + 1] {
    if g.slot >= 0 && layout.dynamic p.table g.ty then s.globals = s.globals + 1
  }
  s.site = (input.read data (i - 1)).site
  let first = reserve f s 0 0
  enter f s first
  var dst = 0
  var size = 0
  var resultaddr = 0
  var srcsize = 0
  var borrowed = 0
  if app && p.functions[entry].scrub then {
    borrowed = emit f s { op = ARG, ty = PTR, imm = 0 }
  } else if app then {
    let sig = ref p.functions[entry]
    var slot = 0
    for j in 0..sig.n {
      if p.general && entry == 1 then break
      let ty = sig.params[j]
      s.path.slots[j + 1] = emit f s { op = ARG, ty = (if ty == input.PAIR then INT else if ty == input.STR || ty >= layout.FIRST then PTR else ty), imm = slot }
      slot = slot + 1
      if ty == input.PAIR || layout.wide p.table ty then {
        s.path.slots[j + 1 + input.LOCALS] = emit f s { op = ARG, ty = INT, imm = slot }
        if p.table.types[ty].kind == layout.VIEW && slot < 64 then f.counted = f.counted | u64 1 << u64 slot
        slot = slot + 1
      }
    }
    if layout.aggregate p.table sig.result then resultaddr = emit f s { op = ARG, ty = PTR, imm = slot }
    if layout.wide p.table sig.result then f.result = input.STR
  } else {
    size = runtime_args f s entry
    dst = s.path.slots[1]
    srcsize = if separate then emit f s { op = ARG, ty = INT, imm = 3 } else size
  }
  var boot = 0
  if p.general && entry == 1 then boot = emit f s { op = ARG, ty = PTR, imm = 0 }
  s.path.slots[0] = emit f s { op = INIT, ty = MEM }
  if p.functions[entry].stacks > s.globals then aggregate.places f s (p.functions[entry].stacks - s.globals)
  if borrowed != 0 then {
    let sig = ref p.functions[entry]
    for j in 0..sig.n {
      s.path.slots[j + 1] = aggregate.read f s (aggregate.address f s borrowed (16 * j)) PTR
      if layout.wide p.table sig.params[j] then s.path.slots[j + 1 + input.LOCALS] = aggregate.read f s (aggregate.address f s borrowed (16 * j + 8)) INT
    }
  }
  if boot != 0 then {
    let issue = memory.startup f s p.builtin
    if issue.len != 0 then return issue
  }
  if boot != 0 && p.assets != 0 then {
    put s boot
    put s (emit f s { op = DATA, ty = PTR, imm = 0 })
    put s (aggregate.literal f s p.assets)
    if !invoke f s p.builtin[input.REGISTER_BLOBS] 3 input.UNIT then return "asset registration"
  }
  if boot != 0 && !tasks.children f s p boot then return "child dispatch capacity"
  if boot != 0 && p.direction >= 4 then {
    if !tasks.grants f s p boot then return "program value capacity"
  } else if boot != 0 && p.direction != 0 then {
    put s boot
    put s (aggregate.literal f s p.direction)
    if !invoke f s p.argument 2 input.CAP then return "program argument capacity"
    s.path.slots[1] = take s
  }
  if p.general then {
    let sig = ref p.functions[entry]
    for j in 0..sig.n {
      let ty = sig.params[j]
      if addressed[j + 1] && !layout.aggregate p.table ty && !layout.dynamic p.table ty then {
        let addr = aggregate.slot f s p.table.types[ty].size
        if !aggregate.assign f s p addr ty s.path.slots[j + 1] s.path.slots[j + 1 + input.LOCALS] then return "argument copy"
        s.path.slots[j + 1] = addr
        s.path.slots[j + 1 + input.LOCALS] = 0
      }
    }
  }
  var captures = arr SLOTS bool
  var first_initializer = f.nb
  var first_value = f.nv + 1
  for j in i..n {
    let op = input.read data j
    s.site = op.site
    let k = op.op
    if k == input.ENDFN then break
    if k == input.PARAM then {
      if op.imm != 0 && boot == 0 then {
        put s s.path.slots[op.id]
        if !aggregate.stack f s p op.ty op.imm op.ty then return "stack parameter"
        s.path.slots[op.id] = take s
      }
      continue
    }
    if k == input.CHUNK then continue
    if k == input.IF || k == input.FOR || k == input.LOOP || k == input.INLINE then {
      if !descend s then return "control capacity"
      let frame = ref s.frames[s.top - 1]
      if s.path.current != 0 then {
        if k == input.INLINE then {
          frame.inlined = true
          frame.ty = op.ty
          frame.depth = s.count
          frame.saved = s.path
        } else if k == input.IF then branch f s frame op.ty else if k == input.LOOP then loophead f s frame 0 lastset j else {
          let hi = take s
          s.path.slots[op.id] = take s
          loophead f s frame op.id lastset j
          let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[op.id], b = hi }
          looptest f s frame cond
        }
      }
    } else if k == input.TEST then {
      if s.path.current != 0 then looptest f s s.frames[s.top - 1] (take s)
    } else if k == input.ELSE || k == input.ENDIF || k == input.ENDFOR || k == input.ENDLOOP || k == input.ENDINLINE then {
      if s.top == 0 then return "control underflow"
      let frame = ref s.frames[s.top - 1]
      if frame.saved.current != 0 then {
        if k == input.ENDINLINE then {
          inlinepath f s frame
          if s.path.current != 0 && frame.ty != input.UNIT then putwide s frame.result frame.second
        } else if k == input.ELSE then other f s frame else if k == input.ENDIF then join f s frame else endfor f s frame
      }
      if k != input.ELSE then s.top = s.top - 1
    } else if k == input.INIT_GLOBAL then {
      if s.path.current != 0 && !aggregate.global_value f s p op then return "global capacity"
      let g = p.globals[op.id]
      for block in first_initializer..f.nb + 1 {
        if f.reasons[block] != 0 then f.origins[block] = g.name * 256 + g.length
      }
      claims f first_value (g.name * 256 + g.length)
      first_initializer = f.nb + 1
      first_value = f.nv + 1
    } else if s.path.current == 0 then continue else if k == input.LITERAL then put s (emit f s { op = CONST, ty = op.ty, imm = op.imm }) else if k == input.LOCAL then {
      if addressed[op.id] then aggregate.fetch f s p.table s.path.slots[op.id] op.ty else putwide s s.path.slots[op.id] s.path.slots[op.id + input.LOCALS]
    } else if k == input.ADDR then put s s.path.slots[op.id] else if k == input.DEREF then aggregate.fetch f s p.table (take s) op.ty else if k == input.STORE_REF then {
      let dstaddr = take s
      let ty = p.table.fields[p.table.types[op.imm].first].ty
      if p.table.types[ty].parts != 0 && !aggregate.tuple_copy f s p ty 0 dstaddr then return "tuple assignment"
      let value = take s
      if p.table.types[ty].kind == layout.GROW && !layout.held p.table ty then {
        let stride = p.table.types[layout.element p.table ty].size
        if !aggregate.replace_buffer f s p.stackcopy dstaddr value (aggregate.read f s value INT) stride false then return "buffer assignment"
      } else if !holder.store_part f s p dstaddr ty value s.extra[s.count] then return "reference assignment"
    } else if (k == input.COPY || k == input.ZERO) && layout.dynamic p.table op.ty then {
      if !aggregate.stack f s p op.ty op.id (if k == input.ZERO then -1 else op.imm) then return "stack placement"
    } else if k == input.STACK_IDLE then {
      put s (aggregate.home f s (op.imm - 1))
      put s (aggregate.literal f s 1)
      if !invoke f s p.idle 2 input.UNIT then return "stack offer"
    } else if k == input.TUPLE_COPY then {
      if !aggregate.tuple_copy f s p op.ty (input.slots op.imm) 0 then return "tuple placement"
    } else if k == input.EXTEND || k == input.TRIM then {
      if !aggregate.buffer_op f s p op then return "buffer operation"
    } else if k == input.COPY then {
      let prev = (input.read data (j - 1)).op
      if prev == input.MAKE || prev == input.ZERO then continue
      let value = take s
      let dstaddr = aggregate.slot f s p.table.types[op.ty].size
      captures[dstaddr] = resultaddr != 0 && op.ty == f.result
      if !aggregate.transfer f s p op.ty dstaddr value then return "copy capacity"
      put s dstaddr
    } else if k == input.BREAK || k == input.CONTINUE || k == input.LEAVE then {
      if !escape f s k then return "missing loop"
    } else if k == input.COMMIT then {
      if !aggregate.root f s p op.id false op.imm then return "root commit capacity"
    } else if k >= input.GET_GLOBAL && k <= input.GLOBAL_ADDR then {
      if !aggregate.global_value f s p op then return "global capacity"
    } else if k == input.NULL then {
      let ptr = emit f s { op = CONST, ty = PTR }
      if layout.wide p.table op.ty then putwide s ptr (aggregate.literal f s 0) else put s ptr
    } else if k == input.PRESENT then {
      let ptr = take s
      let null = emit f s { op = CONST, ty = PTR }
      put s (emit f s { op = NE, ty = BOOL, a = ptr, b = null })
    } else if k == input.BEGIN_MAKE || k == input.END_MAKE || k == input.INIT_FIELD && op.imm != 0 then {
      if !holder.construct f s p op then return "holder capacity"
    } else if k == input.BEGIN_PUSH || k == input.END_PUSH then {
      if !holder.push_op f s p op then return "push capacity"
    } else if k == input.INIT_FIELD then {
      if s.count == 0 then return "missing field"
      s.ordinals[s.count - 1] = op.id
    } else if k == input.ZERO && op.id == 0 && j + 1 < n && (input.read data (j + 1)).op == input.INIT_GLOBAL then {
      put s 0
    } else if k == input.MAKE || k == input.ZERO then {
      if !aggregate.construct f s p op then return "constructor capacity"
    } else if p.general && op.id == 0 && (k == input.LINK_LOAD || k == input.LINK_STORE) then {
      if !aggregate.sequence f s p op then return "link index capacity"
    } else if p.general && (k == input.LINK_LOAD || k == input.LINK_STORE || k == input.FIELD || k == input.SET_FIELD || k == input.FIELD_ADDR) then {
      if !aggregate.field f s p op then return "field capacity"
    } else if p.general && (k == input.LEN || k == input.LOAD || k == input.STORE || k == input.SLICE || k == input.INDEX_ADDR) then {
      if !aggregate.sequence f s p op then return "sequence capacity"
    } else if k == input.FIELD then {
      let x = take s
      put s (if op.id == 1 then x else s.extra[s.count])
    } else if k == input.INTEXT then {
      let a = take s
      if p.general then convert f s op.ty a else put s (emit f s { op = EXTEND, ty = INT, a = a })
    } else if k == input.ROOT_START then {
      put s boot
      put s (aggregate.literal f s p.direction)
      if !invoke f s p.ready 2 input.UNIT then return "entry call capacity"
    } else if k == input.SPAWN_CELL || k == input.SPAWN_PROG || k == input.SPAWN_PREPARED then {
      if !tasks.forkcell f s p op then return "cell spawn"
    } else if k == input.SPAWN then {
      if !tasks.start f s p pool op then return "coroutine spawn"
    } else if k == input.CALL && p.functions[op.id].scrub then {
      if !scrub_call f s p.scrub_call p.builtin[input.ERASE] op.id op.imm then return "scrub call capacity"
    } else if k == input.CALL then {
      var args = op.imm
      if layout.aggregate p.table op.ty then {
        put s (aggregate.slot f s p.table.types[op.ty].size)
        args = args + 1
      }
      if !invoke f s op.id args (if layout.wide p.table op.ty then input.STR else op.ty) then return "call capacity"
    } else if k == input.BUILTIN then {
      if !builtin f s p op then return "unsupported builtin or call capacity"
    } else if k == input.NAME || k == input.STRING || k == input.MESSAGE_SCHEMA then {
      let length = if k == input.STRING then op.imm else op.id
      if k == input.MESSAGE_SCHEMA && (input.read data (j + 1 + (op.id + 7) / 8)).op == input.ROOT_START then continue
      let pos = pool.n
      extend pool length
      for piece in 0..(length + 7) / 8 {
        store pool.bytes (pos + piece * 8) (input.read data (j + piece + 1)).imm
      }
      pool.n = pos + (if length == 0 then 1 else length)
      if k == input.NAME then {
        f.name = pos
        f.length = length
      } else {
        let base = emit f s { op = DATA, ty = PTR, imm = pos }
        if op.ty == input.STR then putwide s base (aggregate.literal f s length) else {
          let digest = aggregate.slot f s 32
          if !aggregate.transfer f s p op.ty digest base then return "digest copy"
          put s digest
        }
      }
    } else if k == input.WRITE then {
      extend pool op.id
      store pool.bytes pool.n op.imm
      put s (emit f s { op = DATA, ty = PTR, imm = pool.n })
      pool.n = pool.n + op.id
      put s (emit f s { op = CONST, ty = INT, imm = op.id })
      if !invoke f s p.output 2 input.UNIT then return "call capacity"
    } else if k == input.EXIT then {
      if !invoke f s p.quit 1 input.UNIT then return "call capacity"
    } else if k == input.LEN then {
      let base = take s
      put s (if app then s.extra[s.count] else length f base size srcsize)
    } else if k == input.LET || k == input.SET then {
      if k == input.SET && p.table.types[op.ty].parts != 0 && !aggregate.tuple_copy f s p op.ty 0 s.path.slots[op.id] then return "tuple assignment"
      let value = take s
      if !layout.dynamic p.table op.ty && (addressed[op.id] || layout.aggregate p.table op.ty) then {
        if k == input.LET then s.path.slots[op.id] = aggregate.slot f s p.table.types[op.ty].size
        if !aggregate.assign f s p s.path.slots[op.id] op.ty value s.extra[s.count] then return "assignment capacity"
      } else {
        s.path.slots[op.id] = value
        s.path.slots[op.id + input.LOCALS] = s.extra[s.count]
      }
    } else if k == input.DROP then {
      let _ = take s
    } else if k >= input.SUB && k <= input.REM || k >= input.BITAND && k <= input.NEG || k == input.ADD && op.ty != INT then {
      arithmetic f s op
    } else if k == input.ADD || k >= input.EQ && k <= input.GE then {
      let b = take s
      let a = take s
      if k == input.ADD then put s (sum f s a b) else put s (emit f s { op = EQ + k - input.EQ, ty = BOOL, a = a, b = b })
    } else if k == input.LOAD || k == input.STORE then {
      let idx = take s
      let base = take s
      byte_access f s base idx (if app then s.extra[s.count] else length f base size srcsize) (k == input.STORE)
    } else if k == input.RETURN then {
      var result = if op.ty != input.UNIT then take s else dst
      if resultaddr != 0 then {
        if !aggregate.transfer f s p op.ty resultaddr result then return "return capacity"
        result = resultaddr
      }
      if layout.wide p.table op.ty then f.lengths[s.path.current] = s.extra[s.count]
      let owner = if resultaddr != 0 then p.table.types[op.ty].parts != 0 else op.ty != input.UNIT && f.values[result].ty >= PTR
      if !aggregate.leave f s p.leave (if owner then result else 0) (if owner && resultaddr != 0 then p.table.types[op.ty].size / 8 else 0) then return "return capacity"
      finish f s RETURN result 0 0
      s.path.current = 0
    } else return "unsupported SSA operation"
    if s.top > f.depth then f.depth = s.top
    if s.count > f.operands then f.operands = s.count
    f.peak = f.nv
    if s.failed == 1 then return "block capacity"
    if s.failed == 2 then return "value capacity"
    if s.failed == 3 then return "operand capacity"
    if s.failed == 4 then return "operand underflow"
  }
  if s.top != 0 || s.path.current != 0 then return "missing terminator"
  if f.storage > 0 then aggregate.copies f p.move p.clear captures resultaddr (if resultaddr == 0 then 0 else p.table.types[f.result].size)
  simplify f
  follow.sends f p.builtin p.clear
  verify f
}

fn connects f ref Func, p int, dest int -> bool = p > 0 && p <= f.nb && (f.blocks[p].yes == dest || f.blocks[p].no == dest)
fn incoming f ref Func, dest int, p int -> bool = dest > 0 && dest <= f.nb && (f.blocks[dest].p == p || f.blocks[dest].q == p)

fn shape f ref Func -> str = {
  if f.na < 0 || f.na > f.args.len then return "argument capacity"
  if f.nb < 1 || f.nb > BLOCKS || f.nv < 1 || f.nv > VALUES || f.nv >= f.values.len then return "SSA size"
  for i in 1..f.nb + 1 {
    let b = f.blocks[i]
    if i == 1 then {
      if b.p != 0 || b.q != 0 then return "entry predecessor"
    } else if !connects f b.p i || b.q != 0 && (!connects f b.q i || b.p == b.q) then return "predecessor"
    if b.site <= 0 || b.first < 1 || b.first > b.end || b.end > f.nv + 1 then return "block range"
    if b.mem < 1 || b.mem > f.nv || b.ctrl < 0 || b.ctrl > f.nv then return "terminator input"
    if b.term == JUMP then {
      if b.ctrl != 0 || !incoming f b.yes i || b.no != 0 then return "jump"
    } else if b.term == BRANCH then {
      if b.ctrl == 0 || b.yes == b.no || !incoming f b.yes i || !incoming f b.no i then return "branch"
    } else if b.term == RETURN || b.term == TRAP then {
      if b.yes != 0 || b.no != 0 || (b.term == TRAP || f.entry == 0 && f.result == input.UNIT) != (b.ctrl == 0) then return "exit"
    } else return "missing terminator"
    for j in b.first..b.end { if f.values[j].block != i then return "overlapping blocks" }
  }
  for j in 1..f.nv + 1 {
    let v = f.values[j]
    if v.site <= 0 || v.block < 1 || v.block > f.nb then return "value block"
    let b = f.blocks[v.block]
    if j < b.first || j >= b.end then return "orphan value"
    if v.op == CALL then {
      if f.entry != 0 || v.a < 0 || v.b < 0 || v.b > f.na || v.a > f.na - v.b || v.c <= 0 || v.d <= 0 || v.d > f.nv then return "call range"
      for k in v.a..v.a + v.b { if f.args[k] <= 0 || f.args[k] > f.nv then return "argument range" }
      continue
    }
    if v.a < 0 || v.a > f.nv || v.b < 0 || v.b > f.nv then return "operand range"
    let limit = if v.op == PHI then f.nb else f.nv
    if v.c < 0 || v.c > limit || v.d < 0 || v.d > limit then return "operand range"
  }
  ""
}

type Dom = rec mask buffer arr WORDS u64

fn dominates dom ref Dom, owner int, block int -> bool = {
  let id = owner - 1
  dom.mask[block][id / 64] & u64 1 << u64 (id % 64) != 0
}

-- Every reachable block is dominated by entry. Propagate the intersection
-- of reachable predecessors, and add each block to its own set.
fn dominators f ref Func, dom ref Dom -> bool = {
  for _ in 0..f.nb + 1 { push dom.mask (arr WORDS u64) }
  dom.mask[1][0] = 1
  for _ in 0..f.nb {
    var change = false
    for i in 2..f.nb + 1 {
      let b = f.blocks[i]
      let left = dom.mask[b.p][0] != 0
      let right = dom.mask[b.q][0] != 0
      if !left && !right then continue
      for j in 0..WORDS {
        let p = dom.mask[b.p][j]
        let q = dom.mask[b.q][j]
        var mask = if left && right then p & q else p | q
        if j == (i - 1) / 64 then mask = mask | u64 1 << u64 ((i - 1) % 64)
        if mask != dom.mask[i][j] then {
          dom.mask[i][j] = mask
          change = true
        }
      }
    }
    if !change then break
  }
  for i in 1..f.nb + 1 { if dom.mask[i][0] == 0 then return false }
  true
}

fn available f ref Func, dom ref Dom, id int, block int, limit int -> bool = {
  if id == 0 then return false
  let owner = f.values[id].block
  if owner == block then id < limit else dominates dom owner block
}

fn checked v Value -> bool = input.integer v.ty && (v.op == ADD || v.op == SUB || v.op == MUL || v.op == CONVERT || (v.op == DIV || v.op == REM) && input.signed v.ty)

fn validtype f ref Func, v Value -> bool = {
  if v.op == CALL then return (input.wordvalue v.ty || v.ty == MEM || v.ty == PTR) && f.values[v.d].ty == MEM
  let x = f.values[v.a].ty
  let y = f.values[v.b].ty
  let t = v.ty
  let k = v.op
  if f.proven && (k == READ || k == UPDATE) then {
    let index = if k == READ then v.b else v.c
    if x != PTR || v.imm < 0 || index != 0 && f.values[index].ty != INT then return false
    return if k == READ then f.values[v.c].ty == MEM && (input.wordvalue t || t == PTR) else t == MEM && (input.wordvalue y || y == PTR)
  }
  if f.proven && k == FRAME then return t == PTR && v.imm >= 0 && v.imm < f.storage
  if k == FRAME then return f.entry == 0 && t == PTR && v.imm >= 0 && v.imm < f.storage && v.imm % 8 == 0
  if k == OFFSET then return f.entry == 0 && t == PTR && x == PTR && v.imm >= 0
  if k == NEXT then return f.entry == 0 && t == PTR && x == PTR && y == INT && v.imm > 0 && (f.proven || f.values[v.b].op == READ)
  if k == ELEMENT || k == SPAN then return f.entry == 0 && t == PTR && x == PTR && y == INT && v.imm > 0
  if k == READ then return f.entry == 0 && x == PTR && f.values[v.c].ty == MEM && (input.wordvalue t || t == PTR)
  if k == UPDATE then return f.entry == 0 && x == PTR && (input.wordvalue y || y == PTR) && f.values[v.d].ty == MEM && t == MEM
  if k == ELEMENTS then return f.entry == 0 && t == PTR && x == PTR && y == INT && f.values[v.c].op == FRAME
  if k == MOVE || k == WIPE then return f.entry == 0 && t == MEM && x == PTR && (if k == MOVE then y == PTR else v.b == 0) && v.imm % 256 > 0 && f.values[v.d].ty == MEM
  if k == COUNT then return f.entry == 0 && t == INT && x == INT && y == 0
  if k == ENTRY then return f.entry == 0 && t == PTR && v.imm > 1
  if k == GLOBAL then return f.entry == 0 && t == PTR && v.imm >= 0
  if k == DATA then return f.entry == 0 && t == PTR && v.imm >= 0
  if k == EXTEND then return t == INT && (x == I32 || x == BYTE)
  if k == SECOND then return t == INT && x == PTR && f.values[v.a].op == CALL
  if k == MEMRESULT then return t == MEM && (f.values[v.a].op == CALL || bytes.atomic f.values[v.a].op) && x != MEM
  if k == FITS then return f.entry == 0 && t == BOOL && x == INT && y == INT && v.imm > 0
  if k == BYTEADDR then return f.entry == 0 && t == PTR && x == PTR && y == INT && v.imm > 0
  if k == ALIGNED then return f.entry == 0 && t == BOOL && x == PTR && (v.imm == 2 || v.imm == 4 || v.imm == 8)
  if k == BARRIER || bytes.atomic k then return bytes.valid f v
  if k == ARG then {
    if f.entry == 0 then return v.block == 1 && v.imm >= 0 && (input.wordvalue t || t == PTR)
    if v.imm < 0 || v.imm > (if f.separate then 3 else 2) || v.block != 1 || v.a != 0 then return false
    if v.imm >= 2 then return t == INT
    if v.imm == 1 && f.entry == 3 then return t == BYTE
    return t == PTR
  }
  if k == RESOLVE then return f.entry == 0 && x == PTR && y == I32 && t == PTR
  if k == DISTANCE then return f.entry == 0 && x == PTR && y == PTR && t == INT
  if k == CONST then return v.a == 0 && (input.fits t v.imm || f.entry == 0 && t == PTR && v.imm == 0)
  if k == INIT then return v.a == 0 && t == MEM && v.block == 1
  if k == PHI then return x == t && y == t && (input.wordvalue t || t == PTR || t == MEM)
  if k == LOAD then return x == PTR && y == INT && f.values[v.c].ty == MEM && t == BYTE
  if k == STORE then return x == PTR && y == INT && f.values[v.c].ty == BYTE && f.values[v.d].ty == MEM && t == MEM
  if k >= EQ && k <= GE then return x == y && (input.numeric x || (x == BOOL || f.entry == 0 && (x == PTR || x == input.CAP)) && k <= NE) && t == BOOL
  if k == FNEG then return x == t && y == 0 && input.floating t
  if k == ADD || k >= SUB && k <= REM then return x == t && y == t && input.numeric t && (k != REM || input.integer t)
  if k >= BITAND && k <= SHR then return x == t && y == t && input.unsigned t
  if k == NOT then return x == t && (input.unsigned t || t == BOOL)
  if k == CONVERT then return input.numeric x && input.numeric t
  if k == INBOUNDS then return x == INT && y == INT && t == BOOL
  k == OVERFLOW && checked f.values[v.a] && t == BOOL
}

fn validguard f ref Func, dom ref Dom, b Block, id int -> bool = {
  let v = f.values[id]
  if f.proven then return v.op != OVERFLOW || v.a == id - 1 && f.values[v.a].block == v.block
  if v.op == BYTEADDR || bytes.atomic v.op then {
    let p = f.blocks[b.p]
    let test = f.values[p.ctrl]
    if v.op != BYTEADDR && input.width v.imm == 8 then return true
    if p.term != BRANCH || b.q != 0 || p.yes != v.block then return false
    if v.op == BYTEADDR then return test.op == FITS && test.a == v.b && test.imm == v.imm
    return test.op == ALIGNED && test.a == v.a && test.imm == f.values[v.a].imm
  }
  if v.op == INBOUNDS || v.op == OVERFLOW || v.op == FITS || v.op == ALIGNED then {
    if b.term != BRANCH || b.ctrl != id || id + 1 != b.end then return false
    let fail = if v.op == OVERFLOW then b.yes else b.no
    let trap = f.blocks[fail]
    return trap.term == TRAP && trap.site == v.site && trap.first == trap.end && trap.q == 0
  }
  if v.op == DIV && input.integer v.ty || v.op == REM || v.op == SHL || v.op == SHR then {
    let pred = f.blocks[b.p]
    let check = f.values[pred.ctrl]
    let limit = f.values[check.b]
    let div = v.op == DIV || v.op == REM
    if b.q != 0 || pred.term != BRANCH || pred.yes != v.block || f.blocks[pred.no].term != TRAP then return false
    if check.op != (if div then NE else LT) || check.a != v.b || limit.op != CONST || limit.imm != (if div then 0 else input.width v.ty) then return false
  }
  if checked v then return v.op == ADD && induction f dom v.a v.block 0 id || id + 1 < b.end && f.values[id + 1].op == OVERFLOW && f.values[id + 1].a == id
  if v.op == SPAN then {
    let upper = f.blocks[b.p]
    let range = f.blocks[upper.p]
    let lower = f.blocks[range.p]
    let hi = f.values[upper.ctrl]
    let ordered = f.values[range.ctrl]
    let lo = f.values[lower.ctrl]
    if hi.op != LE || ordered.op != LE || lo.op != GE || lo.a != v.b || ordered.a != v.b || ordered.b != hi.a then return false
    if f.values[lo.b].op != CONST || f.values[lo.b].imm != 0 then return false
    if b.q != 0 || upper.q != 0 || range.q != 0 || upper.yes != v.block || range.yes != b.p || lower.yes != upper.p then return false
    return f.blocks[upper.no].term == TRAP && f.blocks[range.no].term == TRAP && f.blocks[lower.no].term == TRAP
  }
  if v.op != LOAD && v.op != STORE && v.op != ELEMENT then return true
  let p = f.blocks[b.p]
  let cond = f.values[p.ctrl]
  let base = f.values[v.a]
  if f.entry == 0 then return b.q == 0 && p.term == BRANCH && p.yes == v.block && cond.op == INBOUNDS && cond.a == v.b
  if f.separate && base.op != ARG then return false
  let count = if f.separate && base.imm == 1 then 3 else 2
  if count == 2 && induction f dom v.b v.block 0 0 then return true
  b.q == 0 && p.term == BRANCH && p.yes == v.block && cond.op == INBOUNDS && cond.a == v.b && f.values[cond.b].op == ARG && f.values[cond.b].imm == count
}

fn verify f ref Func -> str = {
  let err = shape f
  if err.len != 0 then return err
  var dom = Dom { }
  if !dominators f dom then return "unreachable block"
  for i in 1..f.nb + 1 {
    let b = f.blocks[i]
    let p = f.blocks[b.p]
    let q = f.blocks[b.q]
    var mem = if b.q != 0 && p.mem != q.mem then 0 else p.mem
    var seen = false
    for id in b.first..b.end {
      let v = f.values[id]
      if v.op == PHI && (v.a == 0 || v.b == 0) then return "phi arity"
      if !validtype f v then return "value type"
      if v.op == PHI then {
        if seen || b.q == 0 || v.c != b.p || v.d != b.q then return "phi edges"
        if !available f dom v.a b.p p.end || !available f dom v.b b.q q.end then return "phi dominance"
        if v.ty == MEM then {
          if mem != 0 || v.a != p.mem || v.b != q.mem then return "memory phi"
          mem = id
        }
        continue
      }
      seen = true
      if v.op == CALL then {
        if v.d != mem || !available f dom mem i id then return "call memory"
        for k in v.a..v.a + v.b {
          let arg = f.args[k]
          if !available f dom arg i id || f.values[arg].ty == MEM then return "call argument"
        }
        if v.ty == MEM then mem = id else if id + 1 >= b.end || f.values[id + 1].op != MEMRESULT then return "missing call memory"
        continue
      }
      if v.op == BARRIER || bytes.atomic v.op then {
        if v.d != mem then return "atomic memory"
        if v.ty == MEM then mem = id else if id + 1 >= b.end || f.values[id + 1].op != MEMRESULT then return "missing atomic memory"
      }
      if v.op == SECOND && (v.a != id - 2 || f.values[v.a].block != i) then return "call length"
      if v.op == MEMRESULT then {
        if v.a != id - 1 || f.values[v.a].block != i then return "call projection"
        mem = id
      }
      if v.a != 0 && !available f dom v.a i id || v.b != 0 && !available f dom v.b i id || v.c != 0 && !available f dom v.c i id || v.d != 0 && !available f dom v.d i id then return "dominance"
      if !validguard f dom b id then return "failure edge"
      if v.op == INIT then {
        if mem != 0 then return "duplicate initial memory"
        mem = id
      } else if (v.op == LOAD || v.op == READ) && v.c != mem then return "stale load" else if v.op == STORE || v.op == UPDATE || v.op == MOVE || v.op == WIPE then {
        if v.d != mem then return "stale store"
        mem = id
      }
    }
    if b.mem != mem || !available f dom mem i b.end then return "memory order"
    if b.ctrl != 0 && !available f dom b.ctrl i b.end then return "control dominance"
    let len = f.lengths[i]
    if b.term == RETURN && f.result == input.STR then {
      if len <= 0 || len > f.nv || !available f dom len i b.end || f.values[len].ty != INT then return "return length"
    } else if len != 0 then return "unexpected return length"
    let ty = f.values[b.ctrl].ty
    if b.term == BRANCH && ty != BOOL then return "branch type"
    if b.term == RETURN && ty != (if f.entry == 0 then if f.result >= layout.FIRST then PTR else f.result else if f.entry == 1 then INT else PTR) then return "return type"
  }
  ""
}

type Outcome = rec
  result int,
  trap int,
  reads int,
  writes int

fn over a int, b int -> bool = b > 0 && a > 9223372036854775807 - b || b < 0 && a < -9223372036854775808 - b

-- Interpret verified graphs only. Pointers are input numbers, never
-- addresses. Evaluate every incoming phi before assigning any result.
fn eval f ref Func, dst view byte, src str, fill byte -> Outcome = {
  assert f.entry >= 1 && f.entry <= 3
  assert f.separate || f.entry == 3 || dst.len == src.len
  var result = Outcome { }
  var scratch = buffer int
  let n = f.nv + 1
  for _ in 0..2 * n { push scratch 0 }
  let values = scratch[0..n]
  let inputs = scratch[n..2 * n]
  var i = 1
  var prev = 0
  loop {
    let b = ref f.blocks[i]
    var first = b.first
    while first < b.end && f.values[first].op == PHI {
      let v = ref f.values[first]
      inputs[first] = values[if b.p == prev then v.a else v.b]
      first = first + 1
    }
    for j in b.first..first { values[j] = inputs[j] }
    for j in first..b.end {
      let v = ref f.values[j]
      let op = v.op
      let x = values[v.a]
      let y = values[v.b]
      if op == ARG then values[j] = if v.imm == 3 then src.len else if v.imm == 2 then dst.len else if v.imm == 1 && f.entry == 3 then int fill else v.imm else if op == CONST then values[j] = v.imm else if op == LOAD then {
        values[j] = int (if x == 0 then dst[y] else src[y])
        result.reads = result.reads + 1
      } else if op == STORE then {
        assert x == 0
        dst[y] = byte values[v.c]
        result.writes = result.writes + 1
      } else if op == ADD then {
        if !over x y then values[j] = x + y
      } else if op == OVERFLOW then {
        let add = ref f.values[v.a]
        values[j] = if over values[add.a] values[add.b] then 1 else 0
      } else if op == INBOUNDS then values[j] = if x >= 0 && x < y then 1 else 0 else if op != INIT then {
        values[j] = if compare op x y then 1 else 0
      }
    }
    if b.term == RETURN then {
      result.result = values[b.ctrl]
      return result
    }
    if b.term == TRAP then {
      result.trap = b.site
      return result
    }
    prev = i
    i = if b.term == JUMP || values[b.ctrl] != 0 then b.yes else b.no
  }
}

fn compare op int, x int, y int -> bool = {
  if op == EQ then return x == y
  if op == NE then return x != y
  if op == LT then return x < y
  if op == LE then return x <= y
  if op == GT then return x > y
  x >= y
}

-- Whether v is how many elements something has, which is never negative.
fn is_length f ref Func, v Value -> bool = v.op == COUNT || v.op == ARG && v.ty == INT && v.imm < 64 && f.counted >> u64 v.imm & 1 != 0

-- A nonnegative initial index and a unit step. The caller must also
-- establish that the step is only reached on the true edge of i < limit.
fn unit_index f ref Func, i int -> bool = {
  let v = f.values[i]
  if v.op != PHI || v.ty != INT then return false
  let lo = f.values[v.a]
  if lo.op != CONST || lo.imm < 0 then return false
  let next = f.values[v.b]
  next.op == ADD && next.a == i && f.values[next.b].op == CONST && f.values[next.b].imm == 1
}

-- For byte indexing, limit must also be the wrapper's shared count.
-- Repeat the proof on the final graph when verifying removed checks.
fn induction f ref Func, dom ref Dom, i int, block int, limit int, step int -> bool = {
  if !unit_index f i then return false
  let v = f.values[i]
  let head = f.blocks[v.block]
  let cond = f.values[head.ctrl]
  if head.term != BRANCH || cond.op != LT || cond.a != i then return false
  if step == 0 then {
    let bound = f.values[cond.b]
    if bound.op != ARG || bound.imm != 2 || limit != 0 && cond.b != limit then return false
  } else if step != v.b then return false
  if f.blocks[head.yes].q != 0 then return false
  dominates dom head.yes block && dominates dom head.yes f.values[v.b].block
}

-- Preserve the selected edge's phi operand, even if it was second.
fn reachable f ref Func = {
  var seen = arr LABELS bool
  seen[1] = true
  for _ in 0..f.nb {
    var change = false
    for i in 1..f.nb + 1 {
      if !seen[i] then continue
      let b = f.blocks[i]
      if b.yes != 0 && !seen[b.yes] then {
        seen[b.yes] = true
        change = true
      }
      if b.no != 0 && !seen[b.no] then {
        seen[b.no] = true
        change = true
      }
    }
    if !change then break
  }
  var number = arr LABELS int
  var n = 0
  for i in 1..f.nb + 1 {
    if !seen[i] then {
      for id in f.blocks[i].first..f.blocks[i].end { f.values[id].block = 0 }
      continue
    }
    n = n + 1
    number[i] = n
    let b = ref f.blocks[i]
    if !seen[b.q] || !connects f b.q i then b.q = 0
    let second = i != 1 && (!seen[b.p] || !connects f b.p i)
    if second then {
      b.p = b.q
      b.q = 0
    }
    for id in b.first..b.end {
      let v = ref f.values[id]
      if v.op != PHI then break
      if second then v.a = v.b
      if b.q == 0 then v.b = 0
    }
  }
  for i in 1..f.nb + 1 {
    if !seen[i] then continue
    var b = f.blocks[i]
    b.p = number[b.p]
    b.q = number[b.q]
    b.yes = number[b.yes]
    b.no = number[b.no]
    for id in b.first..b.end {
      let v = ref f.values[id]
      v.block = number[i]
      if v.op == PHI then {
        v.c = b.p
        v.d = b.q
      }
    }
    f.blocks[number[i]] = b
    f.reasons[number[i]] = f.reasons[i]
    f.origins[number[i]] = f.origins[i]
    f.lengths[number[i]] = f.lengths[i]
  }
  f.nb = n
}

-- Memory and terminator inputs are roots. Unused arithmetic results
-- cannot discard faults because the failure branches are roots too.
fn sweep f ref Func = {
  var live = arr SLOTS int
  var work = arr SLOTS int
  var n = 0
  for i in 1..f.nb + 1 {
    let b = f.blocks[i]
    n = keep live work n b.ctrl
    n = keep live work n b.mem
    n = keep live work n f.lengths[i]
  }
  while n > 0 {
    n = n - 1
    let v = f.values[work[n]]
    if v.op == CALL then {
      for k in v.a..v.a + v.b { n = keep live work n f.args[k] }
      n = keep live work n v.d
      continue
    }
    n = keep live work n v.a
    n = keep live work n v.b
    if v.op == PHI then continue
    n = keep live work n v.c
    n = keep live work n v.d
  }
  compact f live[0..live.len]
  simplify f
}

fn keep live ref arr SLOTS int, work ref arr SLOTS int, n int, id int -> int = {
  if id == 0 || live[id] != 0 then return n
  live[id] = id
  work[n] = id
  n + 1
}

fn literal v ref Value, n int = {
  v.op = CONST
  v.a = 0
  v.b = 0
  v.imm = n
}

-- When a checked sum overflows the result is unreachable. Keep the
-- trapping edge and give its dead success path a temporary zero.
fn fold f ref Func, alias ref arr SLOTS int, id int = {
  let v = ref f.values[id]
  let x = f.values[v.a]
  let y = f.values[v.b]
  if v.op == ADD && id < f.nv && f.values[id + 1].op == OVERFLOW then {
    if x.op == CONST && y.op == CONST then {
      let fail = over x.imm y.imm
      literal f.values[id + 1] (if fail then 1 else 0)
      literal v (if fail then 0 else x.imm + y.imm)
    } else if x.op == CONST && x.imm == 0 || y.op == CONST && y.imm == 0 then {
      alias[id] = if x.op == CONST then v.b else v.a
      literal f.values[id + 1] 0
    }
  } else if v.op >= EQ && v.op <= GE && !input.floating x.ty && x.op == CONST && y.op == CONST then {
    literal v (if compare v.op x.imm y.imm then 1 else 0)
  }
}

-- Limit value numbering to expressions with fully represented effects.
-- A load consumes the same memory ID and its earlier read must dominate.
fn equivalent f ref Func, dom ref Dom, id int -> int = {
  let v = f.values[id]
  if v.op != CONST && v.op != LOAD && !(v.op >= EQ && v.op <= GE) then return id
  for j in 1..id {
    let x = ref f.values[j]
    if x.op == v.op && x.ty == v.ty && x.a == v.a && x.b == v.b && x.c == v.c && x.imm == v.imm && available f dom j v.block id then return j
  }
  id
}

-- A discharged check leaves a jump into the continuation. Join
-- contiguous chains when the continuation has no other predecessor.
fn merge f ref Func -> bool = {
  var changed = false
  for i in 1..f.nb + 1 {
    let b = ref f.blocks[i]
    if b.term != JUMP || b.yes == i then continue
    let id = b.yes
    let next = f.blocks[id]
    if next.q != 0 || next.p != i || b.end != next.first then continue
    b.end = next.end
    b.term = next.term
    b.yes = next.yes
    b.no = next.no
    b.ctrl = next.ctrl
    b.mem = next.mem
    b.site = next.site
    f.lengths[i] = f.lengths[id]
    f.reasons[i] = f.reasons[id]
    f.origins[i] = f.origins[id]
    if b.yes != 0 then {
      let out = ref f.blocks[b.yes]
      if out.p == id then out.p = i else out.q = i
    }
    if b.no != 0 then {
      let out = ref f.blocks[b.no]
      if out.p == id then out.p = i else out.q = i
    }
    f.blocks[id] = Block { }
    changed = true
  }
  changed
}

fn rewrite f ref Func, level int -> bool = {
  var dom = Dom { }
  if !dominators f dom then return false
  var alias = arr SLOTS int
  for id in 1..f.nv + 1 {
    alias[id] = id
    let v = f.values[id]
    if level == 1 then fold f alias id else if level == 2 then alias[id] = equivalent f dom id else if v.op == INBOUNDS && induction f dom v.a v.block v.b 0 then literal f.values[id] 1 else if v.op == OVERFLOW && induction f dom f.values[v.a].a v.block 0 v.a then literal f.values[id] 0
    alias[id] = alias[alias[id]]
  }
  let nv = f.nv
  let nb = f.nb
  compact f alias[0..alias.len]
  var changed = false
  for i in 1..f.nb + 1 {
    let b = ref f.blocks[i]
    let cond = f.values[b.ctrl]
    if b.term != BRANCH || cond.op != CONST then continue
    if cond.imm == 0 then b.yes = b.no
    b.term = JUMP
    b.no = 0
    b.ctrl = 0
    changed = true
  }
  if !changed && level == 3 then changed = merge f
  if changed then reachable f
  sweep f
  changed || f.nb < nb || f.nv < nv
}

fn optimize f ref Func, level int -> str = {
  if f.entry == 0 then return "app optimization unsupported"
  if level < 0 || level > 3 then return "unknown optimization level"
  let before = verify f
  if before.len != 0 then return before
  for pass in 1..level + 1 {
    let budget = f.nv + f.nb + 1
    for i in 0..budget {
      let changed = rewrite f pass
      let err = verify f
      if err.len != 0 then return err
      if !changed then break
      if i + 1 == budget then return "nonconverging SSA rewrite"
    }
  }
  ""
}
