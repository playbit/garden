-- The GPU relay. Each occupied slot owns one host stream and two queues
-- with opposite writers. A close echo fences reuse of a stream number.
const STREAMS int = 8

const CLOSE u16 = 3
const MAGIC u32 = 0x55504747
const VERSION u32 = 10
const Q int = std.wgpu.QUEUE

-- Byte offsets in cell/gpu.h's gpu_ring. Each shared counter has its own cache line.
const HOST_HEAD int = 64

const HOST_TAIL int = 128
const HOST_ASLEEP int = 192
const CELL_HEAD int = 256
const CELL_TAIL int = 320
const CELL_ASLEEP int = 384
const GONE_PROTOCOL u32 = 2

-- Requests share the layout of std.wgpu.Note. A mint carries its reply
-- writer in the first slot. The second slot must be absent.
type Ask = rec
  kind u32,
  head u32,
  tail u32,
  stream u32,
  reply opt wchan Grant,
  extra arr 16 byte

type Grant = rec
  reason u32,
  pad u32,
  tx opt wchan Ask,
  rx opt rchan std.wgpu.Note

-- struct sys_boot_message as delivered to this role.
type Boot = rec
  kind u32,
  cell u32,
  count int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  answer opt wchan Grant,
  unused arr 16 byte,
  ring opt cap Memory,
  tx opt wchan std.wgpu.Note,
  rx opt rchan Ask,
  port opt cap Mailbox,
  tail arr 32 byte

type Client = rec
  used bool,
  gone bool,
  ended bool,
  unlisted bool,
  opened bool,
  closing bool,
  fences int,
  minted bool,
  pending bool,
  queues bool,
  cell u32,
  generation int,
  voucher int,
  name u32,
  head u32,
  tail u32,
  peerhead u32,
  peertail u32,
  toldhead u32,
  toldtail u32,
  asked int,
  waited int,
  answers int

type Mapped = rec mem cap Memory, bytes view byte in mem

type Caps = rec
  txs arr STREAMS opt wchan std.wgpu.Note,
  grants arr STREAMS opt wchan Grant,
  readers arr STREAMS opt task int,
  writers arr STREAMS opt task int,
  ours arr STREAMS opt Mapped,
  theirs arr STREAMS opt Mapped,
  notify wchan Event

-- A worker can have reported just before its slot was reclaimed. The
-- generation keeps that event from acting on the next occupant.
type Event = rec
  slot int,
  generation int,
  kind Kind,
  note Ask

type Kind = enum#u32 Message#1 | Closed#2 | Malformed#3 | Sent#4 | SendFailed#5

global clients arr STREAMS Client
global serial int
global expected int
global seen int
global ended int
global refused int
global minted int
global desktop bool
global first int
global full bool
global fulltail u32
global held bool
global frame std.wgpu.Frame
global incoming arr std.wgpu.FRAME_MAX byte
global outgoing arr std.wgpu.FRAME_MAX byte
global waiting bool
global waits int
global framesin int
global framesout int
global knocks int
global notes int

fn fail why str = {
  print "gpu: FAILED: " why "\n"
  exit 1
}

fn reader k int, generation int, rx rchan Ask, report wchan Event -> int = {
  var checked = rx
  var valid = std.mailbox.valid checked
  loop {
    if !valid then {
      if !send report Event { slot = k, generation = generation, kind = Malformed } then return 0
    }
    for msg in checked {
      if !send report Event { slot = k, generation = generation, kind = Message, note = msg } then return 0
    }
    valid = std.mailbox.valid checked
    if valid then break
  }
  let _ = send report Event { slot = k, generation = generation, kind = Closed }
  0
}

fn writer k int, generation int, tx wchan std.wgpu.Note, msg std.wgpu.Note, report wchan Event -> int = {
  let sent = send tx msg
  let _ = send report Event { slot = k, generation = generation, kind = (if sent then Sent else SendFailed) }
  0
}

fn notify caps ref Caps, k int, msg std.wgpu.Note = {
  if let tx = caps.txs[k] then {
    clients[k].pending = true
    caps.writers[k] = Some (spawn coro writer k clients[k].generation (clone tx) msg (clone caps.notify))
    caps.txs[k] = Some tx
    notes = notes + 1
  }
}

