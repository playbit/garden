-- run: kept: true true 42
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
    let running = try spawn prog child Start { 40, clone tx }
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
}
