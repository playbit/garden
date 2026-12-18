-- run: clipboard snapshots: both private offers stayed readable and released independently; size limits and malformed formats are distinct

-- A focused client can keep two native import snapshots alive at once.
-- Drive the production session dispatcher over channels, without a Mac.
type Frame = rec slot int, size int, bytes arr std.clipboard.MAX_PACKET byte

type Bus = rec tx wchan Frame, ready rchan bool

global peers arr sys.clipboard.PEERS sys.clipboard.Port

fn dispatch rx rchan Frame, ack wchan bool -> int = {
  for f in rx {
    if f.size == 0 then sys.clipboard.disconnect (ref peers) f.slot else sys.clipboard.handle (ref peers) f.slot f.bytes[0..f.size]
    try send ack true
  }
  0
}

fn input bus ref Bus, slot int, bytes str = {
  var f = Frame { slot = slot, size = bytes.len }
  for i in 0..bytes.len { f.bytes[i] = bytes[i] }
  try send bus.tx f
  let _ = try recv bus.ready
}

fn importoffer bus ref Bus, host ref std.clipboard.Link, client ref std.clipboard.Link, n u32 -> u64 = {
  let q = std.clipboard.Head { op = std.clipboard.IMPORT, request = n }
  input bus 1 (std.clipboard.packet q (encode (u64 n)))
  let sent = try recv host.inbox
  assert load u64 sent std.clipboard.HEADER == u64 n
  complete bus client (std.clipboard.header sent) n (100 + u64 n)
}

fn complete bus ref Bus, client ref std.clipboard.Link, forwarded std.clipboard.Head, n u32, native u64 -> u64 = {
  use std.clipboard
  var h = forwarded
  assert h.op == clipboard.IMPORT && h.offer == 0
  h.op = clipboard.BEGIN
  h.offer = native
  input bus 0 (clipboard.packet h (encode (u16 1)))
  h.op = clipboard.FORMAT
  input bus 0 (clipboard.packet h (encode (u16 0x7801)))
  h.op = clipboard.PUBLISH
  input bus 0 (clipboard.packet h "")
  let begin = try recv client.inbox
  let format = try recv client.inbox
  let end = try recv client.inbox
  let result = clipboard.header begin
  assert format[0] == clipboard.FORMAT && std.ap.equal format[clipboard.HEADER..format.len] (encode (u16 0x7801))
  assert result.request == n && result.offer != 0 && (clipboard.header end).offer == result.offer
  result.offer
}

-- Home releases its last snapshot immediately before requesting another
-- with the physical gesture. Exercise those calls without yielding to the
-- sender between them, at the native adapter's eight-snapshot limit.
fn replacefull bus ref Bus, host ref std.clipboard.Link, client ref std.clipboard.Link = {
  use std.clipboard
  var ids = arr 8 u64
  for i in 0..8 { ids[i] = importoffer bus host client (u32 (10 + i)) }
  let ports = ref peers
  let close = clipboard.Head { op = clipboard.RELEASE, offer = ids[7] }
  let paste = clipboard.Head { op = clipboard.IMPORT, request = 99 }
  let ticket = u64 0xD081BE67
  sys.clipboard.handle ports 1 (clipboard.packet close "")
  sys.clipboard.handle ports 1 (clipboard.packet paste (encode ticket))
  var publish = clipboard.Head { op = clipboard.BEGIN, request = 91, offer = 92 }
  sys.clipboard.handle ports 1 (clipboard.packet publish (encode (u16 0)))
  publish.op = clipboard.PUBLISH
  sys.clipboard.handle ports 1 (clipboard.packet publish "")
  var stage = clipboard.Head { }
  var forwarded = clipboard.Head { }
  var released = false
  for _ in 0..4 {
    let packet = try recv host.inbox
    let h = clipboard.header packet
    match h.op {
      clipboard.BEGIN => stage = h
      clipboard.RELEASE => {
        assert h.offer == 117 && !released
        released = true
      }
      clipboard.IMPORT => {
        assert released && load u64 packet clipboard.HEADER == ticket
        forwarded = h
      }
      _ => {
        assert h.op == clipboard.PUBLISH && stage.request == h.request && stage.offer == h.offer && forwarded.request != 0
      }
    }
  }
  ids[7] = complete bus client forwarded paste.request 118
  stage.op = clipboard.DONE
  input bus 0 (clipboard.packet stage (encode clipboard.DENIED))
  let rejected = try recv client.inbox
  assert rejected[clipboard.HEADER] == clipboard.DENIED
  for i in 0..8 {
    let read = clipboard.Head { op = clipboard.READ, request = u32 (30 + i), offer = ids[i] }
    input bus 1 (clipboard.packet read "")
    let msg = try recv host.inbox
    var h = clipboard.header msg
    let native = if i == 7 then u64 118 else u64 (110 + i)
    assert h.op == clipboard.READ && h.offer == native
    h.op = clipboard.END_DATA
    input bus 0 (clipboard.packet h "")
    let end = try recv client.inbox
    assert end[0] == clipboard.END_DATA && (clipboard.header end).offer == ids[i]
    input bus 1 (clipboard.packet { op = clipboard.RELEASE, offer = ids[i] } "")
    let done = try recv host.inbox
    assert done[0] == clipboard.RELEASE && (clipboard.header done).offer == native
  }
}

