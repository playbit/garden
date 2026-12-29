-- run: inline: 4 12 6
-- run: 1 written 5002 5033 5002, by view 6002 6033 6002 left 102
-- run: 1 beside a ref 81028002, a view 1029002, itself 11021302
-- run: 1 a record 710204 710225, beside a ref 1602150225, itself 1402150250
-- run: 1 texts 706, by view 1006 all changed one to this
-- run: 1 in a chain 5033, before a push 102210133
-- run: 1 chosen 410221210221, returned 100 left 210221
-- run: 2 written 5002 5033 5002, by view 6002 6033 6002 left 102
-- run: 2 beside a ref 81028002, a view 1029002, itself 11021302
-- run: 2 a record 710225 710225, beside a ref 1602150225, itself 1402150250
-- run: 2 texts 706, by view 1006 all changed one to this
-- run: 2 in a chain 5033, before a push 102220233
-- run: 2 chosen 41020233, returned 4102220233 left 220222
-- run: 4 written 5004 5044 5002, by view 6004 6044 6002 left 102
-- run: 4 beside a ref 81048002, a view 4049002, itself 11041304
-- run: 4 a record 710524 710225, beside a ref 1602150225, itself 1402150250
-- run: 4 texts 701, by view 1001 all changed one to this
-- run: 4 in a chain 5044, before a push 404240444
-- run: 4 chosen 4104240224, returned 4133240224 left 240224
type Box = rec items buffer 4 int
fn copyout box Box -> buffer 4 int = box.items

fn first n int, visit (fn int) = {
  for j in 0..n {
    if j == 3 then return
    visit j
  }
}

type Pair = rec n int, ok bool
fn find tx wchan int, n int, test (fn int -> bool) -> Pair = {
  let copytx = clone tx
  drop copytx
  for i in 0..n {
    if test i then {
      if i == 0 then return Pair { 0, true }
      return Pair { i, true }
    }
  }
  Pair { n, false }
}

fn seek n int, test (fn int -> bool) -> int = {
  var i = 0
  loop {
    if i >= n then return -1
    if test i then return i
    i = i + 1
  }
}

fn finalvalue visit (fn -> int) -> int = {
  loop {
    let n = visit ()
    if n > 0 then return n
  }
  0
}

fn echo n int, callback (fn) -> int = { callback (); n }
fn enter body (fn) = { body () }
fn escape tx wchan int -> int = {
  enter {
    let h = clone tx
    first 3 { if it == 1 then return it from escape }
    drop h
  }
  -1
}

fn apply visit (fn -> int) -> int = visit ()

