-- The tasks of a cell get their turns beside one that never has to wait.
-- Native G only: through C neither the exchange nor a select that tries the
-- busy channel before another arm lets the others go (docs/lang.md 4).
-- A runtime that keeps a task waiting stops with its name.
type Pair = rec n int, ok bool

const LAPS int = 20000000
const WORDS int = 3000

fn main = {
  exchange ()
  for how in 0..4 { words how }
  pairs ()
  print "turns: ok\n"
}

-- Two tasks hand a word to and fro, so one of them can always run. A word, a
-- close and a child's end must still reach the tasks that wait for them.
fn exchange = {
  let there, back = channel int
  let here, forth = channel int
  let mate = spawn coro answer back here
  let news, seen = channel int 3
  let out, input = channel int 1
  let word = spawn coro on_word input (clone news)
  let more, ends = channel int 1
  let close = spawn coro on_close ends (clone news)
  let child = spawn coro on_end (try spawn cell brief 0) news
  let peer = try spawn cell tell out more
  var count = 0
  var laps = 0
  while count < 3 {
    assert laps < LAPS
    laps = laps + 1
    try send there laps
    assert try recv forth == laps
    select {
      recv seen n => count = count + try n
      default => { }
    }
  }
  drop there
  try await mate
  try await word
  try await close
  try await child
  assert try await peer == 0
}

fn answer input rchan int, out wchan int = { for n in input { try send out n } }
fn on_word input rchan int, news wchan int = {
  assert try recv input == 7
  try send news 1
}
fn on_close input rchan int, news wchan int = {
  for _ in input { panic "a word on the quiet channel" }
  try send news 1
}
fn on_end child cell, news wchan int = {
  assert try await child == 0
  try send news 1
}
fn brief us int = work us
fn tell out wchan int, more wchan int = {
  work 500
  try send out 7
  work 500
  drop more
}

-- The peer always has a word ready, and each takes some work. A task that
-- yields gets a turn for every word, and one with timers a little later.
fn words how int = {
  let out, input = channel int 16
  let quiet, still = channel int
  let stop, stopped = channel int
  let peer = try spawn cell count out
  let beside = spawn coro turns stop
  var n = 0
  var going = true
  while going {
    assert n < WORDS
    if how == 0 then assert try recv input == n
    else if how == 1 then select { recv input v => assert try v == n }
    else if how == 2 then select {
      recv still _ => panic "a word on the quiet channel"
      recv input v => assert try v == n
    }
    else select {
      recv input v => assert try v == n
      recv still _ => panic "a word on the quiet channel"
      until (monotime () + 60sec) => panic "a busy channel paused"
    }
    n = n + 1
    work 20
    select {
      recv stopped _ => going = false
      default => { }
    }
  }
  drop input
  drop quiet
  try await beside
  assert try await peer == 0
}

fn pairs = {
  let out, input = channel Pair 16
  let quiet, still = channel int
  let stop, stopped = channel int
  let peer = try spawn cell count_pairs out
  let beside = spawn coro turns stop
  var n = 0
  var going = true
  while going {
    assert n < WORDS
    select {
      recv input v => assert (try v).n == n
      recv still _ => panic "a word on the quiet channel"
    }
    n = n + 1
    work 20
    select {
      recv stopped _ => going = false
      default => { }
    }
  }
  drop input
  drop quiet
  try await beside
  assert try await peer == 0
}

fn turns stop wchan int = {
  for _ in 0..200 { yield () }
  for _ in 0..5 { select { until (monotime () + 1ms) => { } } }
  drop stop
}

fn count out wchan int = {
  var n = 0
  while send out n { n = n + 1 }
}
fn count_pairs out wchan Pair = {
  var n = 0
  while (send out Pair { n, true }) { n = n + 1 }
}

fn work us int = {
  let t0 = cpuTicks ()
  while (cpuTicks () - t0) * 1000000 < us * cpuHz () { }
}
