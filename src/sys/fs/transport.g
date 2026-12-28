-- Paired filesystem transport. Init grants two duplex endpoints. Only the
-- owner knows the grants and can publish a complete record. The link stays
-- open: after comparing inventories each end pushes what it commits, in its
-- own archive order, so an ancestor always leaves before its descendants.
type Boot = rec port opt cap Mailbox, owner opt cap Mailbox

type Link = rec tx wchan arr byte, rx rchan arr byte

-- mark goes in front of every message, on a port that several links share.
type Port = rec
  link Link,
  mark buffer MARK byte,
  window int,
  pos int,
  pending arr byte

fn refuse = {
  write "fspeer: refused\n"
  exit 1
}

fn open device cap Mailbox -> Link = {
  let tx, rx = std.mailbox.split arr byte device
  var checked = rx
  if !std.mailbox.valid checked then refuse ()
  Link { tx, checked }
}

-- The owner can announce a commit between a request and its reply.
global news bool

-- Records that are published here and not yet durable, as the peer numbers
-- them. The first durable of them can be accepted.
global landing buffer int

global durable int

fn notice bytes arr byte -> peer.Frame = {
  if let q = decode peer.Frame bytes then {
    if q.op == peer.CHANGED then news = true
    if q.op == peer.DURABLE then durable = landing.len
    return q
  }
  refuse ()
  peer.Frame { }
}

fn exchange owner ref Link, q peer.Frame -> peer.Frame = {
  if send owner.tx (encode q) then for bytes in owner.rx {
    let reply = notice bytes
    if reply.op != peer.CHANGED && reply.op != peer.DURABLE then return reply
  }
  refuse ()
  peer.Frame { }
}

fn local owner ref Link, q peer.Frame -> peer.Frame = {
  let reply = exchange owner q
  if reply.op != 0 then refuse ()
  reply
}

-- Control bytes cannot occur in escaped data or in a nibble of an ID. A
-- reboot can truncate either an escape or a control message. LANE and the
-- nibbles of a filesystem ID say whose link the bytes after them are, up to
-- the next LANE. Whoever holds such a port takes them out (sys.home.link).
const LANE byte = 252

const RESTART byte = 253
const READY byte = 254
const ESC byte = 255

-- A link that owes an answer for this long starts over. A lost frame, a
-- broken frame and a lost peer all end here. Nothing expires on an idle link.
const PATIENCE Duration = 5sec

const MARK int = 33

-- What a message has room for behind a mark.
const ROOM int = 4000 - MARK

fn mark id arr 16 byte -> buffer MARK byte = {
  var out = buffer MARK byte
  push out LANE
  for b in id {
    push out (b >> 4)
    push out (b & 15)
  }
  out
}

global epochid arr 32 byte
global ids arr 64 byte

-- One message is written to the port whole, so its mark stays with it.
fn emit p ref Port, data str = {
  var packet = arr 4000 byte
  let n = p.mark.len
  std.blit packet[0..n] p.mark
  std.blit packet[n..n + data.len] data
  if std.mailbox.submit p.link.tx packet[0..n + data.len] < 0 then refuse ()
}

-- The connection request answered last.
global answered arr 32 byte

-- The port fills while no peer reads it. The requests in it still count.
fn signal p ref Port, kind byte = {
  var packet = arr 65 byte
  packet[0] = kind
  store packet 1 epochid
  if kind == READY then {
    std.blit packet[33..65] ids[0..32]
    std.blit answered ids[0..32]
    emit p packet
    return
  }
  emit p packet[0..33]
}

fn put p ref Port, data str = {
  var packet = arr ROOM byte
  var n = 0
  for c in data {
    if n >= packet.len - 1 then {
      emit p packet[0..n]
      n = 0
    }
    if c >= LANE then {
      packet[n] = ESC
      n = n + 1
      packet[n] = c - LANE
    } else packet[n] = c
    n = n + 1
  }
  if n > 0 then emit p packet[0..n]
}

