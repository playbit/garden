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
-- old messages still waiting for credit on it.
type Binding = rec
  control opt wchan arr byte,
  data opt cap Mailbox,
  transport opt std.quic.Connection,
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
  h.data = None
  h.paired = false
  var msg = arr 16 byte
  store msg 0 (u32 3)
  store msg 8 h.generation
  if let tx = h.control then {
    if sendraw tx msg None then h.control = Some tx else h.closed = true
  }
}

-- Closing the parent wakes a stream read even in a fragmented broadcast.
fn invalidate = {
  revision = revision + 1
  binding.transport = None
  end binding
}

fn fence = {
  changing = changing + 1
  invalidate ()
}

fn notify h ref Binding = {
  if let tx = h.wake then {
    let _ = select {
      send tx true => true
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
  for i in 0..16 {
    msg[24 + i] = local[i]
    msg[40 + i] = remote[i]
  }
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
      h.data = Some data
      h.paired = true
      return true
    }
  }
  false
}

-- Headless and Home both number the first confirmed identity one.
fn matches selection ref std.account.Selection, version int, p ref Profile -> bool = p.enrolled && upcoming.generation == 0 && current version && selection.generation != 0 && selection.generation == p.generation && std.ap.equal selection.logical (std.account.storeid p.account)

-- Always prove the confirmed account on this connection. Source's independently
-- renewable resume token and its early Join belong to the source connection.
fn writepart s ref std.quic.Stream, bytes str, version int, deadline MonoTime -> bool = std.ap.writeguarded s bytes deadline {
  current version
}

