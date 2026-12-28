-- run: 1 1
-- run: 2 1
-- run: 9 1
-- run: 3 1
-- run: 4 5 2
-- run: 0
-- run: 9 0 2
-- run: 6 1
-- run: 6 1
-- run: 9 1
-- run: 9 1
-- run: 9 1
-- run: 100 1
-- run: 101 1
-- run: 102 1
-- run: 50 1
-- run: 50 1
-- run: 8 1
-- run: 70 1
-- run: ABZDY
-- run: 0 past fifteen bytes, 7 short, 0
-- run: 1 past fifteen bytes, 1
-- run: 2
-- run: each 1008
-- run: 11 1
-- run: 12 1
-- run: 12 1
-- run: 12 1
-- run: 13 1
-- run: 14 1
-- run: 15 1
-- run: 16 1
-- run: 16 1
-- run: 17 1
-- run: 18 1
-- run: 21 23 1
-- run: 22 23 0
-- run: 5 7 5 2 9
-- run: 5 7 5 2 9
-- run: 5 42 7
-- run: 5 44 7
-- run: 5 7 8
-- run: 65 62 7 past fifteen bytes
-- run: 33 7 33 2 9
-- run: 34 7 34 2 9
-- run: 5 41 7
-- run: 44 5 7
-- run: 53 7 8
-- run: 54 7 8
-- run: 62 61 7 past fifteen bytes
-- run: 31 7 31 2 9
-- run: 5 7 5 2 9
-- run: 41 43 7
-- run: 5 5 7
-- run: 55 7 8
-- run: 56 7 8
-- run: 61 63 7 past fifteen bytes
-- run: 5 1
-- A return passes on the sequence that a choice gives. An arm can call a
-- function, name a buffer, copy one, make an empty one or leave by itself.
type Row = rec n int, text str
fn one n int -> buffer int = {
  var b = buffer int
  push b n
  b
}

fn two n int -> buffer int = {
  var b = one n
  push b (n + 1)
  b
}

fn letter n int -> buffer 8 byte = {
  var b = buffer 8 byte
  push b (byte (65 + n))
  b
}

fn arms i int, j int -> buffer int = {
  var own = one 9
  if i == 0 then return if j == 0 then one 1 else if j == 1 then one 2 else own
  if i == 1 then return match j {
    0 => one 3
    1 => {
      var x = one 4
      push x 5
      x
    }
    _ => buffer int
  }
  if i == 2 then return {
    push own j
    if j == 0 then copy (ref own) else return one 6
  }
  own
}

-- A binding's choice inside an arm has a stack of its own.
fn nested o opt int, j int -> buffer int = {
  for i in 0..5 {
    let kept = one (100 + i)
    if i == j then return if let k = o then one k else {
      let z = if i > 2 then one 50 else one 60
      if z[0] == 60 then kept else z
    }
  }
  return if j > 9 then one 70 else panic "outside"
}

fn bounded n int -> buffer 8 byte = {
  for i in 0..4 {
    if i == n then return match i {
      2 => letter 25
      _ => letter i
    }
  }
  letter 24
}

fn rows n int -> buffer Row = {
  var out = buffer Row
  push out Row { n, "past fifteen bytes" }
  if n > 0 then return if n == 1 then out else buffer Row
  push out Row { 7, "short" }
  out
}

-- The block runs in place, so its return only ends the block.
fn each n int, f (fn int -> buffer int) -> int = {
  var sum = 0
  for i in 0..n { for x in f i { sum = sum + x } }
  sum
}

fn show b view int = {
  for x in b { print x " " }
  print b.len "\n"
}

-- An argument can end the function before its call. The arms around it still
-- share the choice's stack.
fn first i int -> buffer int = {
  if i < 5 then return if i == 0 then one (if i > 7 then panic "seven" else panic "zero") else if i == 1 then one 11 else one 12
  if i == 5 then one (if i > 7 then panic "seven" else panic "five") else if i == 6 then one 13 else one 14
}

fn middle i int -> buffer int = {
  if i < 5 then return match i {
    1 => one 15
    2 => one (if i > 7 then panic "seven" else panic "two")
    _ => one 16
  }
  let kept = if i == 5 then one 17 else if i == 6 then one (if i > 7 then panic "seven" else panic "six") else one 18
  let other = one 19
  if other[0] == 19 then kept else other
}

fn word n int -> str = if n == 0 then "zero" else "past fifteen bytes"

-- A call that fills another buffer takes nothing from the choice around it.
fn filling i int = {
  var words = buffer str
  let kept = if i == 0 then {
    push words (word i)
    one 21
  } else one 22
  let other = one 23
  print kept[0] " " other[0] " " words.len "\n"
}

-- The result of a block is read after the block has ended, while other
-- values take stacks: beside a binding, as an argument and in a loop.
fn bound n int, f (fn int -> buffer int) = {
  let kept = f n
  let other = one 7
  var own = f n
  push own 8
  let last = one 9
  print kept[0] " " other[0] " " own[0] " " own.len " " last[0] "\n"
}

fn three a view int, b view int, c buffer int = print a[0] " " b[0] " " c[0] "\n"
fn passed n int, f (fn int -> buffer int) = three (f n) (f (n + 1)) (one 7)
fn looped n int, f (fn int -> buffer int) = for x in f n {
  let other = one 7
  let last = one 8
  print x " " other[0] " " last[0] "\n"
}

fn row n int -> Row = Row { n, "past fifteen bytes" }
fn records n int, f (fn int -> Row) = rows3 (f n) (f (n + 1)) (row 7)
fn rows3 a Row, b Row, c Row = print a.n " " b.n " " c.n " " b.text "\n"

fn blocks = {
  let k = one 5
  for j in 0..3 {
    bound j { i =>
      let near = one 31
      if i == 1 then return if j == 2 then one 32 else one 33
      if i == 2 then return near
      k
    }
    bound j { i =>
      if i == 1 then return one 34
      return k
    }
    passed j { i =>
      let near = one 41
      if i == 1 then return match j {
        0 => one 42
        _ => k
      }
      if i == 2 then return near
      if i == 3 then return one 43
      k
    }
    passed j { i =>
      if i == 1 then return one 44
      return k
    }
    looped j { i =>
      if i == 1 then return if j == 2 then two 51 else two 53
      if i == 2 then return two 55
      k
    }
    records j { i =>
      let near = row 61
      if i == 1 then return row 62
      if i == 2 then return near
      if i == 3 then return match j {
        2 => row 63
        _ => row 64
      }
      row 65
    }
  }
  show k
}

fn main = {
  for i in 0..4 { for j in 0..3 { show (arms i j) } }
  for j in 0..5 { show (nested None j) }
  show (nested (Some 8) 1)
  show (nested None 10)
  for i in 0..5 { print (bounded i) }
  print "\n"
  for i in 0..3 {
    for r in rows i { print r.n " " r.text ", " }
    print i "\n"
  }
  print "each " (each 5 { i =>
    if i == 2 then return if i == 3 then one 10 else one 1000
    one i
  }) "\n"
  for i in 1..5 { show (first i) }
  for i in 6..8 { show (first i) }
  show (middle 1)
  for i in 3..6 { show (middle i) }
  show (middle 7)
  for i in 0..2 { filling i }
  blocks ()
}
