-- run: home_link: met, and known again
-- run: fspeer: in step, 0 waiting, 0 refused
-- run: fspeer: in step, 0 waiting, 0 refused
-- run: home_link: Carol gets nothing
-- run: home_link: a lost approval undoes nothing
-- run: home: the vault did not keep a change of the pairings
-- run: home: the vault did not keep a change of the pairings
-- run: home_link: no pairing without two people
-- run: home: the vault did not keep a change of the pairings
-- run: home: the vault did not keep a change of the pairings
-- run: home: the vault did not keep a change of the pairings
-- run: home_link: what the vault refuses never was
-- run: home_link: a stranger cannot hurry a meeting
-- run: home_link: ok

-- Gardens that meet over one port and share a project (docs/pairing.md). Each
-- runs Home's link cell. This program is the people, the vaults and the wire.
type Person = rec
  who int,
  orders wchan sys.home.link.Order,
  heard rchan sys.home.link.News,
  news sys.home.link.News,
  child cell,
  wire task int,
  vault task int

const ANNA int = 0
const BEN int = 1
const CAROL int = 2

-- Not a Garden. The test speaks for it.
const MALLORY int = 3

const PEOPLE int = 4

type Side = rec tx opt wchan arr byte

-- What each end reads from, and whom what it writes goes to.
global sides arr PEOPLE Side

global peer arr PEOPLE int

-- Each one's vault holds one item. Full refuses to keep more, Locked answers
-- nothing and Slow keeps nothing before the mood changes.
type Mood = enum#u32 Well#0 | Locked#1 | Full#2 | Slow#3

global items arr PEOPLE buffer 1024 byte
global moods arr PEOPLE Mood

-- The next frame with a body of this length is lost.
global losing int

-- One byte in this many is changed.
global noise u64

global seed u64 = 7

-- The wire takes nothing for a moment before each BURST of chunks.
global slow bool

const BURST int = 40

-- Chunks on the wire, and those that had a word in them that anybody may read.
global chunks int

-- How often Anna said what she shares, which is as long for one as for eight.
global lists int

-- Anna's vault has a new secret and has not said yet that it cannot keep it.
global deciding bool

global refused int
global readable int

fn main = {
  let ends = monotime () + 100sec
  let _ = spawn coro limit ends
  moods[BEN] = Locked
  var anna = begin ANNA
  var ben = begin BEN
  meets (ref anna) (ref ben)
  shares (ref anna) (ref ben)
  noisy (ref anna) (ref ben)
  busy (ref anna) (ref ben)
  ben = again ben
  see (ref ben) Live
  see (ref ben) Offered
  see (ref anna) Live
  print "home_link: met, and known again\n"
  fills (ref anna) (ref ben)
  stranger (ref anna)
  print "home_link: Carol gets nothing\n"
  join ANNA BEN
  see (ref anna) Live
  loses (ref anna) (ref ben)
  print "home_link: a lost approval undoes nothing\n"
  refuses (ref anna)
  forgets (ref anna) (ref ben)
  declines (ref anna) (ref ben)
  print "home_link: no pairing without two people\n"
  full ()
  join ANNA MALLORY
  anna = again anna
  crowded (ref anna)
  anna = again anna
  var ear = attach ()
  early (ref anna) (ref ear)
  print "home_link: what the vault refuses never was\n"
  trim items[ANNA]
  anna = again anna
  hurries (ref anna)
  print "home_link: a stranger cannot hurry a meeting\n"
  assert readable > 0
  finish anna
  finish ben
  assert refused == 5
  print "home_link: ok\n"
  exit 0
}

fn limit ends MonoTime = {
  select { until ends => { } }
  panic "home_link: too slow"
}

-- ---- People ----

type Want = enum#u32 Ready#0 | Here#1 | Compare#2 | Met#3 | Live#4 | Alone#5 | Offered#6 | Waits#7 | Shut#8 | Nobody#9 | Looks#10 | Bare#11

