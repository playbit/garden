-- tests.live_tails: a value on a data stack that held a larger one keeps
-- every byte it wrote.
-- The last value's pages stay on the stack, offered to other cells. A copy
-- that goes past the first of them has to claim its own. Each case writes
-- where a larger value was, 24 MiB in most, then takes the whole memory
-- share, so the offered pages go. An unclaimed one comes back as zeros.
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
const MOST int = 1024 * 1024 * 1024

const PIECE int = 65536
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

-- Hold all the memory that the share has room for, to the last piece, for a
-- moment. Bedrock takes offered pages back before it refuses one that they
-- would make room for.
fn take = {
  var held = buffer cap Memory
  var piece = MOST
  while piece >= PIECE { if let m = memcreate piece then push held m else piece = piece / 2 }
}

fn copied xs view int = {
  large ()
  let ys = copy xs
  take ()
  assert whole ys 100
}

fn assigned xs buffer int = {
  large ()
  var ys = buffer int
  push ys 1
  ys = xs
  take ()
  assert whole ys 100
}

fn record xs buffer int = {
  large ()
  let bag = Bag { 5, xs }
  take ()
  assert bag.mark == 5 && whole bag.items 100
}

fn tuple xs buffer int = {
  large ()
  let pair = Some ({ xs, 6 })
  take ()
  let ys, mark = try pair
  assert mark == 6 && whole ys 100
}

fn option xs buffer int = {
  large ()
  let some = Some xs
  take ()
  assert whole (try some) 100
}

fn inner xs buffer int = {
  take ()
  assert whole xs 100
}

fn parameter xs buffer int = {
  large ()
  inner xs
}

fn echo xs arr int -> arr int = {
  take ()
  assert whole xs 100
  large ()
  copy xs[0..COUNT]
}

fn task xs buffer int = {
  large ()
  let job = spawn coro echo (copy xs[0..COUNT])
  let ys = try await job
  take ()
  assert whole ys 100
}

fn receive input rchan buffer int -> int = {
  large ()
  let ys = try recv input
  take ()
  assert whole ys 100
  ys.len
}

fn received xs buffer int = {
  let out, input = channel buffer int
  let job = spawn coro receive input
  try send out xs
  assert try await job == COUNT
}

fn encoded = {
  let made = numbers 100 COUNT
  let xs = copy made[0..COUNT]
  large ()
  let bytes = encode xs
  take ()
  let again = encode xs
  assert bytes.len == 8 * COUNT + 8 && again.len == bytes.len
  for i in 0..bytes.len { assert bytes[i] == again[i] }
}

-- A block's value gives its place in the frame to the next block's.
fn sibling xs buffer int = {
  large ()
  if xs.len > 0 then {
    let ys = numbers 100 10
    assert ys.len == 10
  }
  if xs.len > 1 then {
    let note = Note { "a name too long to be kept inline", xs[0..COUNT] }
    take ()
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
-- 235 and 1,465 pages. The stack is free
-- when this returns.
fn many -> int = {
  let xs = notes 7 30000
  xs.len
}

-- The next buffer takes the stack with what is left of the old one, or finds
-- that Bedrock has the pages back.
fn again n int = {
  for evict in 0..2 {
    assert many () == 30000
    if evict == 1 then take ()
    let xs = notes 100 n
    take ()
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

fn maybe input rchan buffer int, n int -> int = {
  large ()
  let got = recv input
  take ()
  assert same (try got) 5 n
  0
}

fn listed n int -> arr int = {
  let xs = numbers 5 n
  copy xs[0..n]
}

-- An option's tag comes before its value. A value of nearly the 16 pages
-- that a stack keeps then ends just past them.
fn edge n int = {
  let out, input = channel buffer int
  let job = spawn coro maybe input n
  try send out (numbers 5 n)
  let _ = try await job
  let list = spawn coro listed n
  large ()
  let got = await list
  take ()
  assert same (try got) 5 n
}

fn main = {
  let xs = make 100
  copied xs[0..COUNT]
  print "live_tails: copied\n"
  assigned xs
  print "live_tails: assigned\n"
  record xs
  print "live_tails: in a record\n"
  tuple xs
  print "live_tails: in a tuple\n"
  option xs
  print "live_tails: in an option\n"
  parameter xs
  print "live_tails: a parameter\n"
  task xs
  print "live_tails: a task's argument and result\n"
  received xs
  print "live_tails: received\n"
  encoded ()
  print "live_tails: encoded\n"
  sibling xs
  print "live_tails: slices in a place a buffer had\n"
  again 0
  again 1
  again 200
  again 4000
  print "live_tails: records with slices, one buffer after another\n"
  for n in 8189..8194 { edge n }
  print "live_tails: options around the kept pages\n"
  print "live_tails: ok\n"
}
