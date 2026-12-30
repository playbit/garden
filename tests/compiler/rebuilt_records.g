-- run: local 1 2, from its parts 1 2, left out -1 3
-- run: global 3 2, from its parts 3 9
-- run: through a reference 1 2, from its parts 1 7
-- run: a field 1 5 beside 3, from its parts 1 6 beside 3
-- run: one kept 1 8, exchanged 2 2, named 1 1, parts 2 2, one read 2 12
-- run: left out before it is read -1 -1, a slice of it 8
-- run: n b a c 3 4 5
-- run: awaited 20 10, returned 1 from the middle
-- run: sent 8 5 closed, last 8 5 closed, global 8 5 closed, reference 8 5 closed, field 8 5 closed, beside a tail 8 5 closed
-- A record is rebuilt from what it holds. Its fields that hold slices are
-- built where they lie, one after another in the order written, after the
-- other operands (docs/lang.md 2, "The order of evaluation"). A handle that
-- goes in before such a field stays open.
type Note = rec name str, marks slice int
type Box = rec head Note, n int
type Outer = rec box Box, k int
type Two = rec a Note, b Note
type Mixed = rec a Note, b Note, c Note, n int
type Port = rec out wchan int, inner Note
type Last = rec inner Note, out wchan int
type Holder = rec port Port, k int
type Tail = rec out wchan int, body arr byte

global saved Box
global kept Port

fn note n int -> Note = {
  var xs = arr 8 int
  for i in 0..8 { xs[i] = n + i }
  Note { "a name too long for a slice header", xs }
}

fn first x Note -> int = {
  if x.marks.len == 0 then return -1
  assert x.name.len == 34 && x.name[33] == 114 && x.marks[7] == x.marks[0] + 7
  x.marks[0]
}

fn change x Note, n int -> Note = note (x.marks[0] + n)

fn said s str, n int -> int = {
  print s " "
  n
}

fn later n int -> Note = {
  yield ()
  note n
}

fn locals = {
  var x = Box { head = note 1, n = 1 }
  x = Box { head = x.head, n = x.n + 1 }
  print "local " (first x.head) " " x.n
  x = Box { head = Note { x.head.name, x.head.marks }, n = 2 }
  print ", from its parts " (first x.head) " " x.n
  x = Box { n = 3 }
  print ", left out " (first x.head) " " x.n "\n"
  saved = Box { head = note 3, n = 1 }
  saved = Box { head = saved.head, n = saved.n + 1 }
  print "global " (first saved.head) " " saved.n
  saved = Box { head = Note { saved.head.name, saved.head.marks }, n = 9 }
  print ", from its parts " (first saved.head) " " saved.n "\n"
}

fn through r ref Box = {
  r = Box { head = r.head, n = r.n + 1 }
  print "through a reference " (first r.head) " " r.n
  r = Box { head = Note { r.head.name, r.head.marks }, n = 7 }
  print ", from its parts " (first r.head) " " r.n "\n"
}

fn field = {
  var o = Outer { box = Box { head = note 1, n = 2 }, k = 3 }
  o.box = Box { head = o.box.head, n = 5 }
  print "a field " (first o.box.head) " " o.box.n " beside " o.k
  o.box = Box { head = Note { o.box.head.name, o.box.head.marks }, n = 6 }
  print ", from its parts " (first o.box.head) " " o.box.n " beside " o.k "\n"
}

fn pair -> Two = Two { a = note 1, b = note 2 }

fn pairs = {
  var t = pair ()
  t = Two { a = t.a, b = note 8 }
  print "one kept " (first t.a) " " (first t.b)
  t = pair ()
  t = Two { a = t.b, b = t.a }
  print ", exchanged " (first t.a) " " (first t.b)
  t = pair ()
  t = Two { b = t.a, a = t.b }
  print ", named " (first t.a) " " (first t.b)
  t = pair ()
  t = Two { a = Note { t.b.name, t.b.marks }, b = Note { t.a.name, t.a.marks } }
  print ", parts " (first t.a) " " (first t.b)
  t = pair ()
  t = Two { a = t.b, b = change t.a 10 }
  print ", one read " (first t.a) " " (first t.b) "\n"
  t = pair ()
  let old = t.a.marks
  t = Two { b = t.a }
  print "left out before it is read " (first t.a) " " (first t.b) ", a slice of it " old.len "\n"
}

fn order = {
  let m = Mixed { b = note (said "b" 4), a = Note { (note 0).name, (note (said "a" 3)).marks }, c = note (said "c" 5), n = said "n" 2 }
  print (first m.a) " " (first m.b) " " (first m.c) "\n"
}

fn leave n int -> int = {
  var x = Box { head = note 1, n = 1 }
  x = Box { head = { if n > 0 then return first x.head; note 9 }, n = 2 }
  0
}

fn tasks = {
  let one = spawn coro later 10
  let two = spawn coro later 20
  var t = pair ()
  t = Two { b = (try await one), a = (try await two) }
  print "awaited " (first t.a) " " (first t.b) ", returned " (leave 1) " from the middle\n"
}

fn sent s str, out wchan int, input rchan int, old rchan int, x Note = {
  try send out 8
  print s " " (try recv input) " " x.marks[0] (if let _ = recv old then " open" else " closed")
}

fn put r ref Port, out wchan int, x Note = { r = Port { out = out, inner = Note { "second", x.marks } } }

fn owners = {
  let more = note 5
  let a, ra = channel int 1
  let b, rb = channel int 1
  var x = Port { out = a, inner = note 1 }
  x = Port { out = b, inner = Note { "second", more.marks } }
  sent "sent" (clone x.out) rb ra x.inner
  let c, rc = channel int 1
  let d, rd = channel int 1
  var y = Last { inner = note 1, out = c }
  y = Last { inner = Note { "second", more.marks }, out = d }
  sent ", last" (clone y.out) rd rc y.inner
  let e, re = channel int 1
  let f, rf = channel int 1
  kept = Port { out = e, inner = note 1 }
  kept = Port { out = f, inner = Note { "second", more.marks } }
  sent ", global" (clone kept.out) rf re kept.inner
  let g, rg = channel int 1
  let j, rj = channel int 1
  var w = Port { out = g, inner = note 1 }
  put (ref w) j more
  sent ", reference" (clone w.out) rj rg w.inner
  let h, rh = channel int 1
  let i, ri = channel int 1
  var z = Holder { port = Port { out = h, inner = note 1 }, k = 3 }
  z.port = Port { out = i, inner = Note { "second", more.marks } }
  sent ", field" (clone z.port.out) ri rh z.port.inner
  let k, rk = channel int 1
  let l, rl = channel int 1
  var v = Tail { out = k, body = copy "first" }
  v = Tail { out = l, body = copy "second" }
  sent ", beside a tail" (clone v.out) rl rk more
  assert z.k == 3 && v.body.len == 6
  print "\n"
}

fn main = {
  locals ()
  var x = Box { head = note 1, n = 1 }
  through (ref x)
  field ()
  pairs ()
  order ()
  tasks ()
  owners ()
}