-- None after the deadline. The bytes come in the order the peer sent them.
fn one p ref Port, end MonoTime -> opt byte = {
  if p.pos == p.pending.len then {
    var arrived = false
    select {
      recv p.link.rx message => if let bytes = message then {
        p.pending = bytes
        p.pos = 0
        arrived = true
      }
      until end => return None
    }
    if !arrived || p.pending.len == 0 then refuse ()
  }
  let c = p.pending[p.pos]
  p.pos = p.pos + 1
  Some c
}

-- A cut can drop the middle of a control. Look for the next one.
fn wirebyte p ref Port, end MonoTime -> opt byte = {
  var c = byte 0
  if let first = one p end then c = first else return None
  while c == RESTART || c == READY {
    let n = if c == READY then 64 else 32
    var i = 0
    while i < n {
      var digit = byte 0
      if let next = one p end then digit = next else return None
      if digit == RESTART || digit == READY then {
        c = digit
        break
      }
      if digit > 15 then return Some 0
      ids[i] = digit
      i = i + 1
    }
    if i == n then break
  }
  Some c
}

-- Each attempt has a fresh ID, so an answer to an earlier one cannot pass.
-- Ignore a stale stream until the other end echoes this ID. Requests wait in
-- the port of an absent peer, so repeat them ever less often until it calls.
global attempts u64

fn connect p ref Port, epoch str = {
  attempts = attempts + 1
  var id = arr 16 byte
  std.blit id epoch
  store id 8 (load u64 epoch 8 ^ attempts)
  for i in 0..16 {
    epochid[2 * i] = id[i] >> 4
    epochid[2 * i + 1] = id[i] & 15
  }
  var wait = 1sec
  loop {
    signal p RESTART
    let end = monotime () + wait
    loop {
      if let c = wirebyte p end then {
        if c == RESTART then {
          signal p READY
          if wait > 2sec then {
            wait = 1sec
            break
          }
        }
        if c == READY && blobs.same ids[32..64] epochid then {
          signal p READY
          return
        }
      } else break
    }
    if wait < 300sec then wait = 2 * wait
  }
}

-- How a pass or the live link ended. Again means that the peer restarted and
-- has our READY. Lost means that this end must open a new connection.
type End = enum#u32 Done#0 | Again#1 | Lost#2

-- A peer that waited for its link has sent one request many times.
fn read p ref Port, dst view byte -> End = {
  let end = monotime () + PATIENCE
  var escaped = false
  var n = 0
  while n < dst.len {
    var c = byte 0
    if let next = wirebyte p end then c = next else return Lost
    if c == READY || c == RESTART && blobs.same ids[0..32] answered then continue
    if c == RESTART then {
      signal p READY
      return Again
    }
    if escaped then {
      if c > ESC - LANE then return Lost
      dst[n] = c + LANE
      escaped = false
    } else if c == ESC then {
      escaped = true
      continue
    } else dst[n] = c
    n = n + 1
  }
  Done
}

-- Inventory keys sort by unsigned big-endian serial, then record hash.
type Key = arr 40 byte

-- A record whose files' contents travel apart from it is alone on the link
-- until the peer can read it, so that nothing behind it arrives too early.
type Item = rec
  key Key,
  slot int,
  size int,
  apart bool,
  contents bool

-- What the other end has of each local archive slot. A record it holds for a
-- missing ancestor is offered again after the next one it accepts, and one it
-- has no room for after RETRY, then twice that and so on. One it refuses stays with its author, and
-- stops nothing but its own descendants. The peer keeps a Lacking one and
-- waits for contents that the record names.
type State = enum#u32 Unsent#0 | Sent#1 | Held#2 | Waiting#3 | Refused#4 | Blocked#5 | Lacking#6

const RETRY Duration = 30sec

global states arr GENERATIONS State

-- Records that waited for contents, so the next one waits for their answer.
global apart arr GENERATIONS bool

global items buffer GENERATIONS Item
global wants buffer GENERATIONS Key
global wire arr std.kvts.FRAME_MAX byte

