-- The session owns the current offer, including eager bytes, across desktop
-- restarts. Init gives each participant a private channel, and the bridge
-- its own channel. Each peer serves its own input in order. A slow recipient
-- backpressures the peer serving it while others keep making progress.
const HOST int = 0

-- Three G channel headers per peer plus the admin and event channels fit in 64.
const PEERS int = 16

const MAX_BYTES int = 16777216
const MAX_READS int = 8

type Port = rec
  tx opt wchan arr byte,
  reader opt task int,
  guarded bool,
  take opt rchan bool,
  give opt wchan bool,
  gen u32,
  local u64

type Host = rec device opt cap Clipboard

type Grant = rec
  device opt cap Clipboard,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  slot int

type Event = rec peer int, generation u32

type Format = rec
  item u16,
  index u16,
  promised bool,
  name buffer 255 byte,
  offset int,
  size int

type Offer = rec
  id u64,
  owner int,
  generation u32,
  original u64,
  items int,
  formats buffer 1024 Format,
  bytes buffer MAX_BYTES byte

-- The two banks keep the last published value intact during construction.
global offers arr 2 Offer

global pending u64
global liveports arr PEERS Port
global exported u64
global current int
global serial u64
global staging bool
global eager bool
global stageid u32
global request u32

type Route = rec
  used bool,
  source int,
  caller u32,
  destination int,
  original std.clipboard.Head,
  forwarded std.clipboard.Head,
  operation byte,
  submitted bool,
  snapshot u64,
  received int

global routes arr MAX_READS Route

-- Each successful native gesture grants exactly one private snapshot. Several
-- gestures can refer to the same unchanged pasteboard, even in one client.
type Snapshot = rec
  owner int,
  generation u32,
  id u64,
  native u64

global snapshots arr MAX_READS Snapshot

fn remember owner int, gen u32, native u64 -> u64 = {
  for i in 0..MAX_READS {
    if snapshots[i].id == 0 then {
      serial = serial + 1
      snapshots[i] = Snapshot { owner = owner, generation = gen, id = serial, native = native }
      return serial
    }
  }
  0
}

fn snapshot owner int, gen u32, id u64 -> int = {
  if id != 0 then for i in 0..MAX_READS {
    if snapshots[i].id == id && snapshots[i].owner == owner && snapshots[i].generation == gen then return i
  }
  -1
}

fn release ports ref arr PEERS Port, i int = {
  let native = snapshots[i].native
  snapshots[i] = Snapshot { }
  enqueue ports HOST std.clipboard.Head { op = std.clipboard.RELEASE, offer = native } 0
}

fn reader slot int, gen u32, rx rchan arr byte, tx wchan Event -> int = {
  for packet in rx {
    if packet.len <= std.clipboard.MAX_PACKET then handle (ref liveports) slot packet
  }
  disconnect (ref liveports) slot
  let sent = send tx Event { peer = slot, generation = gen + 1 }
  0
}

-- One writer at a time can enter a peer's cross-cell channel. The local
-- token keeps other writers parked without using any supervisor queue slots.
fn sendto ports ref arr PEERS Port, slot int, h std.clipboard.Head, body str -> bool = {
  if let end = ports[slot].tx then {
    let out = clone end
    ports[slot].tx = Some end
    if !ports[slot].guarded then {
      ports[slot].guarded = true
      let give, take = channel bool 1
      try send give true
      ports[slot].give = Some give
      ports[slot].take = Some take
    }
    if let g = ports[slot].give then if let t = ports[slot].take then {
      let give = clone g
      let take = clone t
      ports[slot].give = Some g
      ports[slot].take = Some t
      let packet = std.clipboard.packet h body
      let turn = try recv take
      let sent = send out packet
      try send give true
      return sent
    }
  }
  false
}

-- Reserve room for the provider requests and their eventual completions.
-- One worker per destination delivers the controls in order, even if a
-- different reader or publisher has stopped receiving from its channel.
const CONTROLS int = 2 * MAX_READS + 2

