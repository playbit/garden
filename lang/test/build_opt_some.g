-- expect: ok
-- build: E026 found:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 made:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 given:2 Stacks Item converted to opt Item here needs an explicit Some
-- A record that holds a slice is variable-size, and it becomes an opt of
-- itself implicitly only where it is built in place, a field, a pushed
-- element or an assignment (lang.md 2, "The order of evaluation"). As a
-- function's result, a branch's value or an argument it is refused, and Some v, a new
-- value with a stack of its own, goes there instead.
type Item = rec name str, n int
type Box = rec o opt Item
fn take o opt Item -> int = if let i = o then i.n else 0
fn found n int -> opt Item = {
  let i = Item { "x", n }
  if n > 0 then i else None
}
fn made n int -> opt Item = Item { "x", n }
fn given n int -> int = {
  let i = Item { "x", n }
  take i
}
fn placed n int -> int = {
  let i = Item { "x", n }
  let b = Box { i }
  var c = Box { }
  c.o = i
  var xs = buffer opt Item
  push xs i
  take b.o + take c.o + take xs[0]
}
fn some n int -> opt Item = {
  let i = Item { "x", n }
  if n > 0 then return Some i
  print (take (Some i)) (take (Some Item { "y", n }))
  Some Item { "z", n }
}
fn main = {
  print (take (found 1)) (take (made 2)) (given 3) (placed 4) (take (some 5)) "\n"
}
