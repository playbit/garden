-- expect: ok
-- build: E026 main:2 Stacks a link is stored only into a field
-- build: E026 main:3 Stacks a link is stored only into a field
-- build: E026 given:1 Stacks a link is stored only into a field
-- A link is an offset from its own address, so a reference becomes one only
-- in a field: not as an argument, a block's result or a function's.
type Node = rec k int, next opt link int
fn take y link int = { let _ = y }
fn given x ref int -> link int = x
fn asked f (fn -> link int) = { let _ = f () }
fn main = {
  var x = 1
  take (ref x)
  asked { ref x }
  let _ = given (ref x)
  var n = Node { 1, None }
  n.next = ref n.k
  print n.k "\n"
}
