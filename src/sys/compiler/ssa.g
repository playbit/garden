-- IDs begin at 1. A block owns values[first..end] in evaluation order,
-- starting with its phis. Each phi pairs values a,b with edges p,q
-- using predecessor IDs c,d. A loop's second predecessor is its latch.
const BLOCKS int = 64

const VALUES int = 256

type Func = rec
  entry int,
  nb int,
  nv int,
  peak int,
  depth int,
  operands int,
  blocks arr 65 Block,
  values arr 257 Value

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

-- Slot zero is the current memory definition. Bindings that survive
-- a branch are the slots that were in scope before it.
type Path = rec current int, slots arr 33 int

type Frame = rec
  saved Path,
  left Path,
  depth int,
  result int,
  ty int,
  header int,
  index int,
  exit int

type Builder = rec
  path Path,
  site int,
  failed int,
  count int,
  stack arr 256 int,
  top int,
  frames arr 32 Frame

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
  f.values[f.nv] = v
  f.values[f.nv].block = s.path.current
  f.values[f.nv].site = s.site
  f.nv
}

fn put s ref Builder, id int = {
  if s.count == s.stack.len then {
    s.failed = 3
    return
  }
  s.stack[s.count] = id
  s.count = s.count + 1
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

fn guard f ref Func, s ref Builder, condition int, pass bool = {
  let p = s.path.current
  let failure = reserve f s p 0
  let next = reserve f s p 0
  if pass then finish f s BRANCH condition next failure else finish f s BRANCH condition failure next
  enter f s failure
  finish f s TRAP 0 0 0
  enter f s next
}

fn sum f ref Func, s ref Builder, a int, b int -> int = {
  let id = emit f s { op = ADD, ty = INT, a = a, b = b }
  let check = emit f s { op = OVERFLOW, ty = BOOL, a = id }
  guard f s check false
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
  if s.path.current != 0 && frame.ty != input.UNIT then frame.result = take s
  frame.left = s.path
  if s.path.current != 0 then f.blocks[s.path.current].end = f.nv + 1
  s.path = frame.saved
  s.count = frame.depth
  enter f s f.blocks[frame.saved.current].no
}

fn join f ref Func, s ref Builder, frame ref Frame = {
  let a = frame.left.current
  let b = s.path.current
  if a == 0 then return
  if b == 0 then {
    s.path = frame.left
    if frame.ty != input.UNIT then put s frame.result
    return
  }
  let target = reserve f s a b
  finish f s JUMP 0 target 0
  let left = ref f.blocks[a]
  left.term = JUMP
  left.yes = target
  left.mem = frame.left.slots[0]
  enter f s target
  for i in 0..s.path.slots.len {
    if frame.saved.slots[i] != 0 then s.path.slots[i] = phi f s frame.left.slots[i] s.path.slots[i] else s.path.slots[i] = 0
  }
  if frame.ty != input.UNIT then put s (phi f s frame.result (take s))
}

fn beginfor f ref Func, s ref Builder, frame ref Frame, index int = {
  let hi = take s
  let lo = take s
  let h = reserve f s s.path.current 0
  finish f s JUMP 0 h 0
  enter f s h
  frame.header = h
  frame.index = index
  s.path.slots[index] = lo
  for i in 0..s.path.slots.len {
    if s.path.slots[i] != 0 then s.path.slots[i] = phi f s s.path.slots[i] 0
  }
  frame.saved = s.path
  let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[index], b = hi }
  let body = reserve f s h 0
  frame.exit = reserve f s h 0
  finish f s BRANCH cond body frame.exit
  enter f s body
}

fn endfor f ref Func, s ref Builder, frame ref Frame = {
  if s.path.current != 0 then {
    let one = emit f s { op = CONST, ty = INT, imm = 1 }
    s.path.slots[frame.index] = sum f s s.path.slots[frame.index] one
    finish f s JUMP 0 frame.header 0
    f.blocks[frame.header].q = s.path.current
    for i in 0..s.path.slots.len {
      let id = frame.saved.slots[i]
      if id != 0 then {
        f.values[id].b = s.path.slots[i]
        f.values[id].d = s.path.current
      }
    }
  }
  s.path = frame.saved
  s.path.slots[frame.index] = 0
  enter f s frame.exit
}

-- An invariant loop input can be a self-reference, or a chain of
-- phis through nested loops. Follow earlier substitutions until stable.
fn simplify f ref Func = {
  var alias = arr 257 int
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
  var before = arr 258 int
  var n = 0
  for id in 1..f.nv + 1 {
    before[id] = n + 1
    if alias[id] == id then n = n + 1
  }
  before[f.nv + 1] = n + 1
  for id in 1..f.nv + 1 {
    if alias[id] != id then continue
    var v = f.values[id]
    v.a = before[alias[v.a]]
    v.b = before[alias[v.b]]
    if v.op != PHI then {
      v.c = before[alias[v.c]]
      v.d = before[alias[v.d]]
    }
    f.values[before[id]] = v
  }
  for i in 1..f.nb + 1 {
    let b = ref f.blocks[i]
    b.first = before[b.first]
    b.end = before[b.end]
    b.mem = before[alias[b.mem]]
    b.ctrl = before[alias[b.ctrl]]
  }
  f.nv = n
}