fn keyof row ref peer.Frame -> Key = {
  var k = arr 40 byte
  var serial = u64 row.index
  for i in 0..8 {
    k[7 - i] = byte (serial & 255)
    serial = serial >> 8
  }
  store k 8 row.digest
  k
}

fn listed owner ref Link, start int -> opt Item = {
  var row = local owner { op = 1, index = start }
  if row.index == -1 then return None
  if row.index < 1 || row.index > GENERATIONS || row.offset < start || row.offset >= GENERATIONS || row.size < 1 || row.size > peer.MAX then refuse ()
  Some Item { keyof row, row.offset, row.size, row.data[0] != 0, false }
}

fn inventory owner ref Link, pass int = {
  trim items
  trim wants
  let root = local owner { index = pass }
  if std.kvts.reset root.digest < 0 then refuse ()
  var start = 0
  while start < GENERATIONS {
    if let item = listed owner start then {
      if std.kvts.insert item.key < 0 then refuse ()
      push items item
      start = item.slot + 1
    } else break
  }
}

fn compare p ref Port, pulling bool -> End = {
  use std.kvts
  if kvts.begin pulling < 0 then refuse ()
  loop {
    let event, count = kvts.next wire
    match event {
      kvts.DONE => return Done
      kvts.OUTPUT => put p wire[0..count]
      kvts.KEY => {
        if wants.len >= GENERATIONS || count != 40 then return Lost
        var k = arr 40 byte
        std.blit k wire[0..count]
        push wants k
      }
      kvts.INPUT => {
        let head = read p wire[0..4]
        if head != Done then return head
        let size = int (load u32 wire 0)
        if size < 8 || size > wire.len then return Lost
        let rest = read p wire[4..size]
        if rest != Done then return rest
        if kvts.feed wire[0..size] < 0 then return Lost
      }
      _ => return Lost
    }
  }
  Lost
}

-- The puller names what it lacks. Everything else in the server's inventory
-- is held already. The records themselves travel on the live link, where the
-- server can put them in its own order.
fn survey p ref Port, owner ref Link, pulling bool -> End = {
  inventory owner (if pulling then peer.PULL else peer.SERVE)
  let compared = compare p pulling
  if compared != Done then return compared
  let end = arr 40 byte
  if pulling then {
    for k in wants { put p k }
    put p end
    return Done
  }
  for item in items { states[item.slot] = Held }
  for _ in 0..GENERATIONS + 1 {
    var k = arr 40 byte
    let got = read p k
    if got != Done then return got
    if blobs.same k end then return Done
    var found = false
    for item in items {
      if blobs.same item.key k then {
        states[item.slot] = Unsent
        found = true
      }
    }
    if !found then return Lost
  }
  Lost
}

-- Live frames. A record is one GROUP and its PARTs, which other frames can
-- separate. Every answer names the sender's slot. CREDIT returns part bytes,
-- so one large record cannot fill the port behind it.
const GROUP byte = 1

const PART byte = 2
const ACCEPT byte = 3
const WAIT byte = 4
const CREDIT byte = 5
const IDLE byte = 6
const REFUSE byte = 7
const LATER byte = 8
const WANT byte = 9
const BODY byte = 10
const SHOWN byte = 11
const GONE byte = 12
const PARTED int = 5 + peer.PART
const WINDOW int = 512 * 1024

-- Links on one port have that room together, and each end counts alike.
const SHARED int = WINDOW / 8

type Live = rec
  next int,
  waiting int,
  refused int,
  blocked int,
  retry MonoTime,
  delay Duration,
  item Item,
  sent int,
  alone int,
  wanted std.fs.Digest,
  owed int,
  window int,
  idle bool,
  origin int,
  size int,
  contents bool,
  taken int,
  used int,
  heard MonoTime,
  step bool,
  theirs bool

fn answer p ref Port, kind byte, value int = {
  var frame = arr 5 byte
  frame[0] = kind
  store frame 1 (u32 value)
  put p frame
}