fn join p ref Profile, selection ref std.account.Selection, v ref std.vault.Link, s ref std.quic.Stream, r ref std.ap.Reader, state ref std.ap.Session, version int -> bool = {
  use std.ap
  if !matches selection version p then return false
  var nonce = arr 32 byte
  if !ap.emailchallenge r s p.email nonce || !matches selection version p then return false
  var proof = ap.AccountProof { }
  let signed = std.vault.accountproof v p.slot p.name[0..p.namesize] p.email ap.EmailLogin nonce proof
  if !signed || !ap.equal proof.account (arr 16 byte) && !ap.equal proof.account p.account || !matches selection version p then return false
  if !writepart s proof.frame version r.deadline || ap.signedin r s state != ap.Admitted then return false
  if !matches selection version p || !ap.equal state.account p.account then return false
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
      for i in 0..8 { staged.first[i] = bytes[i] }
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

fn take port ref cap Mailbox, retryat ref MonoTime -> bool, opt Frame = {
  if copy retryat != 0 && monotime () >= copy retryat then {
    var tick = arr 1 byte
    tick[0] = STORAGE_RETRY
    if !std.mailbox.write port tick None then return false, None
    retryat = 0
  }
  var bytes = arr 4000 byte
  let n, gift = std.mailbox.read port bytes
  if n == -7 then return true, None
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

fn next h ref Binding, retryat ref MonoTime -> bool, opt Frame = {
  if let data = h.data then {
    var port = data
    let ok, f = take port retryat
    h.data = Some port
    return ok, f
  }
  false, None
}

fn deliver h ref Binding, f Frame -> bool = {
  if let data = h.data then {
    var port = data
    var ok = false
    var packet = f
    if packet.size <= 4000 then {
      var bytes = arr 4000 byte
      let n = int packet.size
      ok = memread packet.memory 0 bytes[0..n] && std.mailbox.write port bytes[0..n] None
    } else {
      let gift = Some (clone packet.memory)
      ok = std.mailbox.write port (encode packet.size) gift
    }
    h.data = Some port
    return ok
  }
  false
}

-- One selected connection has at most one outstanding Send. A receipt for
-- a departed peer can arrive on the surviving connection after End.
type Round = rec
  remote arr 16 byte,
  pending u64,
  deadline MonoTime,
  retryat MonoTime

-- Drain the relay's ordered membership before looking for local work.
-- If an ambiguity lifts with the same two IDs, both old and new
-- envelopes name those IDs. Rejoin with a fresh local ID. After Joined,
-- the idle budget renews on every QUIC read, including prefix fragments.
fn events state ref std.ap.Session, s ref std.quic.Stream, r ref std.ap.Reader, version int, generation u64 = {
  use std.ap
  let zero = arr 16 byte
  r.idle = 10sec
  var retired = zero
  var pair = Round { remote = peer state }
  if !ap.equal pair.remote (arr 16 byte) && !bind binding generation state.id pair.remote then return
  while current version {
    if pair.pending != 0 && monotime () >= pair.deadline then return
    if r.begin == r.end then {
      let chunk = std.quic.waitread s
      if !current version then return
      if chunk.status == std.quic.Ok then {
        for i in 0..chunk.bytes.len { r.pending[i] = chunk.bytes[i] }
        r.begin = 0
        r.end = chunk.bytes.len
      } else if chunk.status != std.quic.Again then return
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
            pair = Round { remote = remote }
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
        } else if op != ap.TOKEN then {
          r.malformed = true
          return
        }
      }
    }
    if r.begin == r.end && pair.pending == 0 && current version && !ap.equal pair.remote (arr 16 byte) then {
      let ok, frame = next binding pair.retryat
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

fn closeconnection h ref Binding, code u64 = {
  if let remaining = h.transport then {
    var closing = remaining
    std.quic.closewitherror closing code
  }
}

fn connection q ref std.quic.Service, v ref std.vault.Link, selection ref std.account.Selection, p ref Profile, version int -> bool = {
  if !matches selection version p then return false
  let _, opened = std.quic.connect q p.ip p.port p.name[0..p.namesize] std.ap.ALPN p.ca[0..p.casize]
  if let conn = opened then {
    var c = conn
    if !current version then return false
    let _, ready = std.quic.firststream c
    if let openedstream = ready then {
      if !current version then return false
      binding.transport = Some c
      var s = openedstream
      var state = std.ap.Session { }
      var r = std.ap.Reader { deadline = monotime () + 10sec }
      let joined = join p selection v s r state version
      if joined then events state s r version selection.generation
      end binding
      closeconnection binding (if r.malformed then 1 else 0)
      return joined
    }
  }
  false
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
      send wake true => true
      default => false
    }
  }
  withdraw ()
  let _ = send wake false
  0
}

-- Forward a closed provider as an explicit event: a closed direction
-- by itself cannot wake a G select. One arm can survive a selection change.
fn expiries input rchan std.quic.StreamOffer, done wchan bool = {
  for reply in input {
    if reply.head.op != std.quic.WaitRetry || reply.head.status != std.quic.Ok then break
    if !send done true then return
  }
  let _ = send done false
}

fn waitretry pending ref bool, clock ref std.quic.RetryClock, ms u32, changes rchan bool, expired rchan bool, version int -> bool = {
  if !current version then return true
  if !copy pending then {
    if !std.quic.retryafter clock ms then return false
    pending = true
  }
  loop {
    select {
      recv expired ok => {
        pending = false
        return ok
      }
      recv changes changed => {
        if !changed then return false
        if !current version then return true
      }
    }
  }
  false
}

fn serve service std.quic.Service, timer std.quic.RetryClock, keeper std.vault.Link, input rchan arr byte, control wchan arr byte, started rchan bool -> int = {
  var q = service
  var clock = timer
  var v = keeper
  binding.control = Some control
  let wake, changes = channel bool 1
  binding.wake = Some (clone wake)
  let _ = go selections input wake
  let ticks, expired = channel bool 1
  let _ = go expiries (clone clock.inbox) ticks
  if let _ = recv started then { } else return 0
  var pending = false
  var backoff = u32 100
  loop {
    attempt = revision
    var selection = wanted
    var p = active
    let version = epoch
    if p.enrolled && retrygeneration == p.generation && current version then {
      account.selectaccount v
    } else if !matches selection version p then {
      if let change = recv changes then { if !change then break } else break
      backoff = u32 100
      continue
    } else if connection q v selection p version then backoff = u32 100
    end binding
    if binding.closed then break
    if !waitretry pending clock backoff (clone changes) (clone expired) version then break
    if backoff < 3200 then backoff = backoff * 2
  }
  binding.wake = None
  binding.control = None
  0
}
