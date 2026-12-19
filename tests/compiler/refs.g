-- run: 6 1 2
type Box = rec n int
fn add n ref int = { n = (copy n) + 1 }
-- The middle argument exits before the last argument or callee can run.
fn mark n ref int -> int = { add n; copy n }
fn late -> int = { panic "unexpected argument" }
fn unreachable a int, b int, c int = { panic "unexpected call" }
fn prefix n ref int, stop bool = {
  unreachable (mark n) (if stop then return else return) (late ())
}
fn task_prefix n ref int, stop bool = {
  let _ = spawn coro unreachable (mark n) (if stop then return else return) (late ())
}
fn main = {
  var hits = 0
  prefix hits true
  assert hits == 1
  task_prefix hits false
  assert hits == 2
  var n = 5
  add n
  var v = arr 3 int
  add v[1]
  var box = Box { 1 }
  add box.n
  print n " " v[1] " " box.n "\n"
}
