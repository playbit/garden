-- run: kept: true true 42
-- run: awaited: 1 2 3
-- run: selected: 5 6 7 true
type Feed = rec tx opt wchan int
global feed Feed
global ports arr 2 opt wchan int

type Start = rec n int, out wchan int
fn child s Start = try send s.out s.n
fn full i int -> bool = if ports[i] then true else false

-- A child gets a channel that was only ever reached through a global's
-- reference. A condition leaves the element it looks at in place.
fn tell f ref Feed = {
  if let tx = f.tx then {
    let running = try spawn cell child Start { 40, clone tx }
    assert try await running == 0
  }
}

fn main = {
  let tx, rx = channel int 1
  ports[1] = Some (clone tx)
  feed = Feed { Some tx }
  let first = full 1
  let second = full 1
  tell (ref feed)
  let told = try recv rx
  print "kept: " first " " second " " (told + 2) "\n"
  let out, _ = channel int
  let a = awaited (clone out) 1
  let b, c = both (clone out) out
  print "awaited: " a " " b " " c "\n"
  let d, _ = channel int
  let e, _ = channel int
  let f, _ = channel int
  let g, _ = channel int
  let hold, idle = channel int 1
  print "selected: " (sent (selected idle d)) " " (chosen e) " " (handed f) " " (offered g) "\n"
  drop hold
}

-- A record that a coroutine gives back holds the channel it was given. Bedrock
-- carries the record on, so it has to know that channel.
type Port = rec n int, out wchan int
fn port n int, out wchan int -> Port = { yield (); Port { n, out } }
fn sent p Port -> int = {
  let tx, rx = channel Port 1
  assert send tx p
  let got = try recv rx
  got.n
}
fn awaited out wchan int, n int -> int = {
  let run = spawn coro port n out
  sent (try await run)
}
fn both a wchan int, b wchan int -> int, int = {
  let first = spawn coro port 2 a
  let second = spawn coro port 3 b
  let x, y = await first, second
  return sent (try x), sent (try y)
}

-- So does a record that a select gives. Each has a channel of its own, since
-- any other path that takes the channel to Bedrock would hide a lost one.
fn selected idle rchan int, out wchan int -> Port = select {
  recv idle _ => Port { 4, clone out }
  default => Port { 5, out }
}
fn chosen out wchan int -> int = {
  let p = try select { default => { let q = Some Port { 6, out }; q } }
  sent p
}
fn hand to wchan Port, out wchan int = { assert send to (Port { 7, out }) }
fn handed out wchan int -> int = {
  let tx, rx = channel Port
  let run = spawn coro hand tx out
  let p = try select { recv rx p => p }
  try await run
  sent p
}
fn offered out wchan int -> bool = {
  let tx, rx = channel Port 1
  let p = select { default => Port { 8, out } }
  let ok = select { send tx p ok => ok; default => false }
  drop rx
  ok
}
