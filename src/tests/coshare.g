-- One sibling borrows quota from the unused tail of a live coroutine stack.
-- The same request cannot take its live prefix. Retirement offers the whole stack.
const BLOCK int = 2097152

const LARGE int = 3 * 1024 * 1024
const SMALL int = 2048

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

fn owner ready wchan int, resume rchan int, done wchan int = {
  assert try recv resume == 0
  let warm = go live LARGE 11 (clone ready) (clone resume) false
  assert try await warm == LARGE
  let job = go live LARGE 17 (clone ready) (clone resume) true
  assert try await job == LARGE
  let small = go live SMALL 29 (clone ready) (clone resume) true
  assert try await small == LARGE
  try send ready 0
  assert try recv resume == 0
  let again = go live LARGE 43 ready resume false
  assert try await again == LARGE
  try send done 1
}

-- Leave 32 MiB of the measured share for private backing and stack aliases.
-- Enough for the 24 MiB backing and a 16 KiB live prefix, too little for
-- both that backing and 24 MiB of charged aliases.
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
  assert lo > 16
  (lo - 16) * BLOCK
}

-- WAIT can race the arrival of the ready message. Only the borrower
-- wakes the owner after the allocation has succeeded.
fn acquire n int -> cap Memory = {
  let deadline = ticks () + hz ()
  while ticks () < deadline { if let m = memcreate n then return m }
  try memcreate n
}

fn borrower ready rchan int, resume wchan int = {
  let n = requestsize ()
  try send resume 0
  assert try recv ready == LARGE
  for i in 0..32 {
    if let m = memcreate n then panic "coshare: charged live pages were reclaimed\n"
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
  } else panic "coshare: could not map borrowed Memory\n"
  drop m
  print "coshare: sibling obtained " n " bytes with a live prefix\n"
  try send resume 1
  assert try recv ready == 0
  let idle = acquire n
  drop idle
  print "coshare: sibling obtained " n " bytes before waking owner\n"
  try send resume 0
}

fn main = {
  let ready, recvready = channel int
  let resume, recvresume = channel int
  let done, result = channel int
  let a = try spawn owner ready recvresume done
  let b = try spawn borrower recvready resume
  assert try recv result == 1
  print "coshare: ok\n"
}