-- The caller validated the whole checked stream. The wrapper arguments
-- are a pair of bases (or a base and a byte) followed by a single count.
fn build f ref Func, data str, entry int -> str = {
  let error = input.check data
  if error.len != 0 then return error
  if entry < 1 || entry > 3 then return "runtime entry"
  f = Func { entry = entry }
  var s = Builder { }
  let n = input.count data
  var i = 0
  while i < n {
    let op = input.read data i
    i = i + 1
    if op.op == input.FN && op.id == entry then {
      s.site = op.site
      break
    }
  }
  let first = reserve f s 0 0
  enter f s first
  let dst = emit f s { op = ARG, ty = PTR, imm = 0 }
  let src = emit f s { op = ARG, ty = (if entry == 3 then BYTE else PTR), imm = 1 }
  let size = emit f s { op = ARG, ty = INT, imm = 2 }
  s.path.slots[0] = emit f s { op = INIT, ty = MEM }
  s.path.slots[1] = dst
  s.path.slots[2] = src
  for j in i..n {
    let op = input.read data j
    s.site = op.site
    let k = op.op
    if k == input.ENDFN then break
    if k == input.PARAM then continue
    if k == input.IF || k == input.FOR then {
      if !descend s then return "control capacity"
      let frame = ref s.frames[s.top - 1]
      if s.path.current != 0 then {
        if k == input.IF then branch f s frame op.ty else beginfor f s frame op.id
      }
    } else if k == input.ELSE || k == input.ENDIF || k == input.ENDFOR then {
      if s.top == 0 then return "control underflow"
      let frame = ref s.frames[s.top - 1]
      if frame.saved.current != 0 then {
        if k == input.ELSE then other f s frame else if k == input.ENDIF then join f s frame else endfor f s frame
      }
      if k != input.ELSE then s.top = s.top - 1
    } else if s.path.current == 0 then continue else if k == input.LITERAL then put s (emit f s { op = CONST, ty = op.ty, imm = op.imm }) else if k == input.LOCAL then put s s.path.slots[op.id] else if k == input.LEN then {
      let _ = take s
      put s size
    } else if k == input.LET || k == input.SET then s.path.slots[op.id] = take s else if k == input.DROP then {
      let _ = take s
    } else if k == input.ADD || k >= input.EQ && k <= input.GE then {
      let b = take s
      let a = take s
      if k == input.ADD then put s (sum f s a b) else put s (emit f s { op = EQ + k - input.EQ, ty = BOOL, a = a, b = b })
    } else if k == input.LOAD || k == input.STORE then {
      let idx = take s
      let base = take s
      let test = emit f s { op = INBOUNDS, ty = BOOL, a = idx, b = size }
      guard f s test true
      if k == input.LOAD then {
        put s (emit f s { op = LOAD, ty = BYTE, a = base, b = idx, c = s.path.slots[0] })
      } else {
        let v = take s
        s.path.slots[0] = emit f s { op = STORE, ty = MEM, a = base, b = idx, c = v, d = s.path.slots[0] }
      }
    } else if k == input.RETURN then {
      let result = if entry == 1 then take s else dst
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
  simplify f
  verify f
}

fn connects f ref Func, p int, dest int -> bool = p > 0 && p <= f.nb && (f.blocks[p].yes == dest || f.blocks[p].no == dest)
fn incoming f ref Func, dest int, p int -> bool = dest > 0 && dest <= f.nb && (f.blocks[dest].p == p || f.blocks[dest].q == p)

fn shape f ref Func -> str = {
  if f.nb < 1 || f.nb > BLOCKS || f.nv < 1 || f.nv > VALUES then return "SSA size"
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
      if b.yes != 0 || b.no != 0 || b.term == TRAP != (b.ctrl == 0) then return "exit"
    } else return "missing terminator"
    for j in b.first..b.end { if f.values[j].block != i then return "overlapping blocks" }
  }
  for j in 1..f.nv + 1 {
    let v = f.values[j]
    if v.site <= 0 || v.block < 1 || v.block > f.nb then return "value block"
    let b = f.blocks[v.block]
    if j < b.first || j >= b.end then return "orphan value"
    if v.a < 0 || v.a > f.nv || v.b < 0 || v.b > f.nv || v.c < 0 || v.c > f.nv || v.d < 0 || v.d > f.nv then return "operand range"
  }
  ""
}

type Dom = rec mask arr 65 u64

