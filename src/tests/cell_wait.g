-- run: cell_wait: ok
-- Seven nonzero exits and one deliberate fault. Only one watcher takes 23.

fn delayed gate rchan int = exit (try recv gate)
fn finish held wchan int = exit 37
fn fail = { panic "cell_wait: deliberate child fault" }

fn observe child cell, expected int = {
  assert try await child == expected
  if let _ = await child then panic "second completion"
}

fn canceled child cell, back wchan cell = {
  if let _ = await child then panic "canceled wait took the end"
  try send back child
}

fn choose child cell, gate rchan int -> cell = {
  select {
    await child _ => panic "child ran early"
    recv gate v => assert try v == 1
  }
  child
}

-- EOF tells us the child released its writer. Move the Cell before
-- taking its result, even if the notice has reached this queue.
fn moved = {
  let held, closed = channel int
  let early = try spawn cell finish held
  if let _ = recv closed then panic "unexpected data"
  let observer = try spawn cell observe early 37
  assert try await observer == 0
  let out, input = channel cell
  let receiver = try spawn cell receive input
  let release, gate = channel int
  let live = try spawn cell delayed gate
  try send out live
  try send release 255
  assert try await receiver == 0
}

fn receive input rchan cell = observe (try recv input) 255

type Holder = rec worker opt cell

global shared Holder

fn watching -> int = select { await shared.worker code => if let n = code then n else 0 }

fn transfer h ref Holder -> cell = {
  let child = h.worker
  try spawn cell observe (try child) 71
}

-- A reference can take the field while a borrower is asleep. The
-- old borrower must wake even if the new holder keeps the child live.
fn borrowers = {
  let open, gate = channel int
  shared.worker = spawn cell delayed gate
  let a = spawn coro watching
  let b = spawn coro watching
  yield ()
  try send open 23
  let x, y = await a, b
  let first = try x
  let second = try y
  assert first == 23 && second == 0 || first == 0 && second == 23
  let _, held = channel int
  shared.worker = spawn cell delayed held
  let c = spawn coro watching
  yield ()
  shared.worker = None
  assert try await c == 0
  let release, input = channel int
  shared.worker = spawn cell delayed input
  let d = spawn coro watching
  yield ()
  let owner = transfer shared
  assert try await d == 0
  try send release 71
  assert try await owner == 0
  select {
    await shared.worker _ => panic "disabled case"
    default => { }
  }
}

fn buffer h ref Holder -> rchan cell = {
  let out, input = channel cell 1
  let child = h.worker
  try send out (try child)
  input
}

fn stall input rchan rchan cell = std.time.sleep 10sec

-- The later offer moves the buffered Cell to Bedrock while its await
-- is still being registered. The outer send cannot win.
fn registering = {
  let _, gate = channel int
  shared.worker = spawn cell delayed gate
  let out, input = channel rchan cell
  let _ = try spawn cell stall input
  select {
    await shared.worker code => if let _ = code then panic "child still live"
    send out (buffer shared) _ => panic "nobody listening"
    until (monotime () + 1sec) => panic "stranded borrower"
  }
}

-- A private wait cannot be satisfied from outside, even if this pair
-- needs Bedrock to carry Memory. Only the child should exit.
fn stranded = {
  let tx, rx = channel cap Memory
  let _ = recv rx
  drop tx
}

fn main = {
  let stuck = try spawn cell stranded
  observe stuck 2
  registering ()
  borrowers ()
  moved ()
  let release, gate = channel int
  let slow = try spawn cell delayed gate
  let other, input = channel int 1
  let fast = try spawn cell delayed input
  select {
    await slow _ => panic "blocked child ready"
    default => { }
  }
  try send other 41
  select {
    await slow _ => panic "wrong child"
    await fast status => assert try status == 41
    until (monotime () + 2sec) => panic "missed end"
  }
  let next, ready = channel int
  let choice = spawn coro choose slow ready
  yield ()
  try send next 1
  let returned = try await choice
  let back, inbox = channel cell 1
  let waiting = spawn coro canceled returned back
  yield ()
  drop waiting
  let child = try recv inbox
  try send release 17
  observe child 17
  let fault = try spawn cell fail
  let a, b = await fault, fast
  assert try a == std.cell.FAULTED
  if let _ = b then panic "selected twice"
  print "cell_wait: ok\n"
}
