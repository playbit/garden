-- The native adapter can reject a fully staged publication. Use the actual
-- session dispatcher and its channel messages to drive that boundary.
fn publish bus ref clipboardsnapshots.Bus, peer int, request u32, id u64 = {
  var h = std.clipboard.Head { op = std.clipboard.BEGIN, request = request, offer = id }
  clipboardsnapshots.input bus peer (std.clipboard.packet h (encode (u16 1)))
  h.op = std.clipboard.FORMAT
  clipboardsnapshots.input bus peer (std.clipboard.packet h (encode (u16 0x7801)))
  h.op = std.clipboard.PUBLISH
  clipboardsnapshots.input bus peer (std.clipboard.packet h "")
}

fn candidate host ref std.clipboard.Link -> std.clipboard.Head = {
  let begin = try recv host.inbox
  let format = try recv host.inbox
  let end = try recv host.inbox
  let h = std.clipboard.header end
  assert begin[0] == std.clipboard.BEGIN && format[0] == std.clipboard.FORMAT && h.op == std.clipboard.PUBLISH && (std.clipboard.header begin).offer == h.offer
  h
}

fn finish bus ref clipboardsnapshots.Bus, h std.clipboard.Head, status byte = {
  var d = h
  d.op = std.clipboard.DONE
  clipboardsnapshots.input bus 0 (std.clipboard.packet d (encode status))
}

fn result link ref std.clipboard.Link, request u32, status byte = {
  let reply = try recv link.inbox
  assert reply[0] == std.clipboard.DONE && (std.clipboard.header reply).request == request && reply[std.clipboard.HEADER] == status
}

fn quiet link ref std.clipboard.Link = {
  select {
    recv link.inbox unexpected => panic "unexpected clipboard message"
    default => { }
  }
}

fn read bus ref clipboardsnapshots.Bus, host ref std.clipboard.Link, owner ref std.clipboard.Link, slot int, native u64, original u64 = {
  var h = std.clipboard.Head { op = std.clipboard.READ, request = 0x80000001, offer = native }
  clipboardsnapshots.input bus 0 (std.clipboard.packet h "")
  let message = try recv owner.inbox
  var q = std.clipboard.header message
  assert q.op == std.clipboard.READ && q.offer == original
  q.op = std.clipboard.DATA
  clipboardsnapshots.input bus slot (std.clipboard.packet q "promised bytes")
  q.op = std.clipboard.END_DATA
  clipboardsnapshots.input bus slot (std.clipboard.packet q "")
  let data = try recv host.inbox
  let end = try recv host.inbox
  assert (std.clipboard.header data).request == h.request && std.ap.equal data[std.clipboard.HEADER..data.len] "promised bytes"
  assert end[0] == std.clipboard.END_DATA && (std.clipboard.header end).offer == native
}

fn commitblocked started wchan bool -> int = {
  try send started true
  let h = std.clipboard.Head { op = std.clipboard.PUBLISH, request = 21, offer = 22 }
  sys.clipboard.handle (ref clipboardsnapshots.peers) 2 (std.clipboard.packet h "")
  0
}

-- The publisher still cannot receive LIMIT. The other publisher can
-- already use the freed route to replace the offer and get its receipt.
fn capacity bus ref clipboardsnapshots.Bus, host ref std.clipboard.Link, old ref std.clipboard.Link, next ref std.clipboard.Link, reader ref std.clipboard.Link, first u64 -> u64 = {
  var requests = arr 8 std.clipboard.Head
  for i in 0..8 {
    let h = std.clipboard.Head { op = std.clipboard.IMPORT, request = u32 (10 + i) }
    clipboardsnapshots.input bus 3 (std.clipboard.packet h (encode (u64 7)))
    let forwarded = try recv host.inbox
    requests[i] = std.clipboard.header forwarded
  }
  for i in 0..8 { assert std.clipboard.emit next std.clipboard.Head { } "earlier reply" }
  let begin = std.clipboard.Head { op = std.clipboard.BEGIN, request = 21, offer = 22 }
  clipboardsnapshots.input bus 2 (std.clipboard.packet begin (encode (u16 0)))
  let signal, started = channel bool 1
  let refused = go commitblocked signal
  let waiting = try recv started
  quiet host
  quiet old
  finish bus requests[0] std.clipboard.DENIED
  result reader 10 std.clipboard.DENIED
  read bus host old 1 first 11
  publish bus 1 25 12
  quiet old
  let accepted = candidate host
  finish bus accepted std.clipboard.OK
  let retired = try recv old.inbox
  assert retired[0] == std.clipboard.RELEASE && (std.clipboard.header retired).offer == 11
  result old 25 std.clipboard.OK
  for i in 0..8 {
    let prior = try recv next.inbox
    assert std.ap.equal prior[std.clipboard.HEADER..prior.len] "earlier reply"
  }
  assert try await refused == 0
  result next 21 std.clipboard.LIMIT
  for i in 1..8 {
    finish bus requests[i] std.clipboard.DENIED
    result reader (u32 (10 + i)) std.clipboard.DENIED
  }
  accepted.offer
}

