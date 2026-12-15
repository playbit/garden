fn context logical arr 16 byte -> buffer 64 byte = {
  var data = buffer 64 byte
  for b in "garden.store.transport.v1\0" { push data b }
  for b in logical { push data b }
  data
}

fn topic secret arr 32 byte -> arr 32 byte = {
  var data = buffer 64 byte
  for b in "garden.store.topic.v1\0" { push data b }
  for b in secret { push data b }
  sha256 data
}

-- Count only the relay's present records. A third member of this account
-- leaves the room without a unique pair until the next presence change.
fn peer state ref std.ap.Session -> arr 16 byte = {
  let zero = arr 16 byte
  var found = zero
  for m in state.peers {
    if !std.ap.equal m.peer zero && std.ap.equal m.account state.account then {
      if !std.ap.equal found zero then return zero
      found = m.peer
    }
  }
  found
}

-- One control Channel lasts for the store subscription. Every admission
-- gets its own duplex endpoint. Dropping that endpoint also retires any
-- old messages still waiting for credit on it. Input and output are
-- named from KVR's side.
type Binding = rec
  control opt wchan arr byte,
  input opt wchan arr byte,
  output opt rchan std.mailbox.Packet,
  worker opt task int,
  generation u64,
  paired bool,
  closed bool,
  wake opt wchan bool

-- Nonzero while this confirmed generation awaits vault storage capacity.
global retrygeneration u64

global binding Binding
global wanted std.account.Selection
global upcoming std.account.Selection
global revision int
global attempt int
global changing int

fn current version int -> bool = changing == 0 && version == epoch && attempt == revision

-- Losing control also ends the binding at KVR. Never publish a new
-- Pair past an End that could not be queued.
fn end h ref Binding = {
  if !h.paired then return
  h.input = None
  h.output = None
  h.paired = false
  var msg = arr 16 byte
  store msg 0 (u32 3)
  store msg 8 h.generation
  if let tx = h.control then {
    if sendraw tx msg None then h.control = Some tx else h.closed = true
  }
}

-- Cancel only the selected membership, including a fragmented stream read.
fn invalidate = {
  revision = revision + 1
  binding.worker = None
  end binding
}

fn fence = {
  changing = changing + 1
  invalidate ()
}

fn notify h ref Binding = {
  if let tx = h.wake then {
    let _ = select {
      send tx true ok => ok
      default => false
    }
    h.wake = Some tx
  }
}

fn settled = {
  assert changing > 0
  changing = changing - 1
  notify binding
}

fn identitychanged = {
  let selected = upcoming
  withdraw ()
  if selected.generation == active.generation && active.enrolled && std.ap.equal selected.logical (std.account.storeid active.account) then wanted = selected
  notify binding
}

fn withdraw = {
  invalidate ()
  wanted = std.account.Selection { }
  upcoming = std.account.Selection { }
}

-- KVR's local Pair: kind, reserved, pair generation, account generation,
-- then both opaque peer IDs. Attach the endpoint only to these bytes.
fn pairheader generation u64, accountgeneration u64, local arr 16 byte, remote arr 16 byte -> arr 56 byte = {
  var msg = arr 56 byte
  store msg 0 (u32 2)
  store msg 8 generation
  store msg 16 accountgeneration
  store msg 24 local
  store msg 40 remote
  msg
}

fn bind h ref Binding, accountgeneration u64, local arr 16 byte, remote arr 16 byte -> bool = {
  end h
  if h.closed then return false
  if std.ap.equal remote (arr 16 byte) then return true
  if let value = h.control then {
    var tx = value
    assert h.generation < 0xffffffffffffffff
    h.generation = h.generation + 1
    let status, port = std.mailbox.offer tx (pairheader h.generation accountgeneration local remote)
    if status == -8 then h.closed = true else h.control = Some tx
    if let data = port then {
      h.paired = true
      let input, output = std.mailbox.packets data
      var reader = output
      if !std.mailbox.valid reader then return false
      h.input = Some input
      h.output = Some reader
      return true
    }
  }
  false
}

