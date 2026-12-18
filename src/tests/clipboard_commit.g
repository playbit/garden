-- run: clipboard commit: rejected native replacements preserve the previous promise; timeout and release retire matching reads

-- The native adapter can reject a fully staged publication. Use the actual
-- session dispatcher and its channel messages to drive that boundary.
fn publish bus ref clipboard_snapshots.Bus, peer int, request u32, id u64 = {
  use std.clipboard
  var h = clipboard.Head { op = clipboard.BEGIN, request = request, offer = id }
  clipboard_snapshots.input bus peer (clipboard.packet h (encode (u16 1)))
  h.op = clipboard.FORMAT
  clipboard_snapshots.input bus peer (clipboard.packet h (encode (u16 0x7801)))
  h.op = clipboard.PUBLISH
  clipboard_snapshots.input bus peer (clipboard.packet h "")
}

fn candidate host ref std.clipboard.Link -> std.clipboard.Head = {
  let begin = try recv host.inbox
  let format = try recv host.inbox
  let end = try recv host.inbox
  let h = std.clipboard.header end
  assert begin[0] == std.clipboard.BEGIN && format[0] == std.clipboard.FORMAT && h.op == std.clipboard.PUBLISH && (std.clipboard.header begin).offer == h.offer
  h
}

fn finish bus ref clipboard_snapshots.Bus, h std.clipboard.Head, status byte = {
  var d = h
  d.op = std.clipboard.DONE
  clipboard_snapshots.input bus 0 (std.clipboard.packet d (encode status))
}

fn result link ref std.clipboard.Link, request u32, status byte = {
  let reply = try recv link.inbox
  assert reply[0] == std.clipboard.DONE && (std.clipboard.header reply).request == request && reply[std.clipboard.HEADER] == status
}

fn quiet link ref std.clipboard.Link = {
  select {
    recv link.inbox _ => panic "unexpected clipboard message"
    default => { }
  }
}

fn read bus ref clipboard_snapshots.Bus, host ref std.clipboard.Link, owner ref std.clipboard.Link, slot int, native u64, original u64 = {
  use std.clipboard
  var h = clipboard.Head { op = clipboard.READ, request = 0x80000001, offer = native }
  clipboard_snapshots.input bus 0 (clipboard.packet h "")
  let message = try recv owner.inbox
  var q = clipboard.header message
  assert q.op == clipboard.READ && q.offer == original
  q.op = clipboard.DATA
  clipboard_snapshots.input bus slot (clipboard.packet q "promised bytes")
  q.op = clipboard.END_DATA
  clipboard_snapshots.input bus slot (clipboard.packet q "")
  let data = try recv host.inbox
  let end = try recv host.inbox
  assert (clipboard.header data).request == h.request && std.ap.equal data[clipboard.HEADER..data.len] "promised bytes"
  assert end[0] == clipboard.END_DATA && (clipboard.header end).offer == native
}

fn commitblocked started wchan bool -> int = {
  try send started true
  let h = std.clipboard.Head { op = std.clipboard.PUBLISH, request = 21, offer = 22 }
  sys.clipboard.handle (ref clipboard_snapshots.peers) 2 (std.clipboard.packet h "")
  0
}

-- The publisher still cannot receive LIMIT. The other publisher can
-- already use the freed route to replace the offer and get its receipt.
fn capacity bus ref clipboard_snapshots.Bus, host ref std.clipboard.Link, old ref std.clipboard.Link, next ref std.clipboard.Link, reader ref std.clipboard.Link, first u64 -> u64 = {
  use std.clipboard
  var requests = arr 8 clipboard.Head
  for i in 0..8 {
    let h = clipboard.Head { op = clipboard.IMPORT, request = u32 (10 + i) }
    clipboard_snapshots.input bus 3 (clipboard.packet h (encode (u64 7)))
    let forwarded = try recv host.inbox
    requests[i] = clipboard.header forwarded
  }
  for _ in 0..8 { assert clipboard.emit next { } "earlier reply" }
  let begin = clipboard.Head { op = clipboard.BEGIN, request = 21, offer = 22 }
  clipboard_snapshots.input bus 2 (clipboard.packet begin (encode (u16 0)))
  let signal, started = channel bool 1
  let refused = spawn coro commitblocked signal
  let _ = try recv started
  quiet host
  quiet old
  finish bus requests[0] clipboard.DENIED
  result reader 10 clipboard.DENIED
  read bus host old 1 first 11
  publish bus 1 25 12
  quiet old
  let accepted = candidate host
  finish bus accepted clipboard.OK
  let retired = try recv old.inbox
  assert retired[0] == clipboard.RELEASE && (clipboard.header retired).offer == 11
  result old 25 clipboard.OK
  for _ in 0..8 {
    let prior = try recv next.inbox
    assert std.ap.equal prior[clipboard.HEADER..prior.len] "earlier reply"
  }
  assert try await refused == 0
  result next 21 clipboard.LIMIT
  for i in 1..8 {
    finish bus requests[i] clipboard.DENIED
    result reader (u32 (10 + i)) clipboard.DENIED
  }
  accepted.offer
}

