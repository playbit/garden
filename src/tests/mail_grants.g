-- The C peer transfers duplex Mailboxes with queued traffic, then signals
-- a separate channel. Polling the grant after that signal must keep its data.
type Grants = rec
  port opt cap Mailbox,
  direct opt cap Mailbox,
  discard opt cap Mailbox,
  erased opt cap Mailbox,
  onward opt cap Mailbox,
  stream opt cap Mailbox

type Nested = rec input rchan int, output wchan int, refused rchan int

-- The native sender supplied only SEND for this reader field.
fn check_closed source rchan rchan int = {
  let input = try recv source
  let value = recv input
  if value then panic "received on a SEND-only grant"
}

-- The peer signals after queuing the packet. A blocking receive would
-- hide a missed poll on the newly imported reader.
fn poll reader rchan std.mailbox.Packet -> std.mailbox.Packet = {
  select {
    recv reader message => return try message
    default => panic "missing queued packet"
  }
}

fn release handle cap Any = { drop handle }

-- No suspension since open. A newly imported reader can prefetch immediately.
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
    let _, direct = mailbox.packets rawport
    var first = poll (clone direct)
    assert first.size == 1 && first.bytes[0] == 21
    let gift = first.gift
    let mem = try gift
    assert memsize mem == 4096
    try sendraw control "D" None
    assert try recv ready == 42
    let fresh = poll direct
    assert fresh.size == 1 && fresh.bytes[0] == 22
    if fresh.gift then panic "unexpected attachment"
  } else panic "missing raw grant"
  if let port = g.discard then {
    let _, outer = mailbox.split Nested port
    let gift = try recv outer
    assert try recv gift.input == 17
    assert try recv gift.input == 23
    let relay, source = channel rchan int 1
    let worker = try spawn cell check_closed source
    try send relay (clone gift.refused)
    let value = recv gift.refused
    if value then panic "received on a refused reader"
    assert try await worker == 0
  } else panic "missing nested reader"
  if let abandoned = g.erased then release abandoned else panic "missing erased grant"
  if let port = g.stream then {
    let unused, stream = mailbox.split arr byte port
    drop unused
    var reader = stream
    assert mailbox.prefetch reader 4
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
    recv ready value => assert try value == 42
    default => panic "Memory grant hid a ready receive"
  }
  try send proceed 1
  assert try recv seen == 2 && await receiver
}

fn read_byte reader rchan arr byte, result wchan int -> int = {
  let bytes = try recv reader
  assert bytes.len == 1
  try send result (int bytes[0])
  0
}

-- Both batches fill the peer's queue. One prefetch must take the first batch
-- in full, and leave the next batch for the other handle.
fn eager_alias port cap Mailbox, reader rchan arr byte, control wchan Grants, ready rchan int = {
  let _, bytes = std.mailbox.split arr byte port
  var eager = bytes
  yield ()
  try sendraw control "E" None
  assert try recv ready == 42
  assert std.mailbox.prefetch eager 16
  try sendraw control "F" None
  assert try recv ready == 42
  for i in 0..16 {
    select {
      recv reader later => assert (try later).len == 1 && int (try later)[0] == 32 + i
      default => panic "prefetch consumed a later byte"
    }
  }
  for i in 1..17 {
    let packet = try recv eager
    assert packet.len == 4000
    for value in packet { assert int value == i }
  }
}

-- A parked reader owns the next byte. Empty polls and a competing prefetch
-- through aliases must leave that byte and the independent prefetch window free.
fn duplicate control wchan Grants, grants rchan Grants, ready rchan int = {
  var first = try recv grants
  if let port = first.stream then {
    use std.mailbox
    let _, reader = mailbox.split arr byte port
    let eager_port = first.direct
    eager_alias (try eager_port) (clone reader) (clone control) ready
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
    let direct = second.direct
    let _, duplicate_bytes = mailbox.split arr byte (try direct)
    select {
      recv duplicate_bytes _ => panic "unexpected byte on alias"
      default => { }
    }
    let other = second.stream
    let _, independent_bytes = mailbox.split arr byte (try other)
    var competing = duplicate_bytes
    var independent = independent_bytes
    yield ()
    assert !mailbox.prefetch competing 16
    assert !mailbox.prefetch competing 15
    assert mailbox.prefetch independent 16
    drop competing
    let packet_port = second.port
    let output, packets = mailbox.packets (try packet_port)
    select {
      recv packets _ => panic "unexpected byte on duplicate"
      default => { }
    }
    drop packets
    var writer = output
    assert mailbox.submit writer "W" >= 0
    try sendraw control "Q" None
    select {
      recv result value => assert try value == 73
      until (monotime () + 1sec) => panic "duplicate canceled original reader"
    }
    let _ = try await task
    assert (try recv independent)[0] == 74
    drop writer
  } else panic "missing original"
}

fn granted grants rchan Grants -> cap Mailbox = {
  var grant = try recv grants
  let port = grant.stream
  try port
}

fn request_alias control wchan Grants = { try sendraw control "B" None }

-- The request runs after the select parks. Receiving the grant retires
-- the losing case’s credit. Keep the duplicate unopened as that handle
-- goes away and an unrelated signal wakes this cell.
fn inherited control wchan Grants, grants rchan Grants, ready rchan int = {
  let output, reader = std.mailbox.split arr byte (granted (clone grants))
  yield ()
  let task = spawn coro request_alias (clone control)
  var pending = Grants { }
  select {
    recv reader _ => panic "unexpected early message"
    recv grants grant => pending = try grant
  }
  assert await task
  let port = pending.stream
  let alias = try port
  drop reader
  drop output
  try sendraw control "R" None
  assert try recv ready == 42
  yield ()
  let _, reader_alias = std.mailbox.packets alias
  var packet = poll reader_alias
  assert packet.size == 1 && packet.bytes[0] == 75
  let gift = packet.gift
  let mem = try gift
  assert memsize mem == 4096
}

-- Sixteen clones park before a second handle for the same queue arrives.
-- All seventeen readers must make progress within the shared credit limit.
fn blocking control wchan Grants, grants rchan Grants = {
  let _, reader = std.mailbox.split arr byte (granted (clone grants))
  let report, result = channel int 17
  var tasks = buffer task int
  for _ in 0..16 {
    let task = spawn coro read_byte (clone reader) (clone report)
    push tasks task
  }
  yield ()
  try sendraw control "B" None
  let _, alias = std.mailbox.split arr byte (granted grants)
  yield ()
  let last = spawn coro read_byte alias report
  yield ()
  try sendraw control "N" None
  var seen = arr 17 bool
  for _ in 0..17 {
    select {
      recv result message => {
        let value = try message
        assert !seen[value]
        seen[value] = true
      }
      until (monotime () + 1sec) => panic "blocked duplicate reader"
    }
  }
  let _ = try await last
  try sendraw control "Z" None
}

fn main startup cap Mailbox = {
  let control, grants = std.mailbox.split Grants startup
  memory_poll ()
  select {
    recv grants _ => panic "unexpected early grant"
    default => { }
  }
  let signal, ready = channel int 1
  try sendraw control "A" signal
  assert try recv ready == 42
  select {
    recv grants grant => take (try grant) (clone control) (clone ready)
    default => panic "missing queued Mailboxes"
  }
  duplicate (clone control) (clone grants) (clone ready)
  inherited (clone control) (clone grants) ready
  blocking control grants
  print "mail_grants: unrelated select ready, queued packets and attachments retained\n"
}
