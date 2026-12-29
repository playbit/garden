-- expect: ok
-- build: E026 two:3 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 passed:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 given:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 branch:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 half:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 from_block:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 from_return:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 asked:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 generic:1 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 matched:2 Stacks Item converted to opt Item here needs an explicit Some
-- Each place that takes a value of variable size as an opt and has no
-- place of its own to build it in: a result of two, a call's results
-- passed on, a branch, a block's result and return, a block's argument,
-- a generic one and a match. A field, an array's element, a global and a
-- started coroutine's argument have one.
type Item = rec name str, n int
type Pair = rec left opt Item, right opt Item
fn take o opt Item -> int = if let i = o then i.n else 0
fn item n int -> Item = Item { "x", n }
fn branch c bool -> int = { let i = item 1; take (if c then i else i) }
fn half c bool -> int = { let i = item 1; take (if c then i else None) }
fn two c bool -> opt Item, int = { let i = item 1; if c then return None, 1; i, 2 }
fn pair -> Item, int = { item 1, 2 }
fn passed -> opt Item, int = pair ()
fn given -> opt Item, int = { return pair () }
fn made f (fn int -> opt Item) -> int = take (f 1)
fn asked f (fn opt Item -> int) -> int = { let b = item 2; f b }
fn mapped x T, f (fn T -> opt T) -> opt T = f x
fn from_block -> int = made { x => item x }
fn from_return -> int = made { x => if x > 1 then return item x; None }
fn into_block -> int = asked { _ => 3 }
fn generic -> int = take (mapped (item 1) { x => x })
fn matched n int -> int = { let i = item n; take (match n { 0 => i; _ => None }) }
fn spawned n int -> int = { let i = item n; let t = spawn coro take i; try await t }
fn placed c bool -> int = {
  let i = item 4
  let p = Pair { i, if c then i else None }
  var rows = arr 2 opt Item
  rows[0] = i
  rows[1] = if c then i else None
  take p.left + take p.right + take rows[0]
}
global kept opt Item = if true then item 5 else None
fn main = {
  let a, b = two true
  let c, d = passed ()
  let e, g = given ()
  print (take a) (take c) (take e) "\n"
  print (branch true) (half true) b d g (from_block ()) (from_return ()) (into_block ()) (generic ()) "\n"
  print (matched 0) (spawned 1) (placed true) (take kept) "\n"
}