fn is n ref sys.home.link.News, want Want -> bool = {
  use sys.home.link
  match want {
    Ready => n.safe == link.Kept
    Here => n.there.len > 0 && n.page == link.Waiting
    Compare => n.page == link.Compare
    Met => n.page == link.Met
    Live => n.live != 0 && n.answered
    Alone => n.live == 0
    Offered => n.offers[0].name.len > 0 || n.offers[1].name.len > 0
    Waits => n.page == link.Stopped && n.why == link.Ended
    Looks => n.page == link.Waiting
    Bare => n.live != 0 && n.answered && n.offers[0].name.len == 0 && n.offers[1].name.len == 0
    Shut => n.page == link.Closed
    Nobody => n.friends.len == 0
  }
}

fn see p ref Person, want Want = {
  let late = monotime () + 25sec
  loop {
    if is (ref p.news) want then return
    select {
      recv p.heard news => p.news = try news
      until late => {
        print "home_link: who, wanted, page, why, safe, live, friends, chunks\n"
        say4 p.who (int (u32 want)) (int (u32 p.news.page)) (int (u32 p.news.why))
        say4 (int (u32 p.news.safe)) (int (p.news.live & 255)) p.news.friends.len chunks
        panic "home_link"
      }
    }
  }
}

fn say4 a int, b int, c int, d int = {
  print a
  print " "
  print b
  print " "
  print c
  print " "
  print d
  print "\n"
}

fn begin who int -> Person = {
  use sys.home.link
  let out, sent = channel arr byte 4
  let tx, inbox = channel arr byte 4
  let ask, asked = channel arr byte 1
  let answer, answered = channel arr byte 1
  let orders, rx = channel link.Order 16
  let said, heard = channel link.News 1
  sides[who].tx = Some tx
  let line = spawn coro wire who sent
  let safe = spawn coro keeper who asked answer
  let child = try spawn cell garden link.Start { std.gateway.Peer { out, inbox }, Some ask, Some answered, rx, said }
  Person { who, orders, heard, link.News { }, child, line, safe }
}

fn garden start sys.home.link.Start = sys.home.link.run start

-- Closing the last sender ends link.run. Check its result before replacing it.
fn finish p Person = {
  sides[p.who].tx = None
  assert try await p.child == 0
  assert try await p.wire == 0
  assert try await p.vault == 0
}

fn again p Person -> Person = {
  let who = p.who
  finish p
  begin who
}

fn ask p ref Person, act sys.home.link.Act, friend u64 = {
  assert send p.orders sys.home.link.Order { act = act, friend = friend, symbols = p.news.symbols }
}

fn join a int, b int = {
  peer = arr PEOPLE int
  for i in 0..PEOPLE { peer[i] = -1 }
  peer[a] = b
  peer[b] = a
}

fn id c byte -> arr 16 byte = {
  var out = arr 16 byte
  for i in 0..16 { out[i] = c + byte i }
  out
}

fn offer c byte, name str -> sys.home.link.Offer = {
  var o = sys.home.link.Offer { filesystem = id c }
  for b in name { push o.name b }
  o
}

fn carry p ref Person, o sys.home.link.Offer, friend u64 -> rchan sys.fs.peer.Ends = {
  let volume, links = channel sys.fs.peer.Ends 1
  var who = arr std.pair.LIMIT u64
  who[5] = friend
  assert send p.orders sys.home.link.Order { offer = o, who = who, volume = Some volume }
  links
}

-- The project's end of a transport that this test does not look at. A project
-- that is there does not let go of it.
type Idle = rec links rchan sys.fs.peer.Ends

global idle buffer 32 Idle

fn leave p ref Person, o sys.home.link.Offer, friend u64 = {
  let links = carry p o friend
  push idle Idle { links }
}

fn kept who int -> sys.home.link.Saved = if items[who].len == 0 then sys.home.link.Saved { } else try decode sys.home.link.Saved items[who]

-- What a page said before it was opened again may still be on its way.
fn hears p ref Person, other ref Person = {
  let late = monotime () + 10sec
  while !is (ref p.news) Here || !std.ap.equal p.news.there other.news.name || !is (ref other.news) Here {
    select {
      recv p.heard news => p.news = try news
      recv other.heard news => other.news = try news
      until late => panic "home_link: two open pages do not meet"
    }
  }
}

