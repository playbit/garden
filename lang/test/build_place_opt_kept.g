-- expect: ok
-- The places in which a value of variable size becomes an opt where it is
-- built (build_place_opt.g has those where it may not): a field, an array's
-- element, a global and a started coroutine's argument.
type Item = rec name str, n int
type Pair = rec left opt Item, right opt Item
fn take o opt Item -> int = if let i = o then i.n else 0
fn item n int -> Item = Item { "x", n }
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
fn main = print (spawned 1) (placed true) (take kept) "\n"
