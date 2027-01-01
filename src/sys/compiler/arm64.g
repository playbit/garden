-- A runtime has a descriptor followed by at most one RX page.
-- Ordinary functions instead borrow the remaining object text buffer.
const HEADER int = 67

const CAPACITY int = 4096
const LIMIT int = HEADER + CAPACITY

type Buffer = rec
  bytes view byte,
  size int,
  base int,
  entries int,
  error int

-- Address relocations use zero for literals and one ID beyond
-- the private symbol table for this object's zero-filled storage.
const GLOBALS int = 8192

const FUNCTION int = GLOBALS + 1
const BAD_TARGET int = 1
const TOO_BIG int = 2
const BAD_OPERAND int = 3
const BAD_FUNCTION int = 4
const PRESSURE int = 5

fn fail p ref Buffer, reason int -> bool = {
  if p.error == 0 then p.error = reason
  p.size = 0
  false
}

fn begin p ref Buffer, t input.Target -> bool = {
  p.error = 0
  if p.bytes.len != LIMIT || t.header != HEADER || t.page != CAPACITY || t.tag.len != 18 || t.tag[17] != 0 then return fail p BAD_TARGET
  if t.isa <= 0 || t.isa > 0xffffffff || t.base < 0 || t.base > 0x7fffffffffffffff - CAPACITY || t.base % CAPACITY != 0 then return fail p BAD_TARGET
  std.blit p.bytes[0..18] t.tag
  store p.bytes 18 (u32 t.isa)
  p.size = HEADER
  p.base = t.base
  p.entries = 0
  true
}

-- Zero is outside the encoder's instruction subset and signals a bad operand.
fn word p ref Buffer, ins u32 = {
  if p.error != 0 then return
  if ins == 0 then {
    let _ = fail p BAD_OPERAND
    return
  }
  if p.size > p.bytes.len - 4 then {
    let _ = fail p TOO_BIG
    return
  }
  store p.bytes p.size ins
  p.size = p.size + 4
}

-- Arm A64 data processing and register-offset byte loads and stores.
-- Register 31 means SP or ZR depending on the instruction, never a value.
fn valid r int -> bool = r >= 0 && r < 31

fn triple op u32, dst int, a int, b int -> u32 = {
  if !valid dst || !valid a || !valid b then return 0
  op | u32 dst | u32 a << 5 | u32 b << 16
}

fn move dst int, src int -> u32 = {
  if !valid dst || !valid src then return 0
  0xaa0003e0 | u32 src << 16 | u32 dst
}

-- MOVN initializes all other lanes to ones. Taking the one's
-- complement this way handles the smallest signed integer too.
fn constant p ref Buffer, dst int, n int = {
  if !valid dst then {
    let _ = fail p BAD_OPERAND
    return
  }
  let neg = n < 0
  var bits = u64 (if neg then -(n + 1) else n)
  if bits >> 16 != 0 && ones n != 0 then {
    word p (0xb20003e0 | ones n | u32 dst)
    return
  }
  let base = if neg then u32 0x92800000 else u32 0xd2800000
  var op = base
  for i in 0..4 {
    let half = bits & 65535
    bits = bits >> 16
    if half == 0 && (op != base || bits != 0) then continue
    let part = if neg && op != base then half ^ 65535 else half
    word p (op | u32 i << 21 | u32 part << 5 | u32 dst)
    op = 0xf2800000
  }
}

fn displacement bytes int, bits int -> u32 = {
  let scale = int (u32 1 << u32 bits)
  if bytes % 4 != 0 || bytes < -2 * scale || bytes >= 2 * scale then return 0xffffffff
  u32 ((bytes / 4 + scale) % scale)
}

fn branch bytes int -> u32 = {
  let rel = displacement bytes 26
  if rel == 0xffffffff then return 0
  0x14000000 | rel
}

fn cmp a int, b int -> u32 = {
  if !valid a || !valid b then return 0
  0xeb00001f | u32 a << 5 | u32 b << 16
}

fn condition op int -> int = match op {
  ssa.EQ => 0
  ssa.NE => 1
  ssa.INBOUNDS => 3
  ssa.OVERFLOW => 6
  ssa.GE => 10
  ssa.LT => 11
  ssa.GT => 12
  ssa.LE => 13
  _ => -1
}

fn cset dst int, cond int -> u32 = {
  if !valid dst || cond < 0 || cond > 13 then return 0
  0x9a9f07e0 | (u32 cond ^ 1) << 12 | u32 dst
}

-- Stack slots start above the outgoing call area. x14/x15 reload
-- operands, x16 breaks copy cycles and x17 carries spill-to-spill moves.
fn stack offset int, r int, loadop bool -> u32 = {
  if !valid r || offset < 0 || offset > 32760 || offset % 8 != 0 then return 0
  let op = if loadop then u32 0xf94003e0 else u32 0xf90003e0
  op | u32 (offset / 8) << 10 | u32 r
}

fn reload p ref Buffer, l ref Layout, loc int, scratch int -> int = {
  if loc < reg.FIRST_SLOT then return loc
  word p (stack (l.outgoing + 8 * (loc - reg.FIRST_SLOT)) scratch true)
  scratch
}

