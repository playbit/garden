-- tests.live_bench: what a claim and a release cost in hot loops. Each line
-- is the least of 15 rounds, in picoseconds a turn.

type Note = rec name str, marks slice int

const ROUNDS int = 15

fn main = {
  var least = arr 8 int
  for i in 0..8 { least[i] = 1000000000000 }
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
    for i in 0..20000 { sum = sum + rows i }
    let j = monotime ()
    assert sum != 0
    keep least 0 (b - a) 200000
    keep least 1 (c - b) 200000
    keep least 2 (d - c) 200000
    keep least 3 (e - d) 200000
    keep least 4 (f - e) 20000
    keep least 5 (g - f) 200000
    keep least 6 (h - g) 200
    keep least 7 (j - h) 20000
  }
  print "call without a stack " least[0] "\n"
  print "buffer local " least[1] "\n"
  print "buffer result copied " least[2] "\n"
  print "record result read " least[3] "\n"
  print "spawn and await with a buffer " least[4] "\n"
  print "buffer result copied in a coroutine " least[5] "\n"
  print "64 KiB buffer, then a small one " least[6] "\n"
  print "buffer of records with slices " least[7] "\n"
}

fn keep least ref arr 8 int, i int, t Duration, n int = {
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

fn note n int -> Note = {
  let b = make n
  Note { "note", b[0..2] }
}

fn record n int -> int = (note n).marks[0]

-- The records lie in the first half of a data stack, and what their slices
-- hold in the second.
fn rows n int -> int = {
  var b = buffer Note
  let marks = arr 3 int
  push b Note { "a name too long to be kept inline", marks }
  b.len + b[0].marks.len + n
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
