-- Two instances of run, one at each end of a fresh byte path. The
-- near link hands the spawner the first Channel's writer via ready.
-- The spawner gives the far link its local delivery writer.
-- Each message can bring another Channel in either direction. T is a
-- fixed value without handles or relative links, at most 3952 bytes
-- (4000 less the three optional handles in the offer). Export each
-- direction once. Move the last local reader and clone a shared writer
-- only at its destination.
--
-- A local writer hears of a closed reader only when it sends. Pair each
-- sink with the opposite direction of a second Channel so dropping an
-- idle reader also wakes the link. Keep a Reader whole for its lifetime.
type Reader T = rec data rchan T, held wchan bool

type Writer T = rec data wchan T, gone rchan bool

type Offer T = rec
  value T,
  tx opt wchan T,
  gone opt rchan bool,
  rx opt rchan T

type Delivery T = rec
  value T,
  tx opt wchan T,
  rx opt rchan T,
  held opt wchan bool

-- Mint one fresh reply writer per offer. Only its proxy is cloned.
fn request value T, input rchan T -> Offer T, Reader T = {
  let tx, rx = channel T 1
  let held, gone = channel bool
  Offer { value, Some tx, Some gone, Some input }, Reader { rx, held }
}

fn reader m ref Delivery T -> Reader T = {
  let rx = m.rx
  let held = m.held
  Reader { try rx, try held }
}

type Port T = rec ready opt wchan wchan Offer T, output opt wchan Delivery T, gone opt rchan bool
type Kind = enum#u32 Data#1 | Finish#2 | Taken#3 | Stop#4 | Ask#5 | Answer#6

type Frame = rec
  kind Kind,
  ends u32,
  id int,
  seq int,
  body str

-- One credit per direction. Only the reader retains an unacknowledged
-- frame. Only the writer can have a delivery in progress. Slot zero is
-- the first Channel. Its message number names both possible new ends,
-- so reusing a slot never reuses a wire id.
const SLOTS int = 9

const RETRY int = 5

type Lane = rec
  live bool,
  reader bool,
  id int,
  seq int,
  next int,
  pending buffer 4000 byte

-- At most one completion queue (SYS_CQ_ENTRIES) of values can arrive
-- with a reader before the runtime switches it to counted delivery.
const BACKLOG int = 16

type Source T = rec rx opt rchan T, early buffer BACKLOG T
type Opening T = rec msg Offer T, early buffer BACKLOG T

