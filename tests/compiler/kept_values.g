-- run: 9 2 3 past fifteen bytes,past fifteen bytes,past fifteen bytes
-- run: 60 2 3 short,past fifteen bytes,past fifteen bytes
-- run: 5 past fifteen bytes 7 past fifteen bytes 1
-- run: none 60 62 4 short,short,past fifteen bytes
-- run: 1 20 20 past fifteen bytes
-- run: 3 30 30 past fifteen bytes
-- run: 5 40 30 past fifteen bytes
-- run: 30 50 50 short
-- run: 1 2 2;9 2 2;9
-- run: 1 2 2;8 2 2;8
-- run: 1 7 7 past fifteen bytes
-- run: 7 past fifteen bytes 17
-- run: 9 19 2 12 8 28 2 22 12 22
-- run: 50 -50 7 7;7 -7 8 8;60 -60 9 9;2 -2 10 10;30 11 1111;40 12 12;8 -8 13 13;13 -13 14 14;
-- run: 1 2 3 past fifteen bytes,past fifteen bytes,past fifteen bytes
-- run: 1 2 3 past fifteen bytes,past fifteen bytes,past fifteen bytes
-- run: 16 short 18 short 2
-- run: 1 1 4 past fifteen bytes,past fifteen bytes,past fifteen bytes
-- run: 2 20 20 past fifteen bytes
-- run: arm 20 30 30 short
-- run: 1 40 30 past fifteen bytes
-- run: 6 50 50 past fifteen bytes
-- run: 9 2 2;9 2 2;9
-- run: 1 2 2;8 2 2;8
-- run: 1 7 7 past fifteen bytes
-- run: 7 past fifteen bytes 17
-- run: 9 19 2 12 8 28 2 22 12 22
-- run: 3 -3 7 7;7 -7 8 8;60 -60 9 9;2 -2 10 10;30 11 1111;40 12 12;8 -8 13 13;13 -13 14 14;
-- run: 40 41 2;50 51 2;40 41 2;50 51 2;1
-- run: block 1 11 11 21 21
-- run: 1 70 5 71 5 2 80 81 2;
-- run: 1 past fifteen bytes 2 past fifteen bytes 1
-- run: 1 past fifteen bytes 2 past fifteen bytes 2
-- run: 3 4 2;3 4 2;3
-- A value keeps its stack, its form and its content until its last use,
-- whatever the code beside it does.
type Part = rec n int, text str
type Row = rec n int, xs buffer int

fn part n int -> Part = Part { n, if n < 10 then "past fifteen bytes" else "short" }
fn some n int -> opt Part = if n == 0 then None else Some (part n)
fn ints n int -> buffer int = {
  var xs = buffer int
  push xs n
  push xs (n + 1)
  xs
}
fn row n int -> Row = Row { n, ints n }
fn parts n int -> buffer Part = {
  var xs = buffer Part
  push xs (part n)
  push xs (part (n + 1))
  xs
}

-- These run in place of the call. The value can be a place the block names.
fn give_part f (fn -> Part) -> Part = f ()
fn give_some f (fn -> opt Part) -> opt Part = f ()
fn give_ints f (fn -> buffer int) -> buffer int = f ()
fn give_row f (fn -> Row) -> Row = f ()
fn give_parts f (fn -> buffer Part) -> buffer Part = f ()

fn set_part a ref Part, n int -> int = {
  a = part n
  n
}
fn set_some a ref (opt Part), n int -> int = {
  a = some n
  n
}
fn set_first xs view int, n int -> int = {
  xs[0] = n
  n
}
fn set_last xs view int, n int -> int = {
  xs[xs.len - 1] = n
  n
}
fn set_parts xs view Part, n int -> int = {
  xs[0] = part n
  n
}

fn see xs view int = {
  for x in xs { print x " " }
  print xs.len ";"
}
fn three a Part, b Part, c Part = print a.n " " b.n " " c.n " " a.text "," b.text "," c.text "\n"
fn two a Part, n int, b Part = print a.n " " n " " b.n " " a.text "\n"
fn lists a view int, n int, b view int = {
  see a
  see b
  print n "\n"
}
fn both a view Part, n int = {
  for x in a { print x.n " " x.text " " }
  print n "\n"
}

-- The last arm's payload lies on a stack that the next arguments must not take.
fn payloads i int, k Part = {
  let o = some i
  three (match o {
    None => k
    Some r => r
  }) (part 2) (part 3)
  three (if let r = some i then r else part 60) (part 2) (part 3)
}

-- A pushed call in an arm takes its place, never that of the choice.
fn pushes i int = {
  var words = buffer str
  let a = if i == 0 then {
    push words (encode Part { 1, "past fifteen bytes" })
    part 5
  } else part 16
  let b = match i {
    0 => part 7
    _ => {
      push words (encode Part { 2, "past fifteen bytes" })
      push words (if i == 1 then encode Part { 3, "x" } else "y")
      part 18
    }
  }
  print a.n " " a.text " " b.n " " b.text " " words.len "\n"
}