fn tell caps ref Caps, k int = {
  let c = clients[k]
  if c.gone || !c.queues || c.pending || c.head == c.toldhead && queue.used c.peertail c.toldtail < std.wgpu.NOTE_TAIL then return
  clients[k].toldhead = c.head
  clients[k].toldtail = c.peertail
  notify caps k { kind = u32 std.wgpu.NoteMoved, head = c.head, tail = c.peertail, stream = u32 (k + 1) }
}

fn attach caps ref Caps, k int, cell u32, voucher int, name u32, tx wchan std.wgpu.Note, rx rchan Ask = {
  serial = serial + 1
  clients[k] = Client { used = true, cell = cell, generation = serial, minted = voucher != 0, unlisted = voucher != 0, voucher = voucher, name = name }
  caps.txs[k] = Some tx
  caps.readers[k] = Some (spawn coro reader k serial rx (clone caps.notify))
}

fn give caps ref Caps, k int, f std.wgpu.Frame, bytes str -> bool = {
  if let q = caps.ours[k] then {
    let n = queue.put q.bytes clients[k].head clients[k].tail f bytes
    caps.ours[k] = Some q
    assert n >= 0
    clients[k].head = queue.advance clients[k].head n
    return n > 0
  }
  false
}

fn finish caps ref Caps, k int, reason u32, why str = {
  let c = clients[k]
  if c.ended then return
  print "gpu: stream " (k + 1) ": " why "\n"
  clients[k].closing = c.opened
  clients[k].opened = false
  clients[k].ended = true
  if reason == 0 then return
  if !c.queues then {
    notify caps k { kind = u32 std.wgpu.NoteRefused, head = reason, stream = u32 (k + 1) }
  } else {
    var bytes = arr 8 byte
    store bytes[0..8] 0 reason
    let _ = give caps k { size = 8, kind = std.wgpu.GPU_GONE, stream = u16 (k + 1) } bytes[0..8]
  }
}

fn gone caps ref Caps, k int = {
  let c = clients[k]
  if c.gone then return
  if c.answers != 0 then print "gpu: stream " (k + 1) ": " c.answers " of vzrun's frames came after one of its client's, " (c.waited / c.answers * 1000000000 / cpuHz ()) " ns after it went onto the ring on average\n"
  finish caps k 0 "its client is gone"
  clients[k].closing = true
  clients[k].gone = true
  for i in 0..STREAMS { if clients[i].voucher == k + 1 then clients[i].voucher = 0 }
  if c.minted then minted = minted - 1 else ended = ended + 1
  caps.txs[k] = None
  caps.grants[k] = None
  caps.readers[k] = None
  caps.writers[k] = None
  caps.ours[k] = None
  caps.theirs[k] = None
}

fn makequeues caps ref Caps, k int -> bool = {
  if let mine = memcreate Q then if let peer = memcreate Q then {
    let theirs = clone peer
    let gift = clone mine
    if let a = map mine then if let b = map theirs then {
      caps.ours[k] = Some Mapped { mine, a }
      caps.theirs[k] = Some Mapped { theirs, b }
      clients[k].queues = true
      notify caps k { kind = u32 std.wgpu.NoteQueue, head = std.wgpu.DAWN, stream = u32 (k + 1), mine = Some peer, theirs = Some gift }
      return true
    }
  }
  false
}

-- The two sides of the stream speak different types over the same
-- wire. The relay reads Ask, the client writes Note, as for NoteMint.
-- BootClient with a reply writer in the first capability slot.
fn client relay wchan Boot -> rchan std.wgpu.Grant = {
  let answer, reply = channel std.wgpu.Grant 1
  var request = arr 384 byte
  store request[0..4] 0 (u32 BootClient)
  request[256] = 1
  try sendraw relay request[0..384] answer
  reply
}

fn mint caps ref Caps, voucher int, name u32, reply wchan Grant = {
  var k = -1
  var count = 0
  for i in 0..STREAMS {
    if !clients[i].used then {
      k = i
      count = count + 1
    }
  }
  if count < 2 then {
    let _ = std.mailbox.post reply Grant { reason = std.wgpu.GONE_NO_SERVICE }
    print "gpu: a stream for a vouched cell refused: no place but the one kept for a client init names\n"
    return
  }
  let requests, inbox = channel Ask
  let out, replies = channel std.wgpu.Note
  if std.mailbox.post reply Grant { tx = Some requests, rx = Some replies } then {
    attach caps k 0 (voucher + 1) name out inbox
    minted = minted + 1
    print "gpu: stream " (k + 1) ": made for a cell its client vouches for\n"
  } else {
    let _ = std.mailbox.post reply Grant { reason = std.wgpu.GONE_NO_SERVICE }
  }
}