type Control = rec h std.clipboard.Head, value u64

type Outbox = rec
  generation u32,
  records arr CONTROLS Control,
  releaseowed u64,
  head int,
  count int,
  busy bool,
  worker opt task int

global outboxes arr PEERS Outbox

fn room slot int -> bool = {
  var count = outboxes[slot].count
  for i in 0..MAX_READS {
    if routes[i].used && routes[i].source == slot && routes[i].caller == outboxes[slot].generation then count = count + 1
    if slot == HOST && snapshots[i].id != 0 then count = count + 1
    if slot == HOST && routes[i].used && routes[i].operation == std.clipboard.PUBLISH && !routes[i].submitted then count = count + 1
  }
  count < CONTROLS - 1
}

-- One extra slot remains for the publishing cell's OK after queuing a
-- RELEASE to itself. Every admitted route claims its terminal reply, and
-- every imported snapshot claims a native RELEASE until it is closed. A
-- publication that is still streaming owns a native PUBLISH queue slot.
fn appendcontrol slot int, c Control = {
  assert outboxes[slot].count < CONTROLS
  let index = (outboxes[slot].head + outboxes[slot].count) % CONTROLS
  outboxes[slot].records[index] = c
  outboxes[slot].count = outboxes[slot].count + 1
}

-- A completed send can resume after disconnect dropped its task and the
-- same slot already serves a replacement. Only the owning generation can
-- consume a queued record or mark its writer idle.
fn writecontrols slot int, gen u32, out wchan arr byte -> int = {
  while outboxes[slot].generation == gen && outboxes[slot].count > 0 {
    let c = outboxes[slot].records[outboxes[slot].head]
    let packet = if c.h.op == std.clipboard.IMPORT then std.clipboard.packet c.h (encode c.value) else if c.h.op == std.clipboard.DONE then std.clipboard.packet c.h (encode (byte c.value)) else std.clipboard.packet c.h ""
    let sent = send out packet
    if outboxes[slot].generation != gen then return 0
    outboxes[slot].head = (outboxes[slot].head + 1) % CONTROLS
    outboxes[slot].count = outboxes[slot].count - 1
    if !sent then {
      outboxes[slot].count = 0
      break
    }
    if outboxes[slot].releaseowed != 0 && room slot then {
      appendcontrol slot Control { h = std.clipboard.Head { op = std.clipboard.RELEASE, offer = outboxes[slot].releaseowed } }
      outboxes[slot].releaseowed = 0
    }
  }
  if outboxes[slot].generation == gen then outboxes[slot].busy = false
  0
}

fn enqueue ports ref arr PEERS Port, slot int, h std.clipboard.Head, value u64 = {
  if let end = ports[slot].tx then {
    appendcontrol slot Control { h = h, value = value }
    if !outboxes[slot].busy then {
      outboxes[slot].busy = true
      outboxes[slot].worker = Some (go writecontrols slot ports[slot].gen (clone end))
    }
    ports[slot].tx = Some end
  }
}

fn post ports ref arr PEERS Port, slot int, h std.clipboard.Head, value u64 -> bool = {
  if !room slot || !ready ports slot then return false
  enqueue ports slot h value
  true
}

fn receipt ports ref arr PEERS Port, slot int, h std.clipboard.Head, status byte = {
  var r = h
  r.op = std.clipboard.DONE
  enqueue ports slot r (u64 status)
}

fn message ports ref arr PEERS Port, slot int, original std.clipboard.Head, op byte, body str -> bool = {
  var h = original
  h.op = op
  sendto ports slot h body
}

fn done ports ref arr PEERS Port, slot int, h std.clipboard.Head, status byte = {
  let sent = message ports slot h std.clipboard.DONE (encode status)
}

