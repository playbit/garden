-- run: stack sizes: ok
-- One coroutine with a large stack among many with small ones. All park
-- before any ends. The rounds start them in two orders, so that a slot
-- of the task table gets a stack of the other size in the next round.
const SMALL int = 60

type Wide = rec data arr 40 int

fn leaf n int -> int = {
  var xs = arr 24000 int
  for i in 0..xs.len { xs[i] = n + i }
  var sum = 0
  for x in xs { sum = sum + x }
  sum - 24000 * 23999 / 2
}

fn deep n int, gate rchan int -> int = {
  let a = leaf n
  let _ = recv gate
  assert leaf n == a
  a / 24000
}

-- The argument and the result lie in the stack's fixed prefix.
fn small w Wide, gate rchan int -> Wide = {
  let _ = recv gate
  var r = w
  r.data[39] = w.data[0]
  r
}

fn round deep_first bool = {
  var tasks = buffer task Wide
  let tx, rx = channel int
  var large = arr 2 opt task int
  if deep_first then large[0] = Some (spawn coro deep 7 (clone rx))
  for i in 0..SMALL {
    var w = Wide { }
    for j in 0..w.data.len { w.data[j] = i * 100 + j }
    push tasks (spawn coro small w (clone rx))
  }
  if !deep_first then large[1] = Some (spawn coro deep 7 (clone rx))
  yield ()
  drop tx
  for i in 0..SMALL {
    let r = try await tasks[i]
    for j in 0..39 { assert r.data[j] == i * 100 + j }
    assert r.data[39] == i * 100
  }
  if let t = large[if deep_first then 0 else 1] then assert (try await t) == 7
}

fn main = {
  for i in 0..6 { round (i % 2 == 0) }
  print "stack sizes: ok\n"
}
