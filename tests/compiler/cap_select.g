-- run: selected ends: 19 23

fn read rx rchan rchan int -> int = select {
  recv rx value => try recv (try value)
  until (monotime () + 2sec) => panic "missed end"
}

fn local -> int = {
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
  print "selected ends: " a " " b "\n"
}