-- Both look, one chooses, and both see the same symbols.
fn compare a ref Person, b ref Person, again bool = {
  use sys.home.link
  ask a link.Enter (if again then a.news.friends[0].id else 0)
  ask b link.Enter (if again then b.news.friends[0].id else 0)
  hears a b
  hears b a
  ask a link.Choose 0
  see a Compare
  see b Compare
  assert std.ap.equal a.news.symbols b.news.symbols
}

-- A press for symbols that are no longer there counts for nothing.
fn meets a ref Person, b ref Person = {
  use sys.home.link std.ap
  join ANNA BEN
  see a Ready
  std.time.sleep 500ms
  moods[BEN] = Well
  see b Ready
  compare a b false
  assert items[ANNA].len == 0 && items[BEN].len == 0
  var stale = link.Order { act = link.Match, symbols = a.news.symbols }
  stale.symbols[2] = stale.symbols[2] ^ 1
  assert send a.orders stale
  ask b link.Match 0
  std.time.sleep 300ms
  assert items[ANNA].len == 0 && items[BEN].len == 0
  ask a link.Match 0
  see a Met
  see b Met
  see a Live
  see b Live
  assert ap.equal a.news.friends[0].name b.news.name
  let x = kept ANNA
  let y = kept BEN
  assert x.entries.len == 1 && y.entries.len == 1
  assert ap.equal x.entries[0].secret y.entries[0].secret && x.entries[0].side + y.entries[0].side == 3
}

-- Ben hears of the project that is shared with him and of no other. It is
-- carried once he shares it too, until Anna stops.
-- Nobody reads what the transport asks. It still ends when she stops.
fn shares a ref Person, b ref Person = {
  let friend = a.news.friends[0].id
  let diary = carry a (offer 60 "Diary") 0
  let weather = carry a (offer 1 "Weather") friend
  see b Offered
  assert b.news.offers[0].name.len > 0
  var names = 0
  for o in b.news.offers { if o.name.len > 0 then names = names + 1 }
  assert names == 1
  select {
    recv weather _ => panic "carried before Ben has it"
    until (monotime () + 300ms) => { }
  }
  let his = carry b (offer 1 "Weather") b.news.friends[0].id
  let nosy = carry b (offer 60 "Diary") b.news.friends[0].id
  let ends = try recv weather
  let _ = try recv his
  let closed = carry a (offer 1 "Weather") 0
  let late = monotime () + 5sec
  loop {
    select {
      recv ends.asks more => if let _ = more then { } else break
      until late => panic "a stopped project goes on"
    }
  }
  select {
    recv closed _ => panic "a stopped project started"
    recv diary _ => panic "a project that is not shared started"
    recv nosy _ => panic "a project that nobody shared started"
    until (monotime () + 300ms) => { }
  }
  leave a (offer 1 "Weather") friend
}

-- Bytes change on the way. Both go on, and know each other when it is over.
fn noisy a ref Person, b ref Person = {
  noise = 40
  std.time.sleep 3sec
  noise = 0
  let hers = a.news.friends[0].id
  let his = b.news.friends[0].id
  leave a (offer 1 "Weather") 0
  see b Bare
  leave b (offer 60 "Diary") 0
  leave b (offer 1 "Weather") 0
  see a Bare
  leave a (offer 1 "Weather") hers
  see b Offered
  leave b (offer 1 "Weather") his
  see a Offered
  assert (kept ANNA).entries.len == 1 && (kept BEN).entries.len == 1
}