fn event caps ref Caps, e ref Event = {
  let k = e.slot
  let c = clients[k]
  if !c.used || c.generation != e.generation || c.gone then return
  if u32 e.kind == u32 Sent then {
    clients[k].pending = false
    return
  }
  if u32 e.kind == u32 Closed || u32 e.kind == u32 SendFailed then {
    gone caps k
    return
  }
  if !c.ended && u32 e.kind == u32 Message && e.note.extra[0] == 0 then {
    if let reply = e.note.reply then {
      if e.note.kind == u32 std.wgpu.NoteMint && !c.minted then {
        mint caps k e.note.stream reply
        return
      }
    } else {
      if e.note.kind == u32 std.wgpu.NoteQueue && !c.queues then {
        if !makequeues caps k then finish caps k std.wgpu.GONE_NO_SERVICE "no memory for its queues"
        return
      }
      if e.note.kind == u32 std.wgpu.NoteMoved && c.queues && e.note.tail % 8 == 0 && queue.used c.head e.note.tail <= queue.used c.head c.tail then {
        clients[k].peerhead = e.note.head
        clients[k].tail = e.note.tail
        return
      }
    }
  }
  finish caps k GONE_PROTOCOL "a note of its client's that is not one: closed"
}

-- A dead host ring ends every live stream. Post directly because a worker
-- still waiting for a client cannot run again after this cell exits.
fn ringfailed caps ref Caps, why str = {
  for k in 0..STREAMS {
    let c = clients[k]
    if !c.used || c.ended then continue
    if let tx = caps.txs[k] then {
      use std.wgpu
      if c.queues then {
        var reason = arr 8 byte
        store reason[0..8] 0 GONE_PROTOCOL
        if give caps k { size = 8, kind = wgpu.GPU_GONE, stream = u16 (k + 1) } reason[0..8] then {
          let _ = std.mailbox.post tx wgpu.Note { kind = u32 wgpu.NoteMoved, head = clients[k].head, tail = c.peertail, stream = u32 (k + 1) }
        }
      } else {
        let _ = std.mailbox.post tx wgpu.Note { kind = u32 wgpu.NoteRefused, head = GONE_PROTOCOL, stream = u32 (k + 1) }
      }
    }
  }
  fail why
}

-- Keep the reply open until this stream ends, including relay exit.
fn boot caps ref Caps, b ref Boot = {
  var old = -1
  var free = -1
  for k in 0..STREAMS {
    let c = clients[k]
    if c.used && !c.unlisted && c.cell == b.cell then old = k
    if !c.used && (free < 0 || u32 k == b.cell) then free = k
  }
  if b.kind == u32 BootClient && old < 0 then {
    if let answer = b.answer then {
      if free < 0 then ringfailed caps "no space for the requested client stream"
      let requests, inbox = channel Ask
      let out, replies = channel std.wgpu.Note
      if !std.mailbox.post answer Grant { tx = Some requests, rx = Some replies } then ringfailed caps "cannot grant the requested client stream"
      caps.grants[free] = Some answer
      attach caps free b.cell 0 0 out inbox
      seen = seen + 1
      return
    }
    if let tx = b.tx then if let rx = b.rx then {
      seen = seen + 1
      if free < 0 then {
        let _ = std.mailbox.post tx std.wgpu.Note { kind = u32 std.wgpu.NoteRefused, head = std.wgpu.GONE_NO_SERVICE }
        print "gpu: client cell " b.cell " refused: every stream is occupied\n"
        ended = ended + 1
        refused = refused + 1
      } else attach caps free b.cell 0 0 tx rx
      return
    }
  }
  if b.kind == u32 BootGone then {
    if old >= 0 then {
      gone caps old
      clients[old].unlisted = true
      if !clients[old].closing && clients[old].fences == 0 then clients[old] = Client { }
      if b.flags & 1 != 0 then desktop = false
      return
    }
    if refused > 0 then {
      refused = refused - 1
      return
    }
  }
  ringfailed caps "a boot message the GPU's cell does not expect"
}

fn puthost caps ref Caps, ring view byte, f std.wgpu.Frame, payload str -> bool = {
  let head = std.atomic.load u32 ring HOST_HEAD
  let tail = std.atomic.load u32 ring HOST_TAIL
  let n = queue.put ring[Q..2 * Q] head tail f payload
  if n < 0 then ringfailed caps "an index of vzrun's that is not one"
  if n == 0 then {
    full = true
    fulltail = tail
    return false
  }
  std.atomic.store ring HOST_HEAD (queue.advance head n)
  true
}

