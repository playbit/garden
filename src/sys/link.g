-- Two instances of run, one at each end of a fresh byte path. The
-- near link hands the spawner the first Channel's writer via ready.
-- The spawner gives the far link its local delivery writer.
-- Each message can bring another Channel in either direction. The opening value H
-- is fixed, without handles or relative links, at most 3952 bytes
-- (4000 less the three optional handles in the offer). Attached Channels
-- carry T, independently of H. Export each
-- direction once. Move the last local reader and clone a shared writer
-- only at its destination.
--
-- A local writer hears of a closed reader only when it sends. Pair each
-- sink with the opposite direction of a second Channel so dropping an
-- idle reader also wakes the link. Keep a Reader whole for its lifetime.
type Reader T = rec data rchan T, held wchan bool

type Writer T = rec data wchan T, gone rchan bool

type Offer H T = rec
  value H,
  tx opt wchan T,
  gone opt rchan bool,
  rx opt rchan T

type Delivery H T = rec
  value H,
  tx opt wchan T,
  rx opt rchan T,
  held opt wchan bool

-- Mint one fresh reply writer per offer. Only its proxy is cloned.
fn request value H, input rchan T -> Offer H T, Reader T = {
  let tx, rx = channel T 1
  let held, gone = channel bool
  Offer { value, Some tx, Some gone, Some input }, Reader { rx, held }
}

fn reader m ref Delivery H T -> Reader T = {
  let rx = m.rx
  let held = m.held
  Reader { try rx, try held }
}

type Port H T = rec ready opt wchan wchan Offer H T, output opt wchan Delivery H T, gone opt rchan bool
type Kind = enum#u32 Data#1 | Finish#2 | Taken#3 | Stop#4 | Ask#5 | Answer#6 | Prefix#7 | Tail#8

type Frame = rec
  kind Kind,
  ends u32,
  id int,
  seq int,
  body str

-- One opening offer at a time. On attached Channels keep at most
-- four accepted messages ahead of delivery in each direction. The same
-- ring holds encoded sends on a source or queued bodies on a sink.
const SLOTS int = 9

const WINDOW int = 4
const RETRY int = 5

type Record = rec
  next int,
  taildue bool,
  pending buffer 4008 byte,
  prefix buffer 128 byte

type Lane = rec
  live bool,
  reader bool,
  id int,
  seq int,
  retained int,
  reading bool,
  finished bool,
  queued int,
  records arr WINDOW Record,
  first buffer 64 byte

-- At most one completion queue (SYS_CQ_ENTRIES) of values can arrive
-- with a reader before the runtime switches it to counted delivery.
const BACKLOG int = 16

type Saved = rec bytes buffer 4008 byte
type Source T = rec rx opt rchan T, early buffer BACKLOG Saved
type Opening H T = rec msg Offer H T, early buffer BACKLOG Saved

type State H T = rec
  lanes arr SLOTS Lane,
  input opt rchan Offer H T,
  output opt wchan Delivery H T,
  opening opt task opt Opening H T,
  closing bool,
  offeredtx opt Writer T,
  offeredrx opt Source T,
  needed int,
  sources arr SLOTS Source T,
  sinks arr SLOTS opt wchan T,
  reads arr SLOTS opt task opt T,
  writes arr SLOTS opt task bool,
  watches arr SLOTS opt task opt bool,
  done wchan int,
  out wchan arr byte,
  opened int,
  now int,
  retry int,
  cursor int,
  realtime bool,
  term int,
  margin int,
  deadline int,
  lastask int,
  answerdue bool,
  nextask int,
  near bool

-- Neither a blocked delivery nor an idle Channel can stall the clock
-- or another Channel. A worker reports its id before returning the result.
fn takeone id int, rx rchan T, done wchan int -> opt T = {
  let v = recv rx
  let _ = send done id
  v
}

-- A second large arrival can block the queue ahead of the very poll
-- that would let us send the offer. Yield to admit those arrivals and
-- take only stashed values. An expired deadline leaves no receive
-- credit and, unlike default, never polls the sender for another value.
fn takeoffer input rchan Offer H T, done wchan int -> opt Opening H T = {
  if let m = recv input then {
    var opening = Opening { msg = m }
    if let rx = opening.msg.rx then {
      let now = monotime ()
      for _ in 0..BACKLOG {
        yield ()
        select {
          recv rx message => if let v = message then {
            var saved = Saved { }
            for b in encode v { push saved.bytes b }
            push opening.early saved
          } else break
          until now => break
        }
      }
      opening.msg.rx = Some rx
    }
    let _ = send done 0
    return Some opening
  }
  let _ = send done 0
  None
}

