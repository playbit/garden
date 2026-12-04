-- RFC 9114 sections 6.2 and 7.2. A control stream starts with SETTINGS
-- and stays open for the connection's lifetime. QPACK capacity is zero.
type Event = rec slot int, kind int, error u64

type Worker = rec busy bool, out opt wchan quic.Stream, job opt task int

fn settings data str -> bool = {
  var seen = buffer 128 int
  var p = 0
  while p < data.len {
    let id = quic.packet.number data p
    let value = quic.packet.number data p
    if p < 0 || seen.len == 128 || id >= 2 && id <= 5 then return false
    for prior in seen { if prior == id then return false }
    if (id == 8 || id == 51) && value > 1 then return false
    push seen id
  }
  true
}

fn control r ref ap.Reader, s ref quic.Stream -> u64 = {
  var first = true
  var previous = 0x3fffffffffffffff
  loop {
    let frame = frameint r s
    if frame < 0 then return 0x104
    let size = frameint r s
    if size < 0 then return 0x106
    if first && frame != 4 then return 0x10a
    if frame == 4 then {
      if !first then return 0x105
      var data = arr 4096 byte
      if size > data.len then return 0x107
      if !ap.take r s data[0..size] then return 0x104
      if !settings data[0..size] then return 0x109
      first = false
    } else if frame == 7 then {
      var data = arr 8 byte
      if size > 8 || !ap.take r s data[0..size] then return 0x106
      var p = 0
      let id = quic.packet.number data[0..size] p
      if p != size || id % 4 != 0 || id > previous then return 0x108
      if id == 0 then return 0x10b
      previous = id
    } else {
      if frame <= 5 || frame == 6 || frame == 8 || frame == 9 || frame == 13 then return 0x105
      var scratch = arr 2048 byte
      var left = size
      while left > 0 {
        let n = if left > scratch.len then scratch.len else left
        if !ap.take r s scratch[0..n] then return 0x104
        left = left - n
      }
    }
  }
  0
}

-- The encoder may explicitly set its dynamic table capacity to zero.
fn serve incoming quic.Stream, slot int, events wchan Event -> int = {
  var s = incoming
  var r = ap.Reader { deadline = monotime () + 10sec }
  let kind = frameint r s
  var error = u64 0
  if kind == 0 || kind == 2 || kind == 3 then {
    if !send events Event { slot, kind, 0 } then return 0
    r.deadline = 0
    if kind == 0 then error = control r s else {
      var instruction = arr 1 byte
      loop {
        if !ap.take r s instruction then {
          error = 0x104
          break
        }
        if kind == 3 || instruction[0] != 32 then {
          error = if kind == 2 then 0x201 else 0x202
          break
        }
      }
    }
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

fn run connection quic.Connection -> int = {
  var c = connection
  var seen = arr 4 bool
  var workers = arr 4 Worker
  let events, inbox = channel Event 8
  loop {
    loop {
      let ready = select {
        recv inbox event => Some event
        default => None
      }
      if let e = ready then {
        var failure = e.error
        if e.kind >= 0 then {
          if seen[e.kind] then failure = 0x103
          seen[e.kind] = true
        } else {
          workers[e.slot].busy = false
        }
        if failure != 0 then {
          quic.closewitherror c failure
          return 0
        }
      } else break
    }
    let status, opened = quic.stream c quic.AcceptUni
    if let stream = opened then {
      var i = 0
      while i < 4 && workers[i].busy { i = i + 1 }
      if i == 4 then {
        quic.closewitherror c 0x107
        return 0
      }
      let dest = if let existing = workers[i].out then existing else {
        let tx, rx = channel quic.Stream 1
        workers[i].job = Some (go reader rx i (clone events))
        tx
      }
      workers[i].busy = true
      if !send dest stream then return 0
      workers[i].out = Some dest
    } else if status != quic.Again then return 0
  }
  0
}
