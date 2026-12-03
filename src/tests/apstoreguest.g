-- Same grants and main loop as sys.ap, with an ordinary C fixture as KVR
-- and a local selection for the disposable Alice account.
fn main = {
  let _, input = endpoint sys.ap.Boot
  var boot = try recv input
  var compartment = try recv input
  let writer, inbox = channel arr byte 4
  var tx = writer
  let fixture = try decode prog arr byte (sha256 "garden.fixture.apstorekvr.v1")
  let _ = try spawn fixture inbox
  pollclosed tx
  closedcontrol ()
  if let service = boot.service then {
    var q = std.quic.Service { clone service }
    boot.service = Some service
    let due = monotime () + 100ms
    let alarm = try std.quic.retryafter q 100
    let reply = try recv alarm
    assert reply.head.op == std.quic.WaitRetry && reply.head.status == std.quic.Ok && monotime () >= due
  }
  let selectstore, selections = channel arr byte 1
  let hold, idle = channel bool
  let _ = try spawn owner selectstore idle
  compartment.out = Some tx
  compartment.inbox = Some selections
  sys.ap.run boot compartment input
  let _ = send hold true
}

-- The C fixture queues a byte on the second endpoint, then closes the
-- first. Repeated synchronous reads of CLOSED must leave room for the byte.
fn pollclosed tx ref wchan arr byte = {
  use std.mailbox
  let _, first = mailbox.offer tx "close"
  var closed = try first
  let _, second = mailbox.offer tx "ready"
  var ready = try second
  var b = arr 1 byte
  loop {
    let n, _ = mailbox.read closed b
    if n == -8 then break
    assert n == -7
    yield ()
  }
  for _ in 0..32 {
    let n, _ = mailbox.read closed b
    assert n == -8
  }
  let n, _ = mailbox.read ready b
  assert n == 1 && b[0] == 42
}

-- Closing the control reader before the first Pair is permanent. Releasing
-- the reader before signalling ready makes the order independent of timing.
fn closecontrol reader rchan arr byte, signal wchan bool = {
  drop reader
  assert send signal true
}

fn closedcontrol = {
  let control, reader = channel arr byte
  let signal, ready = channel bool
  let _ = try spawn closecontrol reader signal
  assert try recv ready
  var binding = sys.ap.store.Binding { control = Some control }
  var id = arr 16 byte
  id[0] = 1
  assert !sys.ap.store.bind binding 1 (arr 16 byte) id && binding.closed
}

-- This fixture owner can be stopped independently while both QUIC and the
-- AP client stay up. Losing its writer withdraws the local store selection.
fn owner selectstore wchan arr byte, idle rchan bool = {
  var id = arr 16 byte
  for i in 0..16 { id[i] = byte (16 + i) }
  let choice = sys.ap.store.Selection { 1, sys.ap.store.logicalid id }
  assert send selectstore (encode choice)
  let _ = recv idle
}
