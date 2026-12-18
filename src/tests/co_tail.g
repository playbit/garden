-- run: co_tail: ok
-- A small invocation of the same coroutine must leave room for both a
-- Memory object and another large stack while it waits on its live prefix.
const BIG int = 3 * 1024 * 1024

const BLOCK int = 2097152

fn worker n int, seed int, ready wchan int, resume rchan int, park bool -> int = {
  var xs = buffer int
  for i in 0..n { push xs (seed + i) }
  if park then {
    try send ready 1
    assert try recv resume == 1
  }
  for i in 0..n { assert xs[i] == seed + i }
  xs.len
}

-- The receive reuses the scoped buffer's stack number. Its former live
-- prefix must also become available while this destination is waiting.
fn receiveafter ready wchan int, input rchan buffer int -> int = {
  {
    var xs = buffer int
    for i in 0..2097152 { push xs i }
    assert xs.len == 2097152
  }
  try send ready 2
  let ys = try recv input
  ys[0]
}

-- Leave 32 MiB for private backing, the live prefix and its aliases.
fn main = {
  let ready, signal = channel int
  let resume, gate = channel int
  var blocks = 0
  var end = 131073
  while blocks + 1 < end {
    let mid = (blocks + end) / 2
    if let m = memcreate (mid * BLOCK) then {
      drop m
      blocks = mid
    } else end = mid
  }
  assert blocks > 16
  let first = spawn coro worker BIG 11 (clone ready) (clone gate) false
  assert try await first == BIG
  let sendbuf, recvbuf = channel buffer int
  let waiting = spawn coro receiveafter (clone ready) recvbuf
  assert try recv signal == 2
  let room = try memcreate ((blocks - 16) * BLOCK)
  drop room
  var reply = buffer int
  push reply 73
  try send sendbuf reply
  assert try await waiting == 73
  let warm = spawn coro worker BIG 17 (clone ready) (clone gate) false
  assert try await warm == BIG
  let small = spawn coro worker 2048 29 (clone ready) (clone gate) true
  assert try recv signal == 1
  let m = try memcreate ((blocks - 16) * BLOCK)
  drop m
  let second = spawn coro worker BIG 43 ready gate false
  assert try await second == BIG
  try send resume 1
  assert try await small == 2048
  print "co_tail: ok\n"
}
