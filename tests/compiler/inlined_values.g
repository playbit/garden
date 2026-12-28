-- Two values that lie where the original is and must be copied before a view or
-- a later operand changes it (docs/lang.md 3, "Data stacks"): a task's argument
-- and an array in a fixed-size record that an inlined call returns. The checked
-- exporter refuses the first and copies the second late.
-- lang/test/build_inlined_views.g has the rest.
type Row = rec n int, xs buffer int
type Fixed = rec n int, xs buffer 4 int
type Name = rec n int, text buffer 4 byte
fn hit r ref Row -> int = {
  r.xs[0] = 7
  3
}
fn later r Row, n int, tx wchan int = { try send tx (r.xs[0] * 10 + n) }
fn set xs view int -> int = {
  xs[0] = 5
  xs[0]
}
fn see xs slice int, n int -> int = xs[0] * 10 + n
fn fixed r ref Fixed, f (fn int -> int) -> Fixed = {
  let _ = f 1
  copy r
}
fn grow r ref Fixed -> int = {
  r.xs[0] = 8
  3
}
fn name r ref Name, f (fn int -> int) -> Name = {
  let _ = f 1
  copy r
}
fn shout r ref Name -> int = {
  r.text[0] = 90
  3
}
fn main = {
  var r = Row { 1, buffer int }
  push r.xs 1
  let tx, rx = channel int 1
  let task = spawn coro later (copy ref r) (hit (ref r)) tx
  let _ = await task
  print "to a task " (try recv rx) " left " r.xs[0]
  var q = Fixed { 1, buffer 4 int }
  push q.xs 1
  print ", of a fixed record " (set (fixed (ref q) { it }).xs[0..1]) " left " q.xs[0]
  print ", then " (see (fixed (ref q) { it }).xs (grow (ref q))) " left " q.xs[0]
  var t = Name { 1, buffer 4 byte }
  push t.text 65
  print ", its text " (name (ref t) { it }).text (shout (ref t)) " left " t.text "\n"
}
