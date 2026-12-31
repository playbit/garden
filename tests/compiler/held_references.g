-- run: pair 5 3, field 5 3, nested 5 4
-- run: record 6 3, named 6 3, option 6 3, enum 9 8
-- run: returned 7 4, element 7 3, both 7 8
-- run: read after 2 3, value kept 1 5
-- run: options 5 3, 6 3
-- run: across a wait 5 4
-- A reference keeps its place while a later operand is evaluated.
type Two = rec x int, n int
type Outer = rec a int, two Two, b int
type Held = rec r ref Two, n int
type Named = rec n int, r ref Two
type Maybe = rec r opt ref Two, n int
type Choice = rec x int, k opt int
type Mode = enum Pair a int, b int | Alone
global two Two
global outer Outer
fn returned p ref Outer -> ref Two, int = { ref p.two, 4 }
fn change p ref Two, n int -> int = {
  p.n = n
  3
}
fn waiting rx rchan int -> int = {
  var own = Two { }
  let r, n = { ref own, (try recv rx) }
  r.n = 5
  own.n * 10 + n
}
fn main = {
  let a, three = { ref two, 3 }
  a.n = 5
  print "pair " two.n " " three
  let b, also = { ref outer.two, 3 }
  b.n = 5
  print ", field " outer.two.n " " also
  let c, inner = { Held { ref two, 4 }, 3 }
  c.r.n = inner + 2
  print ", nested " two.n " " c.n "\n"
  let d = Held { ref two, 3 }
  d.r.n = 6
  print "record " two.n " " d.n
  let e = Named { r = ref outer.two, n = 3 }
  e.r.n = 6
  print ", named " outer.two.n " " e.n
  var own = Two { }
  let f = Maybe { ref own, 3 }
  if let r = f.r then r.n = 6
  print ", option " own.n " " f.n
  var mode = Pair { 1, 2 }
  let g, eight = { ref mode, 8 }
  g = Pair { 9, eight }
  match mode {
    Pair p q => print ", enum " p " " q "\n"
    Alone => print ", enum alone\n"
  }
  let h, four = returned (ref outer)
  h.n = 7
  print "returned " outer.two.n " " four
  var list = arr 3 Outer
  let i, last = { ref list[1].two, 3 }
  i.n = 7
  print ", element " list[1].two.n " " last
  let j, k, _ = { ref two, ref outer.two, 0 }
  j.n = 7
  k.n = 8
  print ", both " two.n " " outer.two.n "\n"
  two.n = 1
  let l, m = { ref two, change (ref two) 2 }
  print "read after " l.n " " m
  two.n = 1
  let v, w, _ = { two, ref two, change (ref two) 5 }
  print ", value kept " v.n " " w.n "\n"
  var choice = Choice { }
  let o, q = { ref choice.k, change (ref two) 5 }
  o = Some 5
  print "options " (try choice.k) " " q
  var whole = Some (Two { 1, 1 })
  let s, t = { ref whole, change (ref two) 5 }
  s = Some (Two { 1, 6 })
  let held = try whole
  print ", " held.n " " t "\n"
  let tx, rx = channel int
  let task = spawn coro waiting rx
  try send tx 4
  let n = try await task
  print "across a wait " (n / 10) " " (n % 10) "\n"
}
