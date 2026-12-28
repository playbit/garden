-- tests.select_malformed: a select whose arm gets a malformed message
-- drops the message, closes what came with it and chooses again among
-- the same operands (docs/lang.md 4). A child sends the messages, each
-- with a writer beside it, and waits for the writer to close before it
-- goes on. A message kept by its receiver stops the test.
--   ./run.sh incognito=1 _build/tests/select_malformed.g.bin
-- run: select_malformed: bool record handle text points bytes end word watched answers queued shared floods beside packets

type Pair = rec n int, ok bool
type Ask = rec n int, reply opt wchan int
type Text = rec text str, reply wchan int
type Point = rec x u16, y u16

-- Six in a row at each go. No type here accepts these bytes with a
-- writer, whatever their number. A tick says that all six are gone.
fn feed out wchan T, tick wchan int, turn rchan int = {
  var junk = arr 48 byte
  for i in 0..junk.len { junk[i] = 255 }
  for step in turn {
    for n in 0..6 {
      let reply, closed = channel int
      try sendraw out junk[0..(if n == 0 then 3 else 8 + n * 8)] reply
      if let _ = recv closed then panic "unexpected answer"
    }
    if step == 3 then break
    if step != 1 then try send tick 7
  }
}

-- The first select waits, and the tick follows the last malformed
-- message. The second has only its timer. Then a default is chosen past
-- a message already queued, and the child's end while the channel stays
-- open. The two sends can never be chosen, and each losing offer drops
-- its clone once. A well-formed message still arrives. Last, the
-- reader's only writer sends malformed messages and closes.
fn check good T, name str = {
  let out, rx = channel T 2
  let tick, tock = channel int 1
  let start, turn = channel int 1
  let child = try spawn cell feed (clone out) (clone tick) turn
  let full, held = channel int 1
  try send full 0
  let ends, kept = channel wchan int 1
  let filler, _ = channel int
  try send ends filler
  let mine, closed = channel int
  var timers = 0
  var sends = 0
  for step in 0..4 {
    try send start step
    if step == 2 then {
      while !select {
        recv rx v => {
          if let _ = v then panic "accepted"
          panic "closed"
        }
        recv tock _ => true
        default => false
      } {
        let _ = select { until (monotime () + 100us) => 0 }
      }
      continue
    }
    let wait = if step == 1 then 20ms else 60sec
    let chosen = select {
      send full {
        sends = sends + 1
        1
      } _ => panic "sent"
      recv rx v => if let _ = v then 5 else 6
      send ends (clone mine) _ => panic "sent an end"
      recv tock n => {
        assert try n == 7
        0
      }
      until {
        timers = timers + 1
        monotime () + wait
      } => 1
      await child code => {
        assert try code == 0
        3
      }
    }
    assert chosen == step
  }
  assert timers == 3 && sends == 3
  drop mine
  if let _ = recv closed then panic "end"
  try send out good
  select {
    recv rx v => if let _ = v then { } else panic "closed"
    until (monotime () + 60sec) => panic "missed a message"
  }
  let again, once = channel int 1
  let last = try spawn cell feed out tick once
  try send again 3
  select {
    recv rx v => if let _ = v then panic "accepted"
    until (monotime () + 60sec) => panic "missed the close"
  }
  assert try await last == 0
  drop held
  drop kept
  print " " name
}

-- A reader watched by valid ends with None instead, once for each
-- malformed message, then receives again.
fn watch good T = {
  let out, input = channel T 2
  var rx = input
  let tick, tock = channel int 1
  let start, turn = channel int 1
  let child = try spawn cell feed (clone out) tick turn
  assert std.mailbox.valid rx
  try send start 3
  for _ in 0..6 {
    select {
      recv rx v => if let _ = v then panic "accepted"
      until (monotime () + 60sec) => panic "missed a malformed message"
    }
    assert !std.mailbox.valid rx
  }
  assert try await child == 0
  try send out good
  select {
    recv rx v => if let _ = v then { } else panic "refused"
    until (monotime () + 60sec) => panic "missed a message"
  }
  assert std.mailbox.valid rx
  if let _ = recv tock then panic "tick"
}

-- A malformed word arrives on the pull that goes with the request, and a
-- good one is queued behind it. A watched reader hears of the first
-- before it receives the second, in a receive and in a select.
fn answers = {
  let ask, asks = channel int 1
  let reply, input = channel int 2
  var replies = input
  let last, quiet = channel int 1
  let peer = try spawn cell garble asks reply last
  assert std.mailbox.valid replies
  for n in 0..100 {
    try send ask n
    if let _ = recv replies then panic "accepted"
    assert !std.mailbox.valid replies
    assert try recv replies == n
  }
  for n in 0..100 {
    try send ask n
    select {
      recv replies v => if let _ = v then panic "accepted"
      recv quiet _ => panic "quiet"
      until (monotime () + 60sec) => panic "missed a malformed message"
    }
    assert !std.mailbox.valid replies
    assert try recv replies == n
  }
  drop ask
  assert try recv quiet == 1
  assert try await peer == 0
}

