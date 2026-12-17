-- RFC 9114 sections 6.2 and 7.2. A control stream starts with SETTINGS
-- and stays open for the connection's lifetime. QPACK capacity is zero.
type Event = rec slot int, kind int, value u64

type Worker = rec busy bool, out opt wchan quic.Stream, job opt task int

fn settings data str -> u64 = {
  var seen = buffer 128 int
  var p = 0
  while p < data.len {
    let id = quic.packet.number data p
    let value = quic.packet.number data p
    if p < 0 then return 0x106
    if seen.len == 128 then return 0x107
    if id >= 2 && id <= 5 then return 0x109
    for prior in seen { if prior == id then return 0x109 }
    if (id == 8 || id == 51) && value > 1 then return 0x109
    push seen id
  }
  0
}

-- A lost connection closes every stream. Only a stream-specific FIN or
-- reset is evidence that a critical stream closed during the connection.
fn criticalend status quic.Status, fincode u64 -> u64 = {
  if status == quic.Lost || status == quic.Drained then 0 else if status == quic.Eof then fincode else 0x104
}

fn control r ref ap.Reader, s ref quic.Stream, goaway (fn int) -> u64 = {
  var first = true
  var previous = 0x3fffffffffffffff
  loop {
    let frame = frameint r s
    if frame < 0 then return if frame == DISCONNECTED then 0 else if frame == -FRAME_ERROR then 0x106 else 0x104
    let size = frameint r s
    if size < 0 then return if size == DISCONNECTED then 0 else if size == -1 then 0x104 else 0x106
    if first && frame != 4 then return 0x10a
    if frame == 4 then {
      if !first then return 0x105
      var data = arr 4096 byte
      if size > data.len then return 0x107
      let status = ap.takestatus r s data[0..size]
      if status != quic.Ok then return criticalend status 0x106
      let error = settings data[0..size]
      if error != 0 then return error
      first = false
    } else if frame == 7 || frame == 3 then {
      var data = arr 8 byte
      if size > 8 then return 0x106
      let status = ap.takestatus r s data[0..size]
      if status != quic.Ok then return criticalend status 0x106
      var p = 0
      let id = quic.packet.number data[0..size] p
      if p != size then return 0x106
      if frame == 3 || id % 4 != 0 || id > previous then return 0x108
      goaway id
      if id == 0 then return 0x100
      previous = id
    } else {
      if frame <= 5 || frame == 6 || frame == 8 || frame == 9 || frame == 13 then return 0x105
      var scratch = arr 2048 byte
      var left = size
      while left > 0 {
        let n = if left > scratch.len then scratch.len else left
        let status = ap.takestatus r s scratch[0..n]
        if status != quic.Ok then return criticalend status 0x106
        left = left - n
      }
    }
  }
  0
}

-- With no dynamic references, Stream Cancellation releases no entries.
-- Section Acknowledgment and Insert Count Increment have nothing to acknowledge.
fn instructions r ref ap.Reader, s ref quic.Stream, kind int -> u64 = {
  var data = arr 10 byte
  loop {
    let status = ap.takestatus r s data[0..1]
    if status != quic.Ok then return criticalend status 0x104
    if kind == 2 then {
      if data[0] != 32 then return 0x201
    } else {
      if data[0] & 192 != 64 then return 0x202
      if data[0] == 127 then {
        var n = 1
        loop {
          if n == data.len then return 0x202
          let next = ap.takestatus r s data[n..n + 1]
          if next != quic.Ok then return criticalend next 0x104
          n = n + 1
          if data[n - 1] < 128 then break
        }
        var pos = 0
        if qpack.prefixed data[0..n] pos 63 < 0 then return 0x202
      }
    }
  }
  0
}

fn serve incoming quic.Stream, slot int, events wchan Event -> int = {
  var s = incoming
  var r = ap.Reader { deadline = monotime () + 10sec }
  let kind = frameint r s
  var error = u64 0
  if kind == 0 || kind == 2 || kind == 3 then {
    if !send events Event { slot, kind, 0 } then return 0
    r.deadline = 0
    if kind == 0 then {
      error = control r s { id => let _ = send events Event { slot, 7, u64 id } }
    } else error = instructions r s kind
  } else if kind == 1 then error = 0x108
  let _ = send events Event { slot, -1, error }
  0
}

-- Keep the slot's stacks until the connection closes. An extension stream
-- can end while the critical streams continue and the next stream reuses it.
fn reader requests rchan quic.Stream, slot int, events wchan Event -> int = {
  for stream in requests { let _ = serve stream slot (clone events) }
  0
}

