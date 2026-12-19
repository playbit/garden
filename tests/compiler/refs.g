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
fn value n int -> int = n
fn pred n int -> bool = n == 0
fn dropped = {
  let _ = if true then value (if true then return else return) else return
}
fn bound = {
  let x = if true then return else value (if true then return else return)
  print x
}
fn condition = {
  var n = 0
  while pred (if (mark n) == 1 then continue else break) { panic "unexpected body" }
  assert n == 2
}
fn sum stop bool -> int = 40 + (if stop then { return 0 } else {
  while 2 == value (if true then break else continue) { }
  1
})
fn main = {
  assert sum false == 41
  dropped ()
  bound ()
  condition ()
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
