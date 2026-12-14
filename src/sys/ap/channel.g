-- One named rendezvous on the confirmed account's connection. A path
-- can change membership many times. Its link cell and the pair of
-- random names live until the link closes or the account changes.
fn context account arr 16 byte, name arr 32 byte -> buffer 80 byte = {
  var bytes = buffer 80 byte
  for b in "garden.link.transport.v1\0" { push bytes b }
  for b in account { push bytes b }
  for b in name { push bytes b }
  bytes
}

fn topic secret arr 32 byte -> arr 32 byte = {
  var bytes = buffer 64 byte
  for b in "garden.link.topic.v1\0" { push bytes b }
  for b in secret { push bytes b }
  sha256 bytes
}

type Hello = rec near bool, nonce arr 16 byte

type Path = rec
  version int,
  secret arr 32 byte,
  local Hello,
  remote arr 16 byte,
  started bool,
  incoming wchan arr byte,
  outgoing rchan arr byte,
  stop rchan bool,
  stopped bool

fn live p ref Path -> bool = {
  if !p.stopped then select {
    recv p.stop _ => p.stopped = true
    default => { }
  }
  !p.stopped && p.version == epoch
}

-- Both peers send Hello under the rendezvous key, then switch to a
-- key bound to the two roles and both nonces. Confirm before opening
-- the local Channels. Keep the first binding even across a new Join.
fn agree p ref Path, state ref std.ap.Session, bytes str -> bool = {
  if let h = decode Hello bytes then {
    use std.ap
    let zero = arr 16 byte
    if h.near == p.local.near || ap.equal h.nonce zero || ap.equal h.nonce p.local.nonce then return false
    if !ap.equal p.remote zero && !ap.equal p.remote h.nonce then return false
    if ap.equal p.remote zero then {
      if !send p.incoming (copy "") then return false
      p.remote = h.nonce
    }
    var names = arr 32 byte
    store names 0 (if p.local.near then p.local.nonce else p.remote)
    store names 16 (if p.local.near then p.remote else p.local.nonce)
    state.root = std.quic.crypto.hmac p.secret names
    return true
  }
  false
}

type Phase = enum#byte HelloPending#0 | AwaitHello#1 | ConfirmPending#2 | AwaitConfirm#3 | Connected#4

-- Far starts its initial term before confirming to Near. A
-- delayed confirmation can only delay Near's first deadline.
-- On rejoin, prompt Far to replace an Ask lost with the old stream.
fn message p ref Path, state ref std.ap.Session, s ref std.quic.Stream, r ref std.ap.Reader, n int, peer arr 16 byte, phase ref Phase -> bool = {
  var data = arr 4000 byte
  let result = std.ap.readmessage state r s n peer { pos bytes =>
    if n > 4089 || p.version != epoch then return false
    for i in 0..bytes.len { data[pos + i] = bytes[i] }
    true
  }
  if let verified = result then {
    if !live p then return false
    if !verified.direct then return true
    let bytes = data[0..n - 89]
    match copy phase {
      AwaitHello => {
        if !agree p state bytes then return false
        phase = if p.local.near then ConfirmPending else AwaitConfirm
      }
      AwaitConfirm => {
        if !std.ap.equal bytes "!" then return false
        if !p.started then {
          if !send p.incoming (copy "") then return false
          if let ack = recv p.outgoing then { assert ack.len == 0 } else return false
          p.started = true
        } else if !p.local.near && !send p.incoming (copy "") then return false
        phase = if p.local.near then Connected else ConfirmPending
      }
      Connected => { if bytes.len < 40 || !send p.incoming (copy bytes) then return false }
      _ => return false
    }
    return true
  }
  false
}

-- Take ready output first. Only wait for input at a frame boundary.
-- If output arrives during the wait, consume the single read reply
-- before writing, even when stream bytes won the race with Interrupt.
fn nextframe p ref Path, s ref std.quic.Stream, r ref std.ap.Reader, quiet MonoTime -> opt arr byte = {
  use std.quic
  select {
    recv p.outgoing frame => return frame
    default => { }
  }
  if r.begin != r.end then return Some (copy "")
  if !send s.out (encode quic.Header { op = quic.WaitRead }) then return None
  var payload = copy ""
  var reply = copy ""
  select {
    recv s.inbox data => if let bytes = data then reply = bytes else return None
    recv p.outgoing message => {
      if let frame = message then payload = frame else return None
      if !send s.out (encode quic.Header { op = quic.Interrupt }) then return None
      if let data = recv s.inbox then reply = data else return None
    }
    until (if r.limit == 0 then quiet else r.limit) => return None
  }
  let status, count = quic.readreply quic.WaitRead reply r.pending
  if status != quic.Ok && status != quic.Again then return None
  r.begin = 0
  r.end = count
  if !live p then return None
  Some payload
}