fn transfer p ref Buffer, l ref Layout, dst int, src int = {
  if dst == src then return
  if dst >= reg.FIRST_SLOT then {
    let r = reload p l src 17
    word p (stack (l.outgoing + 8 * (dst - reg.FIRST_SLOT)) r false)
  } else if src >= reg.FIRST_SLOT then {
    let _ = reload p l src dst
  } else word p (move dst src)
}

-- The critical edge from a conditional branch gets its own sequence
-- of moves. Emit destinations that are no longer sources first. If all
-- remaining moves form cycles, save one old value in x16.
type Move = rec dst int, src int

type Copies = rec count int, list buffer Move

fn assign c ref Copies, dst int, src int = {
  if dst == src then return
  push c.list Move { dst, src }
  c.count = c.count + 1
}

fn moves p ref Buffer, l ref Layout, c ref Copies = {
  while c.count > 0 {
    var needed = arr reg.LOCATIONS bool
    for i in 0..c.count { needed[c.list[i].src] = true }
    var progress = false
    var i = 0
    while i < c.count {
      if needed[c.list[i].dst] then {
        i = i + 1
        continue
      }
      transfer p l c.list[i].dst c.list[i].src
      progress = true
      c.count = c.count - 1
      c.list[i] = c.list[c.count]
    }
    if !progress then {
      let tail = c.count - 1
      transfer p l 16 c.list[tail].src
      c.list[tail].src = 16
    }
  }
}

-- Labels and pending jumps refer to byte offsets in the output buffer.
const JUMPS int = 2 * ssa.BLOCKS

type Layout = rec
  label arr reg.LABELS int,
  next int,
  fix arr JUMPS Fix,
  count int,
  plan reg.Plan,
  app bool,
  trap int,
  frame int,
  storage int,
  outgoing int,
  saved u64,
  restore int,
  optimize bool,
  flags arr reg.SLOTS bool,
  refs buffer Relocation

-- A branch to a block whose place is not known yet. cond is -1 for a plain
-- branch, a condition of the flags, or HELD + 2 * r for a branch taken while
-- register r is zero. An odd cond is the opposite of the even one below it.
type Fix = rec pos int, target int, cond int

const HELD int = 32

fn immediate op u32, dst int, a int, imm int -> u32 = {
  if !valid dst || !valid a || imm < 0 || imm > 4095 then return 0
  op | u32 dst | u32 a << 5 | u32 imm << 10
}

fn conditional cond int, bytes int -> u32 = {
  let rel = displacement bytes 19
  if cond >= HELD && rel != 0xffffffff && valid ((cond - HELD) / 2) then return 0xb4000000 | u32 (cond % 2) << 24 | rel << 5 | u32 ((cond - HELD) / 2)
  if rel == 0xffffffff || cond < 0 || cond > 13 then return 0
  0x54000000 | rel << 5 | u32 cond
}

-- Constants and relocatable or frame addresses have no register
-- inputs and may be materialized directly at their sole point of use.
fn immediate_value op int -> bool = op == ssa.CONST || op == ssa.FRAME || op == ssa.ENTRY || op == ssa.DATA || op == ssa.GLOBAL

fn materialize p ref Buffer, l ref Layout, v ssa.Value, dst int = {
  if v.op == ssa.CONST then constant p dst v.imm else if v.op == ssa.FRAME then {
    let offset = l.outgoing + 8 * l.plan.slots + v.imm
    relative p dst offset false
  } else if v.op == ssa.ENTRY then relocation p l FUNCTION v.imm dst else relocation p l (if v.op == ssa.GLOBAL then GLOBALS else 0) v.imm dst
}

-- A run of ones, which may wrap around, as the immediate of AND, ORR, EOR
-- and TST (Arm ARM, DecodeBitMasks). Zero if n is not one.
fn run start int, len int -> u32 = 0x400000 | u32 ((64 - start) % 64) << 16 | u32 (len - 1) << 10

fn ones n int -> u32 = {
  if n == 0 || n == -1 then return 0
  var bits = u64 (if n < 0 then -(n + 1) else n)
  var start = 0
  while bits & 1 == 0 {
    bits = bits >> 1
    start = start + 1
  }
  var len = 0
  while bits & 1 != 0 {
    bits = bits >> 1
    len = len + 1
  }
  if bits != 0 then return 0
  if n < 0 then run ((start + len) % 64) (64 - len) else run start len
}

-- Whether the instruction for v takes its second operand as an immediate.
fn takes f ref ssa.Func, v ssa.Value -> bool = {
  let rhs = f.values[v.b]
  if rhs.op != ssa.CONST || input.floating rhs.ty then return false
  let small = rhs.imm >= 0 && rhs.imm <= 4095
  if v.op == ssa.ADD || v.op == ssa.SUB then return small
  if v.op >= ssa.BITAND && v.op <= ssa.BITXOR then return ones rhs.imm != 0
  if v.op == ssa.SHL || v.op == ssa.SHR then return small && rhs.imm < input.width v.ty
  if v.op == ssa.DIV || v.op == ssa.REM then return v.imm == 1 && rhs.imm > 1 && power rhs.imm >= 0
  v.op >= ssa.LOAD && v.op <= ssa.INBOUNDS && small
}

