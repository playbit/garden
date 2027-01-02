type Grants = rec assets opt cap Memory, heap opt cap Space, data opt cap Space
type Run = rec index int, incarnation u64, owner opt cell

fn launch auth ref cap Instance, image ref std.instance.Boot, label str -> Run = {
  use std.instance
  let status, heap, data = instance.spaces auth label
  assert status == 0
  var g = Grants { None, heap, data }
  if let binary = image.memory then {
    var bin = binary
    let bad, _, _ = instance.group0 auth label bin image.code g.assets 1 g.heap g.data
    assert bad < 0
    let i, id, child = instance.group0 auth label bin image.code g.assets (64 * 1024 * 1024) g.heap g.data
    image.memory = Some bin
    assert i >= 0
    Run { i, id, child }
  } else panic "missing image"
}

fn canceled owned cell, back wchan cell = {
  var child = owned
  if let _ = std.instance.finish child then panic "canceled wait took the end"
  try send back child
}

-- The new owner exits with the group Cell still in its table.
fn leave owned cell = exit 5

-- The supervisor alone has Instance. Inspect the share here only as
-- a test oracle. There are at most two roots with three descendants.
fn members auth ref cap Instance, slot int -> int = {
  use std.instance
  var cells = arr 4096 byte
  let n = instance.inspect auth instance.CELLS 0 0 cells
  assert n > 0 && n < 16
  var count = 0
  for i in 0..n {
    if load u32 cells (256 * i + 232) != u32 slot then continue
    let state = load u32 cells (256 * i + 4)
    if state == 0 || state == 3 then continue
    count = count + 1
    var caps = arr 3072 byte
    let k = instance.inspect auth instance.CAPS (u64 (load u32 cells (256 * i))) 0 caps
    assert k >= 0 && k < 64
    for j in 0..k { assert load u32 caps (48 * j + 4) != 6 }
  }
  count
}

fn main events rchan std.instance.Boot = {
  use std.instance
  var supplied = instance.Boot { }
  loop {
    var boot = try recv events
    if boot.kind == 7 then {
      supplied.instance = boot.instance
      break
    }
  }
  let authority = supplied.instance
  var auth = try authority
  let words = try recv events
  assert words.kind == 11
  var racing = try recv events
  var failures = try recv events
  var empty = try recv events
  drop events
  for _ in 0..3 {
    var slow = launch auth racing "race"
    let deadline = monotime () + 5sec
    while members auth slow.index < 3 {
      assert monotime () < deadline
      std.time.sleep 1ms
    }
    var job = launch auth failures "failures"
    let owned = job.owner
    var fast = try owned
    let result = try instance.finish fast
    assert result.code == 0 && result.abnormal == 2
    if let _ = await fast then panic "second result"
    select {
      await slow.owner _ => panic "other group ended"
      until (monotime () + 1ms) => { }
    }
    let out, input = channel cell 1
    let handle = slow.owner
    let wait = spawn coro canceled (try handle) out
    yield ()
    drop wait
    var owner = try recv input
    assert instance.stop auth slow.index slow.incarnation == 0
    let stopped = try instance.finish owner
    assert stopped.code == std.cell.STOPPED && stopped.abnormal == 0
    assert members auth slow.index == 0
    if let _ = instance.finish owner then panic "second take"
  }
  var lost = launch auth racing "race"
  let slot = lost.index
  let until_done = monotime () + 5sec
  while members auth slot < 3 {
    assert monotime () < until_done
    std.time.sleep 1ms
  }
  let abandoned = lost.owner
  var holder = try spawn cell leave (try abandoned)
  if let _ = instance.finish holder then panic "ordinary Cell"
  assert try await holder == 5
  while members auth slot != 0 {
    assert monotime () < until_done
    std.time.sleep 1ms
  }
  var late = launch auth empty "clean"
  while members auth late.index != 0 {
    assert monotime () < until_done
    std.time.sleep 1ms
  }
  var replacement = launch auth empty "clean"
  assert replacement.index == late.index && replacement.incarnation != late.incarnation
  assert instance.stop auth late.index late.incarnation < 0
  let first = late.owner
  var old = try first
  let clean = try instance.finish old
  assert clean.code == 0 && clean.abnormal == 0
  let second = replacement.owner
  var current = try second
  select { await current code => assert try code == 0 }
  if let _ = instance.finish current then panic "selected twice"
  print "scoped: ok\n"
}
