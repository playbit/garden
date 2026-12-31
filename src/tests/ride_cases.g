-- tests.ride_cases: a request that shares its doorbell with the wait for
-- its reply (lang/native/coro.c transmit, lang/crtbedrock/send.c) must not
-- lose the send's result, a sibling's turn, a timer or an alias's message.
-- Each case hangs or fails an assertion if the cell sleeps wrongly.
-- run: ride_cases: ok

type Ask = rec n int, half bool

fn main = {
  alongside ()
  timed ()
  refused ()
  closed ()
  silent true
  silent false
  ordered ()
  shared false
  shared true
  kept ()
  gifts ()
  lost ()
  kinds ()
  waited ()
  leave ()
  print "ride_cases: ok\n"
}

fn double q rchan int, r wchan int = { for v in q { try send r (v * 2) } }

fn pause ms int = {
  let t0 = cpuTicks ()
  while (cpuTicks () - t0) * 1000 < ms * cpuHz () { }
}

-- A sibling that only yields never rings a doorbell for anybody.
fn alongside = {
  let q, qr = channel int
  let r, rr = channel int
  let _ = try spawn cell double qr r
  let stop, done = channel bool 1
  let spin = spawn coro spinner done
  var sum = 0
  for i in 0..50 {
    try send q i
    sum = sum + try recv rr
  }
  assert sum == 2450
  try send stop true
  assert try await spin > 0
}

fn spinner done rchan bool -> int = {
  var turns = 0
  loop {
    select {
      recv done _ => return turns
      default => turns = turns + 1
    }
    yield ()
  }
}

-- The peer answers once the sibling's timers have all gone off. A wait that
-- sleeps past them never ends.
fn timed = {
  let q, qr = channel int
  let r, rr = channel int
  let due, rung = channel int
  let _ = try spawn cell slow qr rung r
  let ticks = spawn coro ticker due
  yield ()
  try send q 21
  assert try recv rr == 42
  try await ticks
}

fn ticker due wchan int = {
  for _ in 0..3 { std.time.sleep 5ms }
  try send due 1
}

fn slow q rchan int, rung rchan int, r wchan int = {
  let v = try recv q
  let _ = try recv rung
  try send r (v * 2)
}

-- Nobody receives on q any more, while the reply channel stays open. The
-- send must return false instead of sleeping for a reply.
fn refused = {
  let q, qr = channel int
  let r, rr = channel int
  let gate, open = channel int
  let s, sr = channel int
  let _ = try spawn cell deaf qr r open s
  assert try recv sr == 1
  assert ask q rr 1 == -1
  try send gate 1
}

fn deaf q rchan int, r wchan int, open rchan int, s wchan int = {
  drop q
  try send s 1
  let _ = try recv open
  drop r
}

fn ask q wchan int, r rchan int, v int -> int = {
  if send q v then {
    if let x = recv r then return x
    return -2
  }
  -1
}

-- The send is pending when the last receiver goes. The peer starts to count
-- only when the first send is in, however late that is.
fn closed = {
  let q, qr = channel int 1
  let r, rr = channel int
  let gate, open = channel int
  let _ = try spawn cell leaver qr r open
  try send q 1
  try send gate 0
  assert ask q rr 2 == -1
  try send gate 1
}

type One = rec n int
type Two = rec n int, m int
type End = rec n int, back wchan int

-- The first reply on a channel arrives inside the send's doorbell while
-- another coroutine waits in a select. How to keep it is known only at the
-- receive. A channel that takes the place of a finished one must not show
-- the old one's message.
fn waited = {
  let stop, done = channel int
  let w = spawn coro chooser done
  yield ()
  for v in 1..4 {
    let q, qr = channel int
    let r, rr = channel One
    let _ = try spawn cell ones qr r
    try send q v
    let x = try recv rr
    assert x.n == v
  }
  let q, qr = channel int
  let r, rr = channel Two
  let _ = try spawn cell twos qr r
  try send q 5
  let two = try recv rr
  assert two.n == 5 && two.m == 10
  let a, ar = channel int
  let b, br = channel End
  let _ = try spawn cell ends ar b
  try send a 6
  let end = try recv br
  try send end.back 3
  assert end.n == 6
  let again = try recv br
  assert again.n == 3
  let c, cr = channel int
  let d, dr = channel arr byte
  let _ = try spawn cell letters cr d
  try send c 7
  let text = try recv dr
  assert text.len == 7 && text[6] == 103
  try send stop 1
  assert try await w == 1
}

fn chooser done rchan int -> int = select {
  recv done v => try v
  until (monotime () + 20sec) => -1
}

fn ones q rchan int, r wchan One = { for v in q { try send r One { v } } }
fn twos q rchan int, r wchan Two = { for v in q { try send r Two { v, v * 2 } } }

fn ends q rchan int, r wchan End = {
  for v in q {
    let back, heard = channel int
    try send r End { v, back }
    let n = try recv heard
    let spare, _ = channel int
    try send r End { n, spare }
  }
}

