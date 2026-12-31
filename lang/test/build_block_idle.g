-- expect: ok
-- A block that suspends asks nothing of what its outside holds: the call
-- that runs it does. Here nothing runs it (lang.md 4, "Suspension points").
persist rows buffer int
fn step = { }
fn idle f (fn) = { }
fn holding v view int, f (fn) -> int = v.len
fn main = {
  let t = spawn coro step ()
  let _ = await t
  push rows 1
  let v = rows[0..1]
  idle { yield () }
  assert holding rows[0..1] { yield () } == 1
  assert v.len == 1
}
