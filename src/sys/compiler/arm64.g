-- The experimental compiler packs a descriptor followed by one RX page.
-- Check these storage limits against the target supplied by the test driver.
const HEADER int = 67

const CAPACITY int = 4096
const LIMIT int = HEADER + CAPACITY

type Page = rec
  bytes arr LIMIT byte,
  size int,
  base int,
  entries int,
  error int

const BAD_TARGET int = 1
const TOO_BIG int = 2
const BAD_OPERAND int = 3
const BAD_FUNCTION int = 4
const PRESSURE int = 5

fn fail p ref Page, reason int -> bool = {
  if p.error == 0 then p.error = reason
  p.size = 0
  false
}

fn begin p ref Page, t input.Target -> bool = {
  p.error = 0
  if t.header != HEADER || t.page != CAPACITY || t.tag.len != 18 || t.tag[17] != 0 then return fail p BAD_TARGET
  if t.isa < 0 || t.isa > 0xffffffff || t.base < 0 || t.base > 0x7fffffffffffffff - CAPACITY || t.base % CAPACITY != 0 then return fail p BAD_TARGET
  std.blit p.bytes[0..18] t.tag
  store p.bytes 18 (u32 t.isa)
  p.size = HEADER
  p.base = t.base
  p.entries = 0
  true
}