-- A constant or an address needs no register if each of its uses can make
-- it or hold it in the instruction. A final single-use comparison can stay
-- in NZCV.
fn selectops f ref ssa.Func, l ref Layout = {
  var uses = arr reg.SLOTS int
  var made = arr reg.SLOTS int
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.op == ssa.CALL then {
      for j in 0..v.b {
        let id = f.args[v.a + j]
        uses[id] = uses[id] + 1
        if j < 8 then made[id] = made[id] + 1
      }
      continue
    }
    uses[v.a] = uses[v.a] + 1
    uses[v.b] = uses[v.b] + 1
    if v.op == ssa.PHI then {
      made[v.a] = made[v.a] + 1
      made[v.b] = made[v.b] + 1
      continue
    }
    if reg.third v.op then uses[v.c] = uses[v.c] + 1
    if takes f v then made[v.b] = made[v.b] + 1
    if v.op == ssa.ELEMENTS then made[v.c] = made[v.c] + 1
    if v.op == ssa.MOVE || v.op == ssa.WIPE then {
      if f.values[v.a].op == ssa.FRAME then made[v.a] = made[v.a] + 1
      if f.values[v.b].op == ssa.FRAME then made[v.b] = made[v.b] + 1
    }
    if v.op == ssa.READ || v.op == ssa.UPDATE then {
      let indexed = if v.op == ssa.READ then v.b else v.c
      if indexed == 0 && f.values[v.a].op == ssa.FRAME then made[v.a] = made[v.a] + 1
      if v.op == ssa.UPDATE && nothing f.values[v.b] then made[v.b] = made[v.b] + 1
    }
  }
  for i in 1..f.nb + 1 {
    let ctrl = f.blocks[i].ctrl
    let len = f.lengths[i]
    uses[ctrl] = uses[ctrl] + 1
    uses[len] = uses[len] + 1
    if f.blocks[i].term == ssa.RETURN then {
      made[ctrl] = made[ctrl] + 1
      made[len] = made[len] + 1
    }
  }
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    let b = f.blocks[v.block]
    if immediate_value v.op && uses[i] == made[i] then l.plan.folded[i] = true
    if b.term == ssa.BRANCH && b.ctrl == i && uses[i] == 1 && i + 1 == b.end && condition v.op >= 0 then l.flags[i] = true
  }
}

fn nothing v ssa.Value -> bool = v.op == ssa.CONST && v.imm == 0

-- Put a value where a call, a return or the other side of an edge needs it.
fn deliver p ref Buffer, f ref ssa.Func, l ref Layout, dst int, id int = {
  if !l.plan.folded[id] then {
    transfer p l dst l.plan.loc[id]
    return
  }
  let r = if dst >= reg.FIRST_SLOT then 17 else dst
  materialize p l f.values[id] r
  if r != dst then transfer p l dst r
}

fn fixup p ref Buffer, l ref Layout, target int, cond int = {
  l.fix[l.count] = Fix { p.size, target, cond }
  l.count = l.count + 1
  word p (branch 0)
}

-- After the backedge copies, a header consisting solely of phis and a
-- flag test can run at the bottom of the loop. Neither successor may
-- need a second set of phi copies.
fn can_rotate f ref ssa.Func, l ref Layout, pred int, head ssa.Block -> bool = {
  if head.q != pred || head.term != ssa.BRANCH || f.blocks[pred].term != ssa.JUMP then return false
  if !l.flags[head.ctrl] || f.values[head.ctrl].op != ssa.LT then return false
  if f.blocks[head.yes].q != 0 || f.blocks[head.no].q != 0 then return false
  for i in head.first..head.ctrl { if f.values[i].op != ssa.PHI then return false }
  true
}

-- Whether a branch can go straight to the target, with nothing to move.
fn plain f ref ssa.Func, l ref Layout, pred int, target int -> bool = {
  let block = f.blocks[target]
  if block.q == 0 then return true
  if target <= pred && can_rotate f l pred block then return false
  for i in block.first..block.end {
    let v = f.values[i]
    if v.op != ssa.PHI then break
    if v.ty == ssa.MEM then continue
    let src = if block.p == pred then v.a else v.b
    if l.plan.folded[src] || l.plan.loc[src] != l.plan.loc[i] then return false
  }
  true
}

fn edge p ref Buffer, f ref ssa.Func, l ref Layout, pred int, target int, fall bool = {
  let block = f.blocks[target]
  var c = Copies { }
  for i in block.first..block.end {
    let v = f.values[i]
    if v.op != ssa.PHI then break
    if v.ty == ssa.MEM then continue
    let src = if block.p == pred then v.a else v.b
    if !l.plan.folded[src] then assign c l.plan.loc[i] l.plan.loc[src]
  }
  moves p l c
  for i in block.first..block.end {
    let v = f.values[i]
    if v.op != ssa.PHI then break
    let src = if block.p == pred then v.a else v.b
    if v.ty != ssa.MEM && l.plan.folded[src] then deliver p f l l.plan.loc[i] src
  }
  if l.optimize && target < pred && can_rotate f l pred block then {
    value p f l block.ctrl
    fixup p l block.yes (scalar.predicate f block.ctrl)
    if block.no != l.next then fixup p l block.no (-1)
  } else if !fall || !l.optimize || target != l.next then fixup p l target (-1)
}

-- Fixed fields use an address already checked by the layout pass.
-- Signed narrow loads extend into the full register.
fn width ty int -> int = if ty == ssa.PTR then 8 else input.width ty / 8

