-- run: nested drop: ok
-- Dropping a reader drops the readers queued in its channel, and dropping a
-- finished coroutine those in its result. The runtime's stack must not grow
-- with such a chain. The local array leaves the runtime little more than
-- what the compiler reserves for it. Below that lies the stack of the
-- parked coroutine, which must keep its values.
type Link = rec next opt rchan Link
type Mixed = rec job opt task rchan Mixed

const DEPTH int = 90

fn parked gate rchan int -> int = {
  var xs = arr 512 int
  for i in 0..xs.len { xs[i] = i }
  let _ = recv gate
  var sum = 0
  for x in xs { sum = sum + x }
  sum
}

-- A depth over SYS_CHANNEL_DEPTH keeps a channel in the cell.
fn chain = {
  let tx, rx = channel Link 17
  try send tx Link { }
  for _ in 0..DEPTH {
    let outer, next = channel Link 17
    try send outer (try recv rx)
    try send tx Link { next = Some next }
  }
}

fn hold rx rchan Mixed -> rchan Mixed = rx

-- Two owners for each level, a channel and the coroutine that returned it.
fn mixed = {
  let tx, rx = channel Mixed 17
  try send tx Mixed { }
  for _ in 0..90 {
    let outer, next = channel Mixed 17
    try send outer (try recv rx)
    let job = spawn coro hold next
    yield ()
    try send tx Mixed { job = Some job }
  }
}

fn deep n int -> int = {
  var xs = arr 6000 int
  for i in 0..xs.len { xs[i] = n }
  chain ()
  mixed ()
  xs[0] + xs[5999]
}

fn main = {
  let tx, rx = channel int
  let a = spawn coro parked rx
  yield ()
  let b = spawn coro deep 21
  assert (try await b) == 42
  drop tx
  assert (try await a) == 512 * 511 / 2
  print "nested drop: ok\n"
}