fn route ports ref arr PEERS Port, source int, dest int, h std.clipboard.Head, offer u64 -> int = {
  if !room source || h.op == std.clipboard.PUBLISH && !room HOST then return -1
  for i in 0..MAX_READS {
    if !routes[i].used then {
      request = request + 1 & 0x7FFFFFFF
      if request == 0 then request = 1
      var f = h
      f.request = if dest == HOST then request else request | 0x80000000
      f.offer = offer
      routes[i] = Route { used = true, source = source, caller = ports[source].gen, destination = dest, original = h, forwarded = f, operation = h.op }
      return i
    }
  }
  -1
}

fn lookup offer ref Offer, item u16, format u16 -> int = {
  for i in 0..offer.formats.len {
    if offer.formats[i].item == item && offer.formats[i].index == format then return i
  }
  -1
}

-- UTF-8 type identifiers are opaque; NUL cannot name an AppKit type.
fn typename s str -> bool = {
  if s.len == 0 then return false
  var i = 0
  while i < s.len {
    let lead = s[i]
    i = i + 1
    if lead == 0 then return false
    if lead < 128 then continue
    if lead < 194 || lead > 244 then return false
    let n = if lead < 224 then 1 else if lead < 240 then 2 else 3
    if n > s.len - i then return false
    let b = s[i]
    if lead == 224 && b < 160 || lead == 237 && b >= 160 || lead == 240 && b < 144 || lead == 244 && b >= 144 then return false
    for j in i..i + n { if s[j] & 192 != 128 then return false }
    i = i + n
  }
  true
}

fn addformat offer ref Offer, h std.clipboard.Head, body str -> byte = {
  if body.len < 2 || body[0] > 1 || !typename body[1..body.len] || int h.item >= offer.items then return std.clipboard.INVALID
  var next = 0
  for i in 0..offer.formats.len {
    if offer.formats[i].item > h.item then return std.clipboard.INVALID
    if offer.formats[i].item == h.item then {
      next = next + 1
      if std.ap.equal offer.formats[i].name body[1..body.len] then return std.clipboard.INVALID
    }
  }
  if int h.format != next then return std.clipboard.INVALID
  if next >= 32 || body.len - 1 > 255 then return std.clipboard.LIMIT
  var f = Format { item = h.item, index = h.format, promised = body[0] == 1, offset = offer.bytes.len }
  for b in body[1..body.len] { push f.name b }
  push offer.formats f
  std.clipboard.OK
}

-- A publication can replace either bank while a reader is parked on
-- TAKEN. Validate the identity before each slice. sendto copies its packet
-- before suspending, so in-flight bytes always belong to that offer.
fn bytes ports ref arr PEERS Port, dest int, h std.clipboard.Head, bank int, f Format -> bool = {
  var pos = 0
  while pos < f.size {
    if offers[bank].id != h.offer then {
      if h.op == std.clipboard.READ then done ports dest h std.clipboard.STALE
      return false
    }
    let end = if f.size - pos > std.clipboard.CHUNK then pos + std.clipboard.CHUNK else f.size
    if !message ports dest h std.clipboard.DATA offers[bank].bytes[f.offset + pos..f.offset + end] then return false
    pos = end
  }
  if h.op != std.clipboard.READ && offers[bank].id != h.offer then return false
  message ports dest h std.clipboard.END_DATA ""
}

-- Native PUBLISH changes the pasteboard. Its caller queues that record
-- behind earlier imports, reads and releases after staging these bytes.
fn manifest ports ref arr PEERS Port, dest int, r u32, bank int, export bool -> bool = {
  var h = std.clipboard.Head { op = std.clipboard.BEGIN, request = r, offer = offers[bank].id }
  let n = offers[bank].formats.len
  if !sendto ports dest h (encode (u16 offers[bank].items)) then return false
  for i in 0..n {
    if offers[bank].id != h.offer then {
      h.item = 0
      h.format = 0
      if !export then done ports dest h std.clipboard.STALE
      return false
    }
    let f = offers[bank].formats[i]
    h.item = f.item
    h.format = f.index
    var decl = buffer 256 byte
    push decl (if f.promised then byte 1 else byte 0)
    for b in f.name { push decl b }
    if !message ports dest h std.clipboard.FORMAT decl then return false
    if export && !f.promised && !bytes ports dest h bank f then return false
  }
  h.item = 0
  h.format = 0
  if export then return offers[bank].id == h.offer
  message ports dest h std.clipboard.PUBLISH ""
}