fn access ty int, loadop bool -> u32 = {
  if ty == ssa.PTR || input.width ty == 64 then return if loadop then 0xf9400000 else 0xf9000000
  if input.width ty == 32 then return if !loadop then 0xb9000000 else if input.signed ty then 0xb9800000 else 0xb9400000
  if input.width ty == 16 then return if !loadop then 0x79000000 else if input.signed ty then 0x79800000 else 0x79400000
  if !loadop then 0x39000000 else if input.signed ty then 0x39800000 else 0x39400000
}

-- Keep the null pointer or null displacement at zero.
fn value p ref Buffer, f ref ssa.Func, l ref Layout, i int = {
  let v = f.values[i]
  if v.op == ssa.INIT || v.op == ssa.PHI || v.op == ssa.MEMRESULT || l.plan.folded[i] then return
  let dst = if l.plan.loc[i] >= reg.FIRST_SLOT then 14 else l.plan.loc[i]
  if v.op == ssa.ARG then {
    if l.app then argument p l v dst
    return
  }
  if v.op == ssa.CALL then {
    call p f l v dst
    return
  }
  if v.op == ssa.SECOND then {
    word p (move dst 1)
    return
  }
  if immediate_value v.op then {
    materialize p l v dst
    return
  }
  if v.op == ssa.READ || v.op == ssa.UPDATE then {
    memory p f l v dst
    return
  }
  if v.op == ssa.MOVE || v.op == ssa.WIPE then {
    brief p f l v
    return
  }
  let checked = i < f.nv && f.values[i + 1].op == ssa.OVERFLOW
  let a = if v.op == ssa.OVERFLOW then 0 else reload p l l.plan.loc[v.a] 14
  let b = if l.plan.folded[v.b] then 0 else reload p l l.plan.loc[v.b] 15
  let imm = f.values[v.b].imm
  if v.op == ssa.ELEMENTS then {
    let place = l.outgoing + 8 * l.plan.slots + f.values[v.c].imm
    framepair p place a b false
    relative p 16 place false
    word p (immediate 0xf100001f 0 b 0)
    word p (csel dst 16 a)
  } else if v.op == ssa.COUNT then {
    word p (0xd378f810 | u32 a << 5)
    word p (immediate 0xf100001f 0 a 0)
    word p (csel dst 16 a)
  } else if v.op == ssa.FITS then atomic.fits p v.imm dst a b else if v.op == ssa.BYTEADDR then word p (triple 0x8b000000 dst a b) else if v.op == ssa.ALIGNED then {
    word p (0xf240001f | atomic.scale (8 * v.imm) - 1 << 10 | u32 a << 5)
    word p (cset dst 0)
  } else if v.op == ssa.BARRIER then word p 0xd5033bbf else if ssa.bytes.atomic v.op then {
    let next = reload p l l.plan.loc[v.c] 17
    atomic.access p v.op v.imm dst a b next
  } else if v.op == ssa.RESOLVE || v.op == ssa.DISTANCE then {
    word p (immediate 0xf100001f 0 b 0)
    if v.op == ssa.RESOLVE then word p (triple 0x8b000000 dst a b) else word p (triple 0xcb000000 dst b a)
    word p (0x9a9f1000 | u32 dst << 5 | u32 dst)
  } else if v.op == ssa.OFFSET then {
    if v.imm <= 4095 then word p (immediate 0x91000000 dst a v.imm) else {
      constant p 16 v.imm
      word p (triple 0x8b000000 dst a 16)
    }
  } else if v.op == ssa.ELEMENT || v.op == ssa.SPAN || v.op == ssa.NEXT then {
    let shift = power v.imm
    if shift >= 0 then word p (triple (0x8b000000 | u32 shift << 10) dst a b) else {
      constant p 16 v.imm
      word p (triple (0x9b000000 | u32 a << 10) dst b 16)
    }
  } else if v.op == ssa.EXTEND then {
    extend p f.values[v.a].ty dst a
  } else if v.op == ssa.CONVERT then {
    let source = f.values[v.a].ty
    if input.floating source || input.floating v.ty then fp.convert p v.ty source dst a else scalar.convert p v.ty source dst a checked
  } else if input.floating v.ty then {
    fp.math p v dst a b
  } else if v.op == ssa.ADD || v.op >= ssa.SUB && v.op <= ssa.REM then {
    scalar.math p v dst a b (if l.plan.folded[v.b] then imm else -1) checked
  } else if v.op >= ssa.BITAND && v.op <= ssa.NOT then {
    scalar.bitwise p v dst a b imm l.plan.folded[v.b]
  } else if v.op == ssa.LOAD then {
    if l.plan.folded[v.b] then word p (immediate 0x39400000 dst a imm) else word p (triple 0x38606800 dst a b)
  } else if v.op == ssa.STORE then {
    let src = reload p l l.plan.loc[v.c] 17
    if l.plan.folded[v.b] then word p (immediate 0x39000000 src a imm) else word p (triple 0x38206800 src a b)
  } else {
    if v.op == ssa.OVERFLOW then {
      if v.a != i - 1 || f.values[v.a].block != v.block || !ssa.checked f.values[v.a] then {
        let _ = fail p BAD_FUNCTION
        return
      }
    } else if input.floating f.values[v.a].ty then fp.compare p f.values[v.a].ty a b else if l.plan.folded[v.b] then word p (immediate 0xf100001f 0 a imm) else word p (cmp a b)
    if !l.flags[i] then word p (cset dst (scalar.predicate f i))
  }
}

