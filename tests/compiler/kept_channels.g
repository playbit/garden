-- run: kept: true true 42
-- run: awaited: 1 2 3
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
