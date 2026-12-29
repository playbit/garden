-- run: built with the old one closed, from a function closed, in a block closed, kept 3
-- run: left a construction closed, a spawn closed, a turn closed, a try closed
-- run: replaced from a late field closed, in a loop closed closed, kept 3 open
type Own = rec n int, name str, tx wchan int
type Tap = rec n int, tx wchan int
type Pair = rec tap Tap, n int
type Name = rec text str, n int
type Held = rec tx wchan int, name Name, n int

-- An owner's channel closes with it. A clone of the reader sees that.
fn state rx rchan int -> str = select {
  recv rx m => if let _ = m then "used" else "closed"
  default => "open"
}
fn own tx wchan int, n int -> opt Own = Some Own { n, "a text past fifteen bytes", tx }
fn next old rchan int, tx wchan int, n int -> opt Own = {
  print (state old)
  own tx n
}
fn set r ref opt Own, old rchan int, tx wchan int = { r = next old tx 2 }

-- An option that is built in its place drops its old owner first, as a
-- record on a data stack does (docs/lang.md 2, "The order of evaluation").
fn replace = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, _ = channel int 1
  var x = own a 0
  print "built with the old one "
  x = next was_a b 1
  print ", from a function "
  set (ref x) was_b c
  print ", in a block "
  let n = {
    x = next was_c d 3
    1
  }
  print ", kept " (if let v = x then v.n + n - 1 else 0) "\n"
}

-- An owner given by name stays with its binding until the form that takes
-- it is complete, so a later operand that leaves closes it.
fn build tx wchan int, leave bool -> int = {
  let tap = Tap { 1, tx }
  let pair = Pair { tap, (if leave then return 0 else 2) }
  pair.n
}
fn hold tap Tap, n int = {
  yield ()
  print tap.n n
}
fn start tx wchan int, leave bool -> int = {
  let tap = Tap { 1, tx }
  let task = spawn coro hold tap (if leave then return 0 else 2)
  let _ = await task
  1
}
fn turn txs rchan wchan int, leave bool = {
  for tx in txs {
    let tap = Tap { 1, tx }
    let pair = Pair { tap, (if leave then continue else 2) }
    assert pair.n == 2
  }
}
fn unwrap tx wchan int, leave bool -> int = {
  let tap = Some (Tap { 1, tx })
  let pair = Pair { try tap, (if leave then return 0 else 2) }
  pair.n
}
fn leave = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  assert build a true == 0
  print "left a construction " (state was_a)
  assert start b true == 0
  print ", a spawn " (state was_b)
  let txs, given = channel wchan int 1
  try send txs c
  drop txs
  turn given true
  print ", a turn " (state was_c)
  assert unwrap d true == 0
  print ", a try " (state was_d) "\n"
}

-- A record with a field on the data stack is built aside when it replaces
-- another. The owner it replaces closes, and the new one stays.
fn name n int -> Name = Name { (if n == 0 then "none" else "a text past fifteen bytes"), n }
fn swap = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  var held = Held { a, (name 0), 0 }
  held = Held { b, (name 1), held.n + 1 }
  print "replaced from a late field " (state was_a)
  let txs, given = channel wchan int 2
  try send txs c
  try send txs d
  drop txs
  for tx in given { held = Held { tx, (name 2), held.n + 1 } }
  print ", in a loop " (state was_b) " " (state was_c) ", kept " held.n " " (state was_d) "\n"
}

fn main = {
  replace ()
  leave ()
  swap ()
}