-- Zero is outside the encoder's instruction subset and signals a bad operand.
fn word p ref Page, ins u32 = {
  if p.error != 0 then return
  if ins == 0 then {
    let _ = fail p BAD_OPERAND
    return
  }
  if p.size > LIMIT - 4 then {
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
fn constant p ref Page, dst int, n int = {
  if !valid dst then {
    let _ = fail p BAD_OPERAND
    return
  }
  let neg = n < 0
  var bits = u64 (if neg then -(n + 1) else n)
  let base = if neg then u32 0x92800000 else u32 0xd2800000
  word p (base | u32 (bits & 65535) << 5 | u32 dst)
  for i in 1..4 {
    bits = bits >> 16
    if bits & 65535 != 0 then {
      let part = if neg then bits ^ 65535 else bits
      word p (0xf2800000 | u32 i << 21 | u32 (part & 65535) << 5 | u32 dst)
    }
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

fn zero r int, bytes int -> u32 = {
  let rel = displacement bytes 19
  if rel == 0xffffffff || !valid r then return 0
  0xb4000000 | rel << 5 | u32 r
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

-- The critical edge from a conditional branch gets its own sequence
-- of moves. Emit destinations that are no longer sources first. If all
-- remaining moves form cycles, save one old value in x16.
const REGS int = 16

type Copies = rec pending u32, src arr REGS int

fn assign c ref Copies, dst int, src int = {
  if dst == src then return
  c.src[dst] = src
  c.pending = c.pending | u32 1 << u32 dst
}

fn moves p ref Page, c ref Copies = {
  while c.pending != 0 {
    var needed = u32 0
    var last = 0
    for r in 0..REGS {
      if c.pending & u32 1 << u32 r != 0 then {
        needed = needed | u32 1 << u32 c.src[r]
        last = r
      }
    }
    if needed & c.pending == c.pending then {
      word p (move 16 c.src[last])
      c.src[last] = 16
    } else {
      for r in 0..REGS {
        let bit = u32 1 << u32 r
        if c.pending & bit != 0 && needed & bit == 0 then {
          word p (move r c.src[r])
          c.pending = c.pending ^ bit
        }
      }
    }
  }
}

-- Labels and pending jumps refer to byte offsets in the output buffer.
const JUMPS int = 2 * ssa.BLOCKS

type Layout = rec
  label arr reg.LABELS int,
  fix arr JUMPS Fix,
  count int,
  loc arr reg.SLOTS int,
  optimize bool,
  fold arr reg.SLOTS bool,
  flags arr reg.SLOTS bool

type Fix = rec pos int, target int, cond int

fn immediate op u32, dst int, a int, imm int -> u32 = {
  if !valid dst || !valid a || imm < 0 || imm > 4095 then return 0
  op | u32 dst | u32 a << 5 | u32 imm << 10
}

fn conditional cond int, bytes int -> u32 = {
  let rel = displacement bytes 19
  if rel == 0xffffffff || cond < 0 || cond > 13 then return 0
  0x54000000 | rel << 5 | u32 cond
}

-- Suppress a constant only when its sole consumer has a matching
-- immediate form. A final single-use comparison can stay in NZCV.
fn selectops f ref ssa.Func, l ref Layout = {
  var uses = arr reg.SLOTS int
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    uses[v.a] = uses[v.a] + 1
    uses[v.b] = uses[v.b] + 1
    if v.op == ssa.STORE then uses[v.c] = uses[v.c] + 1
  }
  for i in 1..f.nb + 1 {
    let ctrl = f.blocks[i].ctrl
    uses[ctrl] = uses[ctrl] + 1
  }
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    let b = f.blocks[v.block]
    let rhs = f.values[v.b]
    if v.op != ssa.PHI && v.op >= ssa.LOAD && v.op <= ssa.ADD && uses[v.b] == 1 && rhs.op == ssa.CONST && rhs.imm >= 0 && rhs.imm <= 4095 then l.fold[v.b] = true
    if b.term == ssa.BRANCH && b.ctrl == i && uses[i] == 1 && i + 1 == b.end && condition v.op >= 0 then l.flags[i] = true
  }
}

fn fixup p ref Page, l ref Layout, target int, cond int = {
  l.fix[l.count] = Fix { p.size, target, cond }
  l.count = l.count + 1
  word p (branch 0)
}

fn edge p ref Page, f ref ssa.Func, l ref Layout, pred int, target int, fall bool = {
  let block = f.blocks[target]
  var c = Copies { }
  for i in block.first..block.end {
    let v = f.values[i]
    if v.op != ssa.PHI then break
    if v.ty == ssa.MEM then continue
    let src = if block.p == pred then v.a else v.b
    assign c l.loc[i] l.loc[src]
  }
  moves p c
  if !fall || !l.optimize || target != pred + 1 then fixup p l target (-1)
}

fn value p ref Page, f ref ssa.Func, l ref Layout, i int = {
  let v = f.values[i]
  let dst = l.loc[i]
  let a = l.loc[v.a]
  let b = l.loc[v.b]
  if v.op == ssa.ARG || v.op == ssa.INIT || v.op == ssa.PHI then return
  let imm = f.values[v.b].imm
  if v.op == ssa.CONST then {
    if !l.fold[i] then constant p dst v.imm
  } else if v.op == ssa.ADD then {
    let checked = i < f.nv && f.values[i + 1].op == ssa.OVERFLOW
    let flags = if checked then u32 0x20000000 else u32 0
    if l.fold[v.b] then word p (immediate (0x91000000 | flags) dst a imm) else word p (triple (0x8b000000 | flags) dst a b)
  } else if v.op == ssa.LOAD then {
    if l.fold[v.b] then word p (immediate 0x39400000 dst a imm) else word p (triple 0x38606800 dst a b)
  } else if v.op == ssa.STORE then {
    if l.fold[v.b] then word p (immediate 0x39000000 l.loc[v.c] a imm) else word p (triple 0x38206800 l.loc[v.c] a b)
  } else {
    if v.op == ssa.OVERFLOW then {
      if v.a != i - 1 || f.values[v.a].block != v.block || f.values[v.a].op != ssa.ADD then {
        let _ = fail p BAD_FUNCTION
        return
      }
    } else if l.fold[v.b] then word p (immediate 0xf100001f 0 a imm) else word p (cmp a b)
    if !l.flags[i] then word p (cset dst (condition v.op))
  }
}

-- SSA order also schedules memory operations before any later aliasing store.
-- A single predecessor excludes phi copies on that edge. Branch
-- directly to it and place the opposite edge's copies inline.
fn block p ref Page, f ref ssa.Func, l ref Layout, id int = {
  let b = f.blocks[id]
  l.label[id] = p.size
  for i in b.first..b.end { value p f l i }
  if p.error != 0 then return
  if b.term == ssa.JUMP then edge p f l id b.yes true else if b.term == ssa.BRANCH then {
    let cond = condition f.values[b.ctrl].op
    if l.flags[b.ctrl] && f.blocks[b.no].q == 0 then {
      fixup p l b.no (int (u32 cond ^ 1))
      edge p f l id b.yes true
    } else if l.flags[b.ctrl] && f.blocks[b.yes].q == 0 then {
      fixup p l b.yes cond
      edge p f l id b.no true
    } else {
      let pos = p.size
      word p (branch 0)
      edge p f l id b.yes false
      if p.error != 0 then return
      let delta = p.size - pos
      let skip = if l.flags[b.ctrl] then conditional (int (u32 cond ^ 1)) delta else zero l.loc[b.ctrl] delta
      store p.bytes pos skip
      edge p f l id b.no true
    }
  } else if b.term == ssa.RETURN then {
    if l.loc[b.ctrl] != 0 then word p (move 0 l.loc[b.ctrl])
    word p 0xd65f03c0
  } else if b.term == ssa.TRAP then word p 0xd4200000 else {
    let _ = fail p BAD_FUNCTION
  }
}

-- Append a verified function. Bind x0, x1 and x2 at entry and leave
-- them alone for the whole leaf. Reserve x16 for parallel copies.
-- The C memset takes a full int. G receives its low byte.
fn emit p ref Page, f ref ssa.Func, optimize bool -> bool = {
  if p.error != 0 then return false
  if p.size < HEADER || f.entry != p.entries + 1 || f.entry > 3 || f.nb == 0 then return fail p BAD_FUNCTION
  var l = Layout { optimize = optimize }
  if optimize then selectops f l
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.op == ssa.ARG then {
      if v.imm < 0 || v.imm > 2 then return fail p BAD_FUNCTION
      l.loc[i] = v.imm
    }
  }
  if !reg.allocate f l.loc 0xfff8 then return fail p PRESSURE
  let offset = 22 + 15 * p.entries
  let name = if f.entry == 1 then "memcmp\0" else if f.entry == 2 then "memcpy\0" else "memset\0"
  std.blit p.bytes[offset..offset + 7] name
  store p.bytes (offset + 7) (u64 (p.base + (p.size - HEADER)))
  if f.entry == 3 then word p 0x53001c21
  for id in 1..f.nb + 1 {
    block p f l id
    if p.error != 0 then return false
  }
  for i in 0..l.count {
    let fix = l.fix[i]
    let delta = l.label[fix.target] - fix.pos
    let ins = if fix.cond < 0 then branch delta else conditional fix.cond delta
    if ins == 0 then return fail p BAD_OPERAND
    store p.bytes fix.pos ins
  }
  p.entries = p.entries + 1
  true
}
