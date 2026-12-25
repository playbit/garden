-- expect: ok
-- run: 5000 12497500 1 4999
-- run: 3 0 2 1
-- run: 2 1 30
-- run: 7 1 2
-- run: 2
-- A buffer on its data stack (lang.md 3, docs/lang_plan.md A5): pushed
-- past a page, its length and elements read back, for over a buffer and
-- over a range, push returning a reference that writes the new element, a
-- buffer of records, a buffer returned from a function and copied into
-- the caller's binding, a buffer parameter copied in and copied again into
-- a var the callee grows, which does not reach the caller, a block's
-- buffer on a stack a later local reuses, and a buffer global.
type Item = rec id int, w float
global log buffer int
fn fill n int -> buffer int = { var xs = buffer int; for i in 0..n { push xs i }; xs }
fn total xs view int -> int = { var s = 0; for x in xs { s = s + x }; s }
fn grow xs buffer int -> int = { var ys = xs; push ys 100; ys.len }
fn main = {
  let xs = fill 5000
  print xs.len " " (total xs) " " xs[1] " " xs[4999] "\n"
  var items = buffer Item
  push items Item { 0, 0 }
  let r = push items Item { 1, 0.5 }
  r.id = 2
  push items Item { 1, 0 }
  var n = 0
  for it in items { n = n + it.id }
  print items.len " " items[0].id " " items[1].id " " items[2].id "\n"
  var ys = buffer int
  push ys 1
  push ys 2
  let m = grow ys
  print ys.len " " ys[0] " " (total ys * 10) "\n"
  { var zs = buffer int; for i in 0..7 { push zs i }; print zs.len " " }
  var ws = buffer int
  push ws 1
  push ws 2
  print ws[0] " " ws[1] "\n"
  push log 5
  push log 6
  print log.len "\n"
  assert m == 3
  var selected = if log.len == 2 then { log } else return
  selected[0] = 0
  assert log[0] == 5
  exit 0
}
