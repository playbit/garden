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
fn take grant Grants, control wchan Grants = {
  var g = grant
  if let port = g.port then {
    let _, packets = std.mailbox.packets port
    let first = try recv packets
    assert first.size == 1 && first.bytes[0] == 11
    let second = try recv packets
    assert second.size == 1 && second.bytes[0] == 12
  } else panic "missing packet grant"
  if let rawport = g.direct then {
    var direct = rawport
    var buf = arr 8 byte
    let size, gift = std.mailbox.read direct buf
    assert size == 1 && buf[0] == 21
    let mem = try gift
    assert memsize mem == 4096
  } else panic "missing raw grant"
  if let abandoned = g.discard then drop abandoned else panic "missing discard grant"
  if let abandoned = g.erased then release abandoned else panic "missing erased grant"
  if let port = g.stream then {
    let _, stream = std.mailbox.open port
    var reader = stream
    assert !std.mailbox.prefetch reader 4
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
    recv grants grant => take grant control
    default => panic "missing queued Mailboxes"
  }
  print "mail_grants: unrelated select ready, standing packets and attachments retained\n"
}