-- What does not concern Ben neither reaches him nor stops his transport, and
-- Anna can stop while her vault is busy.
fn busy a ref Person, b ref Person = {
  let friend = a.news.friends[0].id
  leave a (offer 1 "Weather") 0
  let weather = carry a (offer 1 "Weather") friend
  var ends = try recv weather
  std.time.sleep 500ms
  let before = lists
  assert before > 0
  for _ in 0..3 { leave a (offer 90 "Songs") 0 }
  let volume, other = channel sys.fs.peer.Ends 1
  var who = arr std.pair.LIMIT u64
  who[0] = friend
  who[1] = friend ^ 1
  assert send a.orders sys.home.link.Order { offer = offer 1 "Weather", who = who, volume = Some volume }
  assert goes (ref ends) 1500ms
  select {
    recv other _ => panic "home_link: sharing with another one started his again"
    default => { }
  }
  assert lists == before
  moods[ANNA] = Slow
  ask a sys.home.link.Rename friend
  std.time.sleep 100ms
  leave a (offer 1 "Weather") 0
  assert !goes (ref ends) 500ms
  moods[ANNA] = Well
  see b Bare
  leave a (offer 1 "Weather") friend
  see b Offered
}

-- Each has saves that the other lacks, and one of them is far larger than all
-- the room on the way. Both send at once, and the wire is slower than they are.
-- No transport may end because there is no room for what it has to say, and the
-- two may not wait for each other for good.
fn fills a ref Person, b ref Person = {
  let songs = offer 30 "Songs"
  slow = true
  let one = spawn coro project ANNA (carry a songs a.news.friends[0].id)
  let two = spawn coro project BEN (carry b songs b.news.friends[0].id)
  let late = monotime () + 30sec
  while stores[ANNA].got < SAVES || stores[BEN].got < SAVES {
    std.time.sleep 10ms
    if monotime () >= late then {
      say4 stores[ANNA].got stores[BEN].got stores[ANNA].starts stores[BEN].starts
      panic "home_link: the saves do not arrive"
    }
  }
  slow = false
  var before = 0
  while before != chunks {
    before = chunks
    std.time.sleep 1sec
  }
  assert stores[ANNA].starts == 1 && stores[BEN].starts == 1
  assert stores[ANNA].ends == 0 && stores[BEN].ends == 0
  leave a songs 0
  leave b songs 0
  assert await one
  assert await two
  for i in ANNA..BEN + 1 {
    assert stores[i].starts == 1 && stores[i].ends == 1 && stores[i].got == SAVES
  }
}

const SAVES int = 41
const LARGE int = 1024 * 1024

-- What a project received, and how many transports it got and lost.
type Store = rec
  starts int,
  ends int,
  slot int,
  size int,
  taken int,
  got int,
  received arr SAVES bool

global stores arr PEOPLE Store

fn savesize slot int -> int = if slot == SAVES / 2 then LARGE else 200
fn text slot int, offset int -> byte = byte (u64 (slot + offset) & 255)

-- The project's own cell, as far as its transport sees it. Its saves are in the
-- first slots and those of the other end come after them.
fn project who int, links rchan sys.fs.peer.Ends = {
  let me = ref stores[who]
  for ends in links {
    me.starts = me.starts + 1
    let e = ends
    for bytes in e.asks {
      if !send e.answers (encode (reply who me (try decode sys.fs.peer.Frame bytes))) then break
    }
    me.ends = me.ends + 1
  }
}

fn reply who int, me ref Store, q sys.fs.peer.Frame -> sys.fs.peer.Frame = {
  use sys.fs.peer
  var r = peer.Frame { }
  match q.op {
    0 => {
      r.data[0] = byte (who + 1)
      r.data[16] = 9
      r.digest[0] = 9
    }
    1 => if q.index < SAVES then {
      r.index = q.index + 1
      r.offset = q.index
      r.size = savesize q.index
      r.digest[0] = byte who
      r.digest[1] = byte q.index
    } else r.index = -1
    2 => {
      let left = savesize q.index - q.offset
      r.size = if left < peer.PART then left else peer.PART
      for i in 0..r.size { r.data[i] = text q.index (q.offset + i) }
    }
    3 => {
      me.slot = q.index - 1
      me.size = q.size
      me.taken = 0
      assert q.digest[0] == byte (1 - who) && q.digest[1] == byte me.slot
      assert q.size == savesize me.slot
    }
    4 => {
      assert q.offset == me.taken
      for i in 0..q.size { assert q.data[i] == text me.slot (q.offset + i) }
      me.taken = me.taken + q.size
    }
    5 => {
      assert me.taken == me.size && !me.received[me.slot]
      me.received[me.slot] = true
      r.index = SAVES + me.got
      me.got = me.got + 1
    }
    6 => { }
    _ => panic "home_link: a question that a project here has no answer to"
  }
  r
}

