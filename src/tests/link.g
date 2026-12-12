-- Two real link cells. The test is their byte path and their clocks.
--   tools/build-app.sh tests.link.main
--   ./run.sh incognito=1 _build/tests/link.g.bin
const TERM int = 24

const MARGIN int = 4

type End = rec
  input wchan arr byte,
  output rchan arr byte,
  worker cell,
  expired int

type Path = rec near End, far End

fn connect input rchan sys.link.Message int, output wchan sys.link.Message int -> Path = {
  let a, ai = channel arr byte
  let ao, ar = channel arr byte
  let b, bi = channel arr byte
  let bo, br = channel arr byte
  let near = try spawn cell sys.link.run { input = Some input } ai ao TERM MARGIN
  let far = try spawn cell sys.link.run { output = Some output } bi bo TERM MARGIN
  Path { End { a, ar, near, 0 }, End { b, br, far, 0 } }
}

-- Delay is a function of frame identity, independent of which cell ran
-- first. Drop the first copy of selected frames. A retry gets through.
type Flight = rec due int, near bool, bytes buffer 64 byte

type Network = rec
  flights arr 64 Flight,
  lost arr 64 int,
  seed int,
  now int,
  drops int,
  answered int,
  granted int,
  data int,
  replies int,
  taken arr 6 int,
  trace int,
  replay bool,
  reversed bool,
  first int,
  cutnear bool,
  cutfar bool

global net Network

fn schedule near bool, bytes str = {
  use sys.link
  let f = try decode link.Frame bytes
  if f.kind == link.Answer then net.answered = net.now
  if near && net.cutnear || !near && net.cutfar then return
  let key = (f.seq * 131 + f.id * 17 + int (u32 f.kind) * 7) * 37 + net.seed
  if f.kind == link.Data then net.data = net.data + 1
  if f.kind == link.Taken then net.replies = net.replies + 1
  if net.replay then {
    net.trace = (net.trace * 257 + net.now) % 1000000007
    for b in bytes { net.trace = (net.trace * 257 + int b) % 1000000007 }
  }
  let slot = (f.id * 7 + int (u32 f.kind)) % 64
  if key % 5 == 0 && net.lost[slot] != key then {
    net.lost[slot] = key
    net.drops = net.drops + 1
    return
  }
  for i in 0..64 {
    if net.flights[i].due == 0 then {
      var p = Flight { due = net.now + 1 + key % 3, near = near }
      for b in bytes { push p.bytes b }
      net.flights[i] = p
      return
    }
  }
  panic "link: path overflow\n"
}

fn turn side ref End, near bool, bytes str = {
  if side.expired != 0 then return
  try send side.input (copy bytes)
  for response in side.output {
    if response.len == 0 then return
    schedule (!near) response
  }
  side.expired = net.now
}

-- Replay has a waiting consumer for every value. Let that
-- delivery finish at the current instant before advancing time.
fn advance path ref Path = {
  net.now = net.now + 1
  turn path.near true ""
  turn path.far false ""
  for i in 0..64 {
    if net.flights[i].due == net.now then {
      let p = net.flights[i]
      net.flights[i].due = 0
      let f = try decode sys.link.Frame p.bytes
      if p.near then {
        if !net.cutnear then {
          turn path.near true p.bytes
          if f.kind == sys.link.Taken && f.id < 6 && f.seq > net.taken[f.id] then net.taken[f.id] = f.seq
        }
      } else if !net.cutfar then {
        let before = net.replies
        turn path.far false p.bytes
        if f.kind == sys.link.Answer && path.far.expired == 0 && net.granted < f.seq then net.granted = f.seq
        if net.replay && f.kind == sys.link.Data then {
          if f.id == 3 then net.first = f.seq
          if f.id == 5 && net.first < f.seq then net.reversed = true
          for _ in 0..1000 {
            if net.replies != before then break
            turn path.far false "p"
          }
          assert net.replies == before + 1
        }
      }
    }
  }
}

fn ping tx wchan int, rx rchan int, done wchan bool = {
  for i in 0..1000 {
    try send tx i
    assert try recv rx == i + 1
  }
  drop tx
  for _ in rx { panic "link: extra reply\n" }
  try send done true
}

fn roundtrips seed int = {
  net = Network { seed = seed }
  let sendq, input = channel (sys.link.Message int) 1
  let output, inbox = channel (sys.link.Message int) 1
  var path = connect input output
  let tx, work = channel int
  let reply, rx = channel int
  try send sendq sys.link.Message { value = 41, tx = Some reply, rx = Some work }
  drop sendq
  for _ in 0..20 { advance path }
  var grant = try recv inbox
  assert grant.value == 41
  let a = grant.rx
  let b = grant.tx
  let _ = try spawn cell ping_pong.pong (try a) (try b)
  let finished, done = channel bool 1
  let p = spawn coro ping tx rx finished
  for _ in 0..50000 {
    advance path
    assert path.near.expired == 0 && path.far.expired == 0
    if select {
      recv done ok => ok
      default => false
    } then {
      try await p
      for _ in inbox { panic "link: duplicate grant\n" }
      assert net.drops > 0
      print "link: 1000 round trips, seed " seed "\n"
      return
    }
  }
  panic "link: stalled ping\n"
}

fn consume rx rchan int, base int -> int = {
  for i in 1..17 { assert try recv rx == base + i }
  1
}

-- Freeze time until an input is taken. Poll turns do no network work
-- of their own. The two values enter in order at the same instant.
fn inject path ref Path, tx wchan int, value int = {
  let before = net.data
  try send tx value
  for _ in 0..1000 {
    turn path.near true "p"
    if net.data != before then return
  }
  panic "link: stalled input\n"
}