-- The stream has one caller. Drain each ordered AP event, and give
-- local work a turn between reads. A full destination can refuse a
-- transmission. Only the link cell's Taken releases a lane's credit.
-- While up to four receipts are pending, another local frame can
-- follow immediately. In particular Tail need not wait for Prefix.
-- Even an idle link exchanges renewals every two seconds. Near
-- may have no receipt outstanding when the relay disappears.
-- A message can refresh its per-chunk deadline. Keep the outer
-- limit across every read of the frame, including its final tag.
fn membership p ref Path, stream std.quic.Stream, r ref std.ap.Reader = {
  use std.ap
  var s = stream
  var state = ap.Session { account = active.account, room = topic p.secret, root = p.secret, envelope = ap.LinkEnvelope }
  r.limit = monotime () + 5sec
  if !ap.writeframeuntil s ap.JOIN state.room r.limit || !ap.snapshot r s state then return
  let zero = arr 16 byte
  var peer = store.peer state
  var phase = HelloPending
  var receipt = monotime ()
  var quiet = monotime () + 6sec
  while live p {
    r.limit = if state.seq != state.ack then receipt else 0
    if r.limit != 0 && monotime () >= r.limit then return
    if p.started && state.seq == state.ack && r.begin == r.end && monotime () >= quiet then return
    if !ap.equal peer zero && state.seq - state.ack < 4 then {
      var payload = copy ""
      if phase == HelloPending then {
        payload = encode p.local
        phase = AwaitHello
      } else if phase == ConfirmPending then {
        payload = copy "!"
        phase = if p.local.near then AwaitConfirm else Connected
      } else if phase == Connected then {
        if let frame = nextframe p s r quiet then payload = frame else return
      }
      if payload.len > 0 then {
        if state.seq == state.ack then receipt = monotime () + 5sec
        r.limit = receipt
        if !transmit state s p.version peer payload then return
      }
      if phase == Connected && r.begin == r.end then continue
    }
    if r.begin == r.end then {
      let status, count = std.quic.readinto s true r.pending
      if status == std.quic.Again then continue
      if status != std.quic.Ok then return
      r.begin = 0
      r.end = count
    }
    if r.limit == 0 then r.limit = monotime () + 5sec
    r.deadline = r.limit
    let n, op = ap.prefix r s
    if n == 0 || !live p then return
    quiet = monotime () + 6sec
    if op == ap.MESSAGE then {
      if !message p state s r n peer phase then return
      continue
    }
    let frame = ap.control r s n op
    if frame.len == 0 then return
    if op == ap.PRESENCE && ap.presence state frame then {
      let next = store.peer state
      if !ap.equal peer next then {
        if !ap.equal peer zero && ap.locate state peer >= 0 then return
        peer = next
        phase = HelloPending
        state.root = p.secret
      }
    } else if op == ap.ACCEPTED || op == ap.UNAVAILABLE then {
      let seq = std.quic.crypto.paddedword frame 1
      if seq > state.seq || seq != state.ack + 1 || op == ap.UNAVAILABLE then return
      state.ack = seq
      receipt = monotime () + 5sec
    } else return
  }
}

-- A silent AP cannot acknowledge reset and release a detached slot.
-- OPEN only allocates locally. Even a successful OPEN by a different
-- caller says nothing about the AP. Report starvation only when a
-- bound link cannot replace its own stream on the same generation.
fn relay path Path -> int = {
  var p = path
  var previous = -1
  while live p {
    let opened, serial = link.borrow ()
    if let stream = opened then {
      if !live p then break
      var r = std.ap.Reader { }
      membership p stream r
      previous = serial
      if r.limit != 0 && monotime () >= r.limit && live p then link.closed serial
    } else if serial >= 0 && serial == previous && !std.ap.equal p.remote (arr 16 byte) && live p then link.closed serial
    if live p then std.time.sleep 250ms
  }
  0
}

-- Hold the cell handle independently of a stalled stream or dial.
-- The last writer's release also reports an unexpected cell exit.
fn watch ended rchan bool, notify wchan bool = {
  let _ = recv ended
  let _ = send notify true
}

-- Keep the owner on a cancelable recv. A timed select alone would
-- leave it and its worker running when the caller drops the task.
fn pulse notify wchan bool = {
  loop {
    std.time.sleep 100ms
    if !send notify false then return
  }
}

fn serve keeper std.vault.Link, name arr 32 byte, port sys.link.Port H T -> int = {
  if !active.enrolled || !serving || store.changing != 0 then return 0
  var v = keeper
  let version = epoch
  let ok, secret = std.vault.derive v (std.account.keyname active.slot) (context active.account name)
  if !ok || version != epoch then return 0
  var target = port
  var hello = Hello { }
  if let ready = target.ready then {
    hello.near = true
    target.ready = Some ready
  }
  if !randombytes hello.nonce then return 0
  let incoming, frames = channel arr byte 4
  let output, outgoing = channel arr byte 4
  let held, ended = channel bool
  if let worker = spawn cell sys.link.records target frames output held then {
    let notify, closed = channel bool 1
    let timer = spawn coro pulse (clone notify)
    let _ = spawn coro watch ended notify
    let stop, canceled = channel bool 1
    let path = spawn coro relay { version = version, secret = secret, local = hello, incoming = incoming, outgoing = outgoing, stop = canceled }
    for done in closed { if done || version != epoch then break }
    drop worker
    let _ = send stop true
    drop path
    drop timer
  }
  0
}