-- Whether a transport is still there after this long.
fn goes ends ref sys.fs.peer.Ends, time Duration -> bool = {
  let quiet = monotime () + time
  loop {
    select {
      recv ends.asks more => if let _ = more then { } else return false
      until quiet => return true
    }
  }
}

-- Carol's Garden is on the same port now, and knows somebody else.
-- Both call and neither gets in, whoever calls.
fn stranger a ref Person = {
  use sys.home.link
  var carol = begin CAROL
  see (ref carol) Ready
  var other = link.Saved { version = link.FORMAT }
  push other.entries link.Entry { id = 9, secret = sha256 "somebody else", side = 1 }
  for b in encode other { push items[CAROL] b }
  carol = again carol
  see (ref carol) Ready
  join ANNA CAROL
  see a Alone
  let before = chunks
  std.time.sleep 4sec
  latest (ref carol)
  assert carol.news.live == 0 && !is (ref carol.news) Offered && chunks > before + 4
  latest a
  assert a.news.live == 0
  finish carol
}

fn latest p ref Person = {
  loop {
    select {
      recv p.heard news => p.news = try news
      default => return
    }
  }
}

-- Ben's page never hears that Anna agreed. She has two secrets then and he one,
-- and they still know each other by the first. Pairing once more ends that.
-- Data came under the first secret, which proves nothing about the second.
fn loses a ref Person, b ref Person = {
  use sys.home.link std.time std.ap
  let first = (kept BEN).entries[0].secret
  compare a b true
  ask b link.Match 0
  time.sleep 300ms
  losing = std.pair.FRAME
  ask a link.Match 0
  see a Met
  see b Waits
  assert losing == 0 && (kept ANNA).entries.len == 2 && (kept BEN).entries.len == 1
  assert ap.equal (kept BEN).entries[0].secret first
  ask b link.Leave 0
  see b Live
  see a Live
  time.sleep 500ms
  assert (kept ANNA).entries.len == 2 && a.news.friends.len == 1
  compare a b true
  ask a link.Match 0
  ask b link.Match 0
  see a Met
  see b Met
  time.sleep 1sec
  let x = kept ANNA
  assert x.entries.len == 1 && (kept BEN).entries.len == 1 && !ap.equal x.entries[0].secret first
  assert ap.equal x.entries[0].secret (kept BEN).entries[0].secret
}

-- Her vault cannot forget him, so she hears that and he is still there.
fn refuses a ref Person = {
  use sys.home.link
  moods[ANNA] = Full
  ask a link.Forget a.news.friends[0].id
  see a Nobody
  let late = monotime () + 10sec
  while a.news.why != link.Unforgotten {
    select {
      recv a.heard news => a.news = try news
      until late => panic "home_link: she thinks that he is forgotten"
    }
  }
  assert a.news.friends.len == 1 && (kept ANNA).entries.len == 1 && a.news.safe == link.Kept
  see a Live
  moods[ANNA] = Well
}

-- He still knows her, and calls. She lets nobody in.
fn forgets a ref Person, b ref Person = {
  ask a sys.home.link.Forget a.news.friends[0].id
  see a Nobody
  see b Alone
  std.time.sleep 3sec
  assert (kept ANNA).entries.len == 0
  latest b
  assert b.news.live == 0
  ask b sys.home.link.Forget b.news.friends[0].id
  see b Nobody
}

-- After symbols were on a screen both have to press before there are others.
fn look a ref Person, b ref Person = {
  see a Waits
  see b Waits
  ask a sys.home.link.Look 0
  ask b sys.home.link.Look 0
  see a Looks
  see b Looks
  hears a b
  hears b a
}