fn bit id int -> u64 = u64 1 << u64 (id - 1)

-- Zero is unreachable. A reachable block dominates itself, and
-- inherits only the dominators shared by all reachable predecessors.
fn dominators f ref Func, dom ref Dom -> bool = {
  dom.mask[1] = 1
  for _ in 0..f.nb {
    var change = false
    for i in 2..f.nb + 1 {
      let b = f.blocks[i]
      let p = dom.mask[b.p]
      let q = dom.mask[b.q]
      if p == 0 && q == 0 then continue
      let both = if p == 0 || q == 0 then p | q else p & q
      let mask = both | bit i
      if mask != dom.mask[i] then {
        dom.mask[i] = mask
        change = true
      }
    }
    if !change then break
  }
  for i in 1..f.nb + 1 { if dom.mask[i] == 0 then return false }
  true
}

fn available f ref Func, dom ref Dom, id int, block int, limit int -> bool = {
  if id == 0 then return false
  let owner = f.values[id].block
  if owner == block then id < limit else dom.mask[block] & bit owner != 0
}

fn validtype f ref Func, v Value -> bool = {
  let x = f.values[v.a].ty
  let y = f.values[v.b].ty
  let t = v.ty
  let k = v.op
  if k == ARG then {
    if v.imm < 0 || v.imm > 2 || v.block != 1 || v.a != 0 then return false
    if v.imm == 2 then return t == INT
    if v.imm == 1 && f.entry == 3 then return t == BYTE
    return t == PTR
  }
  if k == CONST then return v.a == 0 && (t == INT || t == BYTE && v.imm >= 0 && v.imm <= 255 || t == BOOL && (v.imm == 0 || v.imm == 1))
  if k == INIT then return v.a == 0 && t == MEM && v.block == 1
  if k == PHI then return x == t && y == t && t >= INT && t <= MEM
  if k == LOAD then return x == PTR && y == INT && f.values[v.c].ty == MEM && t == BYTE
  if k == STORE then return x == PTR && y == INT && f.values[v.c].ty == BYTE && f.values[v.d].ty == MEM && t == MEM
  if k >= EQ && k <= GE then return x == y && (x == INT || x == BYTE || x == BOOL && k <= NE) && t == BOOL
  if k == ADD then return x == INT && y == INT && t == INT
  if k == INBOUNDS then return x == INT && y == INT && t == BOOL
  k == OVERFLOW && x == INT && f.values[v.a].op == ADD && t == BOOL
}

fn validguard f ref Func, b Block, id int -> bool = {
  let v = f.values[id]
  if v.op == INBOUNDS || v.op == OVERFLOW then {
    if b.term != BRANCH || b.ctrl != id || id + 1 != b.end then return false
    let fail = if v.op == INBOUNDS then b.no else b.yes
    let trap = f.blocks[fail]
    return trap.term == TRAP && trap.site == v.site && trap.first == trap.end && trap.q == 0
  }
  if v.op == ADD then return id + 1 < b.end && f.values[id + 1].op == OVERFLOW && f.values[id + 1].a == id
  if v.op != LOAD && v.op != STORE then return true
  let p = f.blocks[b.p]
  let cond = f.values[p.ctrl]
  b.q == 0 && p.term == BRANCH && p.yes == v.block && cond.op == INBOUNDS && cond.a == v.b && f.values[cond.b].op == ARG && f.values[cond.b].imm == 2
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
      if v.a != 0 && !available f dom v.a i id || v.b != 0 && !available f dom v.b i id || v.c != 0 && !available f dom v.c i id || v.d != 0 && !available f dom v.d i id then return "dominance"
      if !validguard f b id then return "failure edge"
      if v.op == INIT then {
        if mem != 0 then return "duplicate initial memory"
        mem = id
      } else if v.op == LOAD && v.c != mem then return "stale load" else if v.op == STORE then {
        if v.d != mem then return "stale store"
        mem = id
      }
    }
    if b.mem != mem || !available f dom mem i b.end then return "memory order"
    if b.ctrl != 0 && !available f dom b.ctrl i b.end then return "control dominance"
    let ty = f.values[b.ctrl].ty
    if b.term == BRANCH && ty != BOOL then return "branch type"
    if b.term == RETURN && ty != (if f.entry == 1 then INT else PTR) then return "return type"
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
  assert f.entry == 3 || dst.len == src.len
  var result = Outcome { }
  var values = arr 257 int
  var inputs = arr 257 int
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
      if op == ARG then values[j] = if v.imm == 2 then dst.len else if v.imm == 1 && f.entry == 3 then int fill else v.imm else if op == CONST then values[j] = v.imm else if op == LOAD then {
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
        let c = if op == EQ then x == y else if op == NE then x != y else if op == LT then x < y else if op == LE then x <= y else if op == GT then x > y else x >= y
        values[j] = if c then 1 else 0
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