-- Headless and Home both number the first confirmed identity one.
fn matches selection ref std.account.Selection, version int, p ref Profile -> bool = p.enrolled && upcoming.generation == 0 && current version && selection.generation != 0 && selection.generation == p.generation && std.ap.equal selection.logical (std.account.storeid p.account)

-- Recheck the local selection between writes on this membership.
fn writepart s ref std.quic.Stream, bytes str, version int, deadline MonoTime -> bool = {
  while current version && monotime () < deadline {
    let status = std.quic.write s bytes
    if status == std.quic.Ok then return true
    if status != std.quic.Again then return false
  }
  false
}

fn join p ref Profile, selection ref std.account.Selection, v ref std.vault.Link, s ref std.quic.Stream, r ref std.ap.Reader, state ref std.ap.Session, version int -> bool = {
  use std.ap
  if !matches selection version p then return false
  state.account = p.account
  let derived, secret = std.vault.derive v (std.account.keyname p.slot) (context selection.logical)
  if !derived || !matches selection version p then return false
  state.root = secret
  state.envelope = ap.StoreEnvelope
  state.room = topic secret
  var request = buffer 37 byte
  for b in ap.header ap.JOIN 32 { push request b }
  for b in state.room { push request b }
  writepart s request version (monotime () + 10sec) && ap.snapshot r s state && matches selection version p
}

-- lib/kvts.h, KVTS_HEADER + 1024 + KVT_KEY_MAX + KVT_HEADER + KVT_VALUE_MAX.
const FRAME_MAX int = 1050118

-- Private staging for one inbound envelope; only the verified byte count
-- becomes visible to the local recipient. Memory copies use no lasting map.
type Frame = rec size u32, memory cap Memory

type Stage = rec memory opt cap Memory, first arr 8 byte

fn framed size int, head str -> bool = size >= 8 && size <= FRAME_MAX && head.len >= 8 && int (load u32 head 0) == size

fn receive state ref std.ap.Session, r ref std.ap.Reader, s ref std.quic.Stream, n int, version int, remote arr 16 byte, deliver (fn Frame -> bool) -> bool = {
  let size = n - 89
  var staged = Stage { }
  var malformed = false
  let event = std.ap.readmessage state r s n remote { pos bytes =>
    if !current version then return false
    if pos == 0 then {
      if size < 8 || size > FRAME_MAX then {
        malformed = true
        return false
      }
      staged.memory = memcreate ((size + 4095) / 4096 * 4096)
      std.blit staged.first bytes[0..8]
    }
    if let object = staged.memory then {
      let ok = memwrite object pos bytes
      staged.memory = Some object
      return ok
    }
    false
  }
  if malformed then r.malformed = true
  if let verified = event then {
    if !current version || r.limit != 0 && monotime () >= r.limit then return false
    if !verified.direct || !std.ap.equal verified.sender remote || !std.ap.equal (peer state) remote then return true
    if !framed size staged.first then {
      r.malformed = true
      return false
    }
    if let object = staged.memory then return deliver Frame { u32 size, object }
  }
  false
}

fn transmitframe state ref std.ap.Session, s ref std.quic.Stream, version int, remote arr 16 byte, f ref Frame -> bool = {
  let size = int f.size
  var head = arr 8 byte
  if !current version || size > memsize f.memory || !memread f.memory 0 head || !framed size head then return false
  if std.ap.equal remote (arr 16 byte) || !std.ap.equal remote (peer state) then return false
  std.ap.sendstream state remote size { bytes =>
    writepart s bytes version (monotime () + 10sec)
  } { pos chunk =>
    current version && memread f.memory pos chunk
  }
}

-- The pair-local one-byte request and delayed echo are never relayed.
const STORAGE_RETRY byte = 1

-- One Send can await a receipt. Keep one local packet with its pair
-- until ordered input drains. Rebinding discards it along with the timer.
-- A canceled select stays registered until a case fires. The worker
-- must own the reader even after End drops the global writer.
type Round = rec
  remote arr 16 byte,
  pending u64,
  deadline MonoTime,
  retryat MonoTime,
  output opt rchan std.mailbox.Packet,
  queued opt std.mailbox.Packet

fn startpair h ref Binding, remote arr 16 byte -> Round = {
  let output = h.output
  h.output = None
  Round { remote = remote, output = output }
}

