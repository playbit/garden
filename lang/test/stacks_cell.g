-- expect: ok
-- stacks: stacks 1
-- stacks: fn main none
-- stacks: fn child none
-- stacks: fn hold 0..0 ys=0
-- stacks: fn worker none
-- stacks: fn scribble 0..0 zs=0
-- A spawned cell has data stacks of its own, and no main waits there
-- (lang.md 3, "Data stacks"). What its coroutines call begins at the
-- first stack, whatever this main holds. The same function called by a
-- coroutine of this cell would begin above hold.
fn main = {
  let c = try spawn cell child
  hold ()
  try await c
}
fn child = {
  let t = spawn coro worker
  try await t
}
fn worker = { yield (); scribble () }
fn hold = {
  var ys = buffer int
  push ys 2
  yield ()
  print ys.len "\n"
}
fn scribble = {
  var zs = buffer int
  push zs 1
  print zs.len "\n"
}
