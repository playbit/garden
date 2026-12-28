-- tests.await_bench: what it costs to start a coroutine and read the buffer
-- it returns. Each line is the least of 15 rounds, in nanoseconds a turn.
-- "made here" builds the same buffer without a coroutine.

const ROUNDS int = 15

fn main = {
  var least = arr 8 int
  for i in 0..8 { least[i] = 1000000000000 }
  for _ in 0..ROUNDS {
    keep least 0 1000 (here 2 1000)
    keep least 1 1000 (bound 2 1000)
    keep least 2 1000 (chosen 2 1000)
    keep least 3 100 (here 8192 100)
    keep least 4 100 (bound 8192 100)
    keep least 5 10 (here 131072 10)
    keep least 6 10 (bound 131072 10)
    keep least 7 10 (chosen 131072 10)
  }
  print "16 bytes, made here " least[0] "\n"
  print "16 bytes, let try await " least[1] "\n"
  print "16 bytes, if let await " least[2] "\n"
  print "64 KiB, made here " least[3] "\n"
  print "64 KiB, let try await " least[4] "\n"
  print "1 MiB, made here " least[5] "\n"
  print "1 MiB, let try await " least[6] "\n"
  print "1 MiB, if let await " least[7] "\n"
}

fn keep least ref arr 8 int, i int, turns int, t Duration = {
  let ns = t / 1ns / turns
  if ns < least[i] then least[i] = ns
}

fn make n int -> buffer int = {
  var b = buffer int
  for i in 0..n { push b i }
  b
}

fn worker n int -> buffer int = {
  yield ()
  make n
}

fn here n int, turns int -> Duration = {
  let start = monotime ()
  var sum = 0
  for _ in 0..turns {
    let b = make n
    sum = sum + b[n - 1]
  }
  assert sum == (n - 1) * turns
  monotime () - start
}

fn bound n int, turns int -> Duration = {
  let start = monotime ()
  var sum = 0
  for _ in 0..turns {
    let t = spawn coro worker n
    let b = try await t
    sum = sum + b[n - 1]
  }
  assert sum == (n - 1) * turns
  monotime () - start
}

fn chosen n int, turns int -> Duration = {
  let start = monotime ()
  var sum = 0
  for _ in 0..turns {
    let t = spawn coro worker n
    if let b = await t then sum = sum + b[n - 1]
  }
  assert sum == (n - 1) * turns
  monotime () - start
}
