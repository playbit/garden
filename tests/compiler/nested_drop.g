-- run: nested drop: ok
-- Dropping a reader drops the readers queued in its channel. The runtime's
-- stack must not grow with such a chain. The local array leaves the runtime
-- little more than what the compiler reserves for it. Below that lies
-- the stack of the parked coroutine, which must keep its values.
type Link = rec next opt rchan Link

-- Close to CO_CHANNELS_MAX (lang/co.h), which bounds the chain in C. In native
-- G the cell's 64 KiB for buffers bound it, little further on.
const DEPTH int = 145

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

fn deep n int -> int = {
  var xs = arr 6000 int
  for i in 0..xs.len { xs[i] = n }
  chain ()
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