-- The third time both agree, but one vault keeps nothing.
fn declines a ref Person, b ref Person = {
  use sys.home.link
  compare a b false
  ask b link.Match 0
  ask a link.Differ 0
  look a b
  ask b link.Choose 0
  see a Compare
  see b Compare
  ask a link.Match 0
  ask b link.Differ 0
  look a b
  assert (kept ANNA).entries.len == 0 && (kept BEN).entries.len == 0
  moods[ANNA] = Full
  ask a link.Choose 0
  see a Compare
  see b Compare
  ask a link.Match 0
  ask b link.Match 0
  see b Met
  see a Shut
  assert a.news.why == link.Unkept && a.news.safe == link.Kept && a.news.friends.len == 0 && (kept ANNA).entries.len == 0
  see a Alone
  moods[ANNA] = Well
}

-- She knows as many as she can, and her vault takes and refuses changes while
-- others are made.
fn full = {
  use sys.home.link
  var s = link.Saved { version = link.FORMAT }
  for i in 1..std.pair.LIMIT + 1 {
    var e = link.Entry { id = u64 i, side = 1 }
    e.secret[0] = byte i
    push e.name (byte (64 + i))
    push s.entries e
  }
  trim items[ANNA]
  for b in encode s { push items[ANNA] b }
}

-- The page that she opened with room for one more must not outlive the room.
-- The vault takes the first change and refuses the second.
fn crowded a ref Person = {
  use sys.home.link std.pair std.time
  see a Ready
  assert a.news.friends.len == pair.LIMIT
  moods[ANNA] = Full
  ask a link.Forget 1
  ask a link.Enter 0
  see a Looks
  told a link.Unforgotten
  assert a.news.page == link.Closed && a.news.friends.len == pair.LIMIT
  ask a link.Rename 2
  told a link.Unchanged
  assert a.news.friends[1].name.len == 1
  moods[ANNA] = Well
  ask a link.Rename 2
  told a link.Fine
  while (kept ANNA).entries[1].name.len > 0 { time.sleep 10ms }
  moods[ANNA] = Slow
  ask a link.Forget 1
  told a link.Fine
  time.sleep 300ms
  ask a link.Rename 2
  time.sleep 100ms
  moods[ANNA] = Full
  told a link.Unchanged
  assert a.news.friends.len == pair.LIMIT - 1 && (kept ANNA).entries.len == pair.LIMIT - 1
  moods[ANNA] = Well
}

-- She proves no pairing while her vault has not kept a change, and does then.
-- He says that he calls to meet, which nobody can check before he is known.
fn early a ref Person, e ref Ear = {
  see a Ready
  ask a sys.home.link.Enter 0
  see a Looks
  moods[ANNA] = Slow
  ask a sys.home.link.Rename 2
  std.time.sleep 100ms
  if proves 1 e then panic "home_link: she proves what her vault may not keep"
  moods[ANNA] = Well
  var id = u64 2
  while !proves id e { id = id + 1 }
}

-- Whether she proves the third pairing to its other end.
fn proves id u64, e ref Ear -> bool = {
  use sys.home.link std.pair
  var c = Call { id = id }
  var known = arr 1 pair.Pairing
  known[0].secret[0] = 3
  known[0].side = 2
  assert pair.call (ref c.p) false
  var out = buffer 4000 byte
  var meet = arr 1 byte
  meet[0] = 1
  framed (ref out) link.CALL id meet
  say out
  let late = monotime () + 5sec
  loop {
    select {
      recv e.rx bytes => {
        let kind, about, body = opened (try bytes)
        if about != id then continue
        if kind == link.BYE then return false
        if kind != link.SAY then continue
        var message = body
        assert pair.take (ref c.p) known false message[0..message.len] c.out
        if c.p.stage == pair.READY then return true
        say (letter id c.out[0..c.p.reply])
      }
      until late => panic "home_link: she says nothing"
    }
  }
}

fn told p ref Person, why sys.home.link.Why = {
  let late = monotime () + 10sec
  while p.news.why != why {
    select {
      recv p.heard news => p.news = try news
      until late => panic "home_link: she does not hear what the vault refused"
    }
  }
}

-- ---- Somebody else on the port ----

type Ear = rec rx rchan arr byte

fn attach -> Ear = {
  let tx, rx = channel arr byte 16
  sides[MALLORY].tx = Some tx
  join ANNA MALLORY
  Ear { rx }
}

