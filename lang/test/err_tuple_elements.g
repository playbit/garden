-- expect: E026 box:1 Stacks buffer opt buffer int, int has elements with variable-size tuple fields
fn pair -> buffer int, int = {
  var xs = buffer int
  xs, 17
}
fn box value T -> buffer T = {
  var values = buffer T
  push values value
  values
}
fn main = {
  let task = spawn coro pair ()
  let held = await task
  let _ = box held
}