-- The value of an inlined call that returns early, as an argument. The caller
-- copies it as the call ends, whichever path that took: a place of the
-- caller's, a parameter, a new value, a local or a choice.
type Row = rec n int, xs buffer int
type Part = rec xs arr 2 int, name str
fn list n int, last int -> buffer int = {
  var xs = buffer int
  push xs n
  push xs last
  xs
}
fn part n int, name str -> Part = {
  var xs = arr 2 int
  xs[0] = n
  xs[1] = n + 1
  Part { xs, name }
}
fn words a str, b str -> buffer str = {
  var w = buffer str
  push w a
  push w b
  w
}
fn pick r ref Row, n int, test (fn int -> bool) -> buffer int = {
  if test n then return r.xs
  if n > 3 then return list n n
  r.xs
}
fn made n int, test (fn int -> bool) -> buffer int = {
  var own = list n 33
  if test n then return own
  if n > 3 then return if n == 4 then list 4 44 else own
  if n == 3 then list 7 77 else own
}
fn given xs buffer int, test (fn int -> bool) -> buffer int = {
  if test 1 then return xs
  put xs 21
  if test 2 then return xs
  list xs[0] xs[1]
}
fn pick_part r ref Part, n int, test (fn int -> bool) -> Part = {
  if test n then return copy r
  if n > 3 then return part n "a made name past fifteen"
  part n "last"
}
fn given_part r Part, test (fn int -> bool) -> Part = {
  if test 1 then return r
  put r.xs 22
  r
}
fn texts w ref buffer str, n int, test (fn int -> bool) -> buffer str = {
  if test n then return copy w
  if n > 3 then return words "made here past fifteen" "b"
  copy w
}
fn chain n int, test (fn int -> bool) -> buffer int = {
  let k = n
  made k { test it }
}
fn put xs view int, n int = { xs[0] = n }
fn total xs slice int -> int = {
  var n = 0
  for x in xs { n = n * 100 + x }
  n
}
fn alter xs buffer int -> int = {
  put xs 50
  total xs
}
fn alter_view xs view int -> int = {
  put xs 60
  total xs
}
fn beside_ref xs buffer int, other ref buffer int -> int = {
  other[0] = 80
  put xs 81
  total xs * 10000 + total other
}
fn beside_view xs slice int, other view int -> int = {
  other[0] = 90
  total xs * 10000 + total other
}
fn both xs buffer int, ys view int -> int = {
  put xs 11
  put ys 13
  total xs * 10000 + total ys
}
fn alter_part r Part -> int = {
  put r.xs 71
  total r.xs[0..2] * 100 + r.name.len
}
fn part_ref r Part, other ref Part -> int = {
  put other.xs 15
  other.name = "changed to a longer text"
  put r.xs 16
  (total r.xs[0..2] * 10000 + total other.xs[0..2]) * 100 + r.name.len
}
fn both_parts a Part, b Part -> int = {
  put a.xs 14
  put b.xs 15
  (total a.xs[0..2] * 10000 + total b.xs[0..2]) * 100 + a.name.len + b.name.len
}
fn set w view str, s str = { w[0] = s }
fn alter_texts w buffer str -> int = {
  set w "changed"
  w[0].len * 100 + w[1].len
}
fn view_texts w view str, all ref buffer str -> int = {
  all[1] = "all changed one to this"
  w[0] = "changed it"
  w[0].len * 100 + w[1].len
}
fn three a slice int, n int, b slice int -> int = (total a * 100 + n) * 10000 + total b
fn add r ref Row, n int -> int = {
  put r.xs n
  push r.xs n
  n
}
-- A call that copies to the stack of a choice or of a returned value has
-- arguments with copies of their own.
fn grown xs buffer int, ys buffer int -> buffer int = {
  put xs 41
  var all = buffer int
  for x in xs { push all x }
  for y in ys { push all y }
  all
}
fn relay r ref Row, n int, test (fn int -> bool) -> buffer int = {
  if test n then return grown (pick r n { it == 2 }) (made n { it == 2 })
  if n == 4 then grown (made n { it == 4 }) (pick r n { it == 4 }) else list n 0
}
fn arguments n int = {
  var r = Row { 1, list 1 2 }
  let xs = list 1 2
  print n " written " (alter (pick (ref r) n { it == 2 })) " " (alter (made n { it == 2 })) " " (alter (given xs { it == n }))
  print ", by view " (alter_view (pick (ref r) n { it == 2 })) " " (alter_view (made n { it == 2 })) " " (alter_view (given xs { it == n })) " left " (total r.xs) "\n"
  print n " beside a ref " (beside_ref (pick (ref r) n { it == 2 }) (ref r.xs))
  r = Row { 1, list 1 2 }
  print ", a view " (beside_view (pick (ref r) n { it == 2 }) r.xs)
  r = Row { 1, list 1 2 }
  print ", itself " (both (pick (ref r) n { it == 2 }) (pick (ref r) n { it == 2 })) "\n"
  var p = part 1 "a name past fifteen bytes"
  print n " a record " (alter_part (pick_part (ref p) n { it == 2 })) " " (alter_part (given_part p { it == n }))
  print ", beside a ref " (part_ref (given_part p { it == n }) (ref p))
  p = part 1 "a name past fifteen bytes"
  print ", itself " (both_parts (given_part p { it == n }) (given_part p { it == n })) "\n"
  var w = words "first past fifteen bytes" "second"
  print n " texts " (alter_texts (texts (ref w) n { it == 2 })) ", by view " (view_texts (texts (ref w) n { it == 2 }) (ref w)) " " w[1] "\n"
  print n " in a chain " (alter (chain n { it == 2 }))
  print ", before a push " (three (pick (ref r) n { it == 2 }) (add (ref r) (n + 20)) (made n { it == 2 })) "\n"
  let c = if n == 2 then grown (given xs { it == n }) (made n { it == 1 }) else grown (pick (ref r) n { it == 1 }) r.xs
  print n " chosen " (total c) ", returned " (total (relay (ref r) n { it == 2 })) " left " (total r.xs) "\n"
}

fn main = {
  assert (finalvalue { 5 }) == 5
  assert (seek 4 { it == 1 }) == 1
  assert (seek 4 { it == 6 }) == -1
  let tx0, rx0 = channel int
  let a = find (clone tx0) 3 { it == 0 }
  let b = find (clone tx0) 3 { it == 2 }
  let c = find (clone tx0) 3 { it == 4 }
  drop tx0
  if recv rx0 then panic "unexpected"
  assert a.ok && a.n == 0 && b.ok && b.n == 2 && !c.ok && c.n == 3
  var ignored = 0
  enter { echo 19 { ignored = ignored + 1 } }
  assert ignored == 1
  let tx, rx = channel int
  assert (escape (clone tx)) == 1
  enter {
    let h = clone tx
    first 3 { if it == 1 then return }
    if true then return
    drop h
  }
  drop tx
  if recv rx then panic "unexpected message"
  var count = 0
  first 6 {
    if it == 1 then return
    count = count + it + 1
  }
  var box = Box { }
  for i in 1..4 { push box.items i }
  var sum = 0
  for v in copyout box { sum = sum + v }
  var changed = 0
  for v in box.items {
    changed = changed + v
    if v == 1 then box.items[1] = 11 else trim box.items
  }
  assert apply { nop (); nop () } == 0
  print "inline: " count " " changed " " sum "\n"
  arguments 1
  arguments 2
  arguments 4
}
