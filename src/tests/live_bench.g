-- tests.live_bench: what a claim and a release cost in hot loops. Each line
-- is the least of 15 rounds, in picoseconds a turn.

type Note = rec name str, marks slice int

const ROUNDS int = 15

fn main = {
  var least = arr 10 int
  for i in 0..10 { least[i] = 1000000000000 }
  for _ in 0..ROUNDS {
    var sum = 0
    let a = monotime ()
    for i in 0..200000 { sum = sum + scalar i }
    let b = monotime ()
    for i in 0..200000 { sum = sum + local i }
    let c = monotime ()
    for i in 0..200000 { sum = sum + result i }
    let d = monotime ()
    for i in 0..200000 { sum = sum + record i }
    let e = monotime ()
    for i in 0..20000 {
      let t = spawn coro worker i
      sum = sum + try await t
    }
    let f = monotime ()
    let t = spawn coro loops 200000
    sum = sum + try await t
    let g = monotime ()
    sum = sum + large 200
    let h = monotime ()
    for _ in 0..20000 { sum = sum + rows 1 }
    let j = monotime ()
    for _ in 0..50 { sum = sum + rows 4096 }
    let k = monotime ()
    for i in 0..200000 {
      let passed = fourth i
      sum = sum + passed[0]
    }
    let l = monotime ()
    assert sum != 0
    keep least 0 (b - a) 200000
    keep least 1 (c - b) 200000
    keep least 2 (d - c) 200000
    keep least 3 (e - d) 200000
    keep least 4 (f - e) 20000
    keep least 5 (g - f) 200000
    keep least 6 (h - g) 200
    keep least 7 (j - h) 20000
    keep least 8 (k - j) 50
    keep least 9 (l - k) 200000
  }
  print "call without a stack " least[0] "\n"
  print "buffer local " least[1] "\n"
  print "buffer result copied " least[2] "\n"
  print "record result read " least[3] "\n"
  print "spawn and await with a buffer " least[4] "\n"
  print "buffer result copied in a coroutine " least[5] "\n"
  print "64 KiB buffer, then a small one " least[6] "\n"
  print "buffer of a record with slices " least[7] "\n"
  print "buffer of 4096 records with slices " least[8] "\n"
  print "buffer result through four functions " least[9] "\n"
}

fn keep least ref arr 10 int, i int, t Duration, n int = {
  let ps = t / 1ns * 1000 / n
  if ps < least[i] then least[i] = ps
}

fn scalar n int -> int = n * 3 + 1

fn local n int -> int = {
  var b = buffer int
  push b n
  push b 2
  b[0] + b.len
}

fn make n int -> buffer int = {
  var b = buffer int
  push b n
  push b 2
  b
}

fn result n int -> int = {
  let b = make n
  b[0] + b.len
}

fn second n int -> buffer int = {
  let b = make n
  b
}

fn third n int -> buffer int = if n % 2 == 0 then second n else second (n + 1)

fn fourth n int -> buffer int = {
  let b = third n
  b
}

fn note n int -> Note = {
  let b = make n
  Note { "note", b[0..2] }
}

fn record n int -> int = (note n).marks[0]

-- The records lie in the first half of a data stack, and what their slices
-- hold in the second.
fn rows n int -> int = {
  var b = buffer Note
  let marks = arr 20 int
  for _ in 0..n { push b Note { "a name too long to be kept inline", marks } }
  b.len
}

fn worker n int -> int = {
  let b = make n
  yield ()
  b[0]
}

fn loops n int -> int = {
  var sum = 0
  for i in 0..n {
    let b = make i
    sum = sum + b[0]
  }
  yield ()
  sum
}

fn large n int -> int = {
  var sum = 0
  for _ in 0..n {
    var b = buffer int
    for i in 0..8192 { push b i }
    let c = make b.len
    sum = sum + c[0]
  }
  sum
}