fn putone id int, tx wchan T, v T, done wchan int -> bool = {
  let ok = send tx v
  let _ = send done id
  ok
}

fn room s ref State H T, need int -> bool = {
  var free = 0
  for i in 1..SLOTS { if !s.lanes[i].live then free = free + 1 }
  free >= need
}

fn pull s ref State H T, i int = {
  if i == 0 then {
    if let rx = s.input then {
      s.opening = Some (spawn coro takeoffer (clone rx) (clone s.done))
      s.input = Some rx
    }
  } else {
    if s.lanes[i].reading then return
    let id = s.lanes[i].id
    if s.lanes[i].finished then {
      if s.lanes[i].retained == 0 then retain s i { kind = Finish, id = id, seq = s.lanes[i].seq }
      return
    }
    while s.lanes[i].retained < WINDOW {
      let seq = s.lanes[i].seq + s.lanes[i].retained
      if seq <= s.sources[i].early.len then {
        retain s i { kind = Data, id = id, seq = seq, body = s.sources[i].early[seq - 1].bytes }
      } else {
        if let rx = s.sources[i].rx then {
          s.lanes[i].reading = true
          s.reads[i] = Some (spawn coro takeone id (clone rx) (clone s.done))
          s.sources[i].rx = Some rx
        }
        return
      }
    }
  }
}

fn retire s ref State H T, i int = {
  s.lanes[i].live = false
  s.reads[i] = None
  s.writes[i] = None
  s.watches[i] = None
  if i == 0 then {
    s.opening = None
    s.input = None
    s.output = None
    s.offeredtx = None
    s.offeredrx = None
  } else {
    s.sources[i] = Source { }
    s.sinks[i] = None
  }
}

fn attach s ref State H T, id int, source opt Source T, sink opt Writer T = {
  var i = 1
  while i < SLOTS && s.lanes[i].live { i = i + 1 }
  assert i < SLOTS
  s.lanes[i] = Lane { live = true, id = id, seq = 1 }
  if let rx = source then {
    s.sources[i] = rx
    s.lanes[i].reader = true
    pull s i
  } else if let w = sink then {
    s.sinks[i] = Some (clone w.data)
    s.watches[i] = Some (spawn coro takeone (-id - 2) (clone w.gone) (clone s.done))
  }
}

-- Keep attachments in transit until the offer is accepted. A refused
-- offer drops them and any values that came with the reader.
fn activate s ref State H T, seq int = {
  s.opened = seq
  s.needed = 0
  let base = 2 * seq
  if let tx = s.offeredtx then attach s (if s.near then base else base + 1) None (Some tx)
  if let rx = s.offeredrx then attach s (if s.near then base + 1 else base) (Some rx) None
}

fn offer s ref State H T, seq int, m Opening H T -> Frame = {
  var opening = m
  var ends = u32 0
  if let tx = opening.msg.tx then {
    if let gone = opening.msg.gone then {
      ends = ends + 1
      s.offeredtx = Some Writer { tx, gone }
      s.needed = s.needed + 1
    } else return Frame { kind = Finish, seq = seq }
  }
  if let rx = opening.msg.rx then {
    ends = ends + 2
    s.offeredrx = Some Source { rx = Some rx, early = opening.early }
    s.needed = s.needed + 1
  }
  Frame { kind = Data, seq = seq, ends = ends, body = encode opening.msg.value }
}

fn outgoing s ref State H T, i int -> Frame = {
  let seq = s.lanes[i].seq + s.lanes[i].retained
  let id = s.lanes[i].id
  if i == 0 then {
    if let t = s.opening then if let m = try await t then return offer s seq m
  } else if let t = s.reads[i] then {
    if let v = try await t then return Frame { kind = Data, id = id, seq = seq, body = encode v }
  }
  Frame { kind = Finish, id = id, seq = seq }
}

fn delivery s ref State H T, v H -> Delivery H T = Delivery { value = v }

fn deliver s ref State H T, i int, f Frame, v H = {
  var m = delivery s v
  if f.ends % 2 == 1 then {
    let tx, rx = channel T
    m.tx = Some tx
    s.offeredrx = Some Source { rx = Some rx }
  }
  if f.ends >= 2 then {
    let tx, rx = channel T
    let held, gone = channel bool
    m.rx = Some rx
    m.held = Some held
    s.offeredtx = Some Writer { tx, gone }
  }
  if let tx = s.output then {
    s.writes[i] = Some (spawn coro putone 0 (clone tx) m (clone s.done))
    s.output = Some tx
  }
}

