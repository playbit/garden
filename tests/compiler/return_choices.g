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
-- A return passes on the sequence that a choice gives. An arm can call a
-- function, name a buffer, copy one, make an empty one or leave by itself.
type Row = rec n int, text str
fn one n int -> buffer int = {
  var b = buffer int
  push b n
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
}
