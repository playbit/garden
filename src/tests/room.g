-- tests.room: more senders than a queue between cells has slots, and none
-- is refused (docs/mailbox.md 3, SYS_MSG_ROOM; lang.md 4, "Limits"). One
-- unbuffered channel into a cell that takes nothing until told: 20
-- coroutines park on it while it is this cell's own, and its crossing
-- sends for them; 20 more send once it has crossed; and another cell's 20
-- send beside one coroutine's 100 values in a row. The queue has 16 slots,
-- so the rest wait for room, here and in the other cell at once. Every
-- send is a try, which ends its cell on false. A sender canceled while it
-- waits for room has sent nothing. Then the taker takes: it counts and
-- sums what arrives, checks the 100 came in the order they were sent, and
-- answers when the last sender is gone. Then a sender is canceled after
-- the queue it waits at made room and before this cell read the word of
-- it: the cell that takes is told to, this one spins without a turn of
-- the runtime's while the event comes, cancels the sender and yields. The
-- sender has yet to leave the record when the event is read, and is
-- passed over. Where the event takes longer than the spin, as on a host
-- with one CPU, the sender leaves first and the case passes without
-- reaching that order. Last, a buffered channel into a cell that takes
-- nothing: 16 sends fill it, two more wait for room, and the cell's end
-- closes the direction, which is their false. Exit 0.
--
--   tools/build-app.sh tests.room.main
--   ./run.sh _build/tests/room.g.bin
--
-- run: room: 40 senders on a queue of 16 slots in this cell, 21 more in another
-- run: room: 160 values taken, 100 of one sender in order
-- run: room: a sender canceled before the word of room was read sent nothing
-- run: room: 2 senders that waited for room read false at the close
-- run: room: ok

const N int = 20
const STREAM int = 100
const FIRST int = 10000
const GHOST int = 999999

fn main = {
  let jobs, work = channel int
  let fin, fins = channel int 64
  let total, totals = channel int 1
  let open, gate = channel int 1
  let ready, readies = channel int 1
  var tasks = buffer task int
  for i in 0..N {
    let t = spawn coro one (clone jobs) (clone fin) (1000 + i)
    push tasks t
  }
  yield ()
  let _ = try spawn cell taker work gate total
  for i in 0..N {
    let t = spawn coro one (clone jobs) (clone fin) (2000 + i)
    push tasks t
  }
  let ghost = spawn coro quiet (clone jobs)
  yield ()
  drop ghost
  let _ = try spawn cell crowd (clone jobs) ready
  let _ = try recv readies
  print "room: " (2 * N) " senders on a queue of 16 slots in this cell, " (N + 1) " more in another\n"
  try send open 1
  var sum = 0
  for _ in 0..2 * N { sum = sum + try recv fins }
  assert sum == series 1000 N + series 2000 N
  drop jobs
  let n = try recv totals
  print "room: " n " values taken, " STREAM " of one sender in order\n"
  assert n == 3 * N + STREAM
  let slow, slows = channel int 16
  let sip, sips = channel int 1
  let left, lefts = channel int 1
  let _ = try spawn cell sipper slows sips left
  for i in 0..16 { try send slow i }
  let waiter = spawn coro quiet (clone slow)
  yield ()
  try send sip 1
  let event = monotime () + 50ms
  while monotime () < event { }
  drop waiter
  yield ()
  drop slow
  assert try recv lefts == 16
  print "room: a sender canceled before the word of room was read sent nothing\n"
  let late, lates = channel int 16
  let stop, stops = channel int 1
  let _ = try spawn cell deaf lates stops
  for i in 0..16 { try send late i }
  let a = spawn coro shut (clone late)
  let b = spawn coro shut late
  yield ()
  try send stop 1
  let closed = try await a + try await b
  print "room: " closed " senders that waited for room read false at the close\n"
  assert closed == 2
  print "room: ok\n"
  exit 0
}

fn series base int, n int -> int = n * base + n * (n - 1) / 2

fn one tx wchan int, fin wchan int, v int -> int = {
  try send tx v
  try send fin v
  v
}

fn quiet tx wchan int -> int = {
  if send tx GHOST then panic "room: a sender canceled while it waited for room sent its value\n"
  0
}

fn shut tx wchan int -> int = {
  if send tx 1 then panic "room: a send into a closed direction completed\n"
  1
}

fn deaf late rchan int, stop rchan int = { let _ = try recv stop }

fn sipper slow rchan int, sip rchan int, left wchan int = {
  let _ = try recv sip
  var n = 0
  for v in slow {
    assert v != GHOST
    n = n + 1
  }
  try send left n
}

fn stream tx wchan int, fin wchan int -> int = {
  for k in 0..STREAM { try send tx (FIRST + k) }
  try send fin 0
  0
}

fn crowd tx wchan int, ready wchan int = {
  let fin, fins = channel int 64
  var tasks = buffer task int
  for i in 0..N {
    let t = spawn coro one (clone tx) (clone fin) (3000 + i)
    push tasks t
  }
  let s = spawn coro stream tx fin
  yield ()
  try send ready 1
  var sum = 0
  for _ in 0..N + 1 { sum = sum + try recv fins }
  assert sum == series 3000 N
  let _ = try await s
}

fn taker work rchan int, gate rchan int, total wchan int = {
  let _ = try recv gate
  var n = 0
  var sum = 0
  var next = FIRST
  for v in work {
    assert v != GHOST
    if v >= FIRST then {
      assert v == next
      next = next + 1
    }
    sum = sum + v
    n = n + 1
  }
  assert next == FIRST + STREAM
  assert sum == series 1000 N + series 2000 N + series 3000 N + series FIRST STREAM
  try send total n
}