fn fromclient caps ref Caps, k int, ring view byte -> bool = {
  let c = clients[k]
  if c.ended || !c.queues then return false
  if let q = caps.theirs[k] then {
    use std.wgpu
    let n, original = queue.read q.bytes c.peerhead c.peertail outgoing[0..wgpu.FRAME_MAX]
    caps.theirs[k] = Some q
    if n == 0 then return false
    var f = original
    let share = f.kind == wgpu.GPU_SHARE && f.size == 40
    let allowed = if c.opened then f.kind == wgpu.GPU_WIRE || share || f.kind == wgpu.GPU_VSYNC && f.size == 0 || f.kind == wgpu.GPU_PRESENT && f.size == 8 else f.kind == wgpu.GPU_OPEN && f.size == 16
    if n < 0 || !allowed then {
      finish caps k GONE_PROTOCOL "a frame or an index of its client's that is not one: closed"
      return false
    }
    f.stream = u16 (k + 1)
    if share then {
      let name = load u32 outgoing[0..40] 24
      if name != 0 then {
        var fromstream = u32 0xffffffff
        for i in 0..STREAMS {
          let peer = clients[i]
          if peer.used && !peer.gone && peer.voucher == k + 1 && peer.name == name then {
            fromstream = u32 (i + 1)
            break
          }
        }
        store outgoing[0..40] 24 fromstream
      }
    }
    if !puthost caps ring f outgoing[0..int f.size] then return false
    clients[k].peertail = queue.advance c.peertail n
    clients[k].opened = true
    if c.asked == 0 then clients[k].asked = cpuTicks ()
    framesout = framesout + 1
    return true
  }
  false
}

-- Send outstanding closes first, then one frame per client in rotating
-- order. A frame which did not fit gets first use of newly freed space.
fn toring caps ref Caps, ring view byte, port wchan arr byte -> int = {
  if full && std.atomic.load u32 ring HOST_TAIL == fulltail then return 0
  full = false
  var moved = 0
  for k in 0..STREAMS {
    if full then break
    if clients[k].closing && puthost caps ring { kind = CLOSE, stream = u16 (k + 1) } "" then {
      clients[k].closing = false
      clients[k].fences = clients[k].fences + 1
      moved = moved + 1
    }
  }
  let start = first
  for i in 0..STREAMS {
    if full then break
    let k = (start + i) % STREAMS
    if clients[k].used && fromclient caps k ring then {
      moved = moved + 1
      first = (k + 1) % STREAMS
    }
  }
  if moved != 0 && std.atomic.swap ring HOST_ASLEEP (u32 0) != 0 then {
    if !sendraw port "k" None then ringfailed caps "the knock on the GPU port"
    knocks = knocks + 1
  }
  moved
}

fn toclients caps ref Caps, ring view byte -> int = {
  var moved = 0
  for _ in 0..64 {
    use std.wgpu
    if !held then {
      let head = std.atomic.load u32 ring CELL_HEAD
      let tail = std.atomic.load u32 ring CELL_TAIL
      let n, f = queue.read ring[2 * Q..3 * Q] head tail incoming[0..wgpu.FRAME_MAX]
      if n < 0 then ringfailed caps "a frame or an index of vzrun's that is not one"
      if n == 0 then {
        if std.atomic.load u32 ring 8 != 0 && std.atomic.load u32 ring CELL_HEAD == tail then ringfailed caps "vzrun closed the ring"
        return moved
      }
      std.atomic.store ring CELL_TAIL (queue.advance tail n)
      held = true
      frame = f
    }
    let f = frame
    let loss = f.kind == wgpu.GPU_GONE && f.size == 8
    let surface = (f.kind == wgpu.GPU_OPEN || f.kind == wgpu.GPU_SURFACE) && f.size == 28
    let close = f.kind == CLOSE && f.size == 0
    let valid = loss || surface || close || f.kind == wgpu.GPU_WIRE || f.kind == wgpu.GPU_VSYNC && f.size == 16 || f.kind == wgpu.GPU_PRESENT && f.size == 0
    if !valid || f.stream == 0 || int f.stream > STREAMS then ringfailed caps "a frame of vzrun's that is not one"
    let k = int f.stream - 1
    let c = clients[k]
    if close then {
      if !c.used || c.fences == 0 then ringfailed caps "unexpected stream close echo"
      clients[k].fences = c.fences - 1
      if c.gone && c.unlisted && !c.closing && c.fences == 1 then clients[k] = Client { }
    } else if c.used && !c.ended && c.queues then {
      if !give caps k f incoming[0..int f.size] then {
        if !waiting then waits = waits + 1
        waiting = true
        return moved
      }
      if loss then {
        clients[k].opened = false
        finish caps k 0 "vzrun ended it"
      }
      if c.asked != 0 then {
        clients[k].waited = c.waited + (cpuTicks () - c.asked)
        clients[k].answers = c.answers + 1
        clients[k].asked = 0
      }
      framesin = framesin + 1
    }
    moved = moved + 1
    held = false
    waiting = false
  }
  moved
}

