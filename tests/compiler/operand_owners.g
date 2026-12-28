-- run: built with the old one closed, from a function closed, in a block closed, kept 3
type Own = rec n int, name str, tx wchan int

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

fn main = replace ()
