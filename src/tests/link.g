-- Two real link cells. The test is their byte path and their clocks.
--   tools/build-app.sh tests.link.main
--   ./run.sh incognito=1 _build/tests/link.g.bin
-- run: link: 4000 byte records after a lost prefix
-- run: link: every lane delivered tails under queue pressure
-- run: link: startup offers, prefilled reader and live traffic in order
-- run: link: seeded replay 677913203
-- run: link: pause, backpressure, 64 ordered values and last writer close
-- run: link: reply on direction 28 after 2 attempts
-- run: link: last reader close, slot reuse and refused offer
-- run: link: control close releases a ninth offer and leaves accepted ends live
-- run: link: both cuts and each one-way cut expired far first
-- run: link: 1000 round trips, seed 17
-- run: link: ok
const TERM int = 24

const MARGIN int = 4

type End = rec
  input wchan arr byte,
  output rchan arr byte,
  worker cell,
  expired int

type Path = rec near End, far End

fn connect output wchan sys.link.Delivery H T, inbox rchan sys.link.Delivery H T -> Path, wchan sys.link.Offer H T, sys.link.Reader (sys.link.Delivery H T) = {
  let offers, input0 = channel (sys.link.Offer H T) 2
  let path, rx = start output inbox input0
  path, offers, rx
}

fn start output wchan sys.link.Delivery H T, inbox rchan sys.link.Delivery H T, input0 rchan sys.link.Offer H T -> Path, sys.link.Reader (sys.link.Delivery H T) = {
  let held, gone = channel bool
  let a, ai = channel arr byte
  let ao, ar = channel arr byte
  let b, bi = channel arr byte
  let bo, br = channel arr byte
  let near = try spawn cell sys.link.run { input = Some input0 } ai ao TERM MARGIN
  let far = try spawn cell sys.link.run { output = Some output, gone = Some gone } bi bo TERM MARGIN
  Path { End { a, ar, near, 0 }, End { b, br, far, 0 } }, sys.link.Reader { inbox, held }
}

-- Delay is a function of frame identity, independent of which cell ran
-- first. Drop the first copy of selected frames. A retry gets through.
type Flight = rec due int, near bool, bytes buffer 4000 byte

-- The tests issue at most 15 offers (wire ids through 31). Keep a
-- separate sequence for each destination, wire id and frame kind.
-- Initial sends run in order. A retry below the high water mark gets through.
type Loss = rec near arr 9 int, far arr 9 int

