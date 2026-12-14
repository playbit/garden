-- run: channel_cancel: ok

fn put tx wchan int, n int, report wchan bool = {
  let sent = send tx n
  try send report sent
}

fn take rx rchan int, report wchan bool = {
  let value = recv rx
  try send report (if let _ = value then true else false)
}

-- The dropping coroutine polls before the canceled task runs again.
-- Keep both ends open so closure cannot supply either result.
fn immediate tx wchan int, rx rchan int = {
  let report, done = channel bool 2
  let sender = spawn coro put (clone tx) 1 (clone report)
  yield ()
  drop sender
  select {
    recv rx _ => panic "received from a canceled sender"
    default => { }
  }
  assert !try recv done
  let reader = spawn coro take (clone rx) report
  yield ()
  drop reader
  select {
    send tx 2 _ => panic "a canceled receiver took the send"
    default => { }
  }
  assert !try recv done
}

fn release tx wchan int = { drop tx }

-- A receive poll can commit the first pending message to the buffer.
-- Drop its task before it reads TAKEN. Withdraw the middle offer and
-- keep the last one in order, even when the ring wraps.
fn buffered tx wchan int, rx rchan int = {
  for _ in 0..24 {
    let report, done = channel bool 3
    try send tx 0
    let first = spawn coro put (clone tx) 1 (clone report)
    let middle = spawn coro put (clone tx) 2 (clone report)
    let last = spawn coro put (clone tx) 3 report
    yield ()
    drop middle
    select {
      recv rx v => assert try v == 0
      default => panic "missing buffer head"
    }
    drop first
    assert try recv rx == 1
    assert try recv rx == 3
    try await last
    var sent = 0
    for ok in done { if ok then sent = sent + 1 }
    assert sent == 2
  }
}

-- A losing select must retire its demand before the winner runs.
fn choose rx rchan int, gate rchan bool = {
  select {
    recv rx _ => panic "loser ran"
    recv gate v => assert try v
  }
}

fn release_gate tx wchan bool = { drop tx }

-- Both credits may be in Bedrock. The first send completes before
-- the second poll and its delivery can still be on the event queue.
fn winner tx wchan int, rx rchan int, cross bool, poll bool = {
  let open, gate = channel bool
  if cross then { let _ = try spawn cell release_gate (clone open) }
  let choice = spawn coro choose rx gate
  yield ()
  if poll then select {
    send open true ok => try ok
    default => panic "missing gate receiver"
  } else try send open true
  select {
    send tx 7 _ => panic "losing case left credit"
    default => { }
  }
  try await choice
}

fn take_post rx rchan int, gate rchan cap Memory = {
  select {
    recv rx _ => panic "losing receive ran"
    recv gate v => {
      let m = try v
      assert memsize m == 4096
    }
  }
}

fn posted tx wchan int, rx rchan int = {
  let open, gate = channel cap Memory
  let choice = spawn coro take_post rx gate
  yield ()
  assert std.mailbox.post open (try memcreate 4096)
  select {
    send tx 7 _ => panic "immediate post left losing credit"
    default => { }
  }
  try await choice
}

fn receivers tx wchan int, rx rchan int = {
  posted (clone tx) (clone rx)
  winner (clone tx) (clone rx) false false
  winner (clone tx) (clone rx) true false
  winner (clone tx) (clone rx) true true
  let report, done = channel bool 2
  let a = spawn coro take (clone rx) (clone report)
  let b = spawn coro take rx report
  yield ()
  drop a
  select {
    send tx 8 ok => try ok
    default => panic "withdrew both credits"
  }
  select {
    send tx 9 _ => panic "extra credit"
    default => { }
  }
  try await b
  let first = try recv done
  assert first != try recv done
}

-- Returning a reader from another cell creates a second local record
-- for the same Bedrock receiver. The first waiter owns their shared pull.
fn giveback rx rchan int, sendback wchan rchan int = { try send sendback rx }

-- The last copy of the owner's handle goes either before the
-- poll or after acceptance but before G dispatches the message.
fn aliases both bool, resume bool = {
  let tx, rx = channel int
  let give, get = channel rchan int 1
  let _ = try spawn cell giveback (clone rx) give
  let alias = try recv get
  let report, done = channel bool 2
  let owner = spawn coro take rx (clone report)
  let other = spawn coro take alias report
  yield ()
  drop owner
  if both then {
    drop other
    select {
      send tx 9 _ => panic "left shared demand"
      default => { }
    }
    assert !try recv done && !try recv done
  } else {
    if resume then yield ()
    select {
      send tx 8 ok => try ok
      default => panic "lost alias demand"
    }
    let first = try recv done
    select {
      recv done second => assert first != try second
      until (monotime () + 1sec) => panic "lost accepted value on alias"
    }
    try await other
  }
}

-- An immediately accepted send moves the owner of the shared pull.
-- Waiting for the reply in that same doorbell would leave the child
-- blocked sending 42 to the other reader before it can reply.
fn trigger storage rchan rchan int, tx wchan int, reply wchan int = {
  let moved = try recv storage
  drop moved
  try send tx 42
  try send reply 1
}

fn timeout = {
  std.time.sleep 1sec
  panic "did not rearm alias before wait"
}

fn moveowner = {
  let tx, rx = channel int
  let give, get = channel rchan int 1
  let _ = try spawn cell giveback (clone rx) give
  let alias = try recv get
  let store, input = channel rchan int 1
  let reply, answer = channel int
  let _ = try spawn cell trigger input tx reply
  let report, done = channel bool 2
  let timer = spawn coro timeout ()
  let owner = spawn coro take (clone rx) (clone report)
  let other = spawn coro take alias report
  yield ()
  drop owner
  assert !try recv done
  try send store rx
  let value = try recv answer
  assert value == 1 && try recv done
  try await other
  drop timer
}

fn gift tx wchan wchan int, end wchan int = { assert !send tx end }
fn forget tx wchan wchan int = { drop tx }

fn disposed = {
  let tx, rx = channel wchan int
  let _ = try spawn cell forget (clone tx)
  let end, reader = channel int
  let sender = spawn coro gift tx end
  yield ()
  drop sender
  if let _ = recv rx then panic "withdrawn capability delivered"
  if let _ = recv reader then panic "unexpected value"
}

-- The remote poll takes the offer before the sender sees TAKEN.
fn poll rx rchan int, gate rchan int, report wchan int = {
  try recv gate
  select {
    recv rx v => try send report (try v)
    default => panic "remote poll missed ordinary send"
  }
}

fn across = {
  let tx, rx = channel int
  let open, gate = channel int
  let report, answer = channel int 1
  let _ = try spawn cell poll rx gate report
  let finish, result = channel bool 1
  let sender = spawn coro put tx 42 finish
  yield ()
  try send open 1
  assert try recv answer == 42
  drop sender
  assert try recv result
}

fn main = {
  let a, b = channel int
  immediate a b
  let c, d = channel int 1
  buffered c d
  let e, f = channel int
  let _ = try spawn cell release (clone e)
  immediate e f
  let g, h = channel int 1
  let _ = try spawn cell release (clone g)
  buffered g h
  let i, j = channel int
  let _ = try spawn cell release (clone i)
  receivers i j
  aliases false false
  aliases false true
  aliases true false
  disposed ()
  across ()
  moveowner ()
  print "channel_cancel: ok\n"
}
