-- A ring each way between two cells through shared Memory: queues of
-- fixed-size values. While both cells run, a value crosses with no trip
-- through the supervisor, where one through a channel takes two.
--
--     let mine, theirs = std.ring.make ()    two parts, one for each cell
--     let _ = try spawn cell worker theirs   in a spawn's arguments or a message
--     var link = try std.ring.open mine      in the cell that uses the part
--     std.ring.put link job -> bool          waits while the other has 16 to take
--     std.ring.take link result -> bool      waits while there is nothing to take
--
-- The worker opens its part the same way, and takes what the other end
-- puts. Values arrive in order. `false` from `put` or `take` says the
-- other cell is gone, as a closed channel does, or wrote what no end
-- writes, or that the coroutine was canceled while it waited. Values put
-- and not taken when a cell goes are lost. A value is flat, holds no
-- handles and is SLOT bytes at most. Both cells name the same type for a
-- direction: a ring carries bytes and does not know the type. One
-- coroutine at a time waits on an end, and a second ends the cell.
--
-- What it costs: a part is four handles, two pages and two channel ends,
-- of the eight a message holds. The two parts together are six of the 128
-- supervisor objects of a program, two pages and, once a part has crossed,
-- two channels of two, and each page is charged as 64 KiB of the
-- program's memory, the least a Memory object takes.
--
-- Each cell owns one page and reads the other's through a clone, since a
-- clone's mapping is read-only. A page holds its owner's counts, of values
-- sent and taken, its nap word, and the slots of what its owner sent. The
-- nap word says whether its owner sleeps and which of the other's counts
-- it waits for. An end with nothing to do looks SPIN times, then writes
-- its nap word, looks once more and receives on its wake channel, which is
-- its one trip through the supervisor. Whoever stores a count then reads
-- the other's nap word and sends one wake for a nap that waits for that
-- count. The atomics are sequentially consistent, so of a sleeper's store
-- and look and the other's store and look at least one sees the other's
-- store. A wake channel holds one wake and a wake that finds it full is
-- dropped: the one it holds wakes the sleeper. A wake left over from a
-- nap that ended early ends a later nap early, and the sleeper looks
-- again.
--
-- The cell that calls `make` need not trust the other. A count that is
-- not one the other end can have made reads as a closed ring, and a taken
-- value is copied and checked as `decode` checks one. The other way round
-- there is no such promise: a cell that opens a part from a cell it does
-- not trust is ended by its first `put` or `take` when the page it was
-- given cannot be written.

-- Values a ring holds at most, and the bytes of the largest.
const SLOTS int = 16

const SLOT int = 248

-- Where a page holds its owner's counts and nap word, and its first slot.
const SENT int = 0

const TAKEN int = 8
const NAP int = 16
const DATA int = 64
const PAGE int = 4096

-- A nap word counts its owner's naps in steps of NAPS. During a nap it is
-- one more, plus the place of the count the nap waits for.
const NAPS int = 16

-- Looks at the other end's count before a sleep: under half the time a
-- sleep and its wake take (docs/measurements/ring-library.md).
const SPIN int = 20000

-- One cell's part of a pair of rings as it crosses to that cell.
type Part = rec
  own opt cap Memory,
  peer opt cap Memory,
  towake opt wchan int,
  wake opt rchan int

-- A part opened in the cell that uses it: its own page and the other's,
-- mapped, the channel it wakes the other on and the one it sleeps on, its
-- counts, and the nap it last woke the other from.
type End = rec
  own cap Memory,
  mine view byte in own,
  peer cap Memory,
  theirs view byte in peer,
  towake wchan int,
  wake rchan int,
  sent int,
  taken int,
  woke int

-- A new pair of rings. Ends the cell when the supervisor refuses a page
-- or its clone, or the cell has no channel left.
fn make -> Part, Part = {
  let a = try memcreate PAGE
  let b = try memcreate PAGE
  let aseen = clone a
  let bseen = clone b
  let wakea, anap = channel int 1
  let wakeb, bnap = channel int 1
  Part { own = a, peer = bseen, towake = wakeb, wake = anap }, Part { own = b, peer = aseen, towake = wakea, wake = bnap }
}

-- Opens a part in this cell. `None` when the part is not whole, a page is
-- not one of a ring, or the supervisor will not map it.
fn open part Part -> opt End = {
  var p = part
  if let own = p.own then if let peer = p.peer then if let towake = p.towake then if let wake = p.wake then {
    if let mine = map own then if let theirs = map peer then {
      if mine.len == PAGE && theirs.len == PAGE then {
        return Some End { own = own, mine = mine, peer = peer, theirs = theirs, towake = towake, wake = wake }
      }
    }
  }
  None
}

-- Puts v, waiting while the other end has SLOTS values to take. `false`
-- when the other end is gone and has that many.
fn put e ref End, v T -> bool = {
  assert (encode v).len <= SLOT
  loop {
    let taken = atomic.load int e.theirs TAKEN
    if taken > e.sent || taken < e.sent - SLOTS then return false
    if taken > e.sent - SLOTS then break
    if !more e TAKEN taken then return false
  }
  store e.mine (DATA + e.sent % SLOTS * SLOT) v
  e.sent = e.sent + 1
  atomic.store e.mine SENT e.sent
  nudge e SENT
  true
}

-- Takes the next value into v, waiting while there is none. `false` when
-- the other end is gone and nothing is left to take, or when what is
-- there is no value of the type.
fn take e ref End, v ref T -> bool = {
  let size = (encode (copy v)).len
  assert size <= SLOT
  var there = true
  loop {
    let sent = atomic.load int e.theirs SENT
    if sent < e.taken || sent > e.taken + SLOTS then return false
    if sent > e.taken then break
    if !there then return false
    there = more e SENT sent
  }
  let off = DATA + e.taken % SLOTS * SLOT
  let got = decode T e.theirs[off..off + size]
  e.taken = e.taken + 1
  atomic.store e.mine TAKEN e.taken
  nudge e TAKEN
  if let x = got then {
    v = x
    return true
  }
  false
}

-- Waits until the other end's count at `word` is no longer `seen`, or a
-- wake left over ends the wait early. `false` when the other end is gone,
-- which a closed wake channel says.
fn more e ref End, word int, seen int -> bool = {
  var looks = 0
  while atomic.load int e.theirs word == seen && looks < SPIN { looks = looks + 1 }
  if looks < SPIN then return true
  let nap = load int e.mine NAP
  assert nap % NAPS == 0
  atomic.store e.mine NAP (nap + 1 + word)
  var there = true
  if atomic.load int e.theirs word == seen then {
    if let _ = recv e.wake then { } else { there = false }
  }
  atomic.store e.mine NAP (nap + NAPS)
  there
}

-- After a store of this end's count at `word`: wakes the other end if it
-- naps for that count and this end has not yet woken it from that nap.
fn nudge e ref End, word int = {
  let nap = atomic.load int e.theirs NAP
  if nap % NAPS != 1 + word || nap == e.woke then return
  e.woke = nap
  select {
    send e.towake 0 => { }
    default => { }
  }
}
