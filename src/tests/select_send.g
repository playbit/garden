-- tests.select_send: gate the receiver so the senders must park. A spare
-- pending slot is neither a buffer slot nor a waiting receiver.
--   ./run.sh _build/tests/select_send.g.bin
--
-- run: select_send: buffered
-- run: select_send: rendezvous
-- run: select_send: handles and close
-- run: select_send: pending limit
-- run: select_send: ok

fn main = {
  let tx, rx = channel int 1
  compete tx rx 10
  print "select_send: buffered\n"
  let out, input = channel int
  compete out input 0
  let local, reader = channel int
  poll local reader
  let shared, inbox = channel int
  let _ = try spawn cell dropwriter (clone shared)
  poll shared inbox
  print "select_send: rendezvous\n"
  handles ()
  print "select_send: handles and close\n"
  interleave ()
  fragments ()
  limit ()
  print "select_send: pending limit\n"
  print "select_send: ok\n"
}

-- A receive probe can pick up the earlier send's ROOM before park.
-- The reply cannot arrive until the last offer has been accepted.
fn interleave = {
  let tx, rx = channel int 1
  let reply, ack = channel bool
  let _ = try spawn cell echo rx reply
  let end = monotime () + 2sec
  for i in 0..512 {
    select {
      send tx i ok => try ok
      recv ack _ => panic "early acknowledgement"
      until end => panic "lost wake"
    }
  }
  assert try recv ack
}

fn echo rx rchan int, reply wchan bool = {
  for i in 0..512 { assert try recv rx == i }
  try send reply true
}

fn compete tx wchan int, rx rchan int, first int = {
  let start, gate = channel int 1
  let report, sum = channel int 1
  let _ = try spawn cell drain rx gate report
  if first != 0 then try send tx first
  select {
    send tx 99 _ => panic "unexpected send"
    default => { }
  }
  let a = spawn coro offer (clone tx) 1
  let b = spawn coro offer (clone tx) 2
  let waiting = spawn coro pending (clone tx)
  yield ()
  drop waiting
  yield ()
  try send start 1
  assert try await a == 1
  assert try await b == 2
  drop tx
  assert try recv sum == first + 3
}

-- This ordinary send can go pending beside the uncommitted offers.
-- Cancellation withdraws it while the gate is shut.
fn pending tx wchan int -> bool = send tx 8

fn dropwriter tx wchan int = { drop tx }

-- A receiver can take a waiting ordinary send on its first poll.
-- Waiting for the sender to run again would let default win.
fn poll tx wchan int, rx rchan int = {
  let sender = spawn coro pending tx
  yield ()
  select {
    recv rx value => assert try value == 8
    default => panic "missed parked sender"
  }
  assert try await sender
}

fn drain rx rchan int, gate rchan int, report wchan int = {
  try recv gate
  var sum = 0
  for v in rx { sum = sum + v }
  try send report sum
}

fn counted calls ref int, v int -> int = {
  calls = copy calls + 1
  v
}

-- A competing sender can take the opportunity first. Retrying must
-- reuse the value even when it takes more than one wake.
fn offer tx wchan int, v int -> int = {
  var calls = 0
  let which = select {
    until (monotime () + 2sec) => panic "send timed out"
    send tx (counted calls v) ok => {
      try ok
      v
    }
  }
  assert calls == 1
  which
}

-- A timeout drops the unaccepted offer. Canceling a task leaves its
-- select waiting. After the peer exits the offer completes with false.
fn handles = {
  let tx, rx = channel wchan int
  let start, gate = channel int 1
  let _ = try spawn cell reply rx gate
  let local, reader = channel int
  let take = spawn coro read reader
  select {
    send local 7 ok => try ok
    send tx (clone local) _ => panic "gate still shut"
    until (monotime () + 2sec) => panic "missed delivery"
  }
  assert try await take == 7
  let lost, empty = channel int
  let deadline = monotime () + 5ms
  select {
    send tx lost _ => panic "no receiver yet"
    until deadline => { }
  }
  assert monotime () >= deadline
  if let _ = recv empty then panic "lost offer"
  let win, answer = channel int 1
  let other, unused = channel int
  let task = spawn coro choose (clone tx) win other
  yield ()
  drop task
  try send start 1
  assert try recv answer == 42
  if let _ = recv unused then panic "second offer"
  let late, closed = channel int
  select {
    send tx late ok => assert !ok
    until (monotime () + 2sec) => panic "missed close"
  }
  if let _ = recv closed then panic "late offer"
}

-- The second offer carries the first offer's channel. This reader
-- pulls through Bedrock after the select parks.
fn read rx rchan int -> int = try recv rx

-- Both cases share one wake, with no competitor to take the credit.
-- The first offer wins on retry and the other handle must drop.
fn choose tx wchan wchan int, win wchan int, other wchan int = {
  select {
    send tx win ok => try ok
    send tx other _ => panic "second case"
  }
}

fn reply rx rchan wchan int, gate rchan int = {
  try recv gate
  let answer = try recv rx
  try send answer 42
}

-- The AP's 17th fragment must let another coroutine open the gate.
fn fragments = {
  use sys.ap
  let tx, rx = channel arr byte 16
  let _, inbox = channel arr byte
  var source = ap.Source { out = tx, inbox = inbox }
  let start, gate = channel int
  let done, finished = channel int 1
  let _ = try spawn cell readparts rx gate done
  assert !ap.sendpart source "expired" (monotime ())
  let deadline = monotime () + 2sec
  for _ in 0..16 { assert ap.sendpart source "first" deadline }
  let opener = spawn coro open start
  assert ap.sendpart source "last" deadline
  try await opener
  assert try recv finished == 17
}

fn open start wchan int = { try send start 1 }

fn readparts rx rchan arr byte, gate rchan int, done wchan int = {
  try recv gate
  for _ in 0..16 { assert std.ap.equal (try recv rx) "first" }
  assert std.ap.equal (try recv rx) "last"
  try send done 17
}

-- Eight full queues are all the sends that a cell may have pending. Another
-- send waits for its own reader, and so does a select's. The queues drain
-- last, and nothing here can wait for that.
fn limit = {
  let start, gate = channel int 2
  let tx, rx = channel int
  let done, result = channel int 1
  let _ = try spawn cell target rx (clone gate) done
  let pipes, inputs = channel rchan int 8
  let _ = try spawn cell drainposts inputs gate
  for _ in 0..7 { let _ = fill (clone pipes) 16 }
  let held = fill pipes 16
  let late, last = channel int
  let begin, begun = channel int 1
  let arrived, arrival = channel int 1
  let _ = try spawn cell target last begun arrived
  let starter = spawn coro open begin
  try send late 7
  try await starter
  assert try recv arrival == 7
  let local, ready = channel int 1
  select {
    send held 1 _ => panic "pending send selected"
    send local 1 ok => try ok
  }
  assert try recv ready == 1
  let opener = spawn coro release start
  select {
    until (monotime () + 2sec) => panic "lost wait at pending limit"
    send tx 42 ok => try ok
  }
  drop held
  try await opener
  assert try recv result == 42
}

fn fill pipes wchan rchan int, count int -> wchan int = {
  let tx, rx = channel int
  try send pipes rx
  for i in 0..count { assert std.mailbox.post tx i }
  tx
}

fn drainposts inputs rchan rchan int, gate rchan int = {
  try recv gate
  for _ in 0..8 {
    let rx = try recv inputs
    for _ in rx { }
  }
}

fn target rx rchan int, gate rchan int, done wchan int = {
  try recv gate
  try send done (try recv rx)
}

fn release start wchan int = { for _ in 0..2 { try send start 1 } }