fn ready ports ref arr PEERS Port, slot int -> bool = {
  if let out = ports[slot].tx then {
    ports[slot].tx = Some out
    return true
  }
  false
}

-- A replaced owner can be backpressured. Keep its release in the session
-- until it is queued. Reserve room for the notice before asking the Mac to
-- publish, so its eventual acceptance never has to be rolled back.
fn flushrelease ports ref arr PEERS Port, slot int = {
  let old = outboxes[slot].releaseowed
  if old != 0 then {
    if post ports slot std.clipboard.Head { op = std.clipboard.RELEASE, offer = old } 0 then outboxes[slot].releaseowed = 0
  }
}

-- Commit only an accepted bank. Detach old read routes before any send can
-- suspend and a peer or a request slot can be reused.
fn accept ports ref arr PEERS Port, native bool = {
  let old = current
  current = 1 - current
  exported = if native then offers[current].id else u64 0
  pending = 0
  let past = offers[old].id
  if past == 0 then return
  let owner = offers[old].owner
  if ports[owner].gen == offers[old].generation then outboxes[owner].releaseowed = offers[old].original
  flushrelease ports owner
  for i in 0..MAX_READS {
    let r = routes[i]
    if r.used && r.operation == std.clipboard.READ && r.destination == owner && r.original.offer == past then {
      routes[i].used = false
      if ports[r.source].gen == r.caller then receipt ports r.source r.original std.clipboard.STALE
    }
  }
}

fn reject id u64 = {
  if id == pending then {
    offers[1 - current].id = 0
    pending = 0
  }
}

fn commit ports ref arr PEERS Port, peer int, h std.clipboard.Head = {
  staging = false
  let bank = 1 - current
  serial = serial + 1
  let id = serial
  offers[bank].id = id
  pending = id
  let owner = offers[current].owner
  if offers[current].id != 0 && ports[owner].gen == offers[current].generation then {
    flushrelease ports owner
    if outboxes[owner].releaseowed != 0 then {
      reject id
      done ports peer h std.clipboard.LIMIT
      return
    }
  }
  if !ready ports HOST then {
    if !room peer then {
      reject id
      done ports peer h std.clipboard.LIMIT
      return
    }
    accept ports false
    receipt ports peer h std.clipboard.OK
    return
  }
  let i = route ports peer HOST h id
  if i < 0 then {
    reject id
    done ports peer h std.clipboard.LIMIT
    return
  }
  let number = routes[i].forwarded.request
  let sent = manifest ports HOST number bank true
  if !routes[i].used || routes[i].forwarded.request != number then return
  if sent then {
    routes[i].submitted = true
    enqueue ports HOST routes[i].forwarded 0
  } else {
    routes[i].used = false
    reject id
    receipt ports peer h std.clipboard.GONE
  }
}

