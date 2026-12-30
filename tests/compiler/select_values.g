-- A select gives an array or a buffer like any other choice: as a function's
-- result, a binding's value, an assigned value or an argument. An arm can
-- give what it received, a new value or one from outside, or leave.
-- The loop runs out of data stacks or handles if a value is kept too long.

type Held = rec n int, m cap Memory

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

fn sent s str -> rchan arr byte = {
  let tx, rx = channel arr byte 1
  if s.len != 0 then try send tx (text s)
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
  print (chosen (sent "a") other 0) " " (chosen (sent "b") other 1) " " (chosen (sent "") other 1) " " (chosen (sent "") other 2) " " (chosen (sent "") other 3) " " (chosen (sent "") other 9) "\n"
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
  var b = select {
    send tx (numbers 4) ok => if ok then numbers 5 else numbers 6
    default => numbers 7
  }
  let first = count b
  b = select {
    recv rx m => try m
    default => numbers 8
  }
  let second = count b
  b = select {
    recv rx m => try m
    default => b
  }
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
  let last = numbers (count (select {
    recv rx m => try m
    default => numbers 3
  }))
  print a " " first " " second " " (count b) " " (total grown) " " (count last) "\n"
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
  print a " " b " " (wait (sent "") { n => if n > 2 then return copy "v"; copy "w" }) "\n"
}

fn held n int -> buffer Held = {
  var xs = buffer Held
  push xs Held { n, try memcreate 4096 }
  xs
}

fn owned rx rchan int, a buffer Held, b buffer Held -> buffer Held = select {
  recv rx m => if (try m) == 1 then a else held 5
  default => b
}

fn handles = {
  let tx, rx = channel int 1
  let a = owned (clone rx) (held 1) (held 2)
  try send tx 1
  let b = owned (clone rx) (held 3) (held 4)
  try send tx 2
  let c = owned rx (held 6) (held 7)
  print a[0].n " " b[0].n " " c[0].n "\n"
}

fn round n int -> int = {
  let tx, rx = channel int 1
  if n != 0 then try send tx n
  let a = owned rx (held 1) (held 2)
  let b = next (sent (if n == 1 then "" else "abc"))
  let full = sent "de"
  let empty = sent ""
  var c = select {
    recv full m => try m
    default => text ""
  }
  c = select {
    recv empty m => try m
    default => if n == 3 then { return 1000 } else text "fgh"
  }
  a[0].n * 100 + b.len * 10 + c.len
}
