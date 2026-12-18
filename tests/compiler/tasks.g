-- run: tasks: ok
-- Two senders park in order. A dropped third sender must withdraw
-- its word before the receiver drains the queue.
fn offer tx wchan int, n int -> int = if send tx n then n else -1
fn main = {
  let tx, rx = channel int
  let first = spawn coro offer (clone tx) 1
  let second = spawn coro offer (clone tx) 2
  {
    let _ = spawn coro offer (clone tx) 3
    yield ()
  }
  drop tx
  assert (try recv rx) == 1
  assert (try recv rx) == 2
  if recv rx then panic "withdrawn"
  assert (try await first) == 1
  assert (try await second) == 2
  if await first then panic "stale result"
  print "tasks: ok\n"
  exit 0
}