fn stage ports ref arr PEERS Port, peer int, h std.clipboard.Head, body str = {
  let k = 1 - current
  if h.op == std.clipboard.BEGIN then {
    if h.offer == 0 || h.item != 0 || h.format != 0 || body.len != 2 then {
      done ports peer h std.clipboard.INVALID
      return
    }
    if load u16 body 0 > 32 || staging && offers[k].owner != peer then {
      done ports peer h std.clipboard.LIMIT
      return
    }
    if pending != 0 then {
      done ports peer h std.clipboard.LIMIT
      return
    }
    staging = true
    offers[k].id = 0
    stageid = h.request
    eager = false
    offers[k].items = int (load u16 body 0)
    offers[k].generation = ports[peer].gen
    offers[k].owner = peer
    offers[k].original = h.offer
    trim offers[k].formats
    trim offers[k].bytes
    return
  }
  if !staging || h.request != stageid || h.offer != offers[k].original || peer != offers[k].owner then {
    done ports peer h std.clipboard.STALE
    return
  }
  if h.op == std.clipboard.FORMAT && !eager then {
    let status = addformat (ref offers[k]) h body
    if status != std.clipboard.OK then {
      staging = false
      done ports peer h status
      return
    }
    eager = body[0] == 0
    return
  }
  if eager then {
    let f = offers[k].formats.len - 1
    if h.item == offers[k].formats[f].item && h.format == offers[k].formats[f].index then {
      if h.op == std.clipboard.DATA && body.len != 0 then {
        if MAX_BYTES - offers[k].bytes.len < body.len then {
          staging = false
          done ports peer h std.clipboard.LIMIT
          return
        }
        for b in body { push offers[k].bytes b }
        offers[k].formats[f].size = offers[k].formats[f].size + body.len
        return
      }
      if h.op == std.clipboard.END_DATA && body.len == 0 then {
        eager = false
        return
      }
    }
  }
  if !eager && h.op == std.clipboard.PUBLISH && h.item == 0 && h.format == 0 && body.len == 0 then {
    var complete = 0
    for i in 0..offers[k].formats.len {
      if offers[k].formats[i].index == 0 then complete = complete + 1
    }
    if complete == offers[k].items then {
      commit ports peer h
      return
    }
  }
  staging = false
  done ports peer h std.clipboard.INVALID
}

fn pull ports ref arr PEERS Port, peer int, h std.clipboard.Head = {
  var dest = HOST
  var offer = u64 0
  if h.offer == offers[current].id && h.offer != 0 && (peer == HOST && h.offer == exported || peer != HOST && ports[peer].local == h.offer) then {
    let i = lookup (ref offers[current]) h.item h.format
    if i < 0 then {
      done ports peer h std.clipboard.INVALID
      return
    }
    let f = offers[current].formats[i]
    if !f.promised then {
      let bank = current
      let sent = bytes ports peer h bank f
      return
    }
    dest = offers[current].owner
    offer = offers[current].original
    if ports[dest].gen != offers[current].generation || !ready ports dest then {
      done ports peer h std.clipboard.GONE
      return
    }
  } else {
    let i = snapshot peer ports[peer].gen h.offer
    if peer == HOST || i < 0 || !ready ports HOST then {
      done ports peer h std.clipboard.STALE
      return
    }
    offer = snapshots[i].native
  }
  let k = route ports peer dest h offer
  if k < 0 then {
    done ports peer h std.clipboard.LIMIT
    return
  }
  let forwarded = routes[k].forwarded
  if !post ports dest forwarded 0 && routes[k].used && forwarded.request == routes[k].forwarded.request then {
    routes[k].used = false
    let status = if ready ports dest then std.clipboard.LIMIT else std.clipboard.GONE
    receipt ports peer h status
  }
}