fn letters q rchan int, r wchan arr byte = { for v in q { try send r (copy "abcdefghi"[0..v]) } }

fn leaver q rchan int, r wchan int, open rchan int = {
  let _ = try recv open
  pause 30
  drop q
  let _ = try recv open
  drop r
}

-- The reply channel closes before the request goes or instead of a reply.
fn silent early bool = {
  let q, qr = channel int
  let r, rr = channel int
  let _ = try spawn cell mute qr r early
  pause 5
  assert ask q rr 3 == -2
}

fn mute q rchan int, r wchan int, early bool = {
  if early then drop r else {
    let _ = try recv q
    drop r
  }
  for _ in q { }
}

-- Several sends before the one that rides keep their order.
fn ordered = {
  let q, qr = channel int 2
  let r, rr = channel int
  let _ = try spawn cell checker qr r
  for i in 0..20 {
    try send q (i * 3)
    try send q (i * 3 + 1)
    try send q (i * 3 + 2)
    assert try recv rr == i
  }
}

fn checker q rchan int, r wchan int = {
  for i in 0..20 {
    for j in 0..3 { assert try recv q == i * 3 + j }
    try send r i
  }
}

-- Another coroutine already waits for a message of the same receiver,
-- under the same handle or under one that came back from another cell.
-- The second request finds its peer waiting, so the pull behind it asks
-- for what the other coroutine has. The peer answers both 20 ms later.
fn shared returned bool = {
  let q, qr = channel int
  let r, rr = channel int
  let give, get = channel rchan int 1
  let _ = try spawn cell giveback (clone rr) give
  let alias = try recv get
  let _ = try spawn cell pairs qr r
  for i in 1..4 {
    let other = spawn coro one (if returned then clone alias else clone rr)
    yield ()
    try send q i
    pause 5
    try send q (i * 2)
    let v = try recv rr
    assert v + try await other == i * 6
  }
}

fn giveback r rchan int, give wchan rchan int = { try send give r }
fn one r rchan int -> int = try recv r

fn pairs q rchan int, r wchan int = {
  for a in q {
    let b = try recv q
    pause 20
    try send r (a * 2)
    try send r (b * 2)
  }
}

-- The first reply arrives while a select that waits for it takes its other
-- arm, so the runtime keeps it. The second request gets no reply. On a
-- busy machine the reply can come before main goes on, so try again then.
-- It can also come late, and the buffer keeps the replier from waiting.
fn kept = {
  let q, qr = channel int
  let r, rr = channel int 1
  let _ = try spawn cell positive qr r
  for _ in 0..50 {
    let open, gate = channel int
    let chosen = spawn coro choose (clone rr) gate
    yield ()
    try send q 4
    pause 5
    if send open 1 && try await chosen == 1 then {
      try send q 0
      assert try recv rr == 8
      return
    }
  }
  panic "the reply always came first\n"
}

fn choose r rchan int, gate rchan int -> int = select {
  recv r _ => 0
  recv gate v => try v
}

fn positive q rchan int, r wchan int = for n in q {
  if n > 0 then {
    pause 1
    try send r (n * 2)
  }
}

fn gifts = {
  let q, qr = channel cap Memory
  let r, rr = channel int
  let _ = try spawn cell sizes qr r
  for i in 1..5 {
    try send q (try memcreate (i * 4096))
    assert try recv rr == i * 4096
  }
}

fn sizes q rchan cap Memory, r wchan int = { for m in q { try send r (memsize m) } }

-- A losing select leaves a pull on the reply channel. A reply that came
-- for it is still the next message.
fn lost = {
  let q, qr = channel int
  let r, rr = channel int 2
  let _ = try spawn cell double qr r
  for i in 0..20 {
    select {
      recv rr _ => panic "ride_cases: a reply to nothing\n"
      until (monotime () + 200us) => { }
    }
    try send q i
    if i % 2 == 1 then std.time.sleep 100us
    try send q 100
    assert try recv rr == i * 2
    assert try recv rr == 200
  }
}

fn kinds = {
  let q, qr = channel Ask
  let r, rr = channel arr byte
  let _ = try spawn cell speller qr r
  for i in 0..20 {
    try send q Ask { i, i % 2 == 0 }
    let b = try recv rr
    assert b.len == (if i % 2 == 0 then i / 2 else i)
  }
}

fn speller q rchan Ask, r wchan arr byte = {
  for a in q {
    var b = buffer byte
    for i in 0..(if a.half then a.n / 2 else a.n) { push b (byte i) }
    try send r (copy b[0..b.len])
  }
}

-- A cell that ends right after its send has nothing left to say.
fn leave = {
  let r, rr = channel int 1
  let _ = try spawn cell parting r
  assert try recv rr == 7
  if let _ = recv rr then panic "ride_cases: a second value\n"
}

fn parting r wchan int = { try send r 7 }
