-- run: mixed drop: ok
-- nested_drop with two owners for each level, a channel and the finished
-- coroutine that returned its reader
type Mixed = rec job opt task rchan Mixed

fn parked gate rchan int -> int = {
  var xs = arr 512 int
  for i in 0..xs.len { xs[i] = i }
  let _ = recv gate
  var sum = 0
  for x in xs { sum = sum + x }
  sum
}

fn hold rx rchan Mixed -> rchan Mixed = rx

-- A depth over SYS_CHANNEL_DEPTH keeps a channel in the cell.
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
  print "mixed drop: ok\n"
}