-- The refused native snapshot has no Garden readers.
fn relay ports ref arr PEERS Port, peer int, h std.clipboard.Head, body str -> bool = {
  for i in 0..MAX_READS {
    if !routes[i].used || routes[i].destination != peer || routes[i].forwarded.request != h.request then continue
    let dest = routes[i].source
    var reply = routes[i].original
    let op = routes[i].operation
    if peer == HOST && op == std.clipboard.PUBLISH then {
      let id = routes[i].forwarded.offer
      if h.op == std.clipboard.DONE && h.offer == id && id == pending && body.len == 1 && body[0] <= std.clipboard.INVALID && (body[0] != std.clipboard.OK || routes[i].submitted && h.item == 0 && h.format == 0) then {
        let caller = routes[i].caller
        routes[i].used = false
        if body[0] == std.clipboard.OK then accept ports true else reject id
        if ports[dest].gen == caller then receipt ports dest reply body[0]
      }
      return true
    }
    if h.op == std.clipboard.DONE && body.len == 1 && body[0] <= std.clipboard.INVALID && (op == std.clipboard.IMPORT || h.offer == routes[i].forwarded.offer && h.item == reply.item && h.format == reply.format) then {
      routes[i].used = false
      let incarnation = routes[i].caller
      if peer == HOST && op == std.clipboard.READ && body[0] == std.clipboard.STALE then {
        let index = snapshot dest incarnation reply.offer
        if index >= 0 then release ports index
      }
      if ports[dest].gen == incarnation then receipt ports dest reply body[0]
      return true
    }
    if op == std.clipboard.IMPORT then {
      if h.op == std.clipboard.BEGIN && body.len == 2 && h.offer != 0 && routes[i].snapshot == 0 then {
        if room HOST then routes[i].snapshot = remember dest routes[i].caller h.offer
        routes[i].forwarded.offer = h.offer
        if routes[i].snapshot == 0 then {
          routes[i].used = false
          receipt ports dest reply std.clipboard.LIMIT
          let notice = std.clipboard.Head { op = std.clipboard.RELEASE, offer = h.offer }
          if !post ports HOST notice 0 then { let sent = sendto ports HOST notice "" }
          return true
        }
      }
      if h.offer != routes[i].forwarded.offer || routes[i].snapshot == 0 then return true
      reply.offer = routes[i].snapshot
      reply.item = h.item
      reply.format = h.format
      if h.op == std.clipboard.PUBLISH then {
        routes[i].used = false
        reply.op = h.op
        enqueue ports dest reply 0
      } else if h.op == std.clipboard.BEGIN || h.op == std.clipboard.FORMAT then {
        let sent = message ports dest reply h.op body
        if !sent && routes[i].forwarded.request == h.request then routes[i].used = false
      }
      return true
    }
    if op == std.clipboard.READ && h.offer == routes[i].forwarded.offer && h.item == reply.item && h.format == reply.format then {
      if h.op == std.clipboard.DATA && body.len > 0 && routes[i].received <= MAX_BYTES - body.len then {
        routes[i].received = routes[i].received + body.len
        let sent = message ports dest reply h.op body
        if !sent && routes[i].forwarded.request == h.request then routes[i].used = false
      } else if h.op == std.clipboard.END_DATA && body.len == 0 then {
        routes[i].used = false
        reply.op = h.op
        enqueue ports dest reply 0
      } else {
        routes[i].used = false
        receipt ports dest reply (if h.op == std.clipboard.DATA && routes[i].received > MAX_BYTES - body.len then std.clipboard.LIMIT else std.clipboard.INVALID)
      }
    }
    return true
  }
  false
}

fn cancelnative h std.clipboard.Head = {
  for i in 0..MAX_READS {
    let r = routes[i]
    if r.used && r.source == HOST && r.operation == std.clipboard.READ && r.original.offer == h.offer then {
      if h.op == std.clipboard.RELEASE || r.original.request == h.request && r.original.item == h.item && r.original.format == h.format then routes[i].used = false
    }
  }
}

