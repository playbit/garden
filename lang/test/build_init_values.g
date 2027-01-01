-- expect: ok
-- run: empty 0, count 3, joined 5 hello
-- run: text 7 8 9, picked 7 8 9, other 0, matched 4 4 4, copied 7 8 9 1
-- run: row 3 gyda, chosen 2 no, made 5 ann, again 7 8 9
-- run: written 7 8 9 2 of 3 4, 9 9 and 3 gyda 1
-- run: many 1000 999, of names 2 bo
-- A global's initializer can bind arrays, buffers and records. They live on
-- data stacks of its own, which the next initializer and main take over
-- (docs/lang.md 3, "Data stacks"). A block or a choice can end in one of them
-- or build the value, and the global keeps a copy.
type Row = rec n int, name str
type Pair A B = rec a A, b B

fn list n int -> buffer int = {
  var xs = buffer int
  push xs n
  push xs (n + 1)
  push xs (n + 2)
  xs
}
fn row n int, name str -> Row = Row { n, name }
fn yes n int -> bool = n > 0

global empty int = {
  let xs = buffer slice int
  let ys = buffer (Pair int str)
  xs.len + ys.len
}
global count int = {
  var xs = buffer int
  for i in 0..3 { push xs i }
  xs.len
}
global joined int = {
  let a = copy "he"
  let b = copy "llo"
  a.len + b.len
}
global word str = "hello"
global text buffer int = {
  var out = buffer int
  for i in 7..10 { push out i }
  out
}
global picked buffer int = if yes count then list 7 else list 1
global other buffer int = if yes empty then list 1 else buffer int
global matched buffer int = match count {
  2 => list 2
  3 => {
    var out = buffer int
    for _ in 0..count { push out 4 }
    out
  }
  _ => buffer int
}
global copied buffer int = {
  var out = text
  push out 1
  out
}
global first Row = {
  let name = copy "gyda"
  Row { count, name }
}
global chosen Row = if yes empty then row 1 "yes" else {
  let name = copy "no"
  Row { 2, name }
}
global made Row = {
  let r = row 5 "ann"
  r
}
global again buffer int = { text }
global many buffer int = {
  var out = buffer int
  for i in 0..1000 { push out i }
  out
}
global names buffer Row = {
  var out = buffer Row
  push out (row 1 "al")
  push out (row 2 "bo")
  out
}

fn show xs slice int = for x in xs { print " " x }

fn main = {
  print "empty " empty ", count " count ", joined " joined " " word "\ntext"
  show text
  print ", picked"
  show picked
  print ", other " other.len ", matched"
  show matched
  print ", copied"
  show copied
  print "\nrow " first.n " " first.name ", chosen " chosen.n " " chosen.name
  print ", made " made.n " " made.name ", again"
  show again
  -- Main's own stacks are none of the globals'.
  let a = list 3
  var b = buffer int
  push b 9
  push b 9
  push text 2
  first = Row { 3, first.name }
  print "\nwritten"
  show text
  print " of " a[0] " " a[1] ","
  show b
  print " and " first.n " " first.name " " copied[3]
  print "\nmany " many.len " " many[999] ", of names " names[1].n " " names[1].name "\n"
}
