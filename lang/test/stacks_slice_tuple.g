-- expect: ok
-- only: main
-- stacks: stacks 5
-- stacks: fn main 0..4 v=0 held=1 tmp=2 tmp=3 tmp=4
-- stacks: fn both none
-- stacks: fn one T=opt int, ref Row none
-- stacks: fn one T=int none
-- stacks: fn among T=opt int, ref Row none
-- stacks: fn within T=opt int, ref Row none
-- stacks: fn beside none
-- A tuple in a slice's elements can hold a reference, so v is copied (tmp)
-- beside such a slice, or a record of one (docs/lang.md 3, "Data stacks").
-- Beside numbers it is read where main has it.
type Row = rec n int, text str
fn both n int, r ref Row -> int, ref Row = {
  n, r
}
fn one x T -> arr 1 T = {
  var a = arr 1 T
  a[0] = x
  a
}
fn among v Row, all slice T -> int = {
  let n, r = try all[0]
  r.n = n
  v.n
}
type Held T = rec items slice T
fn within v Row, held Held T -> int = {
  let n, r = try held.items[0]
  r.n = n
  v.n
}
fn beside v Row, all slice int -> int = v.n + all[0]
fn main = {
  var v = Row { 1, "past fifteen bytes" }
  let all = one (Some (both 2 (ref v)))
  let numbers = one 2
  let held = Held { all[0..1] }
  print (among v all) " " (within v held) " " (beside v numbers) "\n"
}