fn bound i int = {
  let v = if let r = some i then r else {
    print "none "
    part 60
  }
  let w = if let r = some i then { if i == 1 then r else part 61 } else match i {
    0 => part 62
    _ => part 63
  }
  three v w (part 4)
}

fn forwarded f (fn int -> buffer int) = {
  see (f 0)
  see (f 1)
  lists (f 0) 1 (f 1)
}

-- An argument from an inlined call is its own value, also as an arm, in a
-- try and below a field or an element.
fn beside i int -> opt int = {
  var a = part 1
  var o = some 1
  var xs = ints 1
  var r = row 1
  var ps = parts 1
  two (if i == 0 then give_part { a } else part 2) (set_part (ref a) 20) a
  two (match i {
    0 => part 3
    _ => {
      print "arm "
      give_part { a }
    }
  }) (set_part (ref a) 30) a
  two (try (if i == 1 then give_some { o } else some 5)) (set_some (ref o) 40) a
  two (if i == 0 then copy (ref a) else part 6) (set_part (ref a) 50) a
  lists (if i == 0 then give_ints { xs } else xs) (set_first xs 9) xs
  lists (give_row { r }).xs (set_first r.xs 8) r.xs
  two (give_parts { ps })[0] (set_parts ps 7) ps[0]
  both (give_parts { ps })[0..1] (set_parts ps 17)
  for x in (give_ints { xs }) { print x " " (set_first xs (x + 10)) " " }
  for x in (give_row { r }).xs { print x " " (set_first r.xs (x + 20)) " " }
  print xs[0] " " r.xs[0] "\n"
  None
}

-- An ordinary block passes on the place that it names.
fn passed = {
  var xs = ints 1
  for x in { print "block "; xs } { print x " " (set_last xs (x + 10)) " " }
  print xs[1] "\n"
}

-- The place a block names is a local's, which outlives the block here.
fn after n int, xs buffer int, f (fn int) -> buffer int = {
  f n
  xs
}
fn lent = {
  for x in (after 1 (ints 70) { n => print n " " }) {
    let other = ints 5
    print x " " other[0] " "
  }
  see (after 2 (ints 80) { n => print n " " })
  print "\n"
}

-- A whole buffer of records gives a view as a copy and as a reference.
fn viewed = {
  var ps = parts 1
  both (copy (ref ps)) 1
  both (ref ps) 2
  var xs = ints 3
  lists (ref xs) 3 (copy (ref xs))
}

-- A value of a fixed size has no stack, and is captured as its call ends too.
type Dot = rec x int, y int
type Fig = enum One n int | Two n int, m int
type Line = rec a Dot, n int, b Dot
global origin Dot
fn dot n int -> Dot = Dot { n, -n }
fn give_dot n int, f (fn int -> Dot) -> Dot = {
  if n == 0 then return f n
  f (n + 1)
}
fn give_fig f (fn -> Fig) -> Fig = f ()
fn give_int f (fn -> opt int) -> opt int = f ()
fn set_dot a ref Dot, n int -> int = {
  a = dot n
  n
}
fn set_fig a ref Fig, n int -> int = {
  a = Two { n, n }
  n
}
fn set_int a ref (opt int), n int -> int = {
  a = Some n
  n
}
fn dots a Dot, n int, b Dot = print a.x " " a.y " " n " " b.x ";"
fn sum f Fig -> int = match f {
  One n => n
  Two n m => n * 100 + m
}
fn figs a Fig, n int, b Fig = print (sum a) " " n " " (sum b) ";"
fn some_int o opt int -> int = if let n = o then n else 0
fn whole a opt int, n int, b opt int = print (some_int a) " " n " " (some_int b) ";"
fn dot_and a Dot, n int -> Dot, int = a, n
fn fixed i int = {
  var a = dot 50
  origin = dot 60
  var line = Line { a, 1, dot 2 }
  var o = Some 40
  var f = One { 30 }
  dots (give_dot i { j => if j == 0 then return a; dot 3 }) (set_dot (ref a) 7) a
  dots (give_dot i { a }) (set_dot (ref a) 8) a
  dots (give_dot i { origin }) (set_dot (ref origin) 9) origin
  dots (give_dot i { line.b }) (set_dot (ref line.b) 10) line.b
  figs (give_fig { f }) (set_fig (ref f) 11) f
  whole (give_int { o }) (set_int (ref o) 12) o
  let l = Line { (give_dot i { a }), (set_dot (ref a) 13), a }
  dots l.a l.n l.b
  let d, n = dot_and (give_dot i { a }) (set_dot (ref a) 14)
  dots d n a
  print "\n"
}

fn main = {
  for i in 0..2 {
    payloads i (part 9)
    pushes i
    bound i
    let _ = beside i
    fixed i
  }
  forwarded { i =>
    if i == 0 then return ints 40
    ints 50
  }
  passed ()
  lent ()
  viewed ()
}
