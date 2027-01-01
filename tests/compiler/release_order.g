-- run: order 3 7 8 4 1 5 6 10 2 9
-- run: canceled 11 12
-- run: grants released
-- run: peer closed true
-- run: release order: ok
-- What a dropped owner holds goes depth first: the newest message of a queue
-- first, a message's fields in order, all that one holds before the next,
-- and the owner's own end last. Coroutines parked on what goes wake in that
-- order, and each writes its number.
type Node = rec before opt wchan int, next opt rchan Node, job opt task rchan Node, after opt wchan int

fn reader rx rchan int, n int, log wchan int = {
  if let _ = recv rx then panic "unexpected value"
  try send log n
}

fn writer tx wchan Node, n int, log wchan int = {
  assert !send tx Node { }
  try send log n
}

-- The sole sender of a channel whose reader waits
fn mark n int, log wchan int -> wchan int = {
  let tx, rx = channel int
  let _ = spawn coro reader rx n log
  tx
}

-- A depth over SYS_CHANNEL_DEPTH keeps a channel in the cell.
fn leaf a int, b int, log wchan int -> rchan Node = {
  let tx, rx = channel Node 17
  try send tx Node { before = Some (mark a (clone log)), after = Some (mark b log) }
  rx
}

fn hold rx rchan Node -> rchan Node = rx

fn later gate rchan int, rx rchan Node -> rchan Node = {
  let _ = recv gate
  rx
}

-- Full, with a sender that waits for room
fn full n int, first Node, second Node, log wchan int -> rchan Node = {
  let tx, rx = channel Node 17
  try send tx first
  try send tx second
  for _ in 2..17 { try send tx Node { } }
  let _ = spawn coro writer tx n log
  rx
}

fn settle = { for _ in 0..8 { yield () } }

fn tree log wchan int = {
  let a = full 10 Node { } Node { before = Some (mark 5 (clone log)), after = Some (mark 6 (clone log)) } (clone log)
  let job = spawn coro hold (leaf 7 8 (clone log))
  let left = Node { before = Some (mark 1 (clone log)), next = Some a, after = Some (mark 2 (clone log)) }
  let right = Node { before = Some (mark 3 (clone log)), job = Some job, after = Some (mark 4 (clone log)) }
  let root = full 9 left right log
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
  let log, seen = channel int 20
  for round in 0..200 {
    tree (clone log)
    let xs = numbers (clone seen)
    if round == 0 then {
      print "order"
      for x in xs { print " " x }
      print "\n"
    }
    var digits = 0
    for x in xs { digits = digits * 16 + x }
    assert digits == 238439197225
  }
}

-- A queued coroutine that has not ended keeps what it holds until it ends.
fn canceled = {
  let log, seen = channel int 20
  let open, gate = channel int
  let tx, rx = channel Node 17
  try send tx Node { job = Some (spawn coro later gate (leaf 11 12 log)) }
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
  let _ = try spawn cell lender out done
  assert try recv report
  let tx, rx = channel Hidden 17
  try send tx Hidden { unread }
  drop rx
  print "peer closed " (try recv report) "\n"
}

fn main = {
  order ()
  canceled ()
  grants ()
  peer ()
  print "release order: ok\n"
}