fn replay seed int -> int = {
  use sys.link
  net = Network { seed = seed }
  let sendq, input = channel (link.Message int) 2
  let output, inbox = channel (link.Message int) 2
  var path = connect input output
  let a, x = channel int 1
  let b, y = channel int 1
  try send sendq link.Message { value = 10, rx = Some x }
  try send sendq link.Message { value = 20, rx = Some y }
  for _ in 0..50 { advance path }
  var one = try recv inbox
  var two = try recv inbox
  assert one.value == 10 && two.value == 20 && net.taken[0] == 2
  let left = one.rx
  let right = two.rx
  let l = spawn coro consume (try left) 100
  let r = spawn coro consume (try right) 200
  net.replay = true
  let cutstart = net.now + 5 + seed % 21
  let resume = cutstart + 3 + seed % 5
  for i in 1..17 {
    inject path (clone a) (100 + i)
    inject path (clone b) (200 + i)
    for _ in 0..50 {
      net.cutnear = net.now >= cutstart && net.now < resume
      net.cutfar = net.cutnear
      advance path
      if net.taken[3] == i && net.taken[5] == i then break
    }
    assert net.taken[3] == i && net.taken[5] == i
  }
  assert try await l == 1
  assert try await r == 1
  assert net.now > resume && net.drops > 0 && net.reversed
  net.trace
}

fn flood tx wchan int, done wchan bool -> int = {
  for i in 0..64 { try send tx i }
  try send done true
  64
}

fn drain rx rchan int, done wchan bool -> int = {
  var n = 0
  for v in rx {
    assert v == n
    n = n + 1
  }
  try send done true
  n
}

-- Leave one receiver idle past multiple retries. The other direction
-- still drains the last writer's reply and then closes.
fn pause = {
  net = Network { seed = 53 }
  let sendq, input = channel (sys.link.Message int) 1
  let output, inbox = channel (sys.link.Message int) 1
  var path = connect input output
  let data, work = channel int 16
  let reply, back = channel int 1
  try send sendq sys.link.Message { tx = Some reply, rx = Some work }
  for _ in 0..32 { advance path }
  var m = try recv inbox
  let offered = m.tx
  let tx = try offered
  let last = clone tx
  drop tx
  net.cutnear = true
  net.cutfar = true
  let finished, sent = channel bool 1
  let sender = spawn coro flood data finished
  try send last 77
  drop last
  for _ in 0..8 { advance path }
  assert !select {
    recv sent v => v
    default => false
  }
  assert !select {
    recv back _ => true
    default => false
  }
  net.cutnear = false
  net.cutfar = false
  for _ in 0..40 { advance path }
  assert try recv back == 77
  for _ in back { panic "link: duplicate reply\n" }
  assert !select {
    recv sent v => v
    default => false
  }
  let finishedreading, read = channel bool 1
  let held = m.rx
  let reader = spawn coro drain (try held) finishedreading
  for _ in 0..2000 {
    advance path
    if select {
      recv read v => v
      default => false
    } then break
  }
  assert try await reader == 64 && try await sender == 64
  assert path.near.expired == 0 && path.far.expired == 0
  print "link: pause, backpressure, 64 ordered values and last writer close\n"
}

-- Exceed the number of slots, losing some Stop replies on the way.
-- A sender discovers the last reader's drop on its next delivery.
-- Refusal of the whole offer releases both in-transit ends.
fn reuse = {
  use sys.link
  net = Network { seed = 31 }
  let sendq, input = channel (link.Message int) 1
  let output, inbox = channel (link.Message int) 1
  var path = connect input output
  for i in 0..12 {
    let tx, rx = channel int 1
    try send sendq link.Message { value = i, rx = Some rx }
    for _ in 0..30 { advance path }
    let m = try recv inbox
    assert m.value == i
    drop m
    try send tx 1
    for _ in 0..30 { advance path }
    assert !send tx 2
  }
  drop inbox
  let writer, work = channel int 1
  let reply, reader = channel int
  try send sendq link.Message { rx = Some work, tx = Some reply }
  for _ in 0..30 { advance path }
  assert !send sendq link.Message { value = 1 }
  assert !send writer 1
  if let _ = recv reader then panic "link: refused offer answered\n"
  print "link: last reader close, slot reuse and refused offer\n"
}

fn cut near bool, far bool = {
  use sys.link
  net = Network { seed = 71 }
  let sendq, input = channel (link.Message int) 1
  let output, inbox = channel (link.Message int) 1
  var path = connect input output
  let data, work = channel int 1
  let reply, back = channel int 1
  try send sendq link.Message { tx = Some reply, rx = Some work }
  for _ in 0..40 { advance path }
  var m = try recv inbox
  let a = m.tx
  let b = m.rx
  let tx = try a
  let rx = try b
  net.cutnear = near
  net.cutfar = far
  for _ in 0..3 * TERM { advance path }
  assert path.far.expired == net.granted + TERM
  assert path.near.expired == net.answered + TERM + MARGIN
  assert path.far.expired < path.near.expired
  net.cutnear = false
  net.cutfar = false
  assert !send path.near.input (copy "")
  assert !send path.far.input (copy "")
  assert !send data 1 && !send tx 2
  if let _ = recv back then panic "link: near reader open\n"
  if let _ = recv rx then panic "link: far reader open\n"
  if let _ = recv inbox then panic "link: control open\n"
  assert !send sendq link.Message { value = 1 }
}

fn main = {
  let trace = replay 17
  assert trace == replay 17
  assert trace != replay 29
  print "link: seeded replay " trace "\n"
  pause ()
  reuse ()
  cut true true
  cut true false
  cut false true
  print "link: both cuts and each one-way cut expired far first\n"
  roundtrips 17
  print "link: ok\n"
}