-- Take ready output first so continuous input cannot starve it. Always
-- consume the one WaitRead reply, even when bytes beat Interrupt.
fn waitinput s ref std.quic.Stream, r ref std.ap.Reader, pair ref Round -> std.quic.Status, int = {
  use std.quic
  if pair.pending != 0 then return quic.readinto s true r.pending
  if !send s.out (encode quic.Header { op = quic.WaitRead }) then return quic.Lost, 0
  var reply = copy ""
  select {
    recv pair.output message => {
      if let packet = message then pair.queued = Some packet else return quic.Lost, 0
      if !send s.out (encode quic.Header { op = quic.Interrupt }) then return quic.Lost, 0
      if let data = recv s.inbox then reply = data else return quic.Lost, 0
    }
    recv s.inbox data => if let bytes = data then reply = bytes else return quic.Lost, 0
  }
  quic.readreply quic.WaitRead reply r.pending
}

fn next h ref Binding, pair ref Round -> bool, opt Frame = {
  if pair.retryat != 0 && monotime () >= pair.retryat then {
    var tick = arr 1 byte
    tick[0] = STORAGE_RETRY
    if !write h tick then return false, None
    pair.retryat = 0
  }
  if let saved = pair.queued then return take saved pair.retryat
  true, None
}

fn take msg std.mailbox.Packet, retryat ref MonoTime -> bool, opt Frame = {
  var packet = msg
  let n = packet.size
  let bytes = packet.bytes[0..n]
  let gift = packet.gift
  if let object = gift then {
    if n != 4 then return false, None
    let size = load u32 bytes 0
    if size <= 4000 || int size > FRAME_MAX || memsize object < int size then return false, None
    return true, Some Frame { size, object }
  }
  if n == 1 && bytes[0] == STORAGE_RETRY then {
    if copy retryat == 0 then retryat = monotime () + 2sec
    return true, None
  }
  if !framed n bytes then return false, None
  if let object = memcreate 4096 then {
    if memwrite object 0 bytes[0..n] then return true, Some Frame { u32 n, object }
  }
  false, None
}

-- An offered port buffers all 16 slots. A full queue refuses the send.
fn write h ref Binding, bytes str -> bool = {
  let input = h.input
  var tx = try input
  let sent = std.mailbox.submit tx bytes
  h.input = Some tx
  sent >= 0
}

fn deliver h ref Binding, f Frame -> bool = {
  var packet = f
  if packet.size <= 4000 then {
    var bytes = arr 4000 byte
    let n = int packet.size
    return memread packet.memory 0 bytes[0..n] && write h bytes[0..n]
  }
  let input = h.input
  var tx = try input
  let sent = std.mailbox.share tx (encode packet.size) packet.memory
  h.input = Some tx
  sent >= 0
}

-- Drain the relay's ordered membership before looking for local work.
-- If an ambiguity lifts with the same two IDs, both old and new
-- envelopes name those IDs. Rejoin with a fresh local ID. After Joined,
-- the idle budget renews on every QUIC read, including prefix fragments.
fn events state ref std.ap.Session, s ref std.quic.Stream, r ref std.ap.Reader, version int, generation u64 = {
  use std.ap
  let zero = arr 16 byte
  r.idle = 10sec
  var retired = zero
  let initial = peer state
  if !ap.equal initial zero && !bind binding generation state.id initial then return
  var pair = startpair binding initial
  while current version {
    if pair.pending != 0 && monotime () >= pair.deadline then return
    if r.begin == r.end then {
      let status, size = waitinput s r pair
      if !current version then return
      if status == std.quic.Ok then {
        r.begin = 0
        r.end = size
      } else if status != std.quic.Again then return
    }
    if r.begin != r.end then {
      r.limit = if pair.pending == 0 then 0 else pair.deadline
      r.deadline = monotime () + 10sec
      let n, op = ap.prefix r s
      if n == 0 || !current version then return
      if op == ap.MESSAGE then {
        if !receive state r s n version pair.remote { f => deliver binding f } then return
      } else {
        let frame = ap.control r s n op
        if frame.len == 0 || !current version || r.limit != 0 && monotime () >= r.limit then return
        if op == ap.PRESENCE && ap.presence state frame then {
          let remote = peer state
          if !ap.equal remote pair.remote then {
            if !ap.equal remote zero && ap.equal remote retired then return
            if !ap.equal pair.remote zero then retired = pair.remote
            if !bind binding generation state.id remote then return
            pair = startpair binding remote
          }
        } else if op == ap.ACCEPTED || op == ap.UNAVAILABLE then {
          let seq = std.quic.crypto.paddedword frame 1
          if seq == 0 || seq > state.seq || seq != state.ack + 1 then {
            r.malformed = true
            return
          }
          state.ack = seq
          if seq == pair.pending then {
            if op == ap.UNAVAILABLE then return
            pair.pending = 0
          }
        } else {
          r.malformed = true
          return
        }
      }
    }
    if r.begin == r.end && pair.pending == 0 && current version && !ap.equal pair.remote (arr 16 byte) then {
      let ok, frame = next binding pair
      if !ok then return
      if let value = frame then {
        var f = value
        if !transmitframe state s version pair.remote f then return
        pair.pending = state.seq
        pair.deadline = monotime () + 10sec
      }
    }
  }
}

