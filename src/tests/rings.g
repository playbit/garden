-- tests.rings: values across cells through the ring under a channel (lang.md
-- 4, "The ring"), case by case, each checked by the order and sum its
-- receiver reports. Each case sends more values than go through sv before
-- the sender makes the ring. 100 values on a channel of depth 4. 10 values left in
-- the ring by a sender whose cell ended. A sender's end moved to a third
-- cell halfway. A sender's end cloned to another cell, which retires the
-- ring while the first sender's values keep their order. A receiver's end
-- cloned to another cell, the two sharing 100 values. A rendezvous: a send
-- on an unbuffered channel waits until the receiver, busy for 20 ms, takes
-- it. A select that receives from a ring with and without default. A
-- select that sends with default on an unbuffered channel after the ring
-- is made, which hands the channel back to sv. A sender's end with its
-- ring spawned among seven handles, more than a message holds with the
-- ring's two. Exit 0.
-- run: rings: 100 values in order
-- run: rings: 10 values after their sender ended
-- run: rings: a sender moved to a third cell
-- run: rings: a sender's clone retired the ring, order kept
-- run: rings: two receivers shared 100 values
-- run: rings: a rendezvous waited for its receiver
-- run: rings: select took 20 values
-- run: rings: select sent on an unbuffered ring
-- run: rings: a sender moved among seven handles
-- run: rings: ok

fn main = {
  inorder ()
  leftover ()
  moved ()
  retired ()
  shared ()
  rendezvous ()
  selecting ()
  selectsend ()
  crowded ()
  print "rings: ok\n"
}

fn inorder = {
  let tx, rx = channel int 4
  let sumtx, sumrx = channel int
  let _ = try spawn cell ordered rx sumtx 0
  for i in 0..100 { try send tx i }
  drop tx
  assert try recv sumrx == 4950
  print "rings: 100 values in order\n"
}

-- Receives until None, values below 1000 in order from first, and sends
-- the sum of all.
fn ordered rx rchan int, out wchan int, first int = {
  var want = first
  var sum = 0
  for v in rx {
    if v < 1000 then {
      assert v == want
      want = want + 1
    }
    sum = sum + v
  }
  try send out sum
}

fn leftover = {
  let tx, rx = channel int 16
  let donetx, donerx = channel int
  let _ = try spawn cell tenthenend tx donetx
  assert try recv donerx == 10
  var n = 0
  for v in rx {
    assert v == n
    n = n + 1
  }
  assert n == 10
  print "rings: 10 values after their sender ended\n"
}

fn tenthenend tx wchan int, done wchan int = {
  for i in 0..10 { try send tx i }
  try send done 10
}

fn moved = {
  let tx, rx = channel int 8
  let sumtx, sumrx = channel int
  let _ = try spawn cell ordered rx sumtx 0
  for i in 0..30 { try send tx i }
  let _ = try spawn cell sendfrom tx 30
  assert try recv sumrx == 4950
  print "rings: a sender moved to a third cell\n"
}

-- Sends first up to 100 and ends.
fn sendfrom tx wchan int, first int = { for i in first..100 { try send tx i } }

fn retired = {
  let tx, rx = channel int 8
  let sumtx, sumrx = channel int
  let _ = try spawn cell ordered rx sumtx 0
  for i in 0..10 { try send tx i }
  let _ = try spawn cell thousands (clone tx)
  for i in 10..20 { try send tx i }
  drop tx
  assert try recv sumrx == 190 + 10045
  print "rings: a sender's clone retired the ring, order kept\n"
}

fn thousands tx wchan int = { for i in 1000..1010 { try send tx i } }

fn shared = {
  let tx, rx = channel int 4
  let reptx, reprx = channel int
  let _ = try spawn cell splitter rx reptx
  for i in 0..100 { try send tx i }
  drop tx
  assert try recv reprx == 4950
  print "rings: two receivers shared 100 values\n"
}

-- Counts half here and half in a cell of its own, and sends the two sums
-- added. It waits for that cell's sum, since its own end stops that cell.
fn splitter rx rchan int, rep wchan int = {
  let subtx, subrx = channel int
  let _ = try spawn cell counter (clone rx) subtx
  let mytx, myrx = channel int 1
  counter rx mytx
  let a = try recv myrx
  let b = try recv subrx
  let total = a + b
  try send rep total
}

-- Receives until None, each value greater than the last, and sends the sum.
fn counter rx rchan int, rep wchan int = {
  var last = -1
  var sum = 0
  for v in rx {
    assert v > last
    last = v
    sum = sum + v
  }
  try send rep sum
}

fn rendezvous = {
  let tx, rx = channel int
  let _ = try spawn cell late rx
  let freq = cpuHz ()
  for i in 0..6 { try send tx i }
  let t0 = cpuTicks ()
  try send tx 6
  let waited = cpuTicks () - t0
  assert waited * 100 >= freq
  drop tx
  print "rings: a rendezvous waited for its receiver\n"
}

-- Takes 0 to 5, keeps busy for 20 ms, takes 6.
fn late rx rchan int = {
  for i in 0..6 { assert try recv rx == i }
  let freq = cpuHz ()
  let t0 = cpuTicks ()
  var spins = 0
  while cpuTicks () - t0 < freq / 50 { spins = spins + 1 }
  assert try recv rx == 6
}

fn selecting = {
  let tx, rx = channel int 4
  let _ = try spawn cell sendfrom tx 80
  var n = 0
  var polls = 0
  while n < 10 {
    select {
      recv rx v => {
        assert v == 80 + n
        n = n + 1
      }
      default => polls = polls + 1
    }
  }
  while n < 20 {
    select {
      recv rx v => {
        assert v == 80 + n
        n = n + 1
      }
    }
  }
  for _ in rx { panic "rings: a value sendfrom did not send\n" }
  print "rings: select took " n " values\n"
}

fn selectsend = {
  let tx, rx = channel int
  let sumtx, sumrx = channel int
  let _ = try spawn cell ordered rx sumtx 0
  for i in 0..8 { try send tx i }
  var sent = false
  var tries = 0
  while !sent {
    select {
      send tx 8 => sent = true
      default => tries = tries + 1
    }
  }
  for i in 9..20 { try send tx i }
  drop tx
  assert try recv sumrx == 190
  print "rings: select sent on an unbuffered ring\n"
}

fn crowded = {
  let tx, rx = channel int 4
  let sumtx, sumrx = channel int
  let _ = try spawn cell ordered rx sumtx 0
  for i in 0..10 { try send tx i }
  let a, ra = channel int 1
  let b, rb = channel int 1
  let c, rc = channel int 1
  let _ = try spawn cell sendbeside tx (Some a) (Some ra) (Some b) (Some rb) (Some c) (Some rc)
  assert try recv sumrx == 4950
  print "rings: a sender moved among seven handles\n"
}

-- Sends 10 up to 100 on tx; the others, present, only take room.
fn sendbeside tx wchan int, a opt wchan int, ra opt rchan int, b opt wchan int, rb opt rchan int, c opt wchan int, rc opt rchan int = {
  for i in 10..100 { try send tx i }
}