-- Ask the owner to publish the record, now or once more after contents it
-- lacked. Answer with what became of it, or ask for the next contents.
fn finish p ref Port, owner ref Link, l ref Live = {
  let done = exchange owner { op = 5 }
  if done.op == peer.LACKING then {
    var ask = arr 37 byte
    ask[0] = WANT
    store ask 1 (u32 l.origin)
    std.blit ask[5..37] done.digest
    put p ask
    return
  }
  if done.op == 0 then {
    if done.index < 0 || done.index >= GENERATIONS then refuse ()
    states[done.index] = Held
    if done.data[0] != 0 then {
      push landing l.origin
      answer p SHOWN l.origin
      return
    }
  }
  answer p (if done.op == 0 then ACCEPT else if done.op == peer.WITHHELD then WAIT else if done.op == peer.BLOCKED then LATER else REFUSE) l.origin
}

fn again l ref Live, state State = {
  for i in 0..GENERATIONS { if states[i] == state then states[i] = Unsent }
  l.next = 0
}

-- Take one frame. Only the owner's durable publication is accepted. A record
-- that lacks contents while others are on their way is offered again by itself.
fn take p ref Port, owner ref Link, l ref Live -> End = {
  var head = arr 5 byte
  let got = read p head
  if got != Done then return got
  let value = int (load u32 head 1)
  l.heard = monotime ()
  match head[0] {
    GROUP => {
      var rest = arr 44 byte
      let more = read p rest
      if more != Done then return more
      let size = int (load u32 rest 40)
      var serial = u64 0
      for i in 0..8 { serial = serial << 8 | u64 rest[i] }
      if l.size != 0 || value >= GENERATIONS || serial == 0 || serial > u64 GENERATIONS || size < compact.HEADER || size > peer.MAX then return Lost
      var digest = arr 32 byte
      std.blit digest rest[8..40]
      let _ = local owner { op = 3, index = int serial, size = size, digest = digest }
      l.origin = value
      l.size = size
      l.taken = 0
      l.contents = false
    }
    BODY => {
      var q = peer.Frame { op = 9 }
      let more = read p q.data[0..64]
      if more != Done then return more
      let size = load int q.data 8
      if l.size != 0 || size < 0 || size > blobs.CAPACITY - blobs.HEADER then return Lost
      if (exchange owner q).op != 0 then return Lost
      l.size = size
      l.taken = 0
      l.contents = true
      if size == 0 then {
        let _ = local owner { op = 11 }
        finish p owner l
      }
    }
    PART => {
      if value < 1 || value > peer.PART || value > l.size - l.taken then return Lost
      var q = peer.Frame { op = (if l.contents then 10 else 4), offset = l.taken, size = value }
      let more = read p q.data[0..value]
      if more != Done then return more
      let _ = local owner q
      l.taken = l.taken + value
      l.used = l.used + value
      if l.used >= p.window / 4 then {
        answer p CREDIT l.used
        l.used = 0
      }
      if l.taken == l.size then {
        l.size = 0
        if l.contents then { let _ = local owner { op = 11 } }
        finish p owner l
      }
    }
    CREDIT => {
      if value < 1 || value > l.window then return Lost
      l.window = l.window - value
    }
    ACCEPT | WAIT | REFUSE | LATER => {
      if value >= GENERATIONS then return Lost
      if states[value] != Sent then return Done
      l.owed = l.owed - 1
      if head[0] == ACCEPT then l.delay = RETRY
      if head[0] == WAIT then {
        states[value] = Waiting
        l.waiting = l.waiting + 1
      } else if head[0] == LATER then {
        states[value] = Blocked
        if l.blocked == 0 then {
          l.retry = monotime () + l.delay
          if l.delay < 1hour then l.delay = 2 * l.delay
        }
        l.blocked = l.blocked + 1
      } else if head[0] == REFUSE then {
        states[value] = Refused
        l.refused = l.refused + 1
        print "fspeer: the peer refused the record in slot " (value + 1) "\n"
      } else {
        states[value] = Held
        if l.waiting != 0 then {
          again l Waiting
          l.waiting = 0
        }
      }
    }
    WANT => {
      var wanted = arr 32 byte
      let more = read p wanted
      if more != Done then return more
      if value >= GENERATIONS || states[value] != Sent || value != l.alone && apart[value] then return Lost
      l.owed = l.owed - 1
      if value == l.alone then {
        l.wanted = wanted
        states[value] = Lacking
      } else {
        apart[value] = true
        states[value] = Unsent
        if value < l.next then l.next = value
      }
    }
    GONE => {
      if l.size != 0 || (exchange owner { op = 12 }).op != 0 then return Lost
      finish p owner l
    }
    SHOWN => if value == l.alone && states[value] == Sent then l.alone = -1
    IDLE => l.theirs = true
    _ => return Lost
  }
  Done
}

