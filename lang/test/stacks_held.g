-- expect: ok
-- stacks: stacks 3
-- stacks: fn main 0..0 xs=0
-- stacks: fn worker none
-- stacks: fn hold 1..1 ys=1
-- stacks: fn scribble 2..2 zs=2
-- A coroutine runs whenever main waits, also inside a function that main
-- calls (lang.md 3, "Data stacks"). What the coroutine calls begins above
-- everything main can hold then: scribble above hold, though neither
-- calls the other.
fn main = {
  var xs = buffer int
  push xs 1
  let t = spawn coro worker
  hold ()
  try await t
  print xs.len "\n"
}
fn worker = { yield (); scribble () }
fn hold = {
  var ys = buffer int
  push ys 2
  yield ()
  yield ()
  print ys.len "\n"
}
fn scribble = {
  var zs = buffer int
  for i in 0..9 { push zs i }
  print zs.len "\n"
}
