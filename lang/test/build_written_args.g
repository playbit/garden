-- expect: ok
-- run: twice 7, left 7
-- run: a let 5 left 1, a new value 5, a copy 5
-- run: forwarded 5 left 1
-- run: a field 6 left 1, a new record 6
-- run: an element 6 left 1
-- run: a block 2 left 1, its new value 2
-- run: an option 3 left 1
-- run: a global 5 left 1
-- run: while waiting 4 left 1
-- run: a task 8, called 8 left 1
-- run: a handle 4096 9 left 0
-- run: a block's value lent 5 left 1, its text overwritten left past fifteen bytes
-- run: 1 2 3 beside 9, 1 2 3 beside 9
-- run: before a later operand 11, on a stack of the block's 41
-- run: chosen 41 11, a copy 52, in an initializer 11 and called 11
-- A function that writes a parameter through a view gets a value that only
-- it can see. Its caller makes the one copy, or passes a new value as it is.
-- A task's function copies its own (docs/lang.md 3, "Data stacks"). So is the
-- value of a call with a block, which its body can name in place. That copy is
-- made before the next operand runs, and for a task's function too.
type Row = rec n int, xs buffer int
type Part = rec xs arr 1 int, text str
type Held = rec memory cap Memory, xs buffer int
fn put xs view int, n int = { xs[0] = n }
fn list n int -> buffer int = {
  var xs = buffer int
  push xs n
  xs
}
fn both old buffer int, dst view int -> int = {
  put dst 99
  let saved = old[0]
  put old 42
  assert old[0] == 42
  saved
}
fn mark xs buffer int -> int = {
  put xs 5
  xs[0]
}
fn mark_view xs view int -> int = {
  put xs 5
  xs[0]
}
fn sized xs arr int -> int = {
  put xs 5
  xs[0]
}
fn relay xs buffer int -> int = mark xs
fn field r Row -> int = {
  put r.xs 6
  r.xs[0]
}
fn piece p Part -> int = {
  put p.xs 6
  p.xs[0]
}
fn apply x T, f (fn T -> int) -> int = f x
fn maybe xs opt buffer int -> int = if let v = xs then {
  put v 3
  v[0]
} else 0
fn wait xs buffer int, rx rchan int -> int = {
  let n = try recv rx
  put xs n
  xs[0]
}
fn later xs arr int, tx wchan int = {
  put xs 8
  try send tx xs[0]
}
fn four tx wchan int = { try send tx 4 }
fn size held Held -> int, int = {
  put held.xs 9
  memsize held.memory, held.xs[0]
}
fn kept r ref Row, f (fn int -> int) -> buffer int = {
  let _ = f 1
  r.xs
}
fn texts f (fn int -> int) -> buffer Part = {
  let _ = f 1
  pieces
}
fn erase all view Part -> str = {
  all[0].text = "overwritten"
  all[0].text
}
fn show seen slice int, dst view int = {
  put dst 9
  for x in seen { print x " " }
  print "beside " dst[0]
}
fn view_all f (fn int -> int) -> buffer int = {
  let _ = f 1
  shared
}
fn owned xs buffer int, f (fn int -> int) -> buffer int = {
  put xs 4
  let _ = f 1
  xs
}
fn choice n int, f (fn int -> int) -> buffer int = {
  if f n == 1 then return shared
  if n == 2 then list 4 else list 3
}
fn copied xs ref buffer int, f (fn int -> int) -> buffer int = {
  let _ = f 1
  copy xs
}
fn first xs slice int, n int -> int = xs[0] * 10 + xs.len
fn began xs slice int -> int = xs[0] * 10 + xs.len
global shared buffer int = list 1
global started int = began shared
global pieces buffer Part
fn main = {
  var seven = list 7
  let saved = both seven seven
  assert seven[0] == 99
  print "twice " saved ", left " (both (list 7) seven) "\n"
  let xs = list 1
  print "a let " (mark xs) " left " xs[0] ", a new value " (mark (list 1)) ", a copy " (sized (copy xs[0..1])) "\n"
  print "forwarded " (relay xs) " left " xs[0] "\n"
  let r = Row { 1, list 1 }
  print "a field " (field r) " left " r.xs[0] ", a new record " (field Row { 1, list 1 }) "\n"
  var part = Part { arr 1 int, "past fifteen bytes" }
  part.xs[0] = 1
  var parts = buffer Part
  push parts part
  print "an element " (piece parts[0]) " left " parts[0].xs[0] "\n"
  print "a block " (apply xs {
    put it 2
    it[0]
  }) " left " xs[0] ", its new value " (apply (list 1) {
    put it 2
    it[0]
  }) "\n"
  print "an option " (maybe (Some xs)) " left " xs[0] "\n"
  print "a global " (mark shared) " left " shared[0] "\n"
  let tx, rx = channel int
  let four = spawn coro four tx
  print "while waiting " (wait xs rx) " left " xs[0] "\n"
  let _ = await four
  let some = copy xs[0..1]
  let sent, got = channel int 2
  let task = spawn coro later some sent
  let _ = await task
  print "a task " (try recv got)
  let again, last = channel int 2
  later some again
  print ", called " (try recv last) " left " some[0] "\n"
  let bytes, n = size Held { try memcreate 4096, list 0 }
  print "a handle " bytes " " n " left 0\n"
  var row = Row { 1, list 1 }
  pieces = parts
  print "a block's value lent " (mark_view (kept (ref row) { it })) " left " row.xs[0]
  print ", its text " (erase (texts { it })) " left " pieces[0].text "\n"
  push row.xs 2
  push row.xs 3
  var other = list 1
  show (kept (ref row) { it }) other
  print ", "
  show (kept (ref row) { it }) row.xs
  print "\n"
  print "before a later operand " (first (view_all {
    it
  }) (view_all {
    push shared 3
    3
  }).len) ", on a stack of the block's " (first (owned xs {
    it
  }) (mark other)) "\n"
  shared = list 1
  print "chosen " (first (choice 2 { it }) 0) " " (first (choice 1 { it }) 0)
  print ", a copy " (mark (copied (ref row.xs) { it })) (row.xs.len - 1)
  print ", in an initializer " started " and called " (began (view_all { it })) "\n"
}
