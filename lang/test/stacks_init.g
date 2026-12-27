-- expect: ok
-- stacks: stacks 2
-- stacks: fn scribble 0..0 z=0
-- stacks: fn helper none
-- stacks: fn one none
-- stacks: fn child none
-- stacks: fn hold 0..1 a=0 b=1
-- stacks: fn main none
-- An initializer that only calls a function starts no coroutine (lang.md 3,
-- "Data stacks"). The one that runs it here is in a spawned cell, where no
-- main waits, so scribble begins at the first stack and not above hold.
fn scribble = {
  var z = buffer int
  push z 1
  print z.len "\n"
}
fn helper = scribble ()
fn one -> int = {
  helper ()
  1
}
global g int = one ()
fn child = {
  let _ = spawn coro one
  yield ()
}
fn hold = {
  var a = buffer int
  push a 1
  var b = buffer int
  push b 1
  yield ()
  print a.len b.len "\n"
}
fn main = {
  let c = spawn cell child
  hold ()
  let _ = await try c
  print g "\n"
}