-- Take yes if the comparison before found a negative number.
fn csel dst int, yes int, no int -> u32 = 0x9a80b000 | u32 no << 16 | u32 yes << 5 | u32 dst

-- The exponent of a power of two, or -1.
fn power n int -> int = {
  for k in 0..63 { if n == int (u64 1 << u64 k) then return k }
  -1
}

-- An access names a base and either a byte offset or an index, which the
-- instruction scales by the size of the access or by one.
fn memory p ref Buffer, f ref ssa.Func, l ref Layout, v ssa.Value, dst int = {
  let read = v.op == ssa.READ
  let ty = if read then v.ty else f.values[v.b].ty
  let index = if read then v.b else v.c
  let target = if read then dst else if l.plan.folded[v.b] then 31 else reload p l l.plan.loc[v.b] 15
  let op = access ty read
  if index != 0 then {
    let base = reload p l l.plan.loc[v.a] 14
    let i = reload p l l.plan.loc[index] 17
    let scaled = if v.imm > 1 then u32 0x1000 else u32 0
    word p (op - 0x01000000 + 0x00206800 | scaled | u32 i << 16 | u32 base << 5 | u32 target)
    return
  }
  var base = 31
  var offset = v.imm
  if l.plan.folded[v.a] then offset = offset + l.outgoing + 8 * l.plan.slots + f.values[v.a].imm else base = reload p l l.plan.loc[v.a] 14
  let size = width ty
  if offset % size != 0 || offset / size > 4095 then {
    if base == 31 then relative p 14 offset false else {
      constant p 16 offset
      word p (triple 0x8b000000 14 base 16)
    }
    base = 14
    offset = 0
  }
  word p (op | u32 (offset / size) << 10 | u32 base << 5 | u32 target)
}

-- Walk one iteration from the true edge to the backedge. The only
-- effect must be a byte store indexed by the induction variable, in one
-- value or with its address in the value before.
-- A bounds check can be bypassed only for the very same length. Without
-- one the limit can be any number, and the distance to it from a start
-- above zero could wrap.
fn fill_operands f ref ssa.Func, head ssa.Block, test ssa.Value -> int, int = {
  let step = f.values[test.a].b
  let body_id = f.values[step].block
  let body = f.blocks[body_id]
  if body.q != 0 || body.first >= step then return 0, 0
  if head.yes != body_id then {
    let guard = f.blocks[head.yes]
    if guard.q != 0 || guard.term != ssa.BRANCH || guard.yes != body_id || guard.ctrl != guard.end - 1 then return 0, 0
    let check = f.values[guard.ctrl]
    if check.op != ssa.INBOUNDS || check.a != test.a || check.b != test.b then return 0, 0
    for id in guard.first..guard.ctrl { if f.values[id].op != ssa.CONST then return 0, 0 }
  } else if f.values[f.values[test.a].a].imm != 0 then {
    let limit = f.values[test.b]
    if !ssa.is_length f limit && (limit.op != ssa.CONST || limit.imm < 0) then return 0, 0
  }
  if body_id == head.q then {
    if body.term != ssa.JUMP || body.end != step + 1 then return 0, 0
  } else {
    let latch = f.blocks[head.q]
    if latch.q != 0 || latch.term != ssa.JUMP || latch.first != latch.end then return 0, 0
    if body.term != ssa.BRANCH || body.no != head.q || body.ctrl != step + 1 || body.end != step + 2 then return 0, 0
    let check = f.values[body.ctrl]
    if check.op != ssa.OVERFLOW || check.a != step then return 0, 0
  }
  var id = body.first
  while id < step && f.values[id].op == ssa.CONST { id = id + 1 }
  let access = f.values[id]
  if (if access.op == ssa.UPDATE then access.c else access.b) != test.a then return 0, 0
  var source = if access.op == ssa.UPDATE then access.b else access.c
  if access.op == ssa.ELEMENT && access.imm == 1 then {
    let put = f.values[id + 1]
    if put.op != ssa.UPDATE || put.a != id || put.c != 0 || put.imm != 0 then return 0, 0
    source = put.b
    id = id + 1
  } else if access.op != ssa.STORE && access.op != ssa.UPDATE then return 0, 0
  let base = f.values[access.a]
  if base.block == body_id || base.block == head.yes then return 0, 0
  for k in id + 1..step { if f.values[k].op != ssa.CONST then return 0, 0 }
  if f.values[source].ty != ssa.BYTE then return 0, 0
  access.a, source
}

-- Only the memory and index phis can change across this loop. The
-- nonnegative index and the length test prove each unit step fits.
-- Leave the original scalar path, including its checks, for the tail.
fn unroll_fill p ref Buffer, f ref ssa.Func, l ref Layout, head ssa.Block = {
  if head.term != ssa.BRANCH || head.q == 0 || head.end - head.first != 3 || head.ctrl != head.end - 1 then return
  let test = f.values[head.ctrl]
  if test.op != ssa.LT || test.a != head.first + 1 || !ssa.unit_index f test.a then return
  if f.values[head.first].ty != ssa.MEM then return
  let base, source = fill_operands f head test
  if base == 0 || l.plan.folded[base] then return
  let batch = 8
  let i = l.plan.loc[test.a]
  let n = l.plan.loc[test.b]
  let dst = l.plan.loc[base]
  let byte_reg = if l.plan.folded[source] then 31 else l.plan.loc[source]
  if i >= reg.FIRST_SLOT || n >= reg.FIRST_SLOT || dst >= reg.FIRST_SLOT || byte_reg >= reg.FIRST_SLOT then return
  let start = p.size
  if l.plan.folded[test.b] then {
    constant p 16 f.values[test.b].imm
    word p (triple 0xcb000000 16 16 i)
  } else word p (triple 0xcb000000 16 n i)
  word p (immediate 0xf100001f 0 16 batch)
  let tail = p.size
  word p (branch 0)
  if f.values[source].op == ssa.CONST && byte_reg != 31 then constant p byte_reg f.values[source].imm
  word p (triple 0x8b000000 16 dst i)
  for k in 0..batch { word p (0x39000200 | u32 byte_reg | u32 k << 10) }
  word p (immediate 0x91000000 i i batch)
  word p (branch (start - p.size))
  if p.error == 0 then store p.bytes tail (conditional (condition ssa.LT) (p.size - tail))
}

