-- The C peer transfers duplex Mailboxes with standing traffic, then signals
-- a separate channel. Polling the grant after that signal must keep its data.
type Grants = rec
  port opt cap Mailbox,
  direct opt cap Mailbox,
  discard opt cap Mailbox,
  erased opt cap Mailbox,
  onward opt cap Mailbox,
  stream opt cap Mailbox

fn release handle cap Any = { drop handle }

-- No suspension since open. This newly imported reader is still settling.
fn take grant Grants, control wchan Grants, ready rchan int = {
  use std.mailbox
  var g = grant
  if let port = g.port then {
    let _, packets = mailbox.packets port
    let first = try recv packets
    assert first.size == 1 && first.bytes[0] == 11
    let second = try recv packets
    assert second.size == 1 && second.bytes[0] == 12
  } else panic "missing packet grant"
  if let rawport = g.direct then {
    var direct = rawport
    var buf = arr 8 byte
    let size, gift = mailbox.read direct buf
    assert size == 1 && buf[0] == 21
    let mem = try gift
    assert memsize mem == 4096
    try sendraw control "D" None
    assert try recv ready == 42
    let n, empty = mailbox.read direct buf
    assert n == 1 && buf[0] == 22
    if empty then panic "unexpected raw attachment"
  } else panic "missing raw grant"
  if let abandoned = g.discard then drop abandoned else panic "missing discard grant"
  if let abandoned = g.erased then release abandoned else panic "missing erased grant"
  if let port = g.stream then {
    let _, stream = mailbox.open port
    var reader = stream
    assert !mailbox.prefetch reader 4
    let packet = try recv reader
    assert packet.len == 1 && packet[0] == 61
  } else panic "missing byte grant"
  try send control Grants { onward = g.onward }
  try sendraw control "Z" None
}

fn hold a wchan cap Memory, b wchan int, start rchan int, ack wchan int = {
  try send ack 1
  assert try recv start == 1
  drop a
  drop b
  try send ack 2
}

fn receive input rchan cap Memory = {
  let mem = try recv input
  assert memsize mem == 4096
}

fn memory_poll = {
  let give, input = channel cap Memory 1
  let output, ready = channel int 1
  let proceed, start = channel int 1
  let ack, seen = channel int 1
  let _ = try spawn cell hold (clone give) (clone output) start ack
  assert try recv seen == 1
  let receiver = spawn coro receive input
  yield ()
  select {
    recv ready _ => panic "unexpected early data"
    default => { }
  }
  let mem = try memcreate 4096
  try send give mem
  try send output 42
  select {
    recv ready value => assert value == 42
    default => panic "Memory grant hid a ready receive"
  }
  try send proceed 1
  assert try recv seen == 2 && await receiver
}

fn read_byte reader rchan arr byte, result wchan int = {
  let bytes = try recv reader
  assert bytes.len == 1
  try send result (int bytes[0])
}

-- Each duplicate names the endpoint of a parked reader. Drop one unopened,
-- poll one with no byte available, and keep just the writer of the third.
fn duplicate control wchan Grants, grants rchan Grants = {
  var first = try recv grants
  if let port = first.stream then {
    let _, reader = std.mailbox.open port
    select {
      recv reader _ => panic "unexpected early data on original handle"
      default => { }
    }
    let report, result = channel int 1
    let task = spawn coro read_byte reader report
    yield ()
    try sendraw control "P" None
    var second = try recv grants
    if let alias = second.discard then drop alias else panic "missing unused duplicate"
    if let alias = second.direct then {
      var rawport = alias
      var buf = arr 1 byte
      let n, gift = std.mailbox.read rawport buf
      assert n == -7
      if gift then panic "attachment on empty raw poll"
    } else panic "missing raw duplicate"
    if let alias = second.port then {
      let output, unused = std.mailbox.packets alias
      drop unused
      var writer = output
      assert std.mailbox.submit writer "W" >= 0
    } else panic "missing packet duplicate"
    try sendraw control "Q" None
    select {
      recv result value => assert value == 73
      until (monotime () + 1sec) => panic "duplicate canceled original reader"
    }
    assert await task
  } else panic "missing original"
}

fn main = {
  let control, grants = endpoint Grants
  memory_poll ()
  select {
    recv grants _ => panic "unexpected early grant"
    default => { }
  }
  let signal, ready = channel int 1
  try sendraw control "A" signal
  assert try recv ready == 42
  select {
    recv grants grant => take grant (clone control) ready
    default => panic "missing queued Mailboxes"
  }
  duplicate control grants
  print "mail_grants: unrelated select ready, standing packets and attachments retained\n"
}
