-- Leave a function from a later argument of a direct call, and see the
-- owners that the call was to take closed, each once.
type Tap = rec n int, tx wchan int
fn take tap Tap, n int -> int = tap.n + n
fn hold tx wchan int, n int -> int = {
  if n < 0 then drop tx
  n
}
fn see tx ref wchan int = { print "" }
fn closed rx rchan int -> bool = select {
  recv rx m => if let _ = m then false else true
  default => false
}

fn give a wchan int, n int -> int = {
  let tap = Tap { 1, a }
  take tap (if n == 1 then return 0 else n)
}
-- The argument can give the name a new owner first.
fn renew a wchan int, b wchan int, n int -> int = {
  var tap = Tap { 1, a }
  take tap (if true then { tap = Tap { 2, b }; if n == 1 then return 0; n } else 0)
}
fn renew_raw a wchan int, b wchan int, n int -> int = {
  var tx = a
  hold tx (if true then { tx = b; if n == 1 then return 0; n + 1 } else 0)
}
fn renew_lent a wchan int, b wchan int, n int -> int = {
  var tx = a
  see (ref tx)
  hold tx (if true then { tx = b; if n == 1 then return 0; n + 1 } else 0)
}
fn renew_some a wchan int, b wchan int, n int -> int = {
  var tap = Some (Tap { 1, a })
  take (try tap) (if true then { tap = Some (Tap { 2, b }); if n == 1 then return 0; n } else 0)
}

fn main = for i in 0..150 {
  let n = i % 2 + 1
  let left = if n == 1 then 0 else 3
  let a, was_a = channel int
  assert give a n == left && closed was_a
  for how in 0..4 {
    let b, was_b = channel int
    let c, was_c = channel int
    let got = if how == 0 then renew b c n else if how == 1 then renew_raw b c n else if how == 2 then renew_lent b c n else renew_some b c n
    assert got == left && closed was_b && closed was_c
  }
}