fn connection keeper std.vault.Link, selection std.account.Selection, profile Profile, version int, done wchan bool -> int = {
  var v = keeper
  var selected = selection
  var p = profile
  var joined = false
  if matches selected version p then if let ready = link.openstream () then {
    if current version then {
      var s = ready
      var state = std.ap.Session { }
      var r = std.ap.Reader { deadline = monotime () + 10sec }
      joined = join p selected v s r state version
      if joined then events state s r version selected.generation
    }
  }
  let _ = send done joined
  0
}

-- Listen independently of the stream. A new local selection or its owner's
-- departure fences a suspended proof, write, receive and all queued frames.
fn choose selected ref std.account.Selection -> bool = {
  if selected.generation == 0 then return false
  if selected.generation == active.generation && active.enrolled && std.ap.equal selected.logical (std.account.storeid active.account) then {
    withdraw ()
    wanted = copy selected
  } else {
    if selected.generation != active.generation + 1 then return false
    invalidate ()
    upcoming = copy selected
  }
  true
}

fn selections input rchan arr byte, wake wchan bool -> int = {
  for message in input {
    if message.len == 0 then withdraw () else if let choice = decode std.account.Selection message then {
      var selected = choice
      if !choose selected then continue
    } else continue
    let _ = select {
      send wake true ok => ok
      default => false
    }
  }
  withdraw ()
  let _ = send wake false
  0
}

fn waitretry pending ref bool, clock ref std.quic.RetryClock, ms u32, changes rchan bool, version int -> bool = {
  if !current version then return true
  if !copy pending then {
    if !std.quic.retryafter clock ms then return false
    pending = true
  }
  loop {
    select {
      recv clock.inbox result => {
        pending = false
        if let reply = result then return reply.head.op == std.quic.WaitRetry && reply.head.status == std.quic.Ok
        return false
      }
      recv changes message => {
        let changed = try message
        if !changed then return false
        if !current version then return true
      }
    }
  }
  false
}

fn serve timer std.quic.RetryClock, keeper std.vault.Link, input rchan arr byte, control wchan arr byte -> int = {
  var clock = timer
  var v = keeper
  binding.control = Some control
  let wake, changes = channel bool 1
  binding.wake = Some (clone wake)
  let _ = spawn coro selections input wake
  var pending = false
  var backoff = u32 100
  loop {
    attempt = revision
    var selection = wanted
    var p = active
    let version = epoch
    if p.enrolled && retrygeneration == p.generation && current version then {
      account.selectaccount v
    } else if link.incompatible || !matches selection version p then {
      if let change = recv changes then { if !change then break } else break
      backoff = u32 100
      continue
    } else {
      let done, result = channel bool 1
      binding.worker = Some (spawn coro connection (std.vault.share v) selection p version done)
      if let joined = recv result then { if joined then backoff = u32 100 }
      binding.worker = None
    }
    end binding
    if binding.closed then break
    if !waitretry pending clock backoff (clone changes) version then break
    if backoff < 3200 then backoff = backoff * 2
  }
  binding.wake = None
  binding.control = None
  0
}
