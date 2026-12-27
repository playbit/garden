-- tests.live_tails: a value on a data stack that held a larger one keeps
-- every byte it wrote.
-- The last value's pages stay on the stack, offered to other cells. A copy
-- that goes past the first of them has to claim its own. Each case writes
-- where a larger value was, 24 MiB in most, then takes nearly the whole
-- memory share, so the offered pages go. An unclaimed one comes back as zeros.
-- run: live_tails: copied
-- run: live_tails: assigned
-- run: live_tails: in a record
-- run: live_tails: in a tuple
-- run: live_tails: in an option
-- run: live_tails: a parameter
-- run: live_tails: a task's argument and result
-- run: live_tails: received
-- run: live_tails: encoded
-- run: live_tails: slices in a place a buffer had
-- run: live_tails: records with slices, one buffer after another
-- run: live_tails: options around the kept pages
-- run: live_tails: ok
const BLOCK int = 2097152

const LARGE int = 3 * 1024 * 1024
const COUNT int = 32768

type Bag = rec mark int, items buffer int
type Note = rec name str, marks slice int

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

fn encoded room int = {
  let made = numbers 100 COUNT
  let xs = copy made[0..COUNT]
  large ()
  let bytes = encode xs
  take room
  let again = encode xs
  assert bytes.len == 8 * COUNT + 8 && again.len == bytes.len
  for i in 0..bytes.len { assert bytes[i] == again[i] }
}

-- A block's value gives its place in the frame to the next block's.
fn sibling room int, xs buffer int = {
  large ()
  if xs.len > 0 then {
    let ys = numbers 100 10
    assert ys.len == 10
  }
  if xs.len > 1 then {
    let note = Note { "a name too long to be kept inline", xs[0..COUNT] }
    take room
    assert note.marks.len == COUNT
    for i in 0..COUNT { assert note.marks[i] == 100 + i }
  }
}

fn notes seed int, n int -> buffer Note = {
  var xs = buffer Note
  for i in 0..n {
    let marks = numbers (seed + i) 20
    push xs Note { "a name too long to be kept inline", marks[0..20] }
  }
  xs
}

fn kept xs view Note, seed int, n int -> bool = {
  if xs.len != n then return false
  for i in 0..n {
    let note = ref xs[i]
    if note.name.len != 33 || note.name[32] != 101 || note.marks.len != 20 then return false
    for j in 0..20 { if note.marks[j] != seed + i + j then return false }
  }
  true
}

-- The records are in one half of the stack and their slices in the other:
-- 235 and 1,465 pages, more than the share has room for. The stack is free
-- when this returns.
fn many -> int = {
  let xs = notes 7 30000
  xs.len
}

-- The next buffer takes the stack with what is left of the old one, or finds
-- that Bedrock has the pages back.
fn again room int, n int = {
  for evict in 0..2 {
    assert many () == 30000
    if evict == 1 then take room
    let xs = notes 100 n
    take room
    assert kept xs 100 n
  }
}

fn numbers seed int, n int -> buffer int = {
  var xs = buffer int
  for i in 0..n { push xs (seed + i) }
  xs
}

fn same xs view int, seed int, n int -> bool = {
  if xs.len != n then return false
  for i in 0..n { if xs[i] != seed + i then return false }
  true
}

fn maybe room int, input rchan buffer int, n int -> int = {
  large ()
  let got = recv input
  take room
  assert same (try got) 5 n
  0
}

fn listed n int -> arr int = {
  let xs = numbers 5 n
  copy xs[0..n]
}

-- An option's tag comes before its value. A value of nearly the 16 pages
-- that a stack keeps then ends just past them.
fn edge room int, n int = {
  let out, input = channel buffer int
  let job = spawn coro maybe room input n
  try send out (numbers 5 n)
  let _ = try await job
  let list = spawn coro listed n
  large ()
  let got = await list
  take room
  assert same (try got) 5 n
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
  encoded room
  print "live_tails: encoded\n"
  sibling room xs
  print "live_tails: slices in a place a buffer had\n"
  again room 0
  again room 1
  again room 200
  again room 4000
  print "live_tails: records with slices, one buffer after another\n"
  for n in 8189..8194 { edge room n }
  print "live_tails: options around the kept pages\n"
  print "live_tails: ok\n"
}