fn garble asks rchan int, reply wchan int, last wchan int = {
  let junk = arr 9 byte
  for n in asks {
    try sendraw reply junk[0..9] None
    try send reply n
  }
  try send last 1
}

-- The malformed word is still in Bedrock when a watched reader looks, so
-- the look itself brings it in. Nothing comes after it to wake a reader
-- which goes to sleep on it, or to correct a default chosen over it.
fn queued = {
  let out, input = channel int 2
  var words = input
  let tick, tock = channel int 1
  let start, turn = channel int 1
  let peer = try spawn cell stray out tick turn
  assert std.mailbox.valid words
  for step in 0..2 {
    try send start step
    let _ = try recv tock
    if step == 0 then {
      if let _ = recv words then panic "accepted"
    } else select {
      recv words v => if let _ = v then panic "accepted"
      default => panic "missed a malformed message"
    }
    assert !std.mailbox.valid words
  }
  drop start
  assert try await peer == 0
}

fn stray out wchan int, tick wchan int, turn rchan int = {
  let junk = arr 3 byte
  for step in turn {
    try sendraw out junk[0..3] None
    try send tick step
  }
}

-- Two selects share a watched reader. One keeps a pull for it, so the
-- malformed word can come in while the other polls its later arm. The
-- peer sends the next word only when this one is known.
fn shared = {
  let out, input = channel int 2
  var words = input
  let later, hints = channel int 2
  let known, acks = channel int 2
  let stop, stopped = channel int 1
  let peer = try spawn cell hint out later acks
  let other = spawn coro linger (clone words) stopped
  assert std.mailbox.valid words
  var bad = 0
  var good = 0
  while bad < 400 {
    let chosen = select {
      recv words v => if let _ = v then panic "accepted" else 0
      recv hints n => {
        let _ = try n
        1
      }
      until (monotime () + 60sec) => panic "missed a malformed message"
    }
    if chosen == 0 then {
      assert !std.mailbox.valid words
      bad = bad + 1
      try send known 1
    } else good = good + 1
  }
  while good < 400 {
    let _ = try recv hints
    good = good + 1
  }
  try send stop 1
  try await other
  assert try await peer == 0
}

fn hint out wchan int, later wchan int, acks rchan int = {
  let junk = arr 3 byte
  for n in 0..400 {
    try send later n
    let t0 = cpuTicks ()
    while (cpuTicks () - t0) * 1000000 < n % 80 * cpuHz () { }
    try sendraw out junk[0..3] None
    let _ = try recv acks
  }
}

fn linger words rchan int, stopped rchan int = loop {
  select {
    recv stopped _ => return
    recv words _ => { }
  }
  select { until (monotime () + 20us) => { } }
}

-- Three peers keep a channel each full of malformed messages, and a
-- select waits on every channel. The task beside them must still get its
-- turn after a yield, and its timers. The peers count the messages taken
-- meanwhile, which is a few for each yield and some thousands in 20 ms.
-- A runtime that starves the task takes them until its luck changes.
-- The first argument only says which type the channels carry.
fn floods good T, timers bool = {
  let count, counts = channel int 3
  let halt, halted = channel int
  let stop, stopped = channel int
  let a, ar = channel T 16
  let b, br = channel T 16
  let c, cr = channel T 16
  let one = try spawn cell flood a (clone halted) (clone count)
  let two = try spawn cell flood b (clone halted) (clone count)
  let three = try spawn cell flood c halted count
  select { until (monotime () + 5ms) => { } }
  let beside = spawn coro turns stop timers
  let first = spawn coro refuse ar (clone stopped)
  let second = spawn coro refuse br (clone stopped)
  refuse cr stopped
  try await first
  try await second
  try await beside
  drop halt
  var taken = 0
  for _ in 0..3 { taken = taken + try recv counts }
  assert try await one == 0 && try await two == 0 && try await three == 0
  assert taken < (if timers then 100000 else 3000)
}

fn turns stop wchan int, timers bool = {
  if timers then {
    for _ in 0..20 { select { until (monotime () + 1ms) => { } } }
  } else for _ in 0..200 {
    yield ()
  }
  drop stop
}

fn refuse input rchan T, stopped rchan int = select {
  recv input v => if let _ = v then panic "accepted" else panic "closed"
  recv stopped _ => { }
}

