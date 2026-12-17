-- Mutate one fact at a time in the stock copy loop. Confirm that the
-- verifier caught that particular defect before restoring the graph.
fn rejects f ref sys.compiler.ssa.Func, reason str = {
  let err = sys.compiler.ssa.verify f
  if !std.ap.equal err reason then {
    print "expected " reason ", got " err "\n"
    panic "SSA verifier"
  }
}

fn capacity = {
  use sys.compiler.ssa
  var f = ssa.Func { }
  push f.values ssa.Value { }
  var frames = buffer ssa.Frame
  for _ in 0..32 { push frames ssa.Frame { } }
  var s = ssa.Builder { frames = frames[0..frames.len] }
  for i in 0..ssa.BLOCKS { assert ssa.reserve f s 0 0 == i + 1 }
  assert s.failed == 0 && ssa.reserve f s 0 0 == 0 && s.failed != 0 && f.nb == ssa.BLOCKS
  s.failed = 0
  for i in 0..ssa.VALUES { assert ssa.emit f s { } == i + 1 }
  assert s.failed == 0 && ssa.emit f s { } == 0 && s.failed != 0 && f.nv == ssa.VALUES
  for _ in 0..s.frames.len { assert ssa.descend s }
  assert !ssa.descend s && s.top == s.frames.len
  s.failed = 0
  for i in 0..s.stack.len { ssa.put s i }
  assert s.failed == 0
  ssa.put s 1
  assert s.failed != 0 && s.count == s.stack.len
}

fn check data str = {
  use sys.compiler.ssa
  capacity ()
  var f = ssa.Func { }
  assert (ssa.build f data 2).len == 0
  var induction = 0
  var flip = 0
  var storeid = 0
  var init = 0
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    if v.op == ssa.PHI && v.ty == ssa.INT then induction = id
    if v.op == ssa.INBOUNDS then flip = v.block
    if v.op == ssa.STORE then storeid = id
    if v.op == ssa.INIT then init = id
  }
  assert induction != 0 && flip != 0 && storeid != 0 && init != 0
  let v = ref f.values[induction]
  let saved = copy v
  v.c = v.d
  rejects f "phi edges"
  v = saved
  v.b = 0
  rejects f "phi arity"
  v = saved
  v.a = v.b
  rejects f "phi dominance"
  v = saved
  v.ty = ssa.BOOL
  rejects f "value type"
  v = saved
  let b = ref f.blocks[flip]
  let block = copy b
  b.term = 0
  rejects f "missing terminator"
  b = block
  b.yes = block.no
  b.no = block.yes
  rejects f "failure edge"
  b = block
  let store = ref f.values[storeid]
  let save = copy store
  store.d = init
  rejects f "stale store"
  store = save
  assert (ssa.verify f).len == 0
  assert ssa.over 9223372036854775807 1
  assert ssa.over (-9223372036854775808) (-1)
  assert !ssa.over (-9223372036854775808) 9223372036854775807
  proofs f
}

-- Generate bounded checked bodies directly, so a seed exercises all
-- pass prefixes without launching another compiler process per graph.
type Program = rec bytes arr 2048 byte, n int

fn op p ref Program, code int, ty int, arg int = {
  let off = 8 + p.n * 16
  assert off + 16 <= p.bytes.len
  store p.bytes off (u16 code)
  store p.bytes (off + 6) (u16 ty)
  p.n = p.n + 1
  store p.bytes (off + 2) (u16 p.n)
  if code == sys.compiler.input.LITERAL then store p.bytes (off + 8) arg else store p.bytes (off + 4) (u16 arg)
}

fn start p ref Program, i int = {
  use sys.compiler.input
  op p input.FN (if i == 1 then input.INT else input.UNIT) i
  op p input.PARAM (if i == 1 then input.STR else input.VIEW) 1
  op p input.PARAM (if i == 3 then input.BYTE else input.STR) 2
}

fn count p ref Program = {
  use sys.compiler.input
  op p input.LOCAL input.VIEW 1
  op p input.LEN input.INT 0
}

fn index p ref Program, offset int = {
  use sys.compiler.input
  op p input.LOCAL input.INT 3
  if offset != 0 then {
    op p input.LITERAL input.INT offset
    op p input.ADD input.INT 0
  }
}

fn writebyte p ref Program, offset int = {
  use sys.compiler.input
  op p input.LOCAL input.VIEW 1
  index p offset
  op p input.STORE input.UNIT 0
}

fn readbyte p ref Program, src bool, offset int = {
  use sys.compiler.input
  if src then op p input.LOCAL input.STR 2 else op p input.LOCAL input.VIEW 1
  index p offset
  op p input.LOAD input.BYTE 0
}

