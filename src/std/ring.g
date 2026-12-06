-- A queue of fixed-size values from one cell to another through shared
-- Memory. While both cells run, a value crosses with no trip through the
-- supervisor, where one through a channel takes two.
--
--     let tx, rx = std.ring.make ()          two parts, each to its cell
--     let _ = try spawn cell worker rx       in a spawn's arguments or a message
--     var jobs = try std.ring.sender tx      opened in the cell that uses it
--     std.ring.put jobs job -> bool          waits while the ring is full
--
--     var jobs = try std.ring.receiver rx    in the worker
--     std.ring.take jobs j -> bool           waits while the ring is empty
--
-- One cell puts and one takes, in order, from one coroutine each. A value
-- is flat, holds no handles and is SLOT bytes at most, and both cells name
-- the same type: a ring carries bytes and does not know the type. A part
-- is four handles, two pages and two channel ends, so a message holds two
-- parts at most. `false` from `put` or `take` says the other side is gone,
-- as a closed channel does. Values put and not yet taken are lost when the
-- receiver goes.
--
-- Each side owns one page and reads the other's through a clone, since a
-- clone's mapping is read-only. A page holds its owner's count, of values
-- put or taken, and a nap word that is odd while its owner sleeps. The
-- sender's page also holds the slots. A side with nothing to do looks SPIN
-- times, then makes its nap word odd, looks once more and receives on its
-- wake channel, which is its one trip through the supervisor. Whoever
-- stores a count then reads the other's nap word and sends one wake for
-- each nap it finds. The atomics are sequentially consistent, so of a
-- sleeper's store and look and the other's store and look at least one
-- sees the other's store. A wake channel holds one wake and a wake that
-- finds it full is dropped: the one it holds wakes the sleeper. A wake
-- left over from a nap that ended early ends a later nap early, and the
-- sleeper looks again.
--
-- The other cell is not trusted with more than the values. A count that
-- is not one the other side can have made reads as a closed ring, and a
-- taken value is checked as `decode` checks one. The cell that calls
-- `make` gives the other its page: a cell that opens a part from a cell it
-- does not trust is ended by its first `put` or `take` when that page
-- cannot be written.

-- Values a ring holds at most, and the bytes of the largest.
const SLOTS int = 16

const SLOT int = 248

-- Where a page holds its owner's count and nap word, and the sender's its
-- first slot.
const COUNT int = 0

const NAP int = 8
const DATA int = 64
const PAGE int = 4096

-- Looks at the other side's count before a sleep.
const SPIN int = 2000

-- The sending part of a ring as it crosses to its cell.
type Tx = rec
  own opt cap Memory,
  peer opt cap Memory,
  towake opt wchan int,
  wake opt rchan int

-- The receiving part of a ring as it crosses to its cell.
type Rx = rec
  own opt cap Memory,
  peer opt cap Memory,
  towake opt wchan int,
  wake opt rchan int

-- A side opened in the cell that uses it: its own page and the other's,
-- mapped, the channel it wakes the other on and the one it sleeps on, its
-- count, and the nap it last woke the other from.
type End = rec
  own cap Memory,
  mine view byte in own,
  peer cap Memory,
  theirs view byte in peer,
  towake wchan int,
  wake rchan int,
  count int,
  woke int

type Sender = rec end End
type Receiver = rec end End

-- A new ring. Ends the cell when the supervisor has no room for its two
-- pages.
fn make -> Tx, Rx = {
  let w = try memcreate PAGE
  let r = try memcreate PAGE
  let wseen = clone w
  let rseen = clone r
  let wakerx, rxwake = channel int 1
  let waketx, txwake = channel int 1
  Tx { own = w, peer = rseen, towake = wakerx, wake = txwake }, Rx { own = r, peer = wseen, towake = waketx, wake = rxwake }
}

-- Opens the sending part in this cell. `None` when the supervisor will not
-- map its pages or a page is not one of a ring.
fn sender t Tx -> opt Sender = {
  var p = t
  Some Sender { end = try open p.own p.peer p.towake p.wake }
}

-- Opens the receiving part in this cell.
fn receiver r Rx -> opt Receiver = {
  var p = r
  Some Receiver { end = try open p.own p.peer p.towake p.wake }
}

fn open o opt cap Memory, p opt cap Memory, towake opt wchan int, wake opt rchan int -> opt End = {
  let own = try o
  let peer = try p
  let mine = try map own
  let theirs = try map peer
  if mine.len != PAGE || theirs.len != PAGE then return None
  Some End { own = own, mine = mine, peer = peer, theirs = theirs, towake = try towake, wake = try wake }
}

-- Puts v, waiting while the ring is full. `false` when the receiver is
-- gone and the ring is full.
fn put s ref Sender, v T -> bool = {
  assert (encode v).len <= SLOT
  loop {
    let used = s.end.count - atomic.load int s.end.theirs COUNT
    if used < 0 || used > SLOTS then return false
    if used < SLOTS then break
    if !more s.end (s.end.count - SLOTS) then return false
  }
  store s.end.mine (DATA + s.end.count % SLOTS * SLOT) v
  advance s.end
  true
}

-- Takes the next value into v, waiting while the ring is empty. `false`
-- when the sender is gone and the ring holds no more, or when what it
-- holds is no value of the type.
fn take r ref Receiver, v ref T -> bool = {
  var there = true
  loop {
    let held = atomic.load int r.end.theirs COUNT - r.end.count
    if held < 0 || held > SLOTS then return false
    if held > 0 then break
    if !there then return false
    there = more r.end r.end.count
  }
  let off = DATA + r.end.count % SLOTS * SLOT
  let got = decode T r.end.theirs[off..off + (encode (copy v)).len]
  advance r.end
  if let x = got then {
    v = x
    return true
  }
  false
}

-- Waits until the other side's count is no longer `seen`, or a wake left
-- over ends the wait early. `false` when the other side is gone, which a
-- closed wake channel says.
fn more e ref End, seen int -> bool = {
  var looks = 0
  while atomic.load int e.theirs COUNT == seen && looks < SPIN { looks = looks + 1 }
  if looks < SPIN then return true
  let nap = load int e.mine NAP
  atomic.store e.mine NAP (nap + 1)
  var there = true
  if atomic.load int e.theirs COUNT == seen then {
    if let _ = recv e.wake then { } else { there = false }
  }
  atomic.store e.mine NAP (nap + 2)
  there
}

-- Counts one more value put or taken, and wakes the other side if it naps
-- and this side has not yet woken it from that nap.
fn advance e ref End = {
  e.count = e.count + 1
  atomic.store e.mine COUNT e.count
  let nap = atomic.load int e.theirs NAP
  if nap % 2 == 0 || nap == e.woke then return
  e.woke = nap
  select {
    send e.towake 0 => { }
    default => { }
  }
}