type Call = rec id u64, p std.pair.Pair, out arr std.pair.REVEAL byte

fn call id u64 -> Call = {
  var c = Call { id = id }
  assert std.pair.call (ref c.p) true
  c
}

-- He asks to meet with many calls at once. Anna's Garden goes on with one at
-- a time, and after three that showed him symbols her page closes.
-- The newest of these gets an answer, and he takes it to the symbols.
-- Now she takes no other call, however many he makes.
-- He hangs up, as if the symbols were not the ones he wanted.
-- Before she presses, his next symbols must not take the place of these.
-- The first time she has seen nothing yet, but he knows the symbols.
fn hurries a ref Person = {
  use sys.home.link
  var ear = attach ()
  see a Ready
  ask a link.Enter 0
  damaged a (ref ear) 1
  var next = u64 2
  var meet = arr 1 byte
  meet[0] = 1
  for tried in 0..3 {
    var calls = buffer 4000 byte
    for i in 0..5 { framed (ref calls) link.CALL (next + u64 i) meet }
    next = next + 5
    say calls
    var c = call (next - 1)
    take (ref c) (ref ear)
    assert c.p.stage == std.pair.ANSWERED
    say (letter c.id c.out[0..c.p.reply])
    take (ref c) (ref ear)
    assert c.p.stage == std.pair.ASKING
    if tried == 1 then {
      say (letter c.id c.out[0..c.p.reply])
      see a Compare
      assert std.ap.equal a.news.symbols c.p.symbols
    }
    trim calls
    for i in 0..5 { framed (ref calls) link.CALL (next + u64 i) meet }
    next = next + 5
    say calls
    let quiet = monotime () + 500ms
    loop {
      select {
        recv ear.rx bytes => {
          let kind, id, _ = opened (try bytes)
          assert kind != link.SAY || id == c.id
        }
        until quiet => break
      }
    }
    var bye = buffer 4000 byte
    framed (ref bye) link.BYE c.id ""
    say bye
    if tried == 0 then see a Looks
    if tried != 1 then continue
    trim calls
    framed (ref calls) link.CALL next meet
    next = next + 1
    say calls
    see a Waits
    silent (ref ear) 1sec
    latest a
    assert is (ref a.news) Waits
    ask a link.Look 0
    see a Looks
  }
  see a Shut
  assert a.news.why == link.TooMany && (kept ANNA).entries.len == 0
  var last = buffer 4000 byte
  framed (ref last) link.CALL next meet
  say last
  silent (ref ear) 1sec
}

-- Anna answers nothing that Mallory sent.
fn silent e ref Ear, time Duration = {
  let quiet = monotime () + time
  loop {
    select {
      recv e.rx bytes => {
        let kind, _, _ = opened (try bytes)
        assert kind != sys.home.link.SAY
      }
      until quiet => break
    }
  }
}

-- She chose him, he calls too, and his answer is damaged. She can choose again.
fn damaged a ref Person, e ref Ear, id u64 = {
  use sys.home.link
  var out = buffer 4000 byte
  framed (ref out) link.NAMED 0 "Mallory"
  say out
  see a Here
  ask a link.Choose 0
  let late = monotime () + 10sec
  while a.news.page != link.Calling {
    select {
      recv a.heard news => a.news = try news
      until late => panic "home_link: she does not call"
    }
  }
  var meet = arr 1 byte
  meet[0] = 1
  trim out
  framed (ref out) link.CALL id meet
  say out
  var c = call id
  take (ref c) e
  say (letter c.id c.out[0..c.p.reply - 1])
  see a Looks
  assert a.news.why == link.Ended
}

fn take c ref Call, e ref Ear = {
  for bytes in e.rx {
    let kind, id, body = opened bytes
    if kind != sys.home.link.SAY || id != c.id then continue
    var message = body
    let known = arr std.pair.LIMIT std.pair.Pairing
    assert std.pair.take (ref c.p) known[0..0] false message[0..message.len] c.out
    return
  }
}