-- Spin for 50 us after work. A full outgoing ring has no room event.
-- If both queues are blocked for 10 ms, wait for the client to read.
-- A client frame can end its stream after this turn's delivery and
-- close passes. Discard its held reply and send any close with room.
fn run ring view byte, port wchan arr byte, knocksin rchan arr byte, boots rchan Boot = {
  let notify, inbox = channel Event 16
  var caps = Caps { notify = notify }
  var grants = Some boots
  var ready = false
  var start = cpuTicks ()
  loop {
    use std.atomic
    var moved = 0
    if !ready && atomic.load u32 ring 0 == MAGIC then {
      if load u32 ring 4 != VERSION || load u32 ring 12 != std.wgpu.DAWN then ringfailed caps "a ring of another version"
      ready = true
      print "gpu: the ring is mapped and vzrun said hello: " expected " clients\n"
    }
    var closes = false
    if ready then {
      let to = toclients caps ring
      moved = to + toring caps ring (clone port)
      for k in 0..STREAMS {
        if clients[k].used then tell caps k
        if clients[k].closing then closes = true
      }
      if !desktop && seen >= expected && ended == seen && minted == 0 && !closes then break
    }
    yield ()
    var work = false
    select {
      recv grants message => if let grant = message then {
        var b = grant
        boot caps b
        work = true
      } else grants = None
      recv inbox message => {
        var e = try message
        event caps e
        work = true
      }
      recv knocksin knock => {
        let _ = try knock
        work = true
      }
      default => { }
    }
    if moved != 0 || work then {
      start = cpuTicks ()
      continue
    }
    if closes && !full || held && clients[int frame.stream - 1].ended then continue
    let ticks = cpuTicks () - start
    let used = queue.used (atomic.load u32 ring CELL_HEAD) (atomic.load u32 ring CELL_TAIL)
    let stuck = held && Q - used < 8 + std.wgpu.FRAME_MAX && ticks >= cpuHz () / 100
    if ready && (full && !stuck || ticks < cpuHz () / 20000) then continue
    if !held then {
      atomic.store ring CELL_ASLEEP (u32 1)
      if atomic.load u32 ring CELL_HEAD != atomic.load u32 ring CELL_TAIL || atomic.load u32 ring 8 != 0 then {
        let _ = atomic.swap ring CELL_ASLEEP (u32 0)
        continue
      }
    }
    select {
      recv grants message => if let grant = message then {
        var b = grant
        boot caps b
      } else grants = None
      recv inbox message => {
        var e = try message
        event caps e
      }
      recv knocksin knock => { let _ = try knock }
    }
    if !held then { let _ = atomic.swap ring CELL_ASLEEP (u32 0) }
    start = cpuTicks ()
  }
  print "gpu: no client left: " framesout " frames to vzrun, " framesin " to clients, " notes " notes, " knocks " knocks; " waits " frames waited for a client's room\n"
}

fn main = {
  let _, boots = endpoint Boot
  var firstmsg = try recv boots
  if firstmsg.kind != u32 BootGpuRing then fail "expected GPU ring from init"
  if let mem = firstmsg.ring then {
    if memsize mem != 3 * Q then fail "mapping the ring"
    let ring = try map mem
    var b = try recv boots
    if b.kind != u32 BootGpu || b.count < 0 then fail "expected GPU port from init"
    if let device = b.port then {
      let tx, rx = std.mailbox.open device
      expected = b.count
      desktop = b.flags & 1 != 0
      run ring tx rx boots
      return
    }
  }
  fail "missing GPU grant from init"
}
