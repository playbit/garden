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
-- A variable-size argument is read where its caller has it, unless the
-- call can change it there first (docs/lang.md 3, "Data stacks"): through
-- a reference to it, in a block, or as a global. Its caller copies those,
-- so that each callee here still prints the value it was passed. A result
-- that is the argument itself comes back into the var it came from. A copy
-- is made once every operand has run, so it has what a later one wrote.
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
}