-- AppKit finished with an export. Its number is independent of the
-- native import IDs that happen to be live in this same session.
-- The requester can exit after IMPORT was forwarded but before BEGIN arrives.
fn handle ports ref arr PEERS Port, peer int, packet str = {
  if packet.len < std.clipboard.HEADER then return
  let h = std.clipboard.header packet
  let body = packet[std.clipboard.HEADER..packet.len]
  if outboxes[peer].releaseowed != 0 then flushrelease ports peer
  if peer == HOST && h.op == std.clipboard.CANCEL && body.len == 0 && h.request >= 0x80000000 then {
    cancelnative h
    return
  }
  if relay ports peer h body then return
  if h.op == std.clipboard.RELEASE && h.request == 0 && body.len == 0 then {
    if peer == HOST then {
      cancelnative h
      if h.offer == exported then exported = 0
      return
    }
    if ports[peer].local == h.offer then ports[peer].local = 0
    let i = snapshot peer ports[peer].gen h.offer
    if i >= 0 then release ports i
    return
  }
  if peer == HOST && h.op != std.clipboard.READ then {
    if h.op == std.clipboard.BEGIN && h.offer != 0 then {
      let notice = std.clipboard.Head { op = std.clipboard.RELEASE, offer = h.offer }
      if !post ports HOST notice 0 then { let sent = sendto ports HOST notice "" }
    }
    return
  }
  if h.request == 0 || peer != HOST && h.request >= 0x80000000 then return
  if h.op == std.clipboard.IMPORT && body.len == 8 && h.offer == 0 then {
    if ready ports HOST then {
      let k = route ports peer HOST h 0
      if k < 0 then {
        done ports peer h std.clipboard.LIMIT
        return
      }
      let forwarded = routes[k].forwarded
      if !post ports HOST forwarded (load u64 body 0) then {
        routes[k].used = false
        receipt ports peer h std.clipboard.LIMIT
      }
    } else if offers[current].id != 0 then {
      ports[peer].local = offers[current].id
      let bank = current
      let sent = manifest ports peer h.request bank false
    } else done ports peer h std.clipboard.GONE
  } else if h.op == std.clipboard.READ && body.len == 0 then pull ports peer h else if peer != HOST then stage ports peer h body
}

-- A submitted native publication may still commit after its owner exits.
-- Keep its route to accept the bytes and suppress the displaced caller's reply.
fn disconnect ports ref arr PEERS Port, slot int = {
  let gen = ports[slot].gen
  for i in 0..MAX_READS {
    if snapshots[i].id != 0 && (slot == HOST || snapshots[i].owner == slot && snapshots[i].generation == gen) then {
      if slot == HOST then snapshots[i] = Snapshot { } else release ports i
    }
    if routes[i].used && routes[i].destination == slot then {
      if routes[i].operation == std.clipboard.PUBLISH then reject routes[i].forwarded.offer
      let r = routes[i]
      routes[i].used = false
      if r.source != slot && ports[r.source].gen == r.caller then receipt ports r.source r.original std.clipboard.GONE
    }
    if routes[i].used && routes[i].source == slot && routes[i].operation != std.clipboard.PUBLISH then routes[i].used = false
  }
  if slot == HOST then exported = 0
  if staging && offers[1 - current].owner == slot then staging = false
  outboxes[slot] = Outbox { generation = gen + 1 }
  ports[slot].local = 0
  ports[slot].guarded = false
  ports[slot].take = None
  ports[slot].give = None
  ports[slot].tx = None
  ports[slot].gen = gen + 1
}

fn main = {
  let admin, boot = endpoint Grant
  let tx, events = channel Event 8
  let ports = ref liveports
  var host = Host { }
  loop {
    select {
      recv boot grant => {
        var g = grant
        let slot = g.slot
        if let device = g.device then {
          var owned = device
          let sender, receiver = clipboardopen (ref owned)
          g.tx = sender
          g.rx = receiver
          host.device = Some owned
        }
        if slot >= 0 && slot < PEERS && !ready ports slot then {
          if let out = g.tx then if let inbox = g.rx then {
            ports[slot].tx = Some out
            ports[slot].reader = Some (go reader slot ports[slot].gen inbox (clone tx))
          }
        }
      }
      recv events e => {
        if ports[e.peer].gen == e.generation && !ready ports e.peer then {
          ports[e.peer].reader = None
          if e.peer != HOST then try send admin Grant { slot = e.peer }
        }
      }
    }
  }
}