fn flood out wchan T, halted rchan int, count wchan int = {
  let junk = arr 3 byte
  var n = 0
  loop {
    while sendraw out junk[0..3] None { n = n + 1 }
    select {
      recv halted _ => break
      default => { }
    }
  }
  try send count n
}

-- Each request shares its doorbell with the wait for its reply, and a
-- malformed message for a sibling's select comes in between. Half the
-- time the reply waits until the sibling has dropped the message. Then
-- the sibling takes its other arm or a well-formed message.
fn beside = {
  for turn in 0..3 {
    let out, input = channel Pair 2
    let ask, asks = channel int 1
    let reply, replies = channel Pair 1
    let stop, stopped = channel int 1
    let peer = try spawn cell meddle (clone out) asks reply
    let other = spawn coro choose input stopped
    yield ()
    for n in 0..20 {
      try send ask n
      let got = try recv replies
      assert got.n == n && got.ok
    }
    drop ask
    assert try await peer == 0
    if turn == 1 then try send stop 1 else try send out Pair { 7, true }
    assert try await other == (if turn == 1 then -1 else 7)
  }
}

fn choose input rchan Pair, stopped rchan int -> int = select {
  recv input v => (try v).n
  recv stopped _ => -1
  until (monotime () + 60sec) => -2
}

fn meddle out wchan Pair, asks rchan int, reply wchan Pair = {
  var junk = arr 24 byte
  for i in 0..junk.len { junk[i] = 255 }
  for n in asks {
    let held, closed = channel int
    try sendraw out junk held
    if n % 2 == 0 then if let _ = recv closed then panic "unexpected answer"
    try send reply Pair { n, true }
    if n % 2 == 1 then if let _ = recv closed then panic "unexpected answer"
  }
}

-- The two views of one port, for a channel which carries raw messages
-- both ways. The bytes are those of a sending handle in a record.
type Port = rec tx opt wchan arr byte

type Offer = rec zero arr 2 u64, port opt cap Mailbox

fn junk port cap Mailbox, tick wchan int, turn rchan int = {
  let tx, rx = std.mailbox.split arr byte port
  drop rx
  let bytes = arr 4000 byte
  for step in turn {
    for n in 0..6 {
      let reply, closed = channel int
      try sendraw tx bytes[0..n * 700 + 1] reply
      if let _ = recv closed then panic "unexpected answer"
    }
    if step == 0 then try send tick 7
    if step == 2 then try sendraw tx bytes[0..11] (Some (try memcreate 4096))
  }
}

-- A packet's only attachment is a Memory, so a writer is malformed.
fn packets = {
  let through, port = channel Port 1
  let offers, taken = channel Offer 1
  var slot = arr 2 u64
  slot[0] = 1
  assert sendraw through (encode slot) offers
  var way = try recv port
  let first = way.tx
  var control = try first
  var head = arr 4 u64
  head[2] = 1
  let code, kept = std.mailbox.offer control (encode head)
  assert code == 0
  var offer = try recv taken
  let given = offer.port
  let tick, tock = channel int 1
  let start, turn = channel int 1
  let peer = spawn coro junk (try given) (clone tick) turn
  let tx, rx = std.mailbox.packets (try kept)
  for step in 0..3 {
    try send start step
    let chosen = select {
      recv rx v => {
        var p = try v
        let gift = p.gift
        assert p.size == 11 && memsize (try gift) == 4096
        2
      }
      recv tock _ => 0
      until (monotime () + (if step == 1 then 20ms else 60sec)) => 1
    }
    assert chosen == step
  }
  drop start
  try await peer
  if let _ = recv rx then panic "packet"
  drop tx
  drop tick
}

fn main = {
  print "select_malformed:"
  let reply, stay = channel int
  let points = arr 3 Point
  check true "bool"
  check Pair { 1, true } "record"
  check Ask { 1, Some (clone reply) } "handle"
  check Text { "hello", clone reply } "text"
  check (copy points[0..2]) "points"
  check (copy "abc") "bytes"
  check (clone reply) "end"
  check 5 "word"
  watch true
  watch Pair { 1, true }
  watch Ask { 1, Some (clone reply) }
  watch Text { "hello", clone reply }
  watch (copy points[0..2])
  watch (copy "abc")
  watch (clone reply)
  print " watched"
  watch 5
  answers ()
  print " answers"
  queued ()
  print " queued"
  shared ()
  print " shared"
  floods Pair { 1, true } false
  floods Pair { 1, true } true
  floods 5 false
  print " floods"
  beside ()
  print " beside"
  packets ()
  print " packets"
  drop stay
  print "\n"
}
