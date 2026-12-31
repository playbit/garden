-- expect: ok
-- A program that spawn prog starts runs its coroutines in a cell of its
-- own, so its starter may hold a reference into a buffer meanwhile.
persist p buffer int
fn step = { }
fn worker = {
  let t = spawn coro step ()
  let _ = await t
}
fn main = {
  push p 1
  let v = p[0..1]
  let _ = try spawn prog worker
  assert v.len == 1
}
