-- expect: ok
-- run: 2:8 2:8 1:0
-- run: 3:11 1:7 0:0 at 6 1
-- run: 2:6 3:11 0:0 300:44850 kept 2:597
-- run: 0/0 1/2 2/4 1/2 2
-- run: 0:0 2:3 1:3 at 0 3
-- run: 1358247 198 300
-- A buffer, a view or a fixed array holds slices of any element that is
-- copied as it is, not of bytes alone. A push copies what the slice reads onto
-- the buffer's stack (docs/lang.md 3, "Slices").
type P = rec a int, b i32
global g buffer slice int = {
  var a = arr 2 int
  a[1] = 8
  var out = buffer slice int
  push out a[0..2]
  out
}
fn sum xs slice int -> int = {
  var n = 0
  for x in xs { n = n + x }
  n
}
fn show xs view slice int = {
  for i in 0..xs.len {
    if i != 0 then print " "
    print xs[i].len ":" (sum xs[i])
  }
}
fn keep xs buffer slice int, n int -> buffer slice int = {
  var out = xs
  push out out[0][0..n]
  out
}
fn rows -> buffer slice int = {
  var a = arr 3 int
  a[0] = 5
  a[2] = 6
  var out = buffer slice int
  push out a[0..3]
  a[0] = 7
  push out a[0..1]
  push out a[1..1]
  out
}
fn count n int -> buffer int = {
  var b = buffer int
  for i in 0..n { push b i }
  b
}
fn changed = {
  var xs = rows ()
  show xs
  print " at " xs[0][2] " " xs[1].len "\n"
  xs[1] = xs[0]
  xs[0] = xs[0][1..3]
  var b = count 300
  push xs b[0..b.len]
  push b 4
  show xs
  let ys = xs
  xs = buffer slice int
  push xs ys[3][298..300]
  print " kept "
  show xs
  print "\n"
}
fn pairs = {
  var a = arr 3 P
  for i in 0..3 { a[i] = P { i, i32 (i * 2) } }
  var out = buffer slice P
  push out a[0..3]
  push out a[1..2]
  a[1] = P { 0, 0 }
  for x in out { for p in x { print p.a "/" p.b " " } }
  print out[1][0].b "\n"
}
fn fixed = {
  var a = arr 2 int
  a[0] = 3
  var f = arr 3 slice int
  f[1] = a[0..2]
  f[2] = a[0..1]
  a[0] = 4
  show f
  print " at " f[0].len " " f[1][0] "\n"
}
fn many = {
  let b = count 300
  var xs = buffer slice int
  for i in 0..200 { push xs b[0..i] }
  xs[3] = b[0..300]
  var n = 0
  for x in xs { n = n + sum x }
  print n " " xs[199][198] " " xs[3].len "\n"
}
fn main = {
  push g g[0]
  show (keep g 1)
  print "\n"
  changed ()
  pairs ()
  fixed ()
  many ()
}
