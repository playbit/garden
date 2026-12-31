-- Leave a loop turn and a function from the value of an assignment to an
-- option that owns a channel, and see each channel closed once.
type Own = rec n int, name str, tx wchan int
fn own tx wchan int, n int -> opt Own = {
  yield ()
  Some Own { n, "abc", tx }
}
fn closed rx rchan int -> bool = select {
  recv rx m => if let _ = m then false else true
  default => false
}
fn empty r ref opt Own -> bool = match r { None => true; _ => false }
fn put r ref opt Own, tx wchan int, n int -> int = {
  r = if n == 1 then return 0 else own tx n
  1
}
fn main = {
  for _ in 0..150 {
    let a, was = channel int
    var x = own a 1
    for j in 0..3 {
      let b, now = channel int
      assert j != 2 || empty (ref x)
      x = if j == 1 then continue else own b j
      assert !closed (clone now)
    }
    assert closed was
    let c, left = channel int
    assert put (ref x) c 1 == 0
    assert empty (ref x) && closed left
    let d, last = channel int
    assert put (ref x) d 2 == 1
    assert !closed (clone last)
    x = None
    assert closed last
  }
}
