-- A record's new value can read the variable-size field of the record that it
-- replaces, so the field is copied before the old one is emptied (docs/lang.md
-- 2, "The order of evaluation"). The checked exporter empties an enum first.
type Row = rec n int, xs buffer int
type Text = rec n int, s arr byte
type Pair = rec a int, b int
type Held = rec p Pair, xs buffer int
type Kind = enum Many xs buffer int | One n int
type Owner = rec m cap Memory, xs buffer int
global kept Row = Row { 1, buffer int }
global own Owner = Owner { try memcreate 4096, buffer int }
fn same r ref Row -> buffer int = r.xs
fn part r ref Row, f (fn int -> int) -> buffer int = {
  let _ = f 1
  r.xs
}
fn text t ref Text -> str = t.s
fn many k ref Kind -> buffer int = {
  let none = buffer int
  match k {
    Many xs => xs
    One _ => none
  }
}
fn fill r ref Row = {
  r = Row { 1, buffer int }
  for i in 1..5 { push r.xs i }
}
fn renew r ref Row = { r = Row { 2, same r } }
fn show r ref Row = {
  print " " r.n ":"
  for x in r.xs { print x }
}
fn made n int -> buffer int = {
  var xs = buffer int
  for i in 0..n { push xs i }
  xs
}
fn main = {
  var r = Row { 0, buffer int }
  fill (ref r)
  print "from a call"
  r = Row { 3, same (ref r) }
  show (ref r)
  print ", a call with a block"
  r = Row { 4, part (ref r) { it } }
  show (ref r)
  print ", itself"
  r = Row { r.xs.len + 1, { r.xs } }
  show (ref r)
  print ", through a reference"
  renew (ref r)
  show (ref r)
  print ", a global"
  fill (ref kept)
  kept = Row { 6, same (ref kept) }
  show (ref kept)
  for i in 0..100 {
    r = Row { i, same (ref r) }
    push r.xs i
  }
  print "\ngrown to " r.xs.len " ending " r.xs[103]
  r = Row { 7, buffer int }
  print ", emptied to " r.xs.len "\n"
  var t = Text { 1, copy "a text past fifteen bytes" }
  t = Text { 2, copy (text (ref t)) }
  print t.n " " t.s
  t = Text { 3, copy (text (ref t))[2..6] }
  print ", part " t.s
  t = Text { 4, copy t.s[1..3] }
  print ", its part " t.s "\n"
  var k = Many { made 3 }
  k = Many { many (ref k) }
  match k {
    Many xs => print "an enum's " xs.len " ending " xs[2] "\n"
    One n => print "one " n "\n"
  }
  -- An earlier field keeps the value that it had when it ran.
  var h = Held { Pair { 1, 2 }, made 1 }
  h = Held { h.p, { h.p.b = 7; push h.xs 6; h.xs } }
  print "a pair " h.p.a " " h.p.b " beside " h.xs.len "\n"
  -- A handle is taken before the later field gives its binding another.
  var m = try memcreate 4096
  let q = Owner { m, { m = try memcreate 8192; made 4 } }
  print "handles " (memsize q.m) " " (memsize m) " " q.xs.len
  own = Owner { m, { m = try memcreate 12288; made 2 } }
  print ", a global's " (memsize own.m) " " (memsize m) " " own.xs.len "\n"
}