fn letter id u64, body str -> buffer 4000 byte = {
  var out = buffer 4000 byte
  framed (ref out) sys.home.link.SAY id body
  out
}

fn say bytes buffer 4000 byte = {
  let s = ref sides[ANNA]
  let held = s.tx
  if let tx = held then {
    s.tx = Some (clone tx)
    assert send tx (copy bytes[0..bytes.len])
  }
}

-- ---- The wire ----

-- RFC 1662, 4.2, written a second time.
fn framed out ref buffer 4000 byte, kind byte, id u64, body str = {
  var all = buffer 4000 byte
  var number = arr 8 byte
  store number 0 id
  push all kind
  for b in number { push all b }
  for b in body { push all b }
  push out 0x7e
  for b in all {
    if b == 0x7e || b == 0x7d then {
      push out 0x7d
      push out (b ^ 0x20)
    } else push out b
  }
  push out 0x7e
}

-- One whole frame, which is what the link cell writes when it is short.
fn opened bytes str -> byte, u64, buffer 4000 byte = {
  var all = buffer 4000 byte
  var body = buffer 4000 byte
  var escaped = false
  assert bytes[0] == 0x7e && bytes[bytes.len - 1] == 0x7e
  for b in bytes[1..bytes.len - 1] {
    assert b != 0x7e
    if b == 0x7d then {
      escaped = true
      continue
    }
    push all (if escaped then b ^ 0x20 else b)
    escaped = false
  }
  for b in all[9..all.len] { push body b }
  all[0], load u64 all 1, body
}

-- Marsaglia, "Xorshift RNGs", 2003.
fn random -> u64 = {
  seed = seed ^ seed << 13
  seed = seed ^ seed >> 7
  seed = seed ^ seed << 17
  seed
}

fn wire who int, sent rchan arr byte -> int = {
  for bytes in sent {
    chunks = chunks + 1
    if slow && chunks % BURST == 0 then std.time.sleep 20ms
    if holds bytes "Weather" || holds bytes "Diary" then panic "home_link: a project's name is on the wire"
    if holds bytes "Heron" || holds bytes "Owl" || holds bytes " " then readable = readable + 1
    if who == ANNA && bytes.len > 700 && bytes[0] == 0x7e && bytes[bytes.len - 1] == 0x7e then lists = lists + 1
    if deciding && who == ANNA then {
      let kind, _, body = opened bytes
      if kind == sys.home.link.SAY && body.len > std.pair.FRAME then panic "home_link: she used a secret that she had not kept"
    }
    if losing > 0 && bytes.len < 100 then {
      let kind, _, body = opened bytes
      if kind == sys.home.link.SAY && body.len == losing then {
        losing = 0
        continue
      }
    }
    if peer[who] < 0 then continue
    var out = copy bytes[0..bytes.len]
    if noise > 0 then for i in 0..out.len {
      if random () % noise == 0 then out[i] = byte (random () >> 40 & 255)
    }
    let s = ref sides[peer[who]]
    let held = s.tx
    if let tx = held then {
      s.tx = Some (clone tx)
      let _ = send tx out
    }
  }
  0
}

fn holds text str, word str -> bool = {
  for i in 0..text.len - word.len + 1 {
    if std.ap.equal text[i..i + word.len] word then return true
  }
  false
}

-- ---- Vaults ----

fn keeper who int, asked rchan arr byte, answer wchan arr byte -> int = {
  for bytes in asked {
    use std.vault
    let r = try decode vault.Request bytes
    var reply = vault.Reply { serial = r.serial }
    if moods[who] == Locked then reply.status = vault.Locked else if r.op == vault.Put then {
      if moods[who] == Full then {
        refused = refused + 1
        deciding = true
        std.time.sleep 300ms
        deciding = false
        reply.status = vault.Full
      } else {
        while moods[who] == Slow { std.time.sleep 10ms }
        trim items[who]
        for b in r.data { push items[who] b }
      }
    } else if r.op == vault.Get then {
      if items[who].len == 0 then reply.status = vault.Absent
      for b in items[who] { push reply.data b }
    } else reply.status = vault.Invalid
    if !send answer (encode reply) then return 0
  }
  0
}
