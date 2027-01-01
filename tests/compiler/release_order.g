-- run: peer closed true
-- run: order 3 7 8 4 1 5 6 10 2 9
-- run: canceled 11 12
-- run: grants released
-- run: release order: ok
-- What a dropped owner holds goes depth first: the newest message of a queue
-- first, a message's fields in order, all that one holds before the next,
-- and the owner's own end last. Coroutines parked on what goes wake in that
-- order, and each writes its number.
type Node = rec before opt wchan int, next opt rchan Node, job opt task rchan Node, after opt wchan int

-- A dropped task would be canceled, so a witness keeps its own.
type Witness = rec job task int

type Log = rec out wchan int, tasks wchan Witness

fn reader rx rchan int, n int, out wchan int -> int = {
  if let _ = recv rx then panic "unexpected value"
  try send out n
  n
}

fn writer tx wchan Node, n int, out wchan int -> int = {
  assert !send tx Node { }
  try send out n
  n
}

-- The sole sender of a channel whose reader waits. A depth over
-- SYS_CHANNEL_DEPTH keeps a channel in the cell, so it closes at once.
fn mark n int, l ref Log -> wchan int = {
  let tx, rx = channel int 17
  try send l.tasks Witness { job = spawn coro reader rx n (clone l.out) }
  tx
}

fn leaf a int, b int, l ref Log -> rchan Node = {
  let tx, rx = channel Node 17
  try send tx Node { before = Some (mark a l), after = Some (mark b l) }
  rx
}

fn hold rx rchan Node -> rchan Node = rx

fn later gate rchan int, rx rchan Node -> rchan Node = {
  let _ = recv gate
  rx
}

-- Full, with a sender that waits for room
fn full n int, first Node, second Node, l ref Log -> rchan Node = {
  let tx, rx = channel Node 17
  try send tx first
  try send tx second
  for _ in 2..17 { try send tx Node { } }
  try send l.tasks Witness { job = spawn coro writer tx n (clone l.out) }
  rx
}

fn settle = { for _ in 0..8 { yield () } }

fn tree l ref Log = {
  let a = full 10 Node { } Node { before = Some (mark 5 l), after = Some (mark 6 l) } l
  let job = spawn coro hold (leaf 7 8 l)
  let left = Node { before = Some (mark 1 l), next = Some a, after = Some (mark 2 l) }
  let right = Node { before = Some (mark 3 l), job = Some job, after = Some (mark 4 l) }
  let root = full 9 left right l
  settle ()
  drop root
}

fn numbers rx rchan int -> arr 10 int = {
  var xs = arr 10 int
  for i in 0..xs.len { xs[i] = try recv rx }
  xs
}

-- Rounds reuse the records many times. Each must repeat the first.
fn order = {
  let out, seen = channel int 20
  let tasks, kept = channel Witness 20
  var log = Log { out, tasks }
  for round in 0..200 {
    tree (ref log)
    let xs = numbers (clone seen)
    if round == 0 then {
      print "order"
      for x in xs { print " " x }
      print "\n"
    }
    var digits = 0
    for x in xs { digits = digits * 16 + x }
    assert digits == 238439197225
    for _ in 0..xs.len {
      let witness = try recv kept
      let _ = try await witness.job
    }
  }
}

-- A queued coroutine that has not ended keeps what it holds until it ends.
fn canceled = {
  let out, seen = channel int 20
  let tasks, _ = channel Witness 20
  var log = Log { out, tasks }
  let open, gate = channel int
  let tx, rx = channel Node 17
  try send tx Node { job = Some (spawn coro later gate (leaf 11 12 (ref log))) }
  settle ()
  drop rx
  select {
    recv seen _ => panic "released under a live coroutine"
    default => { }
  }
  print "canceled " (try recv seen) " "
  print (try recv seen) "\n"
  assert !send open 1
}

type Grant = rec m cap Memory, next opt rchan Grant

-- More than a cell has handles for
fn grants = {
  let m = try memcreate 4096
  for _ in 0..10000 {
    let tx, rx = channel Grant 17
    let outer, inner = channel Grant 17
    try send outer Grant { m = clone m }
    try send tx Grant { m = clone m, next = Some inner }
    drop rx
  }
  assert memsize m == 4096
  print "grants released\n"
}

fn lender out wchan wchan int, done wchan bool = {
  let tx, rx = channel int
  try send out tx
  try send done true
  let value = recv rx
  try send done (if let _ = value then false else true)
}

type Hidden = rec unread rchan wchan int

-- The reader of an unread message from another cell, itself in a queue
fn peer = {
  let out, unread = channel wchan int 1
  let done, report = channel bool 2
  let lent = try spawn cell lender out done
  assert try recv report
  let tx, rx = channel Hidden 17
  try send tx Hidden { unread }
  drop rx
  let closed = try recv report
  assert (try await lent) == 0
  print "peer closed " closed "\n"
}

fn main = {
  peer ()
  order ()
  canceled ()
  grants ()
  print "release order: ok\n"
}
