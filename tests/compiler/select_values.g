-- A select gives an array or a buffer like any other choice: as a function's
-- result or a binding's value. An arm can give what it received, a new value
-- or one from outside, or leave.
-- The loop runs out of data stacks or handles if a value is kept too long.
-- run: came none soon
-- run: other b one two other other
-- run: bound 10 6 402724
-- run: x kept v
-- run: 2 3 5 9
-- run: rounds 1436250

type Held = rec name str, n int, m cap Memory

fn main = {
  results ()
  bindings ()
  inlined ()
  handles ()
  var all = 0
  for i in 0..3000 { all = all + round (i % 4) }
  print "rounds " all "\n"
}

fn text s str -> arr byte = copy s

global senders buffer wchan arr byte

-- A channel that holds s, or nothing. It stays open.
fn sent s str -> rchan arr byte = {
  let tx, rx = channel arr byte 1
  if s.len != 0 then try send tx (text s)
  trim senders
  push senders tx
  rx
}

-- What came, or else a value of its own.
fn next rx rchan arr byte -> arr byte = select {
  recv rx m => try m
  default => copy "none"
}

fn never rx rchan arr byte -> arr byte = select {
  recv rx m => try m
  until (monotime () + 5000000000) => panic "late"
}

fn chosen rx rchan arr byte, other arr byte, n int -> arr byte = {
  if n == 9 then return other
  select {
    recv rx m => if n == 0 then other else try m
    default => match n {
      1 => { copy "one" }
      2 => { return copy "two" }
      _ => other
    }
  }
}

fn results = {
  print (next (sent "came")) " " (next (sent "")) " " (never (sent "soon")) "\n"
  let other = text "other"
  print (chosen (sent "a") other 0) " " (chosen (sent "b") other 1) " "
  print (chosen (sent "") other 1) " " (chosen (sent "") other 2) " "
  print (chosen (sent "") other 3) " " (chosen (sent "") other 9) "\n"
}

fn count xs arr int -> int = {
  var all = 0
  for x in xs { all = all + x }
  all
}

fn numbers n int -> arr int = {
  var xs = buffer int
  for i in 0..n { push xs i }
  copy xs[0..n]
}

fn bindings = {
  let bound = sent "bound"
  let a = select {
    recv bound m => try m
    default => text ""
  }
  let tx, rx = channel arr int 2
  let b = select {
    send tx (numbers 4) ok => if ok then numbers 5 else numbers 6
    default => numbers 7
  }
  let first = count b
  let again = select {
    recv rx m => try m
    default => b
  }
  let second = count again
  var grown = select {
    recv rx _ => buffer int
    default => { var xs = buffer int; push xs 40; push xs 2; xs }
  }
  push grown 7
  for i in 0..3 {
    let c = select {
      recv rx m => try m
      default => { if i == 1 then continue; numbers (i + 2) }
    }
    push grown c.len
  }
  print a " " first " " second " " (total grown) "\n"
}

fn total xs buffer int -> int = {
  var all = 0
  for x in xs { all = all * 10 + x }
  all
}

fn wait rx rchan arr byte, other (fn int -> arr byte) -> arr byte = select {
  recv rx m => try m
  default => other 3
}

fn inlined = {
  let kept = text "kept"
  let a = wait (sent "x") { copy "y" }
  let b = wait (sent "") { if it == 3 then kept else copy "z" }
  let c = wait (sent "") { n => if n > 2 then return copy "v"; copy "w" }
  print a " " b " " c "\n"
}

fn held n int -> buffer Held = {
  var xs = buffer Held
  push xs Held { "a name past fifteen bytes", n, try memcreate 4096 }
  xs
}

-- The arm that is not taken leaves its buffer to be dropped.
fn owned rx rchan int, n int -> buffer Held = {
  let a = held n
  let b = held (n + 1)
  select {
    recv rx m => if (try m) == 1 then a else held 5
    default => b
  }
}

fn handles = {
  let tx, rx = channel int 1
  let a = owned (clone rx) 1
  try send tx 1
  let b = owned (clone rx) 3
  try send tx 2
  let c = owned (clone rx) 6
  let d = select {
    recv rx _ => held 8
    default => { let e = held 9; e }
  }
  print a[0].n " " b[0].n " " c[0].n " " d[0].n "\n"
}

fn round n int -> int = {
  let tx, rx = channel int 1
  if n != 0 then try send tx n
  let a = owned rx 1
  let b = next (sent (if n == 1 then "" else "abc"))
  let full = sent "de"
  let empty = sent ""
  let c = select {
    recv full m => try m
    default => text ""
  }
  let d = select {
    recv empty m => try m
    default => if n == 3 then { return 1000 } else text "fgh"
  }
  a[0].n * 100 + b.len * 10 + c.len + d.len
}
