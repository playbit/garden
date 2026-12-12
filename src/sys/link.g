-- Two instances of run, one at each end of a fresh byte path. The
-- spawner gives near a reader and far a writer for the first Channel.
-- Each message can bring another Channel in either direction. T is a
-- fixed, handle-free value of at most 3960 bytes (4000 less the 40-byte
-- Frame header). The receiving end must move with its last local holder.
type Message T = rec value T, tx opt wchan T, rx opt rchan T

type Port T = rec input opt rchan Message T, output opt wchan Message T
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

type State T = rec
  lanes arr SLOTS Lane,
  input opt rchan Message T,
  output opt wchan Message T,
  opening opt task opt Message T,
  offeredtx opt wchan T,
  offeredrx opt rchan T,
  needed int,
  sources arr SLOTS opt rchan T,
  sinks arr SLOTS opt wchan T,
  reads arr SLOTS opt task opt T,
  writes arr SLOTS opt task bool,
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
      s.opening = Some (spawn coro takeone 0 (clone rx) (clone s.done))
      s.input = Some rx
    }
  } else if let rx = s.sources[i] then {
    s.reads[i] = Some (spawn coro takeone s.lanes[i].id (clone rx) (clone s.done))
    s.sources[i] = Some rx
  }
}

fn retire s ref State T, i int = {
  s.lanes[i].live = false
  if i == 0 then {
    s.input = None
    s.output = None
    s.offeredtx = None
    s.offeredrx = None
  } else {
    s.sources[i] = None
    s.sinks[i] = None
  }
}

fn attach s ref State T, id int, source opt rchan T, sink opt wchan T = {
  var i = 1
  while i < SLOTS && s.lanes[i].live { i = i + 1 }
  assert i < SLOTS
  s.lanes[i] = Lane { live = true, id = id, seq = 1 }
  if let rx = source then {
    s.sources[i] = Some rx
    s.lanes[i].reader = true
    pull s i
  } else s.sinks[i] = sink
}

-- Keep attachments in transit until the offer is accepted. A refused
-- offer drops them without consuming a value or leaving a proxy behind.
fn activate s ref State T, seq int = {
  s.opened = seq
  s.needed = 0
  let base = 2 * seq
  if let tx = s.offeredtx then attach s (if s.near then base else base + 1) None (Some tx)
  if let rx = s.offeredrx then attach s (if s.near then base + 1 else base) (Some rx) None
}

fn offer s ref State T, seq int, m Message T -> Frame = {
  var msg = m
  var ends = u32 0
  if let tx = msg.tx then {
    ends = ends + 1
    s.offeredtx = Some tx
    s.needed = s.needed + 1
  }
  if let rx = msg.rx then {
    ends = ends + 2
    s.offeredrx = Some rx
    s.needed = s.needed + 1
  }
  Frame { kind = Data, seq = seq, ends = ends, body = encode msg.value }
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
    var m = Message { value = v }
    if f.ends % 2 == 1 then {
      let tx, rx = channel T
      m.tx = Some tx
      s.offeredrx = Some rx
    }
    if f.ends >= 2 then {
      let tx, rx = channel T
      m.rx = Some rx
      s.offeredtx = Some tx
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

fn completed s ref State T, id int = {
  let i = findlane s id
  assert i >= 0
  if s.lanes[i].reader then {
    let f = outgoing s i
    if f.body.len > 3960 then panic "link: value exceeds frame capacity\n"
    let bytes = encode f
    for b in bytes { push s.lanes[i].pending b }
    s.lanes[i].next = s.now
  } else if let t = s.writes[i] then {
    if try await t then {
      if i == 0 then activate s s.lanes[i].seq
      reply s Taken id s.lanes[i].seq
      s.lanes[i].seq = s.lanes[i].seq + 1
    } else {
      reply s Stop id s.lanes[i].seq
      retire s i
    }
  }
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
    if f.id / 2 <= s.opened && (f.kind == Data || f.kind == Finish) then reply s Stop f.id f.seq
    return
  }
  let seq = s.lanes[i].seq
  if s.lanes[i].reader then {
    if f.seq != seq || s.lanes[i].pending.len == 0 then return
    if f.kind == Stop then {
      retire s i
      return
    }
    if f.kind != Taken then return
    let sent = try decode Frame s.lanes[i].pending
    if sent.kind == Finish then {
      retire s i
      return
    }
    s.lanes[i].pending = buffer 4000 byte
    s.lanes[i].seq = seq + 1
    if i == 0 then activate s seq
    pull s i
    return
  }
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
fn run port Port T, incoming rchan arr byte, out wchan arr byte, term int, margin int = {
  assert term > 0 && margin > 0
  let done, events = channel int
  var p = port
  var s = State { input = p.input, output = p.output, done = done, out = out, term = term, margin = margin, deadline = term }
  if let rx = s.input then {
    s.input = Some rx
    s.near = true
    s.deadline = term + margin
  }
  if let tx = s.output then {
    assert !s.near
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
      if id < 0 then break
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
