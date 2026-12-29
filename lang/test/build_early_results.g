-- expect: ok
-- run: returned 1 9 8, last 3 9 8, from a loop 2 9 8
-- run: a call's 1 9 8, a copy's 1 9 8, a field's 1 9 8, empty 7 9 8
-- run: nested 1 9 8, returned from another's 1 9 8, in a branch 1 9 8, in an arm 1 9 8
-- run: grown 1 5 of 201 9, records de 2 9, each time 0 9 1 9 2 9
-- run: across a wait 1 9 8, after another 3 9 8, encoded 1 2 then 3 4
-- run: an option's 1 9 8, a field in a branch 1 9 8, received 5 6
-- run: a field 1 9 8, nested branches 1 9 8 2 9 8 3 9 8, awaited 5 9 8 6 9 8
-- run: of a slice 1 1, of records 6 6 4 4
-- A let or var keeps the buffer that a call with a block returns early, on a
-- stack of its own as it does the value of the last expression. Bindings after
-- it take over the stacks that the call's parameters and locals had
-- (docs/lang.md 3, "Data stacks"). A field, an option's buffer and a received
-- one take that stack too. The last line reads what such a call returns
-- without a binding.
type Row = rec n int, xs buffer int
type Part = rec n int, s slice int
type Pair = rec a int, b int
type Name = rec n int, s slice byte
fn list n int -> buffer int = {
  var xs = buffer int
  push xs n
  xs
}
fn many n int -> buffer int = {
  var xs = buffer int
  for i in 0..200 { push xs (n + i) }
  xs
}
fn names n int -> buffer Name = {
  var xs = buffer Name
  push xs Name { n, "abc" }
  push xs Name { n + 1, "de" }
  xs
}
fn pick x buffer T, y buffer T, f (fn int -> int) -> buffer T = {
  if f 1 == 1 then return x
  y
}
fn search f (fn int -> int) -> buffer int = {
  for i in 0..4 {
    let t = list i
    if f i == 2 then return t
  }
  list 6
}
fn made n int, f (fn int -> int) -> buffer int = {
  if f n == 1 then return list n
  list 6
}
fn copied r ref buffer int, f (fn int -> int) -> buffer int = {
  if f 1 == 1 then return copy r
  list 6
}
fn field r ref Row, f (fn int -> int) -> buffer int = {
  if f 1 == 1 then return r.xs
  list 6
}
fn packed n int, f (fn int -> int) -> arr byte = {
  if f n == 1 then return encode Pair { n, 2 }
  encode Pair { 7, 8 }
}
fn empty f (fn int -> int) -> buffer int = {
  if f 1 == 1 then return buffer int
  list 6
}
fn taken o opt buffer int, f (fn int -> int) -> buffer int = {
  if f 1 == 1 then return try o
  list 6
}
fn received c rchan arr byte, f (fn int -> int) -> arr byte = {
  if f 1 == 1 then return try recv c
  encode Pair { 7, 8 }
}
fn lent r ref buffer int, f (fn int -> int) -> slice int = {
  let _ = f 1
  r
}
fn parts n int -> buffer Part = {
  var xs = buffer Part
  push xs Part { n, (list n)[0..1] }
  xs
}
fn either x buffer Part, f (fn int -> int) -> buffer Part = if f 1 == 1 then return x else parts 4
fn inner x buffer int, y buffer int, f (fn int -> int) -> buffer int = {
  let k = f 0
  pick x y { it + k }
}
fn outer x buffer int, y buffer int, f (fn int -> int) -> buffer int = {
  if f 1 == 1 then return pick x y { it }
  list 6
}
fn got c rchan int -> int = if let n = recv c then n else 0
fn waited c rchan int, d rchan int, x buffer int, y buffer int, f (fn int -> int) -> buffer int = {
  let n = got c
  if f n == 1 then return x
  let m = got d
  if f m == 2 then return y
  list 6
}
fn see v slice int, w slice int, u slice int = print " " v[0] " " w[0] " " u[0]
fn task c rchan int, d rchan int, e rchan int = {
  let v = waited c d (list 1) (list 3) { it }
  let w = list 9
  let n = got e
  let u = list n
  see v w u
}
fn waits first int = {
  let tx, rx = channel int 1
  let ty, ry = channel int 1
  let tz, rz = channel int 1
  let t = spawn coro task rx ry rz
  let other = list 40
  let _ = send tx first
  let _ = send ty 2
  let _ = send tz (other[0] - 32)
  let _ = await t
}
fn returned = {
  let v = pick (list 1) (list 3) { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn last = {
  let v = pick (list 1) (list 3) { it + 1 }
  let w = list 9
  let u = list 8
  see v w u
}
fn looped = {
  let v = search { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn called = {
  let v = made 1 { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn copies = {
  var g = list 1
  let v = copied (ref g) { it }
  let w = list 9
  let u = list 8
  g[0] = 4
  see v w u
}
fn fields = {
  var r = Row { 1, list 1 }
  let v = field (ref r) { it }
  let w = list 9
  let u = list 8
  r.xs[0] = 4
  see v w u
}
fn none = {
  var v = empty { it }
  let w = list 9
  let u = list 8
  push v 7
  see v w u
}
fn pair xs slice byte = if let p = decode Pair xs then print p.a " " p.b
fn encoded = {
  let v = packed 1 { it }
  let w = encode Pair { 3, 4 }
  print " "
  pair v
  print " then "
  pair w
}
fn nested = {
  let v = inner (list 1) (list 3) { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn through = {
  let v = outer (list 1) (list 3) { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn branch c int = {
  let v = if c == 1 then pick (list 1) (list 3) { it } else list 5
  let w = list 9
  let u = list 8
  see v w u
}
fn arm c int = {
  let v = match c {
    1 => pick (list 1) (list 3) { it }
    _ => list 5
  }
  let w = list 9
  let u = list 8
  see v w u
}
fn option = {
  let v = taken (Some (list 1)) { it }
  let w = list 9
  let u = list 8
  see v w u
}
fn chosen c int = {
  var r = Row { 1, list 1 }
  let v = if c == 1 then r.xs else list 5
  let w = list 9
  let u = list 8
  r.xs[0] = 4
  see v w u
}
fn direct = {
  var r = Row { 1, list 1 }
  let v = r.xs
  let w = list 9
  let u = list 8
  r.xs[0] = 4
  see v w u
}
fn branches n int = {
  var r = Row { 1, list 1 }
  let v = if n < 3 then {
    if n == 1 then r.xs else list 2
  } else match n {
    3 => if r.n == 1 then list 3 else r.xs
    _ => r.xs
  }
  let w = list 9
  let u = list 8
  r.xs[0] = 4
  see v w u
}
fn later n int -> buffer int = {
  let tx, rx = channel int 1
  let _ = send tx n
  list (try recv rx)
}
fn chosen_wait n int, f (fn int -> int) -> buffer int = {
  let a = spawn coro later n
  if f 1 == 1 then return try await a
  let b = spawn coro later (n + 1)
  let _ = await a
  try await b
}
fn wait_early n int = {
  let v = chosen_wait 5 { it + n }
  let w = list 9
  let u = list 8
  see v w u
}
fn message = {
  let tx, rx = channel arr byte 2
  let _ = send tx (encode Pair { 5, 6 })
  let v = received rx { it }
  let _ = encode Pair { 3, 4 }
  print " "
  pair v
}
fn projected = {
  var r = list 1
  print " " (lent (ref r) { it }).len " " (lent (ref r) { it })[0]
}
fn sliced = {
  for x in (either (parts 6) { it })[0..1] { print " " x.n " " x.s[0] }
  for x in (either (parts 6) { it + 1 })[0..1] { print " " x.n " " x.s[0] }
}
fn grown = {
  var v = pick (many 1) (many 3) { it }
  let w = many 9
  push v 5
  print " " v[0] " " v[200] " of " v.len " " w[0]
}
fn records = {
  let v = pick (names 1) (names 3) { it }
  let w = names 9
  print " " v[1].s " " v[1].n " " w[0].n
}
fn each = {
  for i in 0..3 {
    let v = pick (list i) (list 7) { it }
    let w = list 9
    print " " v[0] " " w[0]
  }
}
fn main = {
  print "returned"
  returned ()
  print ", last"
  last ()
  print ", from a loop"
  looped ()
  print "\na call's"
  called ()
  print ", a copy's"
  copies ()
  print ", a field's"
  fields ()
  print ", empty"
  none ()
  print "\nnested"
  nested ()
  print ", returned from another's"
  through ()
  print ", in a branch"
  branch 1
  print ", in an arm"
  arm 1
  print "\ngrown"
  grown ()
  print ", records"
  records ()
  print ", each time"
  each ()
  print "\nacross a wait"
  waits 1
  print ", after another"
  waits 5
  print ", encoded"
  encoded ()
  print "\nan option's"
  option ()
  print ", a field in a branch"
  chosen 1
  print ", received"
  message ()
  print "\na field"
  direct ()
  print ", nested branches"
  branches 1
  branches 2
  branches 3
  print ", awaited"
  wait_early 0
  wait_early 1
  print "\nof a slice"
  projected ()
  print ", of records"
  sliced ()
  print "\n"
}
