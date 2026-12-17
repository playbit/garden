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
  var s = ssa.Builder { }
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
}
