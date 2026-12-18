-- run: selected ends: 19 23

fn read rx rchan rchan int -> int = select {
  recv rx value => try recv (try value)
  until (monotime () + 2sec) => panic "missed end"
}

type Ticket = rec reply opt wchan int

fn local -> int = {
  -- The queue owns the first writer. The losing offer owns the second.
  let queue, take = channel Ticket 1
  let first, done1 = channel int
  try send queue Ticket { Some first }
  let second, done2 = channel int
  select {
    send queue Ticket { Some second } _ => panic "overfilled"
    default => { }
  }
  if let _ = recv done2 then panic "unexpected reply"
  drop take
  if let _ = recv done1 then panic "unexpected reply"
  let tx, rx = channel rchan int 17
  let y, n = channel int 1
  try send y 19
  select {
    send tx n ok => assert ok
    default => panic "full"
  }
  let v = read (clone rx)
  let reader = spawn coro read rx
  yield ()
  let next, done = channel int 1
  try send next v
  try send tx done
  try await reader
}

fn sink rx rchan rchan int = exit (read rx)

fn memory = {
  -- At depth 17 the queue is private even though Memory is a Bedrock handle.
  let tx, rx = channel cap Memory 17
  let mem = try memcreate 4096
  select {
    send tx mem ok => assert ok
    default => panic "full"
  }
  let result = try recv rx
  assert memsize result == 4096
}

fn main = {
  let a = local ()
  let tx, rx = channel rchan int 1
  let child = try spawn cell sink rx
  let inbox, out = channel int 1
  try send inbox 23
  select {
    send tx out ok => assert ok
    until (monotime () + 2sec) => panic "gift discarded"
  }
  let b = try await child
  memory ()
  print "selected ends: " a " " b "\n"
}