-- Provider death after cancellation cannot resurrect a native callback.
fn cancel bus ref clipboardsnapshots.Bus, host ref std.clipboard.Link, owner ref std.clipboard.Link, reader ref std.clipboard.Link, native u64 = {
  var pending = arr 8 std.clipboard.Head
  for i in 0..8 {
    let r = std.clipboard.Head { op = std.clipboard.READ, request = u32 (0x80000020 + i), offer = native }
    clipboardsnapshots.input bus 0 (std.clipboard.packet r "")
    let forwarded = try recv owner.inbox
    pending[i] = std.clipboard.header forwarded
  }
  var c = std.clipboard.Head { op = std.clipboard.CANCEL, request = 0x80000020, offer = native, format = 1 }
  clipboardsnapshots.input bus 0 (std.clipboard.packet c "")
  let h = std.clipboard.Head { op = std.clipboard.IMPORT, request = 55 }
  clipboardsnapshots.input bus 3 (std.clipboard.packet h (encode (u64 23)))
  result reader h.request std.clipboard.LIMIT
  c.format = 0
  clipboardsnapshots.input bus 0 (std.clipboard.packet c "")
  clipboardsnapshots.input bus 3 (std.clipboard.packet h (encode (u64 23)))
  let imported = try recv host.inbox
  let active = std.clipboard.header imported
  assert active.op == std.clipboard.IMPORT
  clipboardsnapshots.input bus 0 (std.clipboard.packet std.clipboard.Head { op = std.clipboard.RELEASE, offer = native } "")
  for i in 0..8 {
    var late = pending[i]
    late.op = std.clipboard.END_DATA
    clipboardsnapshots.input bus 2 (std.clipboard.packet late "")
  }
  quiet host
  finish bus active std.clipboard.DENIED
  result reader h.request std.clipboard.DENIED
  clipboardsnapshots.input bus 2 ""
  quiet host
  for i in 0..8 {
    let fresh = std.clipboard.Head { op = std.clipboard.IMPORT, request = u32 (60 + i) }
    clipboardsnapshots.input bus 3 (std.clipboard.packet fresh (encode (u64 24)))
    let request = try recv host.inbox
    assert request[0] == std.clipboard.IMPORT
  }
  for i in 0..8 { assert std.clipboard.emit reader std.clipboard.Head { } "waiting" }
  clipboardsnapshots.input bus 0 ""
  for i in 0..8 {
    let filler = try recv reader.inbox
    assert std.ap.equal filler[std.clipboard.HEADER..filler.len] "waiting"
  }
  var gone = u32 0
  for i in 0..8 {
    let packet = try recv reader.inbox
    let q = std.clipboard.header packet
    assert q.op == std.clipboard.DONE && q.request >= 60 && q.request < 68 && packet[std.clipboard.HEADER] == std.clipboard.GONE
    gone = gone | u32 1 << q.request - 60
  }
  assert gone == 255
}

fn main = {
  let tx, rx = channel clipboardsnapshots.Frame 1
  let ack, ready = channel bool 1
  let worker = go clipboardsnapshots.dispatch rx ack
  var bus = clipboardsnapshots.Bus { tx = tx, ready = ready }
  let a, b = channel arr byte 8
  let c, d = channel arr byte 8
  let e, f = channel arr byte 8
  let g, j = channel arr byte 8
  var host = std.clipboard.Link { out = clone a, inbox = b }
  var old = std.clipboard.Link { out = clone c, inbox = d }
  var next = std.clipboard.Link { out = clone e, inbox = f }
  var reader = std.clipboard.Link { out = clone g, inbox = j }
  clipboardsnapshots.peers[0].tx = Some a
  clipboardsnapshots.peers[1].tx = Some c
  clipboardsnapshots.peers[2].tx = Some e
  clipboardsnapshots.peers[3].tx = Some g
  publish (ref bus) 1 1 11
  let initial = candidate (ref host)
  finish (ref bus) initial std.clipboard.OK
  result (ref old) 1 std.clipboard.OK
  let current = capacity (ref bus) (ref host) (ref old) (ref next) (ref reader) initial.offer
  quiet (ref old)
  read (ref bus) (ref host) (ref old) 1 current 12
  publish (ref bus) 2 2 22
  var candidate1 = candidate (ref host)
  clipboardsnapshots.input (ref bus) 3 (std.clipboard.packet std.clipboard.Head { op = std.clipboard.BEGIN, request = 7, offer = 77 } (encode (u16 1)))
  result (ref reader) 7 std.clipboard.LIMIT
  read (ref bus) (ref host) (ref old) 1 current 12
  candidate1.format = 4
  finish (ref bus) candidate1 std.clipboard.INVALID
  result (ref next) 2 std.clipboard.INVALID
  quiet (ref old)
  read (ref bus) (ref host) (ref old) 1 current 12
  publish (ref bus) 2 3 23
  let accepted = candidate (ref host)
  finish (ref bus) accepted std.clipboard.OK
  result (ref next) 3 std.clipboard.OK
  let retired = try recv old.inbox
  assert retired[0] == std.clipboard.RELEASE && (std.clipboard.header retired).offer == 12
  read (ref bus) (ref host) (ref next) 2 accepted.offer 23
  cancel (ref bus) (ref host) (ref next) (ref reader) accepted.offer
  print "clipboard commit: rejected native replacements preserve the previous promise; timeout and release retire matching reads\n"
}