-- SSA order also schedules memory operations before any later aliasing store.
-- A single predecessor excludes phi copies on that edge. Branch
-- directly to it and place the opposite edge's copies inline.
-- Share only the restore after both result moves. The prologue
-- keeps its offset nonzero. Leave minimum frames branch-free.
fn block p ref Buffer, f ref ssa.Func, l ref Layout, id int = {
  let b = f.blocks[id]
  l.label[id] = p.size
  if l.optimize then unroll_fill p f l b
  for i in b.first..b.end {
    value p f l i
    if f.values[i].op != ssa.PHI && l.plan.loc[i] >= reg.FIRST_SLOT && !l.plan.folded[i] && !l.flags[i] then transfer p l l.plan.loc[i] 14
  }
  if p.error != 0 then return
  if b.term == ssa.JUMP then edge p f l id b.yes true else if b.term == ssa.BRANCH then {
    let short = l.flags[b.ctrl] || l.optimize
    let cond = if l.flags[b.ctrl] then scalar.predicate f b.ctrl else HELD + 2 * reload p l l.plan.loc[b.ctrl] 14 + 1
    let no = short && plain f l id b.no
    let yes = short && plain f l id b.yes
    if no && (b.no != l.next || !yes) then {
      fixup p l b.no (int (u32 cond ^ 1))
      edge p f l id b.yes true
    } else if yes then {
      fixup p l b.yes cond
      edge p f l id b.no true
    } else {
      let pos = p.size
      word p (branch 0)
      edge p f l id b.yes false
      if p.error != 0 then return
      let delta = p.size - pos
      store p.bytes pos (conditional (int (u32 cond ^ 1)) delta)
      edge p f l id b.no true
    }
  } else if b.term == ssa.RETURN then {
    if b.ctrl != 0 then deliver p f l 0 b.ctrl
    if f.lengths[id] != 0 then deliver p f l 1 f.lengths[id]
    if l.app then {
      if l.restore != 0 then {
        word p (branch (l.restore - p.size))
        return
      }
      if l.frame > 16 then l.restore = p.size
      frame p l true
    }
    word p 0xd65f03c0
  } else if b.term == ssa.TRAP then {
    if l.app && (f.length == 0 || f.reasons[id] != 0) then {
      if f.length == 0 then constant p 0 b.site else {
        let origin = f.origins[id]
        relocation p l 0 (if origin == 0 then f.name else origin / 256) 0
        constant p 1 (if origin == 0 then f.length else origin % 256)
        constant p 2 b.site
        let reason = f.reasons[id]
        if reason % 256 == 13 then {
          constant p 3 13
          relocation p l 0 (reason / 256) 4
        } else constant p 3 reason
      }
      relocation p l l.trap 0 0
    }
    word p 0xd4200000
  } else {
    let _ = fail p BAD_FUNCTION
  }
}

-- Append a verified function. Bind x0, x1 and x2 at entry and leave
-- them alone for the whole leaf. Reserve x16 for parallel copies.
-- The C memset takes a full int. G receives its low byte.
fn emit p ref Buffer, f ref ssa.Func, optimize bool -> bool = {
  if p.error != 0 then return false
  if p.size < HEADER || f.entry != p.entries + 1 || f.entry > 3 || f.nb == 0 then return fail p BAD_FUNCTION
  var l = Layout { optimize = optimize }
  if optimize then selectops f l
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.op == ssa.ARG then {
      if v.imm < 0 || v.imm > 2 then return fail p BAD_FUNCTION
      l.plan.forced[i] = reg.bit v.imm
    }
  }
  l.plan.available = 0xfff8
  if !reg.allocate f l.plan then return fail p PRESSURE
  let offset = 22 + 15 * p.entries
  let name = if f.entry == 1 then "memcmp\0" else if f.entry == 2 then "memcpy\0" else "memset\0"
  std.blit p.bytes[offset..offset + 7] name
  store p.bytes (offset + 7) (u64 (p.base + (p.size - HEADER)))
  if f.entry == 3 then word p 0x53001c21
  if !body p f l then return false
  p.entries = p.entries + 1
  true
}

-- A guard's failure has no operands. Keep the success path contiguous
-- and let failures sharing the exact same diagnostic use one sequence.
-- A block that evaluates a panic message must stay in normal order.
fn cold b ssa.Block -> bool = b.term == ssa.TRAP && b.first == b.end