-- Bounds have their own reply. A malformed identifier is still invalid even
-- when its byte count exceeds the limit as well.
fn limits bus ref Bus, inbox rchan arr byte = {
  use std.clipboard
  var h = clipboard.Head { op = clipboard.BEGIN, request = 9, offer = 69 }
  input bus 2 (clipboard.packet h (encode (u16 33)))
  let numitems = try recv inbox
  assert numitems[clipboard.HEADER] == clipboard.LIMIT
  input bus 2 (clipboard.packet h (encode (u16 1)))
  h.op = clipboard.FORMAT
  var name = arr 2 byte
  name[0] = 1
  for i in 0..33 {
    name[1] = byte (65 + i)
    h.format = u16 i
    input bus 2 (clipboard.packet h name)
  }
  let numformats = try recv inbox
  assert numformats[clipboard.HEADER] == clipboard.LIMIT
  var long = arr 257 byte
  long[0] = 1
  for i in 1..long.len { long[i] = 97 }
  for i in 0..2 {
    h.format = 0
    h.op = clipboard.BEGIN
    input bus 2 (clipboard.packet h (encode (u16 1)))
    h.op = clipboard.FORMAT
    input bus 2 (clipboard.packet h long)
    let reply = try recv inbox
    assert reply[clipboard.HEADER] == (if i == 0 then clipboard.LIMIT else clipboard.INVALID)
    long[1] = 0
  }
}

fn retire started wchan bool -> int = {
  try send started true
  sys.clipboard.disconnect (ref peers) 1
  0
}

fn late started wchan bool, orphan std.clipboard.Head -> int = {
  try send started true
  var h = orphan
  h.op = std.clipboard.BEGIN
  h.offer = 103
  sys.clipboard.handle (ref peers) 0 (std.clipboard.packet h (encode (u16 1)))
  0
}

-- The native inbox stays full across retirement. The session queues both
-- its old client's RELEASE and the late native offer's RELEASE.
fn main = {
  use std.clipboard
  let tx, rx = channel Frame 1
  let ack, ready = channel bool 1
  let _ = spawn coro dispatch rx ack
  var bus = Bus { tx = tx, ready = ready }
  let a, b = channel arr byte 8
  let c, d = channel arr byte 8
  let e, f = channel arr byte 8
  var host = clipboard.Link { out = clone a, inbox = b }
  var client = clipboard.Link { out = clone c, inbox = d }
  peers[0].tx = Some a
  peers[1].tx = Some c
  peers[2].tx = Some e
  replacefull (ref bus) (ref host) (ref client)
  let first = importoffer (ref bus) (ref host) (ref client) 1
  let second = importoffer (ref bus) (ref host) (ref client) 2
  assert first != second
  let read = clipboard.Head { op = clipboard.READ, request = 3, offer = first }
  input (ref bus) 2 (clipboard.packet read "")
  let denied = try recv f
  assert denied[0] == clipboard.DONE && denied[clipboard.HEADER] == clipboard.STALE
  input (ref bus) 1 (clipboard.packet read "")
  let request = try recv host.inbox
  var h = clipboard.header request
  assert h.op == clipboard.READ && h.offer == 101
  h.op = clipboard.END_DATA
  input (ref bus) 0 (clipboard.packet h "")
  let completion = try recv client.inbox
  assert completion[0] == clipboard.END_DATA && (clipboard.header completion).offer == first
  input (ref bus) 1 (clipboard.packet { op = clipboard.RELEASE, offer = second } "")
  let closed = try recv host.inbox
  assert closed[0] == clipboard.RELEASE && (clipboard.header closed).offer == 102
  input (ref bus) 1 (clipboard.packet { op = clipboard.IMPORT, request = 4 } (encode (u64 4)))
  let pending = try recv host.inbox
  let orphan = clipboard.header pending
  for _ in 0..8 { assert clipboard.emit (ref host) { } "filler" }
  let signal, started = channel bool 1
  let retiring = spawn coro retire (clone signal)
  let _ = try recv started
  assert peers[1].gen == 1 && sys.clipboard.snapshot 1 0 first < 0
  assert try await retiring == 0
  let arriving = spawn coro late signal orphan
  let _ = try recv started
  for _ in 0..8 {
    let filler = try recv host.inbox
    assert std.ap.equal filler[clipboard.HEADER..filler.len] "filler"
  }
  let remaining = try recv host.inbox
  let released = try recv host.inbox
  assert remaining[0] == clipboard.RELEASE && (clipboard.header remaining).offer == 101
  assert released[0] == clipboard.RELEASE && (clipboard.header released).offer == 103
  assert try await arriving == 0
  let fresh, freshin = channel arr byte 4
  peers[1].tx = Some fresh
  input (ref bus) 1 (clipboard.packet read "")
  let stale = try recv freshin
  assert stale[clipboard.HEADER] == clipboard.STALE
  input (ref bus) 0 ""
  var publication = clipboard.Head { op = clipboard.BEGIN, request = 5, offer = 51 }
  input (ref bus) 2 (clipboard.packet publication (encode (u16 0)))
  publication.op = clipboard.PUBLISH
  input (ref bus) 2 (clipboard.packet publication "")
  let accepted = try recv f
  assert accepted[clipboard.HEADER] == clipboard.OK
  let previous = sys.clipboard.offers[sys.clipboard.current].id
  publication.op = clipboard.BEGIN
  publication.offer = 52
  input (ref bus) 2 (clipboard.packet publication (encode (u16 2)))
  publication.op = clipboard.FORMAT
  input (ref bus) 2 (clipboard.packet publication (encode (u16 0x7801)))
  publication.op = clipboard.PUBLISH
  input (ref bus) 2 (clipboard.packet publication "")
  let refused = try recv f
  assert refused[clipboard.HEADER] == clipboard.INVALID && sys.clipboard.offers[sys.clipboard.current].id == previous
  limits (ref bus) f
  print "clipboard snapshots: both private offers stayed readable and released independently; size limits and malformed formats are distinct\n"
}