-- An AP path can stall independently of the lease. A missed transmission
-- costs a retry, never the one copy retained against the lane's credit.
fn emit s ref State H T, bytes str -> bool = {
  if s.realtime then {
    select {
      send s.out (copy bytes) ok => return ok
      default => return false
    }
  }
  try send s.out (copy bytes)
  true
}

fn reply s ref State H T, kind Kind, id int, seq int = {
  let _ = emit s (encode Frame { kind = kind, id = id, seq = seq })
}

fn findlane s ref State H T, id int -> int = {
  for i in 0..SLOTS { if s.lanes[i].live && s.lanes[i].id == id then return i }
  -1
}

-- The two parts share one credit and are retried together. A G array's
-- encoding includes its eight-byte count. Neither part exceeds 4000.
fn retain s ref State H T, i int, f Frame = {
  assert s.lanes[i].retained < WINDOW && f.seq == s.lanes[i].seq + s.lanes[i].retained
  s.lanes[i].retained = s.lanes[i].retained + 1
  let slot = ref s.lanes[i].records[f.seq % WINDOW]
  slot = Record { next = s.now }
  if f.body.len > 3960 then {
    assert i != 0 && f.kind == Data && f.body.len <= 4008
    let head = encode Frame { kind = Prefix, id = f.id, seq = f.seq, body = f.body[0..64] }
    let tail = encode Frame { kind = Tail, id = f.id, seq = f.seq, body = f.body[64..f.body.len] }
    for b in head { push slot.prefix b }
    for b in tail { push slot.pending b }
  } else {
    for b in encode f { push slot.pending b }
  }
}

-- Only the oldest value can be in a local send. Its completion,
-- never admission into the ring, returns credit to the source.
fn writehead s ref State H T, i int, v T = {
  if let tx = s.sinks[i] then {
    s.writes[i] = Some (spawn coro putone s.lanes[i].id (clone tx) v (clone s.done))
    s.sinks[i] = Some tx
  }
}

-- Stop names the next message the sink expected. If the first Channel
-- closes during an offer, settle the local delivery before sending Stop.
-- Stop can then acknowledge a delivered offer even if Taken was lost.
-- A negative id reports the last reader's drop. Stop travels reliably
-- like Finish, but in the reverse direction. Cancellation can leave a
-- completion for an already retired id. Wire ids are never recycled.
fn completed s ref State H T, event int, unpack (fn str -> opt T) = {
  let id = if event < 0 then -event - 2 else event
  let i = findlane s id
  if i < 0 then return
  if s.lanes[i].reader then {
    let f = outgoing s i
    if i == 0 then retain s i f else {
      s.lanes[i].reading = false
      if f.kind == Finish then s.lanes[i].finished = true else retain s i f
      pull s i
    }
    return
  }
  if s.lanes[i].retained > 0 then return
  if let t = s.writes[i] then {
    if event < 0 && i == 0 then {
      s.closing = true
      s.writes[i] = Some t
      return
    } else if event >= 0 && try await t then {
      let seq = s.lanes[i].seq
      if i == 0 then activate s seq
      s.lanes[i].seq = seq + 1
      if i != 0 || !s.closing then {
        if i != 0 then {
          s.lanes[i].queued = s.lanes[i].queued - 1
          if s.lanes[i].queued > 0 then {
            if let v = unpack s.lanes[i].records[(seq + 1) % WINDOW].pending then writehead s i v else panic "invalid saved value"
          }
        }
        reply s Taken id seq
        return
      }
    }
  }
  if i == 0 then {
    s.output = None
    s.offeredtx = None
    s.offeredrx = None
  }
  s.watches[i] = None
  s.writes[i] = None
  s.sinks[i] = None
  retain s i { kind = Stop, id = id, seq = s.lanes[i].seq }
}

-- A full local queue must not cost a renewal interval. Retry before
-- ordinary traffic on the next turn. A newer Ask replaces an unsent
-- Answer. Start each timer only when the frame enters the queue.
fn renew s ref State H T = {
  if s.near then {
    if s.answerdue && emit s (encode Frame { kind = Answer, seq = s.lastask }) then {
      s.answerdue = false
      s.deadline = s.now + s.term + s.margin
    }
  } else if s.now >= s.nextask && emit s (encode Frame { kind = Ask, seq = s.now }) then {
    s.nextask = s.now + int 2sec
  }
}