-- Send at most one part, and say whether there was one to send.
fn offer p ref Port, owner ref Link, l ref Live -> bool = {
  if l.item.size == 0 && l.alone >= 0 then {
    if states[l.alone] == Sent then return false
    if states[l.alone] == Lacking then return contents p owner l
    l.alone = -1
  }
  if l.item.size == 0 then {
    while l.next < GENERATIONS && states[l.next] != Unsent { l.next = l.next + 1 }
    if l.next == GENERATIONS then return false
    let found = listed owner l.next
    if let item = found then {
      l.next = item.slot
      if states[item.slot] != Unsent then return true
      l.item = item
      l.sent = 0
      if item.apart || apart[item.slot] then l.alone = item.slot
      var head = arr 49 byte
      head[0] = GROUP
      store head 1 (u32 item.slot)
      store head 5 item.key
      store head 45 (u32 item.size)
      put p head
      if l.owed == 0 then l.heard = monotime ()
      states[item.slot] = Sent
      l.owed = l.owed + 1
      l.idle = false
    } else return false
  }
  if l.window + peer.PART > p.window then return false
  let part = local owner { op = (if l.item.contents then 8 else 2), index = l.item.slot, offset = l.sent }
  if part.size < 1 || part.size > peer.PART || part.size > l.item.size - l.sent then refuse ()
  var head = arr PARTED byte
  head[0] = PART
  store head 1 (u32 part.size)
  std.blit head[5..5 + part.size] part.data[0..part.size]
  put p head[0..5 + part.size]
  l.sent = l.sent + part.size
  l.window = l.window + part.size
  if l.sent == l.item.size then {
    l.item.size = 0
    if l.item.contents then awaited l l.item.slot
  }
  true
}

-- The answer to a record comes after the contents that it was waiting for.
fn awaited l ref Live, slot int = {
  states[slot] = Sent
  l.owed = l.owed + 1
}

-- Start the contents the peer asked for.
fn contents p ref Port, owner ref Link, l ref Live -> bool = {
  let slot = l.alone
  let found = exchange owner { op = 7, index = slot, digest = l.wanted }
  if found.op == peer.GONE then {
    if !owing l then l.heard = monotime ()
    answer p GONE slot
    awaited l slot
    return true
  }
  if found.op != 0 then {
    states[slot] = Refused
    l.refused = l.refused + 1
    print "fspeer: the record in slot " (slot + 1) " needs contents that are not here or not granted\n"
    return true
  }
  var head = arr 69 byte
  head[0] = BODY
  std.blit head[5..69] found.data[0..64]
  put p head
  if !owing l then l.heard = monotime ()
  l.item = Item { slot = slot, size = found.size, contents = true }
  l.sent = 0
  if found.size == 0 then awaited l slot
  true
}

fn accept p ref Port = {
  var rest = buffer int
  for i in 0..landing.len {
    if i < durable then answer p ACCEPT landing[i] else push rest landing[i]
  }
  landing = rest
  durable = 0
}

fn owing l ref Live -> bool = l.owed != 0 || l.size != 0 || l.item.size != 0

