-- run: slot_reuse: ok
-- Tasks and channels come and go around ones that stay, more of each than
-- a cell holds at once. Every survivor keeps its values, and a canceled
-- task leaves nothing behind for the next user of its place.

type Held = rec tx wchan int, rx rchan int

fn echo rx rchan int, tx wchan int = { for v in rx { try send tx (v * 3) } }

fn hold gate rchan int, n int -> int = {
  let _ = recv gate
  n
}

-- The channels that stay hold a value each while 3,000 others pass.
fn channels = {
  var held = buffer 24 Held
  for i in 0..24 {
    let tx, rx = channel int 2
    try send tx i
    push held Held { tx = tx, rx = rx }
  }
  for round in 0..1000 {
    let atx, arx = channel int
    let btx, brx = channel int 5
    let t = spawn coro echo arx btx
    try send atx round
    assert try recv brx == round * 3
    let ctx, crx = channel int 40
    try send ctx round
    drop crx
    assert !send ctx 1
    drop atx
    try await t
  }
  for i in 0..held.len {
    try send held[i].tx (i + 100)
    assert try recv held[i].rx == i
    assert try recv held[i].rx == i + 100
  }
}

type Queue = rec
  tx wchan int,
  rx rchan int,
  first int,
  depth int

fn fill tx wchan int, rx rchan int, first int, depth int -> Queue = {
  for n in 0..depth { try send tx (first + n) }
  Queue { tx = tx, rx = rx, first = first, depth = depth }
}

fn queue first int, size int -> Queue = {
  match size {
    0 => {
      let tx, rx = channel int 500
      fill tx rx first 500
    }
    1 => {
      let tx, rx = channel int 1
      fill tx rx first 1
    }
    2 => {
      let tx, rx = channel int 90
      fill tx rx first 90
    }
    3 => {
      let tx, rx = channel int 333
      fill tx rx first 333
    }
    _ => {
      let tx, rx = channel int 200
      fill tx rx first 200
    }
  }
}

fn cycle size int, turns int = {
  for round in 0..400 {
    let q = queue (round * 1000) ((size + round) % 5)
    for _ in 0..turns { yield () }
    for n in 0..q.depth { assert try recv q.rx == q.first + n }
  }
}

-- Full queues of many depths end in another order than they began, so each
-- new one has to find room between others. None writes in another's.
fn queues = {
  let a = spawn coro cycle 0 1
  let b = spawn coro cycle 1 2
  let c = spawn coro cycle 2 3
  let d = spawn coro cycle 3 5
  let e = spawn coro cycle 4 7
  let f = spawn coro cycle 2 4
  try await a
  try await b
  try await c
  try await d
  try await e
  try await f
}

-- Cancel tasks in the middle. Another in the place of one still waits for
-- its own channel and has its own result.
fn tasks = {
  let gate, rx = channel int
  let first = spawn coro hold (clone rx) 1
  for i in 0..2000 {
    let a = spawn coro hold (clone rx) i
    let b = spawn coro hold (clone rx) (i + 1)
    yield ()
    drop a
    yield ()
    let begin, turn = channel int
    let c = spawn coro hold turn (i + 2)
    yield ()
    drop b
    assert send begin 0
    assert try await c == i + 2
  }
  drop rx
  drop gate
  assert try await first == 1
}

fn main = {
  channels ()
  queues ()
  tasks ()
  print "slot_reuse: ok\n"
  exit 0
}