type State T = rec
  lanes arr SLOTS Lane,
  input opt rchan Offer T,
  output opt wchan Delivery T,
  opening opt task opt Opening T,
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
  term int,
  margin int,
  deadline int,
  lastask int,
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
fn takeoffer input rchan Offer T, done wchan int -> opt Opening T = {
  if let m = recv input then {
    var opening = Opening { msg = m }
    if let rx = opening.msg.rx then {
      let now = monotime ()
      for _ in 0..BACKLOG {
        yield ()
        select {
          recv rx v => push opening.early v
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

fn room s ref State T, need int -> bool = {
  var free = 0
  for i in 1..SLOTS { if !s.lanes[i].live then free = free + 1 }
  free >= need
}

fn pull s ref State T, i int = {
  if i == 0 then {
    if let rx = s.input then {
      s.opening = Some (spawn coro takeoffer (clone rx) (clone s.done))
      s.input = Some rx
    }
  } else {
    let seq = s.lanes[i].seq
    let id = s.lanes[i].id
    if seq <= s.sources[i].early.len then {
      retain s i { kind = Data, id = id, seq = seq, body = encode s.sources[i].early[seq - 1] }
    } else if let rx = s.sources[i].rx then {
      s.reads[i] = Some (spawn coro takeone id (clone rx) (clone s.done))
      s.sources[i].rx = Some rx
    }
  }
}

fn retire s ref State T, i int = {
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

fn attach s ref State T, id int, source opt Source T, sink opt Writer T = {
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
fn activate s ref State T, seq int = {
  s.opened = seq
  s.needed = 0
  let base = 2 * seq
  if let tx = s.offeredtx then attach s (if s.near then base else base + 1) None (Some tx)
  if let rx = s.offeredrx then attach s (if s.near then base + 1 else base) (Some rx) None
}

fn offer s ref State T, seq int, m Opening T -> Frame = {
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

fn outgoing s ref State T, i int -> Frame = {
  let seq = s.lanes[i].seq
  let id = s.lanes[i].id
  if i == 0 then {
    if let t = s.opening then if let m = try await t then return offer s seq m
  } else if let t = s.reads[i] then {
    if let v = try await t then return Frame { kind = Data, id = id, seq = seq, body = encode v }
  }
  Frame { kind = Finish, id = id, seq = seq }
}

fn deliver s ref State T, i int, f Frame, v T = {
  if i == 0 then {
    var m = Delivery { value = v }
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
  } else if let tx = s.sinks[i] then {
    s.writes[i] = Some (spawn coro putone f.id (clone tx) v (clone s.done))
    s.sinks[i] = Some tx
  }
}

fn reply s ref State T, kind Kind, id int, seq int = {
  try send s.out (encode Frame { kind = kind, id = id, seq = seq })
}

fn findlane s ref State T, id int -> int = {
  for i in 0..SLOTS { if s.lanes[i].live && s.lanes[i].id == id then return i }
  -1
}

fn retain s ref State T, i int, f Frame = {
  let bytes = encode f
  for b in bytes { push s.lanes[i].pending b }
  s.lanes[i].next = s.now
}

-- Stop names the next message the sink expected. If the first Channel
-- closes during an offer, settle the local delivery before sending Stop.
-- Stop can then acknowledge a delivered offer even if Taken was lost.
-- A negative id reports the last reader's drop. Stop travels reliably
-- like Finish, but in the reverse direction. Cancellation can leave a
-- completion for an already retired id. Wire ids are never recycled.
fn completed s ref State T, event int = {
  let id = if event < 0 then -event - 2 else event
  let i = findlane s id
  if i < 0 || s.lanes[i].pending.len != 0 then return
  if s.lanes[i].reader then {
    let f = outgoing s i
    retain s i f
    return
  }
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

-- The ask number is the far clock at send. Only the far side uses it
-- as a time. A delayed answer never gives a fresh term from arrival.
-- Data can beat the offer. Ignore it until the retry. For a retired
-- id answer again, including when the final acknowledgement was lost.
fn receive s ref State T, f Frame = {
  if f.seq <= 0 || f.id < 0 then return
  if f.kind == Ask then {
    if s.near && f.seq > s.lastask then {
      s.lastask = f.seq
      s.deadline = s.now + s.term + s.margin
      reply s Answer 0 f.seq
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
    if f.kind == Data then reply s Stop f.id f.seq
    return
  }
  let seq = s.lanes[i].seq
  if s.lanes[i].reader && f.kind == Stop then {
    if i == 0 && f.seq == seq + 1 && s.lanes[i].pending.len != 0 then activate s seq
    reply s Taken f.id f.seq
    retire s i
    return
  }
  if s.lanes[i].pending.len != 0 then {
    if f.kind != Taken || f.seq != seq then return
    let sent = try decode Frame s.lanes[i].pending
    if sent.kind != Data then {
      retire s i
      return
    }
    s.lanes[i].pending = buffer 4000 byte
    s.lanes[i].seq = seq + 1
    if i == 0 then activate s seq
    pull s i
    return
  }
  if s.lanes[i].reader then return
  if f.kind != Data && f.kind != Finish then return
  if f.seq < seq then {
    reply s Taken f.id f.seq
    return
  }
  if f.seq != seq then return
  if let busy = s.writes[i] then {
    s.writes[i] = Some busy
    return
  }
  if f.kind == Finish then {
    retire s i
    reply s Taken f.id seq
    return
  }
  if f.ends > 3 || i != 0 && f.ends != 0 then return
  if i == 0 && !room s (int (f.ends % 2 + f.ends / 2)) then return
  if let v = decode T f.body then deliver s i f v
}

-- The path driver supplies local ticks as empty records and polls with
-- one byte. Longer records are peer frames. An empty response ends
-- each turn. A fresh path has new Channels and cannot revive this one.
-- Expiry drops the whole table together, including a parked worker.
-- Create the first Channel here so delivery is counted before anyone
-- can send offers. Importing a prefilled reader at spawn could put
-- several offers and their attachments ahead of the first poll.
fn run port Port T, incoming rchan arr byte, out wchan arr byte, term int, margin int = {
  assert term > 0 && margin > 0
  let done, events = channel int
  var p = port
  var s = State { output = p.output, done = done, out = out, term = term, margin = margin, deadline = term }
  if let ready = p.ready then {
    let tx, rx = channel (Offer T) 2
    try send ready tx
    s.input = Some rx
    s.near = true
    s.deadline = term + margin
  }
  if let tx = s.output then {
    assert !s.near
    let gone = p.gone
    s.watches[0] = Some (spawn coro takeone (-2) (try gone) (clone s.done))
    s.output = Some tx
  } else assert s.near
  s.lanes[0] = Lane { live = true, reader = s.near, seq = 1 }
  if s.near then pull s 0
  for bytes in incoming {
    if bytes.len == 0 then {
      s.now = s.now + 1
      if s.now >= s.deadline then exit 0
      if !s.near then reply s Ask 0 s.now
    } else if bytes.len > 1 then {
      if let f = decode Frame bytes then receive s f
    }
    yield ()
    loop {
      let id = select {
        recv events v => v
        default => -1
      }
      if id == -1 then break
      completed s id
    }
    for i in 0..SLOTS {
      if s.lanes[i].live && s.lanes[i].pending.len > 0 && s.now >= s.lanes[i].next then {
        if i == 0 && !room s s.needed then continue
        try send s.out (copy s.lanes[i].pending[0..s.lanes[i].pending.len])
        s.lanes[i].next = s.now + RETRY
      }
    }
    try send s.out (copy "")
  }
}
