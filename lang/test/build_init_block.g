-- expect: ok
-- build: E026 got:1 Stacks v_it_3 has no stack
-- A parameter written through a view is copied first (docs/lang.md 3,
-- "Data stacks"). A block in a global's initializer has no stack for the
-- copy, and without one it would write its caller's value.
fn list n int -> buffer int = {
  var ys = buffer int
  push ys n
  ys
}
fn nine w view int = { w[0] = 9 }
fn both ys buffer int, f (fn buffer int -> int) -> int = {
  let a = f ys
  a * 10 + ys[0]
}
global xs buffer int = list 1
global got int = both xs { nine it; it[0] }
fn main = { print got "\n" }