-- A counted loop that may have a different upper bound from the view.
-- Distinct seeds are distinct program literals. Half the diamonds
-- can be folded statically, others depend on the loop index.
-- Read twice with identical memory, then across an intervening write.
-- The sum is dead. Its overflow must still be observable at this site.
fn program p ref Program, seed int = {
  use sys.compiler.input
  start p 1
  op p input.LITERAL input.INT 0
  op p input.RETURN input.INT 0
  op p input.ENDFN input.UNIT 0
  start p 2
  op p input.LITERAL input.INT (if seed % 17 == 0 then -1 else 0)
  if seed % 3 == 1 then op p input.LITERAL input.INT (seed % 9) else count p
  op p input.FOR input.INT 3
  op p input.LITERAL input.INT seed
  if seed % 4 >= 2 then {
    op p input.LOCAL input.INT 3
    op p input.ADD input.INT 0
  }
  op p input.LITERAL input.INT (seed + seed % 7)
  op p (input.EQ + seed % 6) input.BOOL 0
  op p input.IF input.BYTE 0
  readbyte p true (if seed % 7 == 0 then 1 else 0)
  op p input.ELSE input.UNIT 0
  if seed % 11 == 0 then readbyte p false (-1) else op p input.LITERAL input.BYTE (seed % 256)
  op p input.ENDIF input.UNIT 0
  writebyte p 0
  readbyte p false 0
  readbyte p false 0
  op p input.EQ input.BOOL 0
  op p input.IF input.UNIT 0
  op p input.LITERAL input.BYTE (seed / 257 % 256)
  writebyte p 0
  readbyte p false 0
  writebyte p (if seed % 13 == 0 then 1 else 0)
  op p input.ELSE input.UNIT 0
  if seed % 2 == 0 then op p input.RETURN input.UNIT 0
  op p input.ENDIF input.UNIT 0
  op p input.ENDFOR input.UNIT 0
  if seed % 3 == 0 then count p else op p input.LITERAL input.INT (if seed % 2 == 0 then 1 else -1)
  op p input.LITERAL input.INT (if seed % 5 == 0 then 9223372036854775807 else if seed % 7 == 0 then -9223372036854775808 else 0)
  op p input.ADD input.INT 0
  op p input.DROP input.UNIT 0
  op p input.RETURN input.UNIT 0
  op p input.ENDFN input.UNIT 0
  start p 3
  op p input.RETURN input.UNIT 0
  op p input.ENDFN input.UNIT 0
  store p.bytes 0 (u32 0x3247304e)
  store p.bytes 4 (u32 p.n)
}

-- Standalone evaluator with no dependency on the instruction selector.
fn main = {
  var seed = 20261217
  var traps = 0
  var pass = 0
  for _ in 0..10000 {
    use sys.compiler.ssa
    seed = seed * 48271 % 2147483647
    var p = Program { }
    program p seed
    var original = ssa.Func { }
    let err = ssa.build original p.bytes[0..8 + p.n * 16] 2
    if err.len != 0 then {
      print "build seed " seed " " err "\n"
      panic "checked generator"
    }
    var src = arr 8 byte
    var dst = arr 8 byte
    let n = seed % 9
    for j in 0..n { src[j] = byte ((seed + j) % 256) }
    let control = ssa.eval original dst[0..n] src[0..n] 0
    if control.trap != 0 then traps = traps + 1
    for level in 1..4 {
      var f = original
      let why = ssa.optimize f level
      if why.len > 0 then {
        print "verify seed " seed " pass " level " " why "\n"
        panic "rewrite failed"
      }
      var got = arr 8 byte
      let r = ssa.eval f got[0..n] src[0..n] 0
      if r.trap != control.trap || r.result != control.result || r.writes != control.writes || r.reads > control.reads || !std.ap.equal got dst then {
        print "seed " seed " pass " level " trap " control.trap " -> " r.trap "\n"
        panic "rewrite mismatch"
      }
      pass = pass + 1
    }
  }
  assert traps > 0 && traps < 10000 && pass == 30000
  print "SSA seed 20261217, 10000 programs, " traps " traps, " pass " comparisons passed\n"
}

-- After optimization there is no residual local guard. Corrupting
-- either part of the dominating proof must make the access invalid.
fn proofs f ref sys.compiler.ssa.Func = {
  use sys.compiler.ssa
  assert (ssa.optimize f 3).len == 0
  var cmpid = 0
  var access = 0
  var zero = 0
  for id in 1..f.nv + 1 {
    let v = f.values[id]
    assert v.op != ssa.OVERFLOW && v.op != ssa.INBOUNDS
    if v.op == ssa.LT then cmpid = id
    if v.op == ssa.LOAD then access = id
    if v.op == ssa.CONST && v.imm == 0 then zero = id
  }
  assert cmpid > 0 && access > 0 && zero > 0
  let limit = f.values[cmpid].b
  f.values[cmpid].b = zero
  rejects f "failure edge"
  f.values[cmpid].b = limit
  f.values[access].b = limit
  rejects f "failure edge"
}