-- Provider death after cancellation cannot resurrect a native callback.
fn cancel bus ref clipboard_snapshots.Bus, host ref std.clipboard.Link, owner ref std.clipboard.Link, reader ref std.clipboard.Link, native u64 = {
  use std.clipboard
  var pending = arr 8 clipboard.Head
  for i in 0..8 {
    let r = clipboard.Head { op = clipboard.READ, request = u32 (0x80000020 + i), offer = native }
    clipboard_snapshots.input bus 0 (clipboard.packet r "")
    let forwarded = try recv owner.inbox
    pending[i] = clipboard.header forwarded
  }
  var c = clipboard.Head { op = clipboard.CANCEL, request = 0x80000020, offer = native, format = 1 }
  clipboard_snapshots.input bus 0 (clipboard.packet c "")
  let h = clipboard.Head { op = clipboard.IMPORT, request = 55 }
  clipboard_snapshots.input bus 3 (clipboard.packet h (encode (u64 23)))
  result reader h.request clipboard.LIMIT
  c.format = 0
  clipboard_snapshots.input bus 0 (clipboard.packet c "")
  clipboard_snapshots.input bus 3 (clipboard.packet h (encode (u64 23)))
  let imported = try recv host.inbox
  let active = clipboard.header imported
  assert active.op == clipboard.IMPORT
  clipboard_snapshots.input bus 0 (clipboard.packet { op = clipboard.RELEASE, offer = native } "")
  for i in 0..8 {
    var late = pending[i]
    late.op = clipboard.END_DATA
    clipboard_snapshots.input bus 2 (clipboard.packet late "")
  }
  quiet host
  finish bus active clipboard.DENIED
  result reader h.request clipboard.DENIED
  clipboard_snapshots.input bus 2 ""
  quiet host
  for i in 0..8 {
    let fresh = clipboard.Head { op = clipboard.IMPORT, request = u32 (60 + i) }
    clipboard_snapshots.input bus 3 (clipboard.packet fresh (encode (u64 24)))
    let request = try recv host.inbox
    assert request[0] == clipboard.IMPORT
  }
  for _ in 0..8 { assert clipboard.emit reader { } "waiting" }
  clipboard_snapshots.input bus 0 ""
  for _ in 0..8 {
    let filler = try recv reader.inbox
    assert std.ap.equal filler[clipboard.HEADER..filler.len] "waiting"
  }
  var gone = u32 0
  for _ in 0..8 {
    let packet = try recv reader.inbox
    let q = clipboard.header packet
    assert q.op == clipboard.DONE && q.request >= 60 && q.request < 68 && packet[clipboard.HEADER] == clipboard.GONE
    gone = gone | u32 1 << q.request - 60
  }
  assert gone == 255
}

fn main = {
  use std.clipboard
  let tx, rx = channel clipboard_snapshots.Frame 1
  let ack, ready = channel bool 1
  let _ = spawn coro clipboard_snapshots.dispatch rx ack
  var bus = clipboard_snapshots.Bus { tx = tx, ready = ready }
  let a, b = channel arr byte 8
  let c, d = channel arr byte 8
  let e, f = channel arr byte 8
  let g, j = channel arr byte 8
  var host = clipboard.Link { out = clone a, inbox = b }
  var old = clipboard.Link { out = clone c, inbox = d }
  var next = clipboard.Link { out = clone e, inbox = f }
  var reader = clipboard.Link { out = clone g, inbox = j }
  clipboard_snapshots.peers[0].tx = Some a
  clipboard_snapshots.peers[1].tx = Some c
  clipboard_snapshots.peers[2].tx = Some e
  clipboard_snapshots.peers[3].tx = Some g
  publish (ref bus) 1 1 11
  let initial = candidate (ref host)
  finish (ref bus) initial clipboard.OK
  result (ref old) 1 clipboard.OK
  let current = capacity (ref bus) (ref host) (ref old) (ref next) (ref reader) initial.offer
  quiet (ref old)
  read (ref bus) (ref host) (ref old) 1 current 12
  publish (ref bus) 2 2 22
  var candidate1 = candidate (ref host)
  clipboard_snapshots.input (ref bus) 3 (clipboard.packet { op = clipboard.BEGIN, request = 7, offer = 77 } (encode (u16 1)))
  result (ref reader) 7 clipboard.LIMIT
  read (ref bus) (ref host) (ref old) 1 current 12
  candidate1.format = 4
  finish (ref bus) candidate1 clipboard.INVALID
  result (ref next) 2 clipboard.INVALID
  quiet (ref old)
  read (ref bus) (ref host) (ref old) 1 current 12
  publish (ref bus) 2 3 23
  let accepted = candidate (ref host)
  finish (ref bus) accepted clipboard.OK
  result (ref next) 3 clipboard.OK
  let retired = try recv old.inbox
  assert retired[0] == clipboard.RELEASE && (clipboard.header retired).offer == 12
  read (ref bus) (ref host) (ref next) 2 accepted.offer 23
  cancel (ref bus) (ref host) (ref next) (ref reader) accepted.offer
  print "clipboard commit: rejected native replacements preserve the previous promise; timeout and release retire matching reads\n"
}