-- An idle link sets no timer.
fn deadline l ref Live -> opt MonoTime = {
  if owing l then return Some (l.heard + PATIENCE)
  if l.blocked != 0 then Some l.retry else None
}

fn live p ref Port, owner ref Link -> End = {
  let _ = local owner { index = peer.LIVE }
  landing = buffer int
  durable = 0
  var l = Live { alone = -1, heard = monotime (), delay = RETRY }
  loop {
    while p.pos < p.pending.len {
      let taken = take p owner l
      if taken != Done then return taken
    }
    news = false
    if durable != 0 then accept p
    if offer p owner l then {
      select {
        recv p.link.rx message => if let bytes = message then {
          p.pending = bytes
          p.pos = 0
        } else refuse ()
        default => { }
      }
      continue
    }
    if l.owed == 0 && l.item.size == 0 && !l.idle then {
      l.idle = true
      answer p IDLE 0
    }
    if l.idle && l.theirs && l.blocked == 0 && !l.step then {
      l.step = true
      joined = true
      print "fspeer: in step, " l.waiting " waiting, " l.refused " refused\n"
    }
    if news || durable != 0 then continue
    var broken = false
    select {
      recv p.link.rx message => if let bytes = message then {
        p.pending = bytes
        p.pos = 0
      } else broken = true
      recv owner.rx message => if let bytes = message then {
        let told = notice bytes
        if told.op != peer.CHANGED && told.op != peer.DURABLE then broken = true
      } else broken = true
      until (deadline l) => {
        let now = monotime ()
        if owing l && now >= l.heard + PATIENCE then return Lost
        if l.blocked != 0 && now >= l.retry then {
          again l Blocked
          l.blocked = 0
        }
      }
    }
    if broken then refuse ()
  }
  Lost
}

-- Whether this connection got as far as being in step.
global joined bool

-- Both ends must open the same filesystem. Each then tells its owner which
-- mount writes the other direction. The lower epoch pulls first.
fn greet p ref Port, owner ref Link, root peer.Frame, first ref bool -> End = {
  put p root.data[0..32]
  var theirs = arr 32 byte
  let got = read p theirs
  if got != Done then return got
  if !blobs.same theirs[16..32] root.data[16..32] || blobs.same theirs[0..16] root.data[0..16] || blobs.same theirs[0..16] (arr 16 byte) then {
    write "fspeer: the other end has another filesystem\n"
    return Lost
  }
  var q = peer.Frame { op = 6 }
  std.blit q.data[0..16] theirs[0..16]
  let _ = local owner q
  first = resolver.names.compare root.data[0..16] theirs[0..16] < 0
  Done
}

fn session p ref Port, owner ref Link, root peer.Frame -> End = {
  for i in 0..GENERATIONS {
    states[i] = Unsent
    apart[i] = false
  }
  var first = false
  let met = greet p owner root first
  if met != Done then return met
  let one = survey p owner first
  if one != Done then return one
  let two = survey p owner (!first)
  if two != Done then return two
  live p owner
}

fn main boots rchan Boot = {
  var b = try recv boots
  let device = b.port
  let service = b.owner
  run (open (try device)) (open (try service)) (buffer MARK byte)
}

-- Whoever mounts a project itself has the two channels already, and gives a
-- mark if others share the port.
-- Connections that keep failing are tried less often.
fn run device Link, service Link, mark buffer MARK byte = {
  var p = Port { link = device, mark = mark, window = (if mark.len == 0 then WINDOW else SHARED) }
  var owner = service
  let root = local owner { }
  connect p root.data[0..16]
  var pause = 0sec
  loop {
    joined = false
    let end = session p owner root
    write "fspeer: link restarted\n"
    if end != Lost then continue
    if joined then pause = 0sec else {
      let resume = monotime () + pause
      select { until resume => { } }
      pause = if pause == 0sec then 1sec else if pause < 8sec then 2 * pause else pause
    }
    connect p root.data[0..16]
  }
}
