-- One sibling borrows quota from the unused tail of a live coroutine stack.
-- The same request cannot take its live prefix. Scope exit and retirement
-- each offer the whole stack.
const BLOCK int = 2097152

const LARGE int = 12 * 1024 * 1024
const SMALL int = 2048
const STORED int = LARGE / 4 * 3

-- The borrower still holds its Memory while we read the live prefix.
fn live n int, seed int, ready wchan int, resume rchan int, park bool -> int = {
  var xs = buffer int
  for i in 0..n { push xs (seed + i) }
  if park then {
    try send ready n
    assert try recv resume == 1
  }
  assert xs.len == n
  for i in 0..n { assert xs[i] == seed + i }
  if n == SMALL then {
    try send ready SMALL
    assert try recv resume == 1
    for i in n..LARGE { push xs (seed + i) }
    for i in 0..LARGE { assert xs[i] == seed + i }
  }
  xs.len
}

fn waitborrow ready wchan int, resume rchan int -> int = {
  try send ready LARGE
  try recv resume
}

fn checkborrow xs view int, reply int -> int = {
  assert reply == 1
  for i in 0..xs.len { assert xs[i] == i }
  xs.len
}

-- The inner binding is gone, but its view is the first argument and
-- must remain live while evaluation of the second argument parks.
fn borrowed n int, ready wchan int, resume rchan int -> int = {
  checkborrow (if n > 0 then {
    var xs = buffer int
    for i in 0..n { push xs i }
    xs[0..xs.len]
  } else panic "co_share: expected a nonempty buffer") (waitborrow ready resume)
}

-- Only scalar messages follow the scope. No new value takes the buffer's
-- stack, and the borrower holds its allocation until this worker replies.
-- A stored tuple keeps its buffer contents after the inner scope ends.
fn scoped ready wchan int, resume rchan int, seed int -> int = {
  var keep = arr 32 int
  for i in 0..32 { keep[i] = seed + i }
  {
    var xs = buffer int
    for i in 0..LARGE { push xs (seed + i) }
    for i in 0..LARGE { assert xs[i] == seed + i }
  }
  try send ready LARGE
  assert try recv resume == 1
  for i in 0..32 { assert keep[i] == seed + i }
  try send ready 32
  assert try recv resume == 0
  let held = Some ({
    var tag = buffer int
    push tag seed
    var values = buffer int
    for i in 0..STORED { push values (seed + i) }
    { values, tag[0] }, 19
  })
  try send ready STORED
  assert try recv resume == 1
  let pair, count = try held
  assert count == 19
  let values, start = pair
  assert values.len == STORED
  for i in 0..values.len { assert values[i] == start + i }
  keep[31]
}

fn owner ready wchan int, resume rchan int, done wchan int = {
  assert try recv resume == 0
  let warm = spawn coro live LARGE 11 (clone ready) (clone resume) false
  assert try await warm == LARGE
  let job = spawn coro borrowed LARGE (clone ready) (clone resume)
  assert try await job == LARGE
  let small = spawn coro live SMALL 29 (clone ready) (clone resume) true
  assert try await small == LARGE
  try send ready 0
  assert try recv resume == 0
  let again = spawn coro scoped ready resume 43
  assert try await again == 74
  try send done 1
}

-- Leave 104 MiB of the measured share for private backing and stack aliases.
-- Enough for the 96 MiB backing and a 16 KiB live prefix, too little for
-- both that backing and the charge for 72 MiB of aliases, over 9 MiB.
fn requestsize -> int = {
  var lo = 0
  var hi = 131073
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if let m = memcreate (mid * BLOCK) then {
      drop m
      lo = mid
    } else hi = mid
  }
  assert lo > 52
  (lo - 52) * BLOCK
}

-- WAIT can race the arrival of the ready message. Only the borrower
-- wakes the owner after the allocation has succeeded.
fn acquire n int -> cap Memory = {
  let deadline = cpuTicks () + cpuHz ()
  while cpuTicks () < deadline { if let m = memcreate n then return m }
  try memcreate n
}

fn borrower ready rchan int, resume wchan int = {
  let n = requestsize ()
  try send resume 0
  assert try recv ready == LARGE
  for _ in 0..32 {
    if let _ = memcreate n then panic "co_share: charged live pages were reclaimed\n"
  }
  try send resume 1
  assert try recv ready == SMALL
  let m = acquire n
  if let bytes = map m then {
    bytes[0] = 85
    bytes[n - 1] = 170
    try send resume 1
    assert try recv ready == SMALL
    assert bytes[0] == 85 && bytes[n - 1] == 170
  } else panic "co_share: could not map borrowed Memory\n"
  drop m
  print "co_share: sibling obtained " n " bytes with a live prefix\n"
  try send resume 1
  assert try recv ready == 0
  let idle = acquire n
  drop idle
  print "co_share: sibling obtained " n " bytes before waking owner\n"
  try send resume 0
  assert try recv ready == LARGE
  let scoped = acquire n
  try send resume 1
  assert try recv ready == 32
  drop scoped
  print "co_share: sibling obtained " n " bytes after scope exit\n"
  try send resume 0
  assert try recv ready == STORED
  for _ in 0..32 { if let _ = memcreate n then panic "co_share: stored tuple lost its buffer\n" }
  try send resume 1
}

fn main = {
  let ready, recvready = channel int
  let resume, recvresume = channel int
  let done, result = channel int
  let _ = try spawn cell owner ready recvresume done
  let _ = try spawn cell borrower recvready resume
  assert try recv result == 1
  print "co_share: ok\n"
}
