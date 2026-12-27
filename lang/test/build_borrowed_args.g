-- expect: ok
-- run: through a reference 1 then 2
-- run: what a reference reaches 12 12 12 12
-- run: a block 1 then 2
-- run: a global 1 then 2, past fifteen bytes
-- run: returned 1 past fifteen bytes
-- run: a part 1 past fifteen bytes
-- run: a choice 1 2
-- run: forwarded 1 past fifteen bytes
-- run: while waiting 1 past fifteen bytes
-- run: a var 1 past fifteen bytes, left 1
-- run: sized 3 of 3, left 4
-- run: a handle moved in 4096
-- run: in turn 1 2 3
-- run: a later operand 2 2 2
-- run: a view of a parameter 9 9 9 9 left 1 2
-- run: a view beside a let 1 1 1
-- run: a block's parameter 9 9 left 1
-- run: an inlined result 1 3 13 21
-- run: a generic function's block 1 91 9
-- run: tried 1
-- run: a reference in a tuple 1 1
-- run: in an initializer 1
-- A variable-size argument is read where its caller has it, unless the
-- call can change it there first (docs/lang.md 3, "Data stacks"): through
-- a reference to it, in a block, or as a global. Its caller copies those,
-- so that each callee here still prints the value it was passed. A result
-- that is the argument itself comes back into the var it came from. A copy
-- is made once every operand has run, so it has what a later one wrote.
-- A let can still be written through a view. A call with such a view beside
-- the let copies it, and a callee that writes its own parameter through a
-- view keeps a copy, whichever branch of a choice the view is of.
type Row = rec n int, text str
type Pair = rec first Row, second Row
global shared Row
fn row n int -> Row = Row { n, "past fifteen bytes" }
fn change r ref Row = { r.n = 2; r.text = "overwritten, and just as long" }
fn referenced v Row, r ref Row -> int = { change r; v.n * 10 + r.n }
fn copied r ref Row, s ref Row -> int = referenced (copy r) s
fn reached p ref Pair, s ref Row -> int = referenced p.first s
type Holder = rec n int, pair ref Pair
fn held h Holder, s ref Row -> int = referenced h.pair.first s
fn lent p ref Pair -> ref Pair = p
fn result p ref Pair, s ref Row -> int = referenced (lent p).first s
fn blocked v Row, f (fn int -> int) -> int = { let after = f 0; v.n * 10 + after }
fn changed v Row = {
  change (ref shared)
  assert v.n == 1
  print "a global " v.n " then " shared.n ", " v.text "\n"
}
fn same v Row -> Row = v
fn show what str, v Row = print what " " v.n " " v.text "\n"
fn inner what str, v Row = show what v
fn outer what str, v Row = inner what v
fn sum v Row, w Row -> int = v.n * 10 + w.n
fn waits v Row, rx rchan int -> int = {
  let got = try recv rx
  show "while waiting" v
  got
}
fn poke tx wchan int = { change (ref shared); try send tx 5 }
fn count xs buffer int -> int = xs.len
fn grow xs buffer int, ys ref buffer int -> int = { push ys 4; xs.len * 10 + ys.len }
fn touch r ref Row -> int = { change r; 1 }
fn after v Row, one int -> int = v.n * one
fn beside v Row, one int, r ref Row -> int = { r.n = 7; v.n * one }
type Loan = rec memory cap Memory, name str
fn size l Loan -> int = memsize l.memory
fn sizes l Loan -> int = size l
fn each xs buffer Row, f (fn Row -> int) = { for x in xs { print " " (f x) } }
fn list n int -> buffer int = { var xs = buffer int; push xs n; push xs 2; xs }
fn nine w view int = { w[0] = 9 }
fn fill w view T, x T = { w[0] = x }
fn ranged xs buffer int -> int = { nine xs[0..1]; xs[0] }
fn whole xs buffer int -> int = { fill xs 9; xs[0] }
fn bound xs buffer int -> int = { let w = xs[0..1]; w[0] = 9; xs[0] }
fn chosen xs buffer int, ys buffer int, first bool -> int = { nine (if first then xs else ys)[0..1]; xs[0] }
fn viewed xs buffer int, w view int -> int = { w[0] = 9; xs[0] }
fn onward xs buffer int -> int = viewed xs xs[0..1]
fn told xs buffer int, f (fn int -> int) -> int = { let _ = f 0; xs[0] }
fn given xs buffer int, f (fn buffer int -> int) -> int = (f xs) * 10 + xs[0]
fn named f (fn int -> int) -> Row = { let _ = f 1; shared }
fn seen v Row, r ref Row -> int = { r.n = 5; v.n }
fn twice v Row, f (fn int -> int) -> int = f ((seen shared (ref shared)) * 10 + v.n)
global held_list opt buffer int
fn generic x T, f (fn T -> int) -> int = (f x) * 10
fn applied x T, f (fn T -> int), g (fn T -> int) -> int = (f x) * 10 + g x
fn passed x T, f (fn T -> T) = { let _ = f x }
fn behind f (fn int -> int) -> opt buffer int = { let _ = f 1; held_list }
fn replaced xs buffer int -> int = { held_list = Some (list 9); xs[0] }
fn tried -> opt int = {
  let n = replaced (try (behind { it }))
  Some n
}
fn both n int, r ref Row -> int, ref Row = {
  n, r
}
fn through v Row, pair opt T -> int = {
  let n, r = try pair
  r.n = n
  v.n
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
global direct_row Row = row 1
global kept_direct int = seen direct_row (ref direct_row)
fn main = {
  var v = row 1
  let a = referenced v (ref v)
  assert a == 12
  print "through a reference " (a / 10) " then " (a % 10) "\n"
  v = row 1
  v = row 1
  print "what a reference reaches " (copied (ref v) (ref v))
  var p = Pair { row 1, row 2 }
  print " " (reached (ref p) (ref p.first))
  p.first = row 1
  print " " (held (Holder { 1, ref p }) (ref p.first))
  p.first = row 1
  print " " (result (ref p) (ref p.first)) "\n"
  v = row 1
  let b = blocked v { _ => { change (ref v); v.n } }
  assert b == 12
  print "a block " (b / 10) " then " (b % 10) "\n"
  shared = row 1
  changed shared
  v = row 1
  v = same v
  v = same (same v)
  show "returned" v
  p = Pair { row 1, row 2 }
  p.second = same p.first
  show "a part" p.second
  let c = sum (if p.first.n == 1 then p.first else v) (if p.first.n == 2 then p.first else row 2)
  print "a choice " (c / 10) " " (c % 10) "\n"
  outer "forwarded" (row 1)
  shared = row 1
  let tx, rx = channel int
  let t = spawn coro poke tx
  assert waits shared rx == 5
  let _ = await t
  var w = row 1
  let _ = sum w w
  print "a var " w.n " " w.text ", left " w.n "\n"
  var xs = buffer int
  for i in 0..3 { push xs i }
  let g = grow xs (ref xs)
  assert g == 34 && count xs == 4
  print "sized " (g / 10) " of 3, left " xs.len "\n"
  let m = try memcreate 4096
  print "a handle moved in " (sizes Loan { m, "past fifteen bytes" }) "\n"
  var rows = buffer Row
  for i in 1..4 { push rows (row i) }
  print "in turn"
  each rows { it.n }
  print "\n"
  shared = row 1
  print "a later operand " (after shared (touch (ref shared)))
  p.first = row 1
  print " " (after p.first (touch (ref p.first)))
  v = row 1
  print " " (beside v (touch (ref v)) (ref v)) "\n"
  let ls = list 1
  let ms = list 2
  print "a view of a parameter " (ranged ls) " " (whole ls) " " (bound ls) " " (chosen ls ms true)
  print " left " ls[0] " " ms[0] "\n"
  print "a view beside a let " (viewed ls ls[0..1])
  let ns = list 1
  print " " (onward ns)
  let os = list 1
  let part = os[0..1]
  print " " (told os { _ => { part[0] = 9; 1 } }) "\n"
  let g1 = given ns { ys => nine ys[0..1]; ys[0] }
  let g2 = given ns { nine it[0..1]; it[0] }
  assert g1 == 91 && g2 == 91
  print "a block's parameter " (g1 / 10) " " (g2 / 10) " left " ns[0] "\n"
  shared = row 1
  print "an inlined result " (seen (named { it }) (ref shared))
  let u = row 1
  shared = row 1
  print " " (twice (row 3) { it - 10 })
  shared = row 1
  print " " (twice (row 3) { it })
  shared = row 2
  print " " (twice u { it }) "\n"
  v = row 1
  print "a generic function's block " (generic (ref v) { r => seen v r } / 10)
  print " " (applied (list 1) { nine it[0..1]; it[0] } { it[0] })
  passed ns[0..1] { it[0] = 9; it }
  print " " ns[0] "\n"
  held_list = Some (list 1)
  if let n = tried () then print "tried " n "\n"
  v = row 1
  let pair = Some (both 2 (ref v))
  print "a reference in a tuple " (through v pair)
  v = row 1
  let all = one (Some (both 2 (ref v)))
  print " " (among v all) "\n"
  assert direct_row.n == 5
  print "in an initializer " kept_direct "\n"
}