-- The ask number is the far clock at send. Only the far side uses it
-- as a time. A delayed answer never gives a fresh term from arrival.
-- Data can beat the offer. Ignore it until the retry. For a retired
-- id answer again, including when the final acknowledgement was lost.
-- Each delivery implies that all earlier local sends succeeded.
fn receive s ref State H T, f Frame, unpack (fn str -> opt T) = {
  if f.seq <= 0 || f.id < 0 then return
  if f.kind == Ask then {
    if s.near && f.seq > s.lastask then {
      s.lastask = f.seq
      s.answerdue = true
      renew s
    }
    return
  }
  if f.kind == Answer then {
    if !s.near && f.seq <= s.now && f.seq + s.term > s.deadline then s.deadline = f.seq + s.term
    return
  }
  let i = findlane s f.id
  if i < 0 then {
    if f.id / 2 > s.opened then return
    if f.kind == Stop || f.kind == Finish then reply s Taken f.id f.seq
    if f.kind == Data || f.kind == Tail then reply s Stop f.id f.seq
    return
  }
  let seq = s.lanes[i].seq
  if s.lanes[i].reader && f.kind == Stop then {
    if i == 0 && f.seq == seq + 1 && s.lanes[i].retained != 0 then activate s seq
    reply s Taken f.id f.seq
    retire s i
    return
  }
  if s.lanes[i].retained > 0 then {
    if f.kind != Taken || f.seq < seq || f.seq - seq >= s.lanes[i].retained then return
    let sent = try decode Frame s.lanes[i].records[seq % WINDOW].pending
    if sent.kind != Data && sent.kind != Tail then {
      retire s i
      return
    }
    s.lanes[i].retained = s.lanes[i].retained - (f.seq - seq + 1)
    s.lanes[i].seq = f.seq + 1
    if i == 0 then activate s seq
    pull s i
    return
  }
  if s.lanes[i].reader then return
  if f.kind != Data && f.kind != Finish && f.kind != Prefix && f.kind != Tail then return
  if f.seq < seq then {
    reply s Taken f.id f.seq
    return
  }
  if s.lanes[i].queued >= WINDOW || f.seq != seq + s.lanes[i].queued then return
  if i == 0 then if let busy = s.writes[0] then {
    s.writes[0] = Some busy
    return
  }
  if f.kind == Finish then {
    if s.lanes[i].queued > 0 then return
    retire s i
    reply s Taken f.id seq
    return
  }
  if f.ends > 3 || i != 0 && f.ends != 0 then return
  if i == 0 && !room s (int (f.ends % 2 + f.ends / 2)) then return
  if i == 0 then {
    if f.kind == Data then if let v = decode H f.body then deliver s i f v
    return
  }
  if f.kind == Prefix then {
    if f.body.len == 64 && s.lanes[i].first.len == 0 then for b in f.body {
      push s.lanes[i].first b
    }
    return
  }
  var bytes = buffer 4008 byte
  if f.kind == Tail then {
    if s.lanes[i].first.len != 64 || f.body.len <= 3896 || f.body.len > 3944 then return
    for b in s.lanes[i].first { push bytes b }
  }
  for b in f.body { push bytes b }
  s.lanes[i].first = buffer 64 byte
  if let v = unpack bytes then {
    s.lanes[i].queued = s.lanes[i].queued + 1
    if s.lanes[i].queued == 1 then writehead s i v else s.lanes[i].records[f.seq % WINDOW].pending = bytes
  }
}

fn start s ref State H T, readyout opt wchan wchan Offer H T, lifetime opt rchan bool = {
  s.deadline = s.term
  if let ready = readyout then {
    let tx, rx = channel (Offer H T) 2
    try send ready tx
    s.input = Some rx
    s.near = true
    s.deadline = s.term + s.margin
  }
  if let tx = s.output then {
    assert !s.near
    let gone = lifetime
    s.watches[0] = Some (spawn coro takeone (-2) (try gone) (clone s.done))
    s.output = Some tx
  } else assert s.near
  s.lanes[0] = Lane { live = true, reader = s.near, seq = 1 }
  if s.near then pull s 0
}

-- The live path's queue may hold fewer frames than one retry pass.
-- Resume at the first part that did not fit. Only a complete attempt
-- starts the retry timer. On wire loss retry both parts together.
-- Give every lane a turn at its oldest record before sending a second.
fn flush s ref State H T = {
  let first = s.cursor
  for offset in 0..WINDOW {
    for j in 0..SLOTS {
      let i = (first + j) % SLOTS
      if !s.lanes[i].live || offset >= s.lanes[i].retained then continue
      if i == 0 && !room s s.needed then continue
      let slot = ref s.lanes[i].records[(s.lanes[i].seq + offset) % WINDOW]
      if s.now < slot.next then continue
      if slot.prefix.len > 0 && !slot.taildue then {
        if !emit s slot.prefix then {
          s.cursor = i
          return
        }
        slot.taildue = true
      }
      if !emit s slot.pending then {
        s.cursor = i
        return
      }
      slot.taildue = false
      slot.next = s.now + s.retry
    }
  }
}

