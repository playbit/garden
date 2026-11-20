-- Two sibling cells share a quota. The same request that fails while a
-- coroutine is live must succeed once its owner is waiting with it retired.
const BLOCK int = 2097152

fn fill xs ref buffer int, seed int = { for i in 0..65536 { push xs (seed + i) } }

fn live ready wchan int, resume rchan int -> int = {
  var xs = buffer int
  fill xs 17
  try send ready 1
  assert try recv resume == 1
  for i in 0..xs.len { assert xs[i] == 17 + i }
  xs.len
}

fn owner ready wchan int, resume rchan int, done wchan int = {
  assert try recv resume == 0
  let job = go live (clone ready) (clone resume)
  assert try await job == 65536
  try send ready 2
  assert try recv resume == 2
  let again = go live ready resume
  assert try await again == 65536
  try send done 1
}

-- Find the largest whole-block object that fits before the owner grows.
-- Leave one block free for backing. The live aliases exceed that margin.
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
  assert lo >= 3
  (lo - 1) * BLOCK
}

-- WAIT can race the arrival of the ready message. The owner's only
-- remaining wakeup comes from this cell after the allocation succeeds.
fn borrower ready rchan int, resume wchan int = {
  let n = requestsize ()
  try send resume 0
  assert try recv ready == 1
  if let m = memcreate n then panic "coshare: charged live pages were reclaimed\n"
  try send resume 1
  assert try recv ready == 2
  let deadline = ticks () + hz ()
  var acquired = false
  while !acquired {
    if let m = memcreate n then {
      drop m
      acquired = true
    }
    if !acquired && ticks () > deadline then panic "coshare: idle quota unavailable\n"
  }
  print "coshare: sibling obtained " n " bytes before waking owner\n"
  try send resume 2
  assert try recv ready == 1
  try send resume 1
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
