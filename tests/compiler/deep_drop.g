-- run: deep drop: 0
-- Dropping a finished task drops what its result owns, and dropping a
-- receiver drops the receivers in its queue, one inside the other. A
-- chain of all the tasks and channels a cell can have is the deepest
-- call into the runtime. The dropping task's own frame is large enough
-- that its stack has little more than the reserved part left for it.
-- The parked task's stack is the one below, and the zeros in its frame
-- must survive.
type Queued = rec next opt rchan Queued

type Held = rec next opt task Held, first opt rchan Queued

-- A queue deeper than Bedrock's stays in the cell.
fn queue chain ref Queued = {
  let next = chain.next
  let tx, rx = channel Queued 17
  try send tx Queued { next }
  chain.next = Some rx
}

fn keep held Held -> Held = held

fn hold chain ref Held = {
  let next = chain.next
  let first = chain.first
  chain.next = Some (spawn coro keep Held { next, first })
  yield ()
}

fn neighbour resume rchan int -> int = {
  var xs = arr 1024 int
  xs[0] = try recv resume
  var changed = 0
  for x in xs[1..1024] { if x != 0 then changed = changed + 1 }
  changed
}

fn deep held Held -> int = {
  var xs = arr 6100 int
  xs[6099] = 1
  drop held
  xs[6099]
}

fn main = {
  var queued = Queued { }
  for _ in 0..94 { queue (ref queued) }
  var held = Held { }
  held.first = queued.next
  for _ in 0..125 { hold (ref held) }
  let out, resume = channel int 1
  let parked = spawn coro neighbour resume
  yield ()
  let dropped = spawn coro deep held
  assert try await dropped == 1
  try send out 0
  print "deep drop: " (try await parked) "\n"
}