-- Keep a loop's continuation next to the test for early exit.
fn body p ref Buffer, f ref ssa.Func, l ref Layout -> bool = {
  l.next = 1
  while l.next <= f.nb {
    let id = l.next
    l.next = id + 1
    while l.next <= f.nb && (l.label[l.next] != 0 || l.app && cold f.blocks[l.next]) {
      l.next = l.next + 1
    }
    let b = f.blocks[id]
    if l.optimize && b.term == ssa.BRANCH && b.no > l.next && l.label[b.no] == 0 then {
      let latch = f.blocks[b.no]
      if latch.q == 0 && latch.term == ssa.JUMP && latch.yes < id && f.blocks[latch.yes].q == b.no then {
        let after = l.next
        l.next = b.no
        block p f l id
        l.next = after
        block p f l b.no
        if p.error != 0 then return false
        continue
      }
    }
    block p f l id
    if p.error != 0 then return false
  }
  if l.app then {
    var emitted = arr reg.LABELS int
    var n = 0
    for id in 2..f.nb + 1 {
      if !cold f.blocks[id] then continue
      var match_id = 0
      for j in 0..n {
        let prev = emitted[j]
        if f.blocks[id].site == f.blocks[prev].site && f.reasons[id] == f.reasons[prev] && f.origins[id] == f.origins[prev] then {
          match_id = prev
          break
        }
      }
      if match_id != 0 then l.label[id] = l.label[match_id] else {
        block p f l id
        if p.error != 0 then return false
        emitted[n] = id
        n = n + 1
      }
    }
  }
  for i in 0..l.count {
    let fix = l.fix[i]
    let delta = l.label[fix.target] - fix.pos
    let ins = if fix.cond < 0 then branch delta else conditional fix.cond delta
    if ins == 0 then return fail p BAD_OPERAND
    store p.bytes fix.pos ins
  }
  true
}

-- AAPCS64 6.1 and 6.8. The frontend splits a small aggregate into
-- eight-byte integer argument slots. Keep x0..x7 free between calls.
-- Fixed x0 results move immediately to the allocated location.
-- Each checked parameter may occupy two slots. Returning an aggregate
-- adds a final pointer to storage reserved by the caller.
const ARG_LIMIT int = 2 * input.PARAMETERS + 1

const VOLATILE u64 = 0x3f00
const PRESERVED u64 = 0x1ff80000

type Relocation = rec
  pos int,
  symbol int,
  offset int,
  dst int

fn adrp dst int, pages int -> u32 = {
  if !valid dst || pages < -1048576 || pages > 1048575 then return 0
  let n = u32 (pages + 2097152) & 0x1fffff
  0x90000000 | (n & 3) << 29 | n >> 2 << 5 | u32 dst
}

fn relocation p ref Buffer, l ref Layout, symbol int, offset int, dst int = {
  if !l.app then {
    let _ = fail p BAD_FUNCTION
    return
  }
  push l.refs Relocation { p.size, symbol, offset, dst }
  if symbol == 0 || symbol == GLOBALS || symbol == FUNCTION then {
    word p (adrp dst 0)
    word p (immediate 0x91000000 dst dst 0)
  } else word p 0x94000000
}

fn extend p ref Buffer, ty int, dst int, src int = {
  let ins = match ty {
    input.BYTE => u32 0x53001c00
    input.I8 => u32 0x93401c00
    input.U16 => u32 0x53003c00
    input.I16 => u32 0x93403c00
    input.U32 => u32 0x2a0003e0
    input.I32 => u32 0x93407c00
    _ => u32 0
  }
  if ty == input.U32 then word p (ins | u32 src << 16 | u32 dst) else if ins != 0 then word p (ins | u32 src << 5 | u32 dst) else if dst != src then word p (move dst src)
}

fn argument p ref Buffer, l ref Layout, v ssa.Value, dst int = {
  if v.imm < 8 then extend p v.ty dst v.imm else {
    frameword p (l.frame + 8 * (v.imm - 8)) dst true
    extend p v.ty dst dst
  }
}

-- The base register of a few bytes and their offset from it, both within
-- reach of the instructions below.
fn anchor p ref Buffer, f ref ssa.Func, l ref Layout, id int, past int, size int, scratch int -> int, int = {
  let inside = l.plan.folded[id]
  let base = if inside then 31 else reload p l l.plan.loc[id] scratch
  let offset = if inside then past + l.outgoing + 8 * l.plan.slots + f.values[id].imm else past
  if offset <= 192 || offset % 16 == 0 && size % 16 == 0 && offset <= 65280 then return base, offset
  if inside then relative p scratch offset false else {
    constant p 16 offset
    word p (triple 0x8b000000 scratch base 16)
  }
  return scratch, 0
}

fn piece p ref Buffer, unit int, r int, base int, offset int, loadop bool = {
  let near = offset <= 255
  let op = match unit {
    16 => if near then u32 0x3c800000 else u32 0x3d800000
    8 => if near then u32 0xf8000000 else u32 0xf9000000
    4 => if near then u32 0xb8000000 else u32 0xb9000000
    2 => if near then u32 0x78000000 else u32 0x79000000
    _ => if near then u32 0x38000000 else u32 0x39000000
  }
  let reach = if near then u32 offset << 12 else u32 (offset / unit) << 10
  word p (op | (if loadop then u32 0x400000 else u32 0) | reach | u32 base << 5 | u32 r)
}

