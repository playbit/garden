-- tests.live_tails: a value on a data stack that held a larger one keeps
-- every byte it wrote.
-- The last value's pages stay on the stack, offered to other cells. A copy
-- that goes past the first of them has to claim its own. Each case writes
-- 256 KiB where 24 MiB were, then takes nearly the whole memory share, so
-- the offered pages go. An unclaimed one comes back as zeros.
-- run: live_tails: copied
-- run: live_tails: assigned
-- run: live_tails: in a record
-- run: live_tails: in a tuple
-- run: live_tails: in an option
-- run: live_tails: a parameter
-- run: live_tails: a task's argument and result
-- run: live_tails: received
-- run: live_tails: ok
const BLOCK int = 2097152

const LARGE int = 3 * 1024 * 1024
const COUNT int = 32768

type Bag = rec mark int, items buffer int

fn make seed int -> buffer int = {
  var xs = buffer int
  for i in 0..COUNT { push xs (seed + i) }
  xs
}

fn whole xs view int, seed int -> bool = {
  if xs.len != COUNT then return false
  for i in 0..COUNT { if xs[i] != seed + i then return false }
  true
}

-- Leave its pages on the lowest free stack, where the next value goes.
fn large = {
  var xs = buffer int
  for i in 0..LARGE { push xs (7 + i) }
  assert xs[LARGE - 1] == LARGE + 6
}

-- The largest Memory that the share has room for, less 40 MiB for the
-- backing of the stacks and the live values.
fn measure -> int = {
  var lo = 0
  var hi = 131073
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if let m = memcreate (mid * BLOCK) then {
      drop m
      lo = mid
    } else hi = mid
  }
  assert lo > 20
  (lo - 20) * BLOCK
}

fn take room int = {
  let m = try memcreate room
  drop m
}

fn copied room int, xs view int = {
  large ()
  let ys = copy xs
  take room
  assert whole ys 100
}

fn assigned room int, xs buffer int = {
  large ()
  var ys = buffer int
  push ys 1
  ys = xs
  take room
  assert whole ys 100
}

fn record room int, xs buffer int = {
  large ()
  let bag = Bag { 5, xs }
  take room
  assert bag.mark == 5 && whole bag.items 100
}

fn tuple room int, xs buffer int = {
  large ()
  let pair = Some ({ xs, 6 })
  take room
  let ys, mark = try pair
  assert mark == 6 && whole ys 100
}

fn option room int, xs buffer int = {
  large ()
  let some = Some xs
  take room
  assert whole (try some) 100
}

fn inner room int, xs buffer int = {
  take room
  assert whole xs 100
}

fn parameter room int, xs buffer int = {
  large ()
  inner room xs
}

fn echo room int, xs arr int -> arr int = {
  take room
  assert whole xs 100
  large ()
  copy xs[0..COUNT]
}

fn task room int, xs buffer int = {
  large ()
  let job = spawn coro echo room (copy xs[0..COUNT])
  let ys = try await job
  take room
  assert whole ys 100
}

fn receive room int, input rchan buffer int -> int = {
  large ()
  let ys = try recv input
  take room
  assert whole ys 100
  ys.len
}

fn received room int, xs buffer int = {
  let out, input = channel buffer int
  let job = spawn coro receive room input
  try send out xs
  assert try await job == COUNT
}

fn main = {
  let room = measure ()
  let xs = make 100
  copied room xs[0..COUNT]
  print "live_tails: copied\n"
  assigned room xs
  print "live_tails: assigned\n"
  record room xs
  print "live_tails: in a record\n"
  tuple room xs
  print "live_tails: in a tuple\n"
  option room xs
  print "live_tails: in an option\n"
  parameter room xs
  print "live_tails: a parameter\n"
  task room xs
  print "live_tails: a task's argument and result\n"
  received room xs
  print "live_tails: received\n"
  print "live_tails: ok\n"
}