-- The path driver supplies local ticks as empty records and polls with
-- one byte. Longer records are peer frames. An empty response ends
-- each turn. A fresh path has new Channels and cannot revive this one.
-- Expiry drops the whole table together, including a parked worker.
-- Create the first Channel here so delivery is counted before anyone
-- can send offers. Importing a prefilled reader at spawn could put
-- several offers and their attachments ahead of the first poll.
fn run port Port H T, incoming rchan arr byte, out wchan arr byte, term int, margin int = {
  assert term > 0 && margin > 0
  let done, events = channel int
  var p = port
  var s = State { output = p.output, done = done, out = out, term = term, margin = margin, retry = RETRY }
  start s p.ready p.gone
  for bytes in incoming {
    if bytes.len == 0 then {
      s.now = s.now + 1
      if s.now >= s.deadline then exit 0
      if !s.near then reply s Ask 0 s.now
    } else if bytes.len > 1 then {
      if let f = decode Frame bytes then receive s f { data => decode T data }
    }
    yield ()
    loop {
      let id = select {
        recv events v => try v
        default => -1
      }
      if id == -1 then break
      completed s id { data => decode T data }
    }
    flush s
    try send s.out (copy "")
  }
}

-- Sample before accepting input, including input queued during a stall.
-- Monotonic time is a lower bound. On a Mac the runner also corrects
-- wall time for time spent asleep, asynchronously after resume.
type Clock = rec last MonoTime, wall int, elapsed int

-- The wall read can fall anywhere between the two monotonic reads.
-- Only a value outside that interval proves a clock step. Count a
-- forward step once, and rebase on a backward step without refunding
-- elapsed time. A scheduling delay alone can do neither.
fn sample c ref Clock, before MonoTime, wall int, after MonoTime -> int = {
  let low = c.wall + int (before - c.last)
  let high = c.wall + int (after - c.last)
  c.elapsed = c.elapsed + int (after - c.last)
  c.last = after
  c.wall = high
  if wall > high then {
    c.elapsed = c.elapsed + (wall - high)
    c.wall = wall
  } else if wall < low then c.wall = wall
  c.elapsed
}

-- Keep every observation. Discarding one on a slow read can lose
-- a rollback followed immediately by a host correction for sleep.
fn elapsed c ref Clock -> int = {
  let before = monotime ()
  let wall = walltime ()
  sample c before wall (monotime ())
}

fn recordbody data str -> opt arr byte = {
  if data.len >= 8 && load int data 0 == data.len - 8 then Some (copy data[8..data.len]) else None
}

-- The first empty record pins the peer. Allow one term for the second
-- (key confirmation), even if the path stalls. Acknowledge only once
-- our lease clock is running. A later empty record asks Far to renew
-- now. The existing deadline holds until an Answer arrives.
-- T is arr byte or a named byte array. The path cannot supply ticks, stop
-- the local clock by withholding input, or keep a blocked send alive.
-- Exit with the table intact. Returning would drop individual
-- ends while another cell can already observe the first close.
fn records port Port H T, incoming rchan arr byte, out wchan arr byte, held wchan bool = {
  let _ = try recv incoming
  let done, events = channel int
  var p = port
  var s = State { output = p.output, done = done, out = out, term = int 30sec, margin = int 5sec, retry = int 500ms, realtime = true }
  var clock = Clock { last = monotime (), wall = walltime () }
  loop {
    let confirmed = select {
      until (monotime () + 100ms) => false
      recv incoming record => if record then true else {
        exit 0
        false
      }
    }
    if elapsed clock >= s.term then exit 0
    if confirmed then break
  }
  clock = Clock { last = monotime (), wall = walltime () }
  start s p.ready p.gone
  try send s.out (copy "")
  loop {
    var frame = copy ""
    let event = select {
      until (monotime () + 100ms) => -1
      recv events id => try id
      recv incoming message => {
        if message then { } else exit 0
        let data = try message
        if data.len == 0 then s.nextask = 0
        frame = data
        -1
      }
    }
    let now = elapsed clock
    if now >= s.deadline then exit 0
    s.now = now
    renew s
    if event != -1 then completed s event { data => recordbody data }
    if frame.len > 0 then if let f = decode Frame frame then receive s f { data => recordbody data }
    flush s
  }
}
