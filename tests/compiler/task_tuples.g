-- run: task tuples: ok

fn bytes n int -> arr byte = if n == 1 then copy "ab" else copy "xyz"

-- The synchronously called helper returns a buffer on a shared stack.
-- Each task must keep its own copy until it is consumed or dropped.
fn payload seed int, tx wchan int -> buffer int, wchan int = {
  var ids = buffer int
  push ids seed
  ids, tx
}

fn reply seed int, tx wchan int -> buffer int, wchan int = payload seed tx

fn rows seed int -> buffer int, int, buffer int = {
  var a = buffer int
  var b = buffer int
  for i in 0..1024 {
    push a (seed + i)
    push b (seed - i)
  }
  a, seed, b
}

fn relay -> buffer int, int, buffer int = {
  let child = spawn coro rows 42
  try await child
}

fn main = {
  let one = spawn coro bytes 1
  let two = spawn coro bytes 2
  let a, b = await one, two
  assert (try a).len == 2 && (try b).len == 3
  let job = spawn coro relay
  let other = spawn coro rows 91
  let new_left, new_seed, new_right = try await other
  let left, seed, right = try await job
  for i in 0..1024 {
    assert left[i] == 42 + i && seed == 42 && right[i] == 42 - i
    assert new_left[i] == 91 + i && new_seed == 91 && new_right[i] == 91 - i
  }
  let tx, rx = channel int
  {
    let first = spawn coro reply 17 (clone tx)
    let second = spawn coro reply 91 (clone tx)
    let third = spawn coro reply 42 tx
    drop third
    yield ()
    let ids, _ = try await first
    assert ids.len == 1 && ids[0] == 17
    let _ = await second
  }
  if recv rx then panic "unexpected message"
  print "task tuples: ok\n"
}