-- Only run consumes connection replies. The body reader can ask for
-- the next request stream, check the peer after FIN or end the session.
type Command = rec next opt wchan quic.Stream, check opt wchan bool, code u64

-- Leave room for other users of the four connection slots between bursts.
const BUSY MonoTime = 0

const KEEPALIVE Duration = 2sec

type Completion = rec commands wchan Command, connection wchan arr byte

fn start c quic.Connection, controlstream quic.Stream -> Completion, task bool = {
  let done, finish = channel Command 1
  let result = Completion { done, clone c.out }
  result, spawn coro run c controlstream finish
}

fn request owner ref Completion, command Command = {
  if send owner.commands command then {
    let _ = send owner.connection (encode quic.Header { op = quic.Interrupt })
  }
}

fn next owner ref Completion -> opt quic.Stream = {
  let tx, rx = channel quic.Stream 1
  request owner { next = Some tx }
  recv rx
}

fn check owner ref Completion -> bool = {
  let tx, rx = channel bool 1
  request owner { check = Some tx }
  if let ok = recv rx then ok else false
}

fn finish result ref Completion, code u64 = {
  let _ = send result.commands Command { code = code }
  let _ = send result.connection (encode quic.Header { op = quic.Drain })
}

-- After local drain or peer disconnect, every worker can finish reading
-- its queued bytes. A stream error takes priority over successful body FIN.
-- SEND_STATUS can observe closure after ACCEPT_UNI returned AGAIN.
-- Only the accept endpoint knows when its queued streams are exhausted.
-- GOAWAY names the first request the server will not process.
-- A close command can arrive before the one-way Drain. Keep
-- accepting pending critical streams until the provider confirms it.
-- If the old connection has exhausted its stream credit, let
-- the caller reconnect instead of blocking control processing.
fn run connection quic.Connection, controlstream quic.Stream, done rchan Command -> bool = {
  var outgoing = controlstream
  var c = connection
  var seen = arr 4 bool
  var workers = arr 4 Worker
  let events, inbox = channel Event 8
  var active = 0
  var last = 0
  var retiring = false
  var idle = BUSY
  var closing = u64 0
  loop {
    let status, opened = quic.stream c quic.AcceptUni
    let outgoingstate = quic.sendstatus outgoing
    if outgoingstate != quic.Ok && outgoingstate != quic.Lost then {
      if outgoingstate == quic.StreamReset || outgoingstate == quic.Eof then quic.closewitherror c 0x104
      return false
    }
    let terminal = status == quic.Lost || status == quic.Drained
    loop {
      let ready = if terminal && active > 0 then recv inbox else select {
        recv inbox event => event
        default => None
      }
      if let e = ready then {
        var failure = e.value
        if e.kind == 7 then {
          retiring = true
          failure = if int e.value <= last then u64 0x100 else u64 0
        } else if e.kind >= 0 then {
          if seen[e.kind] then failure = 0x103
          seen[e.kind] = true
        } else {
          workers[e.slot].busy = false
          active = active - 1
        }
        if failure != 0 then {
          quic.closewitherror c failure
          return false
        }
      } else break
    }
    if let stream = opened then {
      var i = 0
      while i < 4 && workers[i].busy { i = i + 1 }
      if i == 4 then {
        quic.closewitherror c 0x107
        return false
      }
      let dest = if let existing = workers[i].out then existing else {
        let tx, rx = channel quic.Stream 1
        workers[i].job = Some (spawn coro reader rx i (clone events))
        tx
      }
      workers[i].busy = true
      active = active + 1
      if !send dest stream then return false
      workers[i].out = Some dest
      continue
    }
    if status == quic.Lost then return closing == 0 || closing == 0x100
    if status == quic.Drained then {
      if closing == 0 then { if let cmd = recv done then closing = cmd.code else return false }
      quic.closewitherror c closing
      return closing == 0x100
    }
    if status != quic.Again then return false
    if outgoingstate != quic.Ok || closing != 0 then continue
    if idle != BUSY && (retiring || monotime () >= idle) then {
      quic.closewitherror c 0x100
      return true
    }
    let pending = select {
      recv done item => item
      default => None
    }
    if let item = pending then {
      var cmd = item
      if let reply = cmd.check then {
        if retiring then {
          quic.closewitherror c 0x100
          return true
        }
        idle = monotime () + KEEPALIVE
        if !send reply true then return false
      } else if let reply = cmd.next then {
        let _, bidi = quic.open c
        let stream = if let selected = bidi then selected else {
          quic.closewitherror c 0x100
          return false
        }
        idle = BUSY
        last = last + 4
        if !send reply stream then return false
      } else closing = cmd.code
    }
  }
  false
}