type Network = rec
  flights arr 64 Flight,
  lost arr 32 Loss,
  seed int,
  now int,
  drops int,
  answered int,
  granted int,
  data int,
  replies int,
  taken arr 6 int,
  accepted int,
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
  if key % 5 == 0 then {
    let kind = int (u32 f.kind)
    let last = if near then net.lost[f.id].near[kind] else net.lost[f.id].far[kind]
    if f.seq > last then {
      if near then net.lost[f.id].near[kind] = f.seq else net.lost[f.id].far[kind] = f.seq
      net.drops = net.drops + 1
      return
    }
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

fn pong input sys.link.Reader int, tx wchan int = ping_pong.pong (clone input.data) tx

fn ping tx wchan int, rx sys.link.Reader int, done wchan bool = {
  for i in 0..1000 {
    try send tx i
    assert try recv rx.data == i + 1
  }
  drop tx
  for _ in rx.data { panic "link: extra reply\n" }
  try send done true
}

fn roundtrips seed int = {
  net = Network { seed = seed }
  let output, input = channel (sys.link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  let tx, work = channel int
  let grantmsg, rx = sys.link.request 41 work
  try send sendq grantmsg
  drop sendq
  for _ in 0..20 { advance path }
  var grant = try recv inbox.data
  assert grant.value == 41
  let a = sys.link.reader grant
  let b = grant.tx
  let _ = try spawn cell pong a (try b)
  let finished, done = channel bool 1
  let p = spawn coro ping tx rx finished
  for _ in 0..50000 {
    advance path
    assert path.near.expired == 0 && path.far.expired == 0
    if select {
      recv done ok => try ok
      default => false
    } then {
      try await p
      for _ in inbox.data { panic "link: duplicate grant\n" }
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
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  let a, x = channel int 1
  let b, y = channel int 1
  try send sendq link.Offer { value = 10, rx = Some x }
  try send sendq link.Offer { value = 20, rx = Some y }
  for _ in 0..50 { advance path }
  var one = try recv inbox.data
  var two = try recv inbox.data
  assert one.value == 10 && two.value == 20 && net.taken[0] == 2
  let first = link.reader one
  let second = link.reader two
  let l = spawn coro consume (clone first.data) 100
  let r = spawn coro consume (clone second.data) 200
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
  for i in 0..64 {
    try send tx i
    net.accepted = i + 1
  }
  try send done true
  64
}

fn drain rx sys.link.Reader int, done wchan bool -> int = {
  var n = 0
  for v in rx.data {
    assert v == n
    n = n + 1
  }
  try send done true
  n
}

fn replies tx wchan int = {
  let last = clone tx
  try send tx 76
  drop tx
  try send last 77
}

-- Leave one receiver idle past multiple retries. The other direction
-- still drains the last writer's reply and then closes.
-- No room at the destination. Even after retries the fifth value
-- must stay with the sender or in its own Channel buffer.
fn pause = {
  use sys.link
  net = Network { seed = 53 }
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  let data, work = channel int 16
  let grantmsg, back = link.request 41 work
  try send sendq grantmsg
  for _ in 0..32 { advance path }
  var m = try recv inbox.data
  let offered = m.tx
  let tx = try offered
  net.cutnear = true
  net.cutfar = true
  let finished, sent = channel bool 1
  let sender = spawn coro flood data finished
  let pair = spawn coro replies tx
  for _ in 0..8 { advance path }
  assert !select {
    recv sent v => try v
    default => false
  }
  assert !select {
    recv back.data _ => true
    default => false
  }
  net.cutnear = false
  net.cutfar = false
  for _ in 0..40 { advance path }
  assert try recv back.data == 76
  for _ in 0..40 { advance path }
  assert try recv back.data == 77
  try await pair
  for _ in back.data { panic "link: duplicate reply\n" }
  assert !select {
    recv sent v => try v
    default => false
  }
  assert net.accepted == 16 + link.WINDOW && net.taken[3] == 0
  let finishedreading, read = channel bool 1
  let held = link.reader m
  let reader = spawn coro drain held finishedreading
  for _ in 0..2000 {
    advance path
    if select {
      recv read v => try v
      default => false
    } then break
  }
  assert try await reader == 64 && try await sender == 64
  assert path.near.expired == 0 && path.far.expired == 0
  print "link: pause, backpressure, 64 ordered values and last writer close\n"
}

-- Exceed the number of slots, losing some Stop replies on the way.
-- Keep each sender idle until the drop has crossed the link.
-- On offer 14, seed 17 drops Data(28,1). A dropped Ask used to erase
-- the record of that drop between every two attempts.
-- Refusal of the whole offer releases both in-transit ends.
fn reuse = {
  use sys.link
  net = Network { seed = 17 }
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  for i in 0..13 {
    let tx, rx = channel int 1
    try send sendq link.Offer { value = i, rx = Some rx }
    for _ in 0..30 { advance path }
    let m = try recv inbox.data
    assert m.value == i
    drop m
    for _ in 0..30 { advance path }
    assert !send tx 2
  }
  let jobs, queries = channel int
  let request, back = link.request 14 queries
  try send sendq request
  for _ in 0..30 { advance path }
  var delivered = try recv inbox.data
  let offered = delivered.tx
  let reply = try offered
  let before = net.data
  try send reply 42
  var received = false
  for _ in 0..100 {
    advance path
    if select {
      recv back.data v => try v == 42
      default => false
    } then {
      received = true
      break
    }
  }
  assert path.near.expired == 0 && path.far.expired == 0
  assert received && net.data - before == 2
  print "link: reply on direction 28 after " (net.data - before) " attempts\n"
  drop jobs
  drop inbox
  let writer, work = channel int 1
  let grantmsg, reader = link.request 41 work
  try send sendq grantmsg
  for _ in 0..30 { advance path }
  assert !send sendq link.Offer { value = 1 }
  assert !send writer 1
  if let _ = recv reader.data then panic "link: refused offer answered\n"
  print "link: last reader close, slot reuse and refused offer\n"
}

-- All eight directions stay open when the first Channel closes. No
-- credit is available for the ninth, even to discover the refusal.
fn full = {
  use sys.link
  net = Network { seed = 19 }
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  var writers = arr 8 opt wchan int
  var readers = arr 8 opt (link.Reader int)
  for i in 0..8 {
    let tx, rx = channel int 1
    writers[i] = Some tx
    try send sendq link.Offer { value = i, rx = Some rx }
    for _ in 0..30 { advance path }
    var msg = try recv inbox.data
    assert msg.value == i
    readers[i] = Some (link.reader msg)
  }
  let ninth, work = channel int 1
  try send sendq link.Offer { rx = Some work }
  for _ in 0..5 { advance path }
  drop inbox
  for _ in 0..30 { advance path }
  assert !send ninth 1
  assert !send sendq link.Offer { }
  let first = writers[0]
  let last = readers[0]
  let tx = try first
  let rx = try last
  try send tx 88
  for _ in 0..30 { advance path }
  assert try recv rx.data == 88
  print "link: control close releases a ninth offer and leaves accepted ends live\n"
}

-- Lose the acknowledgement of a delivered offer. The subsequent Stop
-- carries the next expected sequence and must preserve the accepted end.
fn losttaken = {
  use sys.link
  net = Network { seed = 13, cutnear = true }
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  let tx, work = channel int 1
  try send sendq link.Offer { rx = Some work }
  for _ in 0..11 { advance path }
  var msg = try recv inbox.data
  let rx = link.reader msg
  drop inbox
  for _ in 0..2 { advance path }
  net.cutnear = false
  for _ in 0..30 { advance path }
  assert net.taken[0] == 0
  assert !send sendq link.Offer { }
  try send tx 42
  for _ in 0..30 { advance path }
  assert try recv rx.data == 42
}

fn cut near bool, far bool = {
  use sys.link
  net = Network { seed = 71 }
  let output, input = channel (link.Delivery int int) 2
  var path, sendq, inbox = connect output input
  let data, work = channel int 1
  let grantmsg, back = link.request 41 work
  try send sendq grantmsg
  for _ in 0..40 { advance path }
  var m = try recv inbox.data
  let a = m.tx
  let rx = link.reader m
  let tx = try a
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
  if let _ = recv back.data then panic "link: near reader open\n"
  if let _ = recv rx.data then panic "link: far reader open\n"
  if let _ = recv inbox.data then panic "link: control open\n"
  assert !send sendq link.Offer { value = 1 }
}

type Big = rec payload arr 3952 byte

-- Send three offers before the first poll. Only one may arrive.
-- Then transfer a reader whose second arrival cannot fit beside the
-- first in the runtime's one-page stash. Neither may block Taken.
-- Fill Channel 0 before its reader belongs to the link cell.
fn prefilled = {
  use sys.link
  net = Network { seed = 17 }
  let output, input = channel (link.Delivery Big Big) 2
  let sendq, input0 = channel (link.Offer Big Big) 2
  var value = Big { }
  for i in 1..3 {
    value.payload[3951] = byte i
    try send sendq link.Offer { value = value }
  }
  var path, inbox = start output input input0
  value.payload[3951] = 3
  try send sendq link.Offer { value = value }
  for i in 1..4 {
    for _ in 0..40 { advance path }
    let initial = try recv inbox.data
    assert int initial.value.payload[3951] == i
  }
  let tx, work = channel Big 2
  value.payload[3951] = 41
  try send tx value
  value.payload[3951] = 42
  try send tx value
  let grant, back = link.request value work
  try send sendq grant
  for _ in 0..40 { advance path }
  var m = try recv inbox.data
  assert m.value.payload[3951] == 42
  let rx = link.reader m
  value.payload[3951] = 43
  try send tx value
  for i in 41..44 {
    for _ in 0..40 { advance path }
    let v = try recv rx.data
    assert int v.payload[3951] == i
  }
  let reply = m.tx
  value.payload[3951] = 44
  try send (try reply) value
  for _ in 0..40 { advance path }
  let answer = try recv back.data
  assert answer.payload[3951] == 44
  assert path.near.expired == 0 && path.far.expired == 0
  print "link: startup offers, prefilled reader and live traffic in order\n"
}

-- Opening metadata and the payload need not have the same shape.
-- Seed 23 loses the first Prefix on lane 3. Tail alone earns no credit.
fn parts = {
  net = Network { seed = 23 }
  let output, input = channel (sys.link.Delivery int (arr 4000 byte)) 1
  var path, sendq, inbox = connect output input
  let tx, work = channel arr 4000 byte 2
  let grant, back = sys.link.request 7 work
  try send sendq grant
  var value = arr 4000 byte
  for i in 1..3 {
    value[0] = byte i
    value[3999] = byte (10 + i)
    try send tx value
  }
  for _ in 0..40 { advance path }
  var m = try recv inbox.data
  let rx = sys.link.reader m
  for i in 1..3 {
    for _ in 0..40 { advance path }
    let v = try recv rx.data
    assert int v[0] == i && int v[3999] == 10 + i
  }
  assert net.lost[3].far[7] == 1
  drop back
  print "link: 4000 byte records after a lost prefix\n"
}

-- Only drain on command. Cross the cell boundary so that flush sees
-- the same four slots and nonblocking sends as the AP path.
fn drainframes frames rchan arr byte, commands rchan int, back wchan int = {
  for limit in commands {
    for _ in 0..limit {
      select {
        recv frames message => {
          let bytes = try message
          let f = try decode sys.link.Frame bytes
          if f.kind == sys.link.Tail then try send back f.id
        }
        default => break
      }
    }
    try send back 0
  }
}

-- Either free just one slot per turn or offset the last lane by
-- one tick so it competes with the first four on every retry.
fn pressure port sys.link.Port int (arr byte), slow bool = {
  use sys.link
  var p = port
  let done, _ = channel int
  let out, frames = channel arr byte 4
  let advance, commands = channel int
  let back, responses = channel int
  let consumer = try spawn cell drainframes frames commands back
  var s = link.State { output = p.output, done = done, out = out, realtime = true, retry = (if slow then 1 else 5) }
  let end = if slow then 2 else 6
  let big = arr 4000 byte
  for i in 1..end {
    s.lanes[i] = link.Lane { live = true, reader = true, id = i * 2, seq = 1 }
    link.retain s i { kind = link.Data, id = i * 2, seq = 1, body = encode (copy big[0..4000]) }
  }
  if slow then {
    for i in 1..5 { link.reply s link.Taken i 1 }
    s.now = 1
    link.renew s
    assert s.nextask == 0
    try send advance 1
    assert try recv responses == 0
    s.now = 2
    link.renew s
    assert s.nextask == 2 + int 2sec
    s.near = true
    link.receive s { kind = link.Ask, seq = 1 } { data => Some (copy data) }
    assert s.answerdue && s.deadline == 0
    try send advance 1
    assert try recv responses == 0
    s.now = 3
    link.renew s
    assert !s.answerdue && s.deadline == 3
    try send advance 1
    assert try recv responses == 0
  } else s.lanes[5].records[1].next = 1
  var tails = arr 6 int
  for i in 0..40 {
    s.now = if slow then i + 4 else i
    if slow && i % 4 == 3 then link.reply s link.Ask 0 i
    link.flush s
    try send advance (if slow then 1 else 4)
    loop {
      let id = try recv responses
      if id == 0 then break
      tails[id / 2] = tails[id / 2] + 1
    }
  }
  for i in 1..end { assert tails[i] >= 2 }
  drop consumer
}

-- A paused guest sees only a millisecond pass before the runner
-- corrects its wall time. A subsequent correction cannot undo sleep.
-- Three two-second stalls inside the read must not eat the margin.
fn main = {
  use sys.link
  let start = monotime ()
  var clock = link.Clock { last = start }
  let wake = start + 1ms
  let reset = wake + 2sec
  assert link.sample clock wake (int 31sec) wake == int 31sec
  assert link.sample clock reset 0 reset == int 33sec
  assert link.sample clock (reset + 1ms) (int 30sec) (reset + 1ms) == int 63sec
  var delayed = link.Clock { last = start }
  for i in 1..4 {
    let now = start + i * 6sec
    assert link.sample delayed (now - 2sec) (int (i * 6sec)) now == int (i * 6sec)
    assert link.sample delayed now (int (i * 6sec)) now == int (i * 6sec)
  }
  assert link.sample delayed (start + 29sec) (int 29sec) (start + 29sec) == int 29sec
  var rollback = link.Clock { last = start, wall = int 100sec }
  let late = start + 9sec
  assert link.sample rollback (start + 1sec) (int 9sec) late == int 9sec
  assert link.sample rollback late (int 36sec) late == int 36sec
  parts ()
  pressure { } true
  pressure { } false
  print "link: every lane delivered tails under queue pressure\n"
  prefilled ()
  let trace = replay 17
  assert trace == replay 17
  assert trace != replay 29
  print "link: seeded replay " trace "\n"
  pause ()
  reuse ()
  full ()
  losttaken ()
  cut true true
  cut true false
  cut false true
  print "link: both cuts and each one-way cut expired far first\n"
  roundtrips 17
  print "link: ok\n"
}