-- Every load precedes the first store, since the ranges may overlap. The
-- last piece can repeat some bytes of the one before.
fn brief p ref Buffer, f ref ssa.Func, l ref Layout, v ssa.Value = {
  let size = v.imm % 256
  let clears = v.op == ssa.WIPE
  let to, to_offset = anchor p f l v.a (v.imm / 256 % 32768) size 14
  var unit = 16
  while unit > size { unit = unit / 2 }
  let n = (size + unit - 1) / unit
  let first = if unit == 16 then 0 else if clears then 31 else 16
  if clears then {
    if unit == 16 then word p 0x6f00e400
  } else {
    let source, offset = anchor p f l v.b (v.imm / 8388608) size 15
    for k in 0..n {
      piece p unit (first + k) source (offset + (if (k + 1) * unit > size then size - unit else k * unit)) true
    }
  }
  for k in 0..n {
    piece p unit (if clears then first else first + k) to (to_offset + (if (k + 1) * unit > size then size - unit else k * unit)) false
  }
}

-- A call that can take a data stack also gets the function's name and
-- its statement, packed as app_stack in lang/native/stack.c reads them.
fn call p ref Buffer, f ref ssa.Func, l ref Layout, v ssa.Value, dst int = {
  for j in 0..v.b {
    let id = f.args[v.a + j]
    let src = l.plan.loc[id]
    if l.plan.folded[id] then materialize p l f.values[id] j else if j < 8 then transfer p l j src else {
      let r = reload p l src 14
      word p (stack (8 * (j - 8)) r false)
    }
  }
  if v.imm != 0 then {
    relocation p l 0 (if v.imm == 1 then f.name else v.imm / 256) v.b
    constant p (v.b + 1) (v.site * 256 + (if v.imm == 1 then f.length else v.imm % 256))
  }
  relocation p l v.c 0 0
  if v.ty != ssa.MEM then extend p v.ty dst 0
}

-- SP is 16-byte aligned. Construct offsets beyond the immediate
-- range in two parts. Register 31 means SP for ADD/SUB immediate.
fn relative p ref Buffer, dst int, offset int, subtract bool = {
  let high = offset / 4096
  let low = offset % 4096
  let op = if subtract then u32 0xd1000000 else u32 0x91000000
  if high > 0 then word p (op | 0x004003e0 | u32 high << 10 | u32 dst)
  if low != 0 || high == 0 then word p (op | u32 low << 10 | u32 (if high == 0 then 31 else dst) << 5 | u32 dst)
}

fn frameword p ref Buffer, offset int, r int, loadop bool = {
  if offset <= 32760 then word p (stack offset r loadop) else {
    relative p 16 offset false
    word p ((if loadop then u32 0xf9400200 else u32 0xf9000200) | u32 r)
  }
}

fn framepair p ref Buffer, offset int, r int, second int, loadop bool = {
  if offset <= 504 then word p ((if loadop then u32 0xa94003e0 else u32 0xa90003e0) | u32 (offset / 8) << 15 | u32 second << 10 | u32 r) else {
    frameword p offset r loadop
    frameword p (offset + 8) second loadop
  }
}

-- Outgoing arguments, spills, inline aggregates, saved registers,
-- padding and frame record.
-- The record at x29 holds the caller's FP and LR in that order.
fn frame p ref Buffer, l ref Layout, leave bool = {
  if !leave then relative p 31 l.frame true
  var offset = l.outgoing + 8 * l.plan.slots + l.storage
  var held = 0
  for r in 19..29 {
    if l.saved & reg.bit r == 0 then continue
    if held != 0 then {
      framepair p offset held r leave
      offset = offset + 16
      held = 0
    } else held = r
  }
  if held != 0 then frameword p offset held leave
  framepair p (l.frame - 16) 29 30 leave
  if leave then relative p 31 l.frame false else relative p 29 (l.frame - 16) false
}

fn app p ref Buffer, f ref ssa.Func, l ref Layout -> bool = {
  if f.entry != 0 || f.nb == 0 then return fail p BAD_FUNCTION
  l.app = true
  l.optimize = true
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.op == ssa.ARG && (v.imm < 0 || v.imm >= ARG_LIMIT) then return fail p BAD_FUNCTION
    if v.op == ssa.CALL then {
      if v.c <= 0 || v.b < 0 || v.b > ARG_LIMIT || v.a < 0 || v.a > f.na - v.b || v.imm != 0 && v.b > 6 then return fail p BAD_FUNCTION
      let out = 8 * (v.b - 8)
      if out > l.outgoing then l.outgoing = out
    }
  }
  for i in 1..f.nb + 1 {
    if f.blocks[i].term == ssa.TRAP && l.trap == 0 then return fail p BAD_FUNCTION
  }
  selectops f l
  l.plan.available = VOLATILE | PRESERVED
  l.plan.clobber = VOLATILE
  l.plan.spill = true
  if !reg.allocate f l.plan then return fail p PRESSURE
  l.storage = f.storage
  var used = l.outgoing + 8 * l.plan.slots + f.storage
  for i in 1..f.nv + 1 {
    let r = l.plan.loc[i]
    if r >= 19 && r < 29 && l.saved & reg.bit r == 0 then {
      l.saved = l.saved | reg.bit r
      used = used + 8
    }
  }
  l.frame = (used + 15) / 16 * 16 + 16
  if l.frame > 1048576 then return fail p TOO_BIG
  frame p l false
  body p f l
}
