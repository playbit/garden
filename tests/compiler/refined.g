-- run: turns 1635285089 1634826337 24952 24952
-- run: fill 5 6, then 0 6 0
-- run: kept 5 7 7 7 0
-- run: climbed 7 1009 5
-- run: empty 0, unread 3
-- What the passes over a program's functions have to keep. Each turn of a
-- loop that is written out has its own copy of a short slice. A fill from
-- above zero can have any limit. Storage that is read keeps its stores,
-- also where they come after such a loop. A limit of 2^63 or more is not a
-- small one. An index that is past the end names no other storage.
type Two = rec a slice byte, b slice byte

fn pairs a slice byte, b slice byte, c slice byte -> int = {
  var t = 0
  for i in 0..2 {
    let x = if i == 0 then a else b
    let y = if i == 0 then c else a
    t = t * 256 + int x[0]
    t = t * 256 + int y[0]
  }
  t
}

fn firsts a slice byte, b slice byte, n int -> int = {
  var t = 0
  for _ in 0..n {
    t = 0
    for i in 0..2 {
      let x = if i == 0 then a else b
      t = t * 256 + int x[0]
    }
  }
  t
}

fn clear a ref arr 64 byte, n int = {
  if n > 64 then return
  for i in 1..n { a[i] = 0 }
}

fn kept a ref arr 4 int -> int = {
  var l = arr 4 int
  for i in 0..3 { a[i] = 7 }
  l[1] = 5
  var s = 0
  for i in 0..4 { s = s + l[i] }
  s
}

fn climb n int -> int = {
  var i = u64 0
  while i < 0xffffffffffffffff {
    i = i + 1
    if i == 7 then break
    if i > 20 then return n
  }
  int i
}

fn rise far bool -> int = {
  let limit = if far then u64 0xffffffffffffffff else 5
  var i = u64 0
  while i < limit {
    i = i + 1
    if i == 1009 then break
  }
  int i
}

fn count xs slice int -> int = xs.len

fn empty n int -> int = {
  var a = arr 4 int
  a[1] = n
  count a[4..4]
}

fn unread n int -> int = {
  var a = arr 4 int
  a[1] = n
  let k = 7
  if n > 5 then a[k] else a[1]
}

fn main = {
  let two = Two { a = "abc", b = "xyz" }
  let one = Two { a = "q", b = "" }
  print "turns " (pairs two.a two.b two.b) " " (pairs two.a two.b one.a) " " (firsts two.a two.b 1) " " (firsts two.a two.b 2) "\n"
  var bytes = arr 64 byte
  bytes[0] = 6
  bytes[9] = 5
  clear bytes (-9223372036854775807 - 1)
  print "fill " bytes[9] " " bytes[0]
  clear bytes 64
  print ", then " bytes[9] " " bytes[0] " " bytes[63] "\n"
  var words = arr 4 int
  let sum = kept words
  print "kept " sum " " words[0] " " words[1] " " words[2] " " words[3] "\n"
  print "climbed " (climb 1) " " (rise true) " " (rise false) "\n"
  print "empty " (empty 5) ", unread " (unread 3) "\n"
}
