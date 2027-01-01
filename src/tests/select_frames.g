-- tests.select_frames: the cases of a select lie in the frame that runs it.
-- Park the widest select beside another wait and answer each case in turn. What
-- lies around the cases in the frame must stay, and so must the other wait.
--   ./run.sh _build/tests/select_frames.g.bin
--
-- run: select_frames: every case
-- run: select_frames: nested
-- run: select_frames: canceled
-- run: select_frames: ok

fn main = {
  every ()
  timed ()
  alone ()
  print "select_frames: every case\n"
  nested ()
  print "select_frames: nested\n"
  canceled ()
  print "select_frames: canceled\n"
  print "select_frames: ok\n"
}

const CASES int = 32

-- The arrays lie in the same frame as the cases.
fn wide hand wchan wchan int, seed int -> int = {
  var r = buffer 32 rchan int
  for _ in 0..CASES {
    let tx, rx = channel int
    push r rx
    try send hand tx
  }
  var before = arr 16 int
  var after = arr 16 int
  for i in 0..16 { before[i] = seed + i }
  for i in 0..16 { after[i] = seed - i }
  let got = select {
    recv r[0] v => try v
    recv r[1] v => 100 + try v
    recv r[2] v => 200 + try v
    recv r[3] v => 300 + try v
    recv r[4] v => 400 + try v
    recv r[5] v => 500 + try v
    recv r[6] v => 600 + try v
    recv r[7] v => 700 + try v
    recv r[8] v => 800 + try v
    recv r[9] v => 900 + try v
    recv r[10] v => 1000 + try v
    recv r[11] v => 1100 + try v
    recv r[12] v => 1200 + try v
    recv r[13] v => 1300 + try v
    recv r[14] v => 1400 + try v
    recv r[15] v => 1500 + try v
    recv r[16] v => 1600 + try v
    recv r[17] v => 1700 + try v
    recv r[18] v => 1800 + try v
    recv r[19] v => 1900 + try v
    recv r[20] v => 2000 + try v
    recv r[21] v => 2100 + try v
    recv r[22] v => 2200 + try v
    recv r[23] v => 2300 + try v
    recv r[24] v => 2400 + try v
    recv r[25] v => 2500 + try v
    recv r[26] v => 2600 + try v
    recv r[27] v => 2700 + try v
    recv r[28] v => 2800 + try v
    recv r[29] v => 2900 + try v
    recv r[30] v => 3000 + try v
    recv r[31] v => 3100 + try v
  }
  for i in 0..16 { assert before[i] == seed + i && after[i] == seed - i }
  got
}

-- A send to nobody has no value, so little in the frame lies above the cases but
-- what the function must restore when it returns.
fn last rx rchan int, full wchan int -> bool = {
  select {
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    send full 0 _ => false
    recv rx _ => true
  }
}

fn timed = {
  let tx, rx = channel int
  let full, _ = channel int
  let t = spawn coro last rx full
  yield ()
  try send tx 1
  assert try await t
}

-- A default alone has no case, and this frame has room for nothing else.
fn alone = { select { default => yield () } }

fn sum a rchan int, b rchan int -> int = {
  var total = 0
  for _ in 0..2 {
    total = total + select {
      recv a v => try v
      recv b v => try v
    }
  }
  total
}

-- A narrow select is parked beside the wide one and answered around it.
fn every = {
  for i in 0..CASES {
    let hand, writers = channel wchan int 1
    let one, a = channel int
    let two, b = channel int
    let first = spawn coro wide hand 1000000
    let narrow = spawn coro sum a b
    var tx = buffer 32 wchan int
    for _ in 0..CASES { push tx (try recv writers) }
    yield ()
    try send two 5
    try send tx[i] 1
    try send one 7
    assert try await first == i * 100 + 1
    assert try await narrow == 12
  }
}

fn later tx wchan int, n int = {
  yield ()
  try send tx n
}

-- The operand of a send runs a select of its own, in the same frame, before
-- any case of the outer one is registered.
fn nested = {
  let tx, rx = channel int 1
  let inner, source = channel int
  let _, quiet = channel int
  let helper = spawn coro later inner 9
  select {
    recv quiet _ => panic "no writer was to send"
    send tx (select {
      recv source v => 1 + try v
      recv rx _ => panic "nothing was sent yet"
    }) ok => try ok
  }
  assert try recv rx == 10
  try await helper
}

fn report a rchan int, b rchan int, done wchan int = {
  let got = select {
    recv a v => try v
    recv b v => 100 + try v
  }
  try send done got
}

-- Cancellation leaves a pending choice where it is. Another task then uses
-- as much stack before the choice is answered.
fn canceled = {
  let _, a = channel int
  let tx, b = channel int
  let done, result = channel int 1
  let waiter = spawn coro report a b done
  yield ()
  drop waiter
  let one, c = channel int 1
  let two, d = channel int 1
  let other = spawn coro sum c d
  try send one 1
  try send two 2
  assert try await other == 3
  try send tx 4
  assert try recv result == 104
}
