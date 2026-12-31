-- This Garden's end of the one port to another Garden. A cell of its own holds
-- the port, so a busy window never holds up a save. It meets other Gardens and
-- knows them again (std.pair, docs/pairing.md), seals all that goes out, and
-- keeps the pair secrets in the vault. Home sees names, never a secret.
--
-- Each shared project has a transport in another cell (sys.fs.transport). Its
-- bytes go through this one, and only to a Garden that the person shares that
-- project with.
type Offer = rec filesystem arr 16 byte, name buffer 64 byte

type Offers = arr projects.LIMIT Offer

-- The Gardens that have a project, by their number in Entry. 0 is none.
type Who = arr std.pair.LIMIT u64

const NAME int = 40

-- The longest made-up name.
const NICK int = 24

-- ---- Between Home and the cell ----

-- Carry says who has a project from now on, and volume takes its transports'
-- channels. The rest is for the Pair page. Match and Choose are for a person's
-- press alone (docs/pairing.md, "What the carrier must do"), and so is Look, which
-- goes on after a meeting whose symbols somebody saw.
type Act = enum#u32 Carry#0 | Enter#1 | Leave#2 | Choose#3 | Match#4 | Differ#5 | Rename#6 | Forget#7 | Look#8

type Order = rec
  act Act,
  friend u64,
  name buffer NAME byte,
  symbols arr 4 byte,
  offer Offer,
  who Who,
  volume opt wchan fs.peer.Ends

type Safe = enum#u32 Unasked#0 | Kept#1 | Shut#2 | Broken#3
type Page = enum#u32 Closed#0 | Waiting#1 | Calling#2 | Compare#3 | Pressed#4 | Met#5 | Stopped#6
type Why = enum#u32 Fine#0 | Silent#1 | Ended#2 | TooMany#3 | NoRoom#4 | Unchanged#5 | Unkept#6 | Unforgotten#7
type Friend = rec id u64, name buffer NAME byte

-- All that Home shows. there is the made-up name of the Garden at the other
-- end while its page is open too. offers is what live shares with this one.
type News = rec
  safe Safe,
  page Page,
  why Why,
  name buffer NICK byte,
  there buffer NICK byte,
  symbols arr 4 byte,
  again u64,
  met u64,
  friends buffer std.pair.LIMIT Friend,
  live u64,
  answered bool,
  offers Offers

type Start = rec
  port std.gateway.Peer,
  vaultout opt wchan arr byte,
  vaultin opt rchan arr byte,
  orders rchan Order,
  heard wchan News

-- ---- What the vault keeps ----

-- One item holds every pairing (docs/vault.md). A Garden has two entries after
-- pairing again, until the other end shows that it has the later one too.
const ITEM str = "gardens"

const FORMAT u32 = 1

type Entry = rec
  id u64,
  name buffer NAME byte,
  secret arr 32 byte,
  side byte

type Saved = rec version u32, entries buffer std.pair.LIMIT Entry

global saved Saved

-- The same pairings in the same order, as std.pair takes them.
global keys arr std.pair.LIMIT std.pair.Pairing

global safe Safe

-- saved has something that the vault does not have yet, and what it is that a
-- person has to hear of if the vault refuses it.
global dirty bool

global saving bool
global refused Why

type Box = rec link opt std.vault.Link

global vault Box

-- ---- One connection ----

-- fresh is the one handshake there can be, and live the Garden that proved
-- itself. id is a number that the caller made up, so nothing left over from
-- another connection counts. counted is one of the attempts to meet, or that
-- live has said something. Until its secret is kept, live is told nothing.
-- newest says that it proved itself with the last of its secrets.
type Conn = rec
  id u64,
  p std.pair.Pair,
  called bool,
  meet bool,
  counted bool,
  kept bool,
  newest bool,
  friend u64,
  heard MonoTime,
  until MonoTime

global fresh Conn
global live Conn
global reply arr std.pair.REVEAL byte

-- The newest call that came in, answered once the bytes that came with it are
-- read. A port keeps what nobody took, so there can be many old ones.
global asked u64

global askedmeet bool

-- An unproven end has this long for each message, and a person this long to
-- compare symbols. A connection that says nothing for SILENCE is over, and
-- each end speaks up at least every PING.
const ANSWER Duration = 5sec

const COMPARE Duration = 60sec
const SILENCE Duration = 15sec
const PING Duration = 5sec
const AGAIN Duration = 32sec
const HERE Duration = 2sec
const OPENED Duration = 600sec
const TRIES int = 3

global wait Duration
global callat MonoTime
global spoke MonoTime

-- ---- The page ----

global page Page
global why Why
global name buffer NICK byte
global there buffer NICK byte
global thereuntil MonoTime
global hereat MonoTime
global pageuntil MonoTime
global again u64
global met u64
global tries int

-- ---- The projects ----

-- What a project's transport needs, and whether one is there. A change of turn
-- ends the one that is.
type Track = rec
  offer Offer,
  who Who,
  volume opt wchan fs.peer.Ends,
  tx opt wchan arr byte,
  running opt task int,
  cargo opt wchan Cargo,
  turn int

global tracks arr projects.LIMIT Track

-- What live shares with this Garden, once it has said so.
global theirs Offers

global answered bool

-- ---- On the port ----

-- A frame is a flag, then these with the two bytes escaped as in RFC 1662, 4.2,
-- and a flag: a kind, the eight bytes of a connection's id, and a body. The
-- port keeps no message bounds and a cut can lose any byte. The next flag then
-- starts over. Nothing in here is trusted, since anybody can write it.
const FLAG byte = 126

const ESCAPE byte = 125
const HEAD int = 9

-- The longest is a project's: a kind, its id and one message of a transport.
const CARGO int = 17 + fs.transport.ROOM

const FRAME int = HEAD + std.pair.FRAME + CARGO
const CALL byte = 1
const SAY byte = 2
const NAMED byte = 3
const BYE byte = 4

-- What a sealed message holds.
const NOTHING byte = 0

const LIST byte = 1
const PROJECT byte = 2

global note buffer FRAME byte
global escaped bool
global skipping bool

type Letter = rec
  kind byte,
  id u64,
  len int,
  bytes arr std.pair.REVEAL byte

global letters opt wchan Letter

-- One message at a time is on its way into the port. Its record has the next
-- number of its direction, so none may overtake it.
type Way = rec out wchan arr byte, give wchan bool, take rchan bool

global owecall bool
global owename bool
global owelist bool
global oweping bool

-- speak, clock, tell and keeper each have a bell. A bell that rings already is
-- enough.
global bells arr 4 opt wchan int

const SPEAK int = 0
const CLOCK int = 1
const TELL int = 2
const KEEP int = 3

fn ring which int = {
  select {
    send bells[which] 1 _ => { }
    default => { }
  }
}

fn show = {
  ring TELL
  ring CLOCK
}

-- Each coroutine can wait for something that no other may wait for: obey for
-- Home, speak for room in the port, tell for Home's attention, and this one
-- for bytes and for a project that takes them. Only keeper waits for the vault.
-- clock ends what takes too long.
-- Bytes and a person's Stop therefore always get through.
fn run boot Start = {
  var b = boot
  skipping = true
  wait = 1sec
  let give, take = channel bool 1
  assert send give true
  var way = Way { clone b.port.out, give, take }
  let write, written = channel Letter 4
  letters = Some write
  let s, spoken = channel int 1
  let c, ticks = channel int 1
  let t, news = channel int 1
  let k, changes = channel int 1
  bells[SPEAK] = Some s
  bells[CLOCK] = Some c
  bells[TELL] = Some t
  bells[KEEP] = Some k
  let _ = spawn coro speak spoken written (share way)
  let _ = spawn coro clock ticks
  let _ = spawn coro tell news (clone b.heard)
  let _ = spawn coro obey (clone b.orders)
  let out = b.vaultout
  let inbox = b.vaultin
  safe = Broken
  if let tx = out then if let rx = inbox then {
    vault.link = Some (std.vault.link tx rx)
    safe = Unasked
  }
  let _ = spawn coro keeper changes
  var carriers = arr projects.LIMIT opt task int
  for i in 0..carriers.len {
    let load, loads = channel Cargo 1
    tracks[i].cargo = Some load
    carriers[i] = Some (spawn coro carry i loads (share (ref way)))
  }
  ring TELL
  for bytes in b.port.inbox {
    sort bytes
    if asked != 0 then called ()
  }
}

fn share w ref Way -> Way = Way { clone w.out, clone w.give, clone w.take }

fn tell news rchan int, heard wchan News = {
  for _ in news { if !send heard (latest ()) then return }
}

fn latest -> News = {
  var n = News { safe = safe, page = page, why = why, name = name, there = there, again = again, met = met, live = live.friend, answered = answered, offers = theirs }
  if page == Compare || page == Pressed then n.symbols = fresh.p.symbols
  for e in saved.entries {
    var listed = false
    for f in n.friends { if f.id == e.id then listed = true }
    if !listed then push n.friends Friend { e.id, e.name }
  }
  n
}

-- ---- Pairings in the vault ----

fn safebox -> opt std.vault.Link = {
  let b = ref vault
  let held = b.link
  if let link = held then {
    var v = link
    let twin = std.vault.share (ref v)
    b.link = Some v
    return Some twin
  }
  None
}

-- The vault first says what it has. Then it gets every change, and what changed
-- while it wrote goes next.
fn keeper changes rchan int = {
  remember 2sec
  for _ in changes {
    while dirty {
      let lost = refused
      dirty = false
      refused = Fine
      saving = true
      if !write () then undo lost
      saving = false
    }
    confirm ()
  }
}

-- A vault is locked until the computer has given it its secret, which can be
-- later than this. Without the list this Garden knows nobody.
fn remember pause Duration = {
  if let link = safebox () then {
    var v = link
    loop {
      let status, bytes = std.vault.get (ref v) ITEM
      if status == std.vault.Locked then {
        safe = Shut
        ring TELL
        std.time.sleep pause
        continue
      }
      safe = if status == std.vault.Absent || status == std.vault.Ok && recall bytes then Kept else Broken
      if status == std.vault.Absent || safe == Broken then {
        saved = Saved { }
        index ()
      }
      if safe == Broken && live.id != 0 then part ()
      show ()
      return
    }
  }
}

fn recall bytes str -> bool = {
  if let found = decode Saved bytes then {
    if found.version != FORMAT then return false
    for e in found.entries { if e.id == 0 || e.side != 1 && e.side != 2 then return false }
    saved = found
    index ()
    return true
  }
  false
}

fn index = {
  keys = arr std.pair.LIMIT std.pair.Pairing
  for i in 0..saved.entries.len {
    keys[i] = std.pair.Pairing { saved.entries[i].secret, saved.entries[i].side }
  }
}

-- What changes together is written together, in the order of the changes. If
-- the vault takes none of it, the page gives the gravest reason.
fn keep reason Why = {
  if u32 reason > u32 refused then refused = reason
  index ()
  dirty = true
  ring KEEP
}

fn write -> bool = {
  if safe != Kept then return false
  saved.version = FORMAT
  let bytes = encode saved
  if let link = safebox () then {
    var v = link
    return std.vault.put (ref v) ITEM bytes == std.vault.Ok
  }
  false
}

-- The vault did not take a change. What it has counts, so the change is gone,
-- and a meeting that began with the change can no longer rely on it.
fn undo lost Why = {
  print "home: the vault did not keep a change of the pairings\n"
  remember 2sec
  leave ()
  why = if u32 refused > u32 lost then refused else lost
  dirty = false
  refused = Fine
  if live.id != 0 && !live.kept then part ()
  show ()
}

-- Once the vault has everything, live may hear from this Garden. The other end
-- takes the first message as a sign that the secret is kept here.
fn confirm = {
  if live.id == 0 || live.kept || dirty || saving then return
  live.kept = true
  wait = 1sec
  owelist = true
  arrange ()
  ring SPEAK
  show ()
}

fn find id u64 -> int = {
  for i in 0..saved.entries.len { if saved.entries[i].id == id then return i }
  -1
}

-- Take out the pairings of one Garden: all of them, the first of two or the
-- last of two.
type Which = enum#u32 Every#0 | Older#1 | Newer#2

fn remove id u64, which Which = {
  var left = buffer std.pair.LIMIT Entry
  let first = find id
  for i in 0..saved.entries.len {
    let e = saved.entries[i]
    let gone = e.id == id && (which == Every || which == Older && !last i || which == Newer && i != first)
    if !gone then push left e
  }
  saved.entries = left
}

-- The other end has the last secret too, so an earlier one is of no use.
fn proved id u64 = {
  let i = find id
  if i < 0 || last i then return
  remove id Older
  keep Unchanged
}

-- ---- Out ----

fn post kind byte, id u64, bytes str = {
  var letter = Letter { kind = kind, id = id, len = bytes.len }
  std.blit letter.bytes[0..bytes.len] bytes
  select {
    send letters letter _ => { }
    default => { }
  }
}

fn stuff packet ref buffer 4000 byte, b byte = {
  if b == FLAG || b == ESCAPE then {
    push packet ESCAPE
    push packet (b ^ 32)
  } else push packet b
}

-- Only the holder of the turn comes here. A frame can take several messages
-- of the port.
fn frame w ref Way, kind byte, id u64, body str -> bool = {
  var packet = buffer 4000 byte
  var head = arr HEAD byte
  head[0] = kind
  store head 1 id
  push packet FLAG
  for b in head { stuff (ref packet) b }
  for b in body {
    if packet.len > 3990 then {
      if !send w.out (copy packet[0..packet.len]) then return false
      trim packet
    }
    stuff (ref packet) b
  }
  push packet FLAG
  send w.out (copy packet[0..packet.len])
}

fn plain w ref Way, kind byte, id u64, body str -> bool = {
  let _ = recv w.take
  let ok = frame w kind id body
  let _ = send w.give true
  ok
}

-- A record is made only once it can go, and only for the connection that it
-- was meant for. One of a project also needs its transport's turn to be on.
fn sealed w ref Way, id u64, i int, turn int, body str -> bool = {
  let _ = recv w.take
  var record = arr FRAME byte
  let n = body.len + std.pair.FRAME
  var ok = live.id == id && live.kept && (i < 0 || tracks[i].turn == turn)
  if ok then ok = std.pair.say (ref live.p) body record[0..n]
  if ok then {
    spoke = monotime ()
    ok = frame w SAY id record[0..n]
  }
  let _ = send w.give true
  ok
}

fn speak spoken rchan int, written rchan Letter, way Way = {
  var w = way
  var mail = Mail { written }
  loop {
    select {
      recv mail.written letter => if let l = letter then {
        if !plain (ref w) l.kind l.id l.bytes[0..l.len] then return
      } else return
      recv spoken more => {
        if let _ = more then { } else return
        if !settle (ref mail) (ref w) then return
      }
    }
  }
}

type Mail = rec written rchan Letter

-- What the handshake says goes before anything sealed under its keys.
fn settle mail ref Mail, w ref Way -> bool = {
  loop {
    select {
      recv mail.written letter => if let l = letter then {
        if !plain w l.kind l.id l.bytes[0..l.len] then return false
      } else return false
      default => break
    }
  }
  if owecall then {
    owecall = false
    if fresh.p.stage == std.pair.CALLING then {
      var meet = arr 1 byte
      if fresh.meet then meet[0] = 1
      if !plain w CALL fresh.id meet then return false
    }
  }
  if owename then {
    owename = false
    if willing () then { if !plain w NAMED 0 name then return false }
  }
  if owelist then {
    owelist = false
    let id = live.id
    if id != 0 then {
      let body = list ()
      let _ = sealed w id (-1) 0 body[0..body.len]
    }
  }
  if oweping then {
    oweping = false
    let _ = sealed w live.id (-1) 0 (arr 1 byte)
  }
  true
}

-- What live may have. A project that is not shared with it is never named, and
-- leaves no gap.
fn list -> buffer byte = {
  var offers = arr projects.LIMIT Offer
  var n = 0
  for i in 0..tracks.len {
    if has tracks[i].who live.friend then {
      offers[n] = tracks[i].offer
      n = n + 1
    }
  }
  var body = buffer byte
  push body LIST
  for b in encode offers { push body b }
  body
}

fn has who Who, id u64 -> bool = {
  if id == 0 then return false
  for w in who { if w == id then return true }
  false
}

-- ---- In ----

fn sort bytes str = {
  for b in bytes {
    if b == FLAG then {
      if note.len >= HEAD && !skipping then letter ()
      trim note
      escaped = false
      skipping = false
      continue
    }
    if skipping then continue
    if b == ESCAPE then {
      escaped = true
      continue
    }
    if note.len == FRAME then {
      skipping = true
      continue
    }
    push note (if escaped then b ^ 32 else b)
    escaped = false
  }
}

fn letter = {
  let id = load u64 note 1
  let n = note.len
  match note[0] {
    CALL => if n == HEAD + 1 && id != 0 && id != fresh.id && id != live.id then {
      asked = id
      askedmeet = note[HEAD] == 1
    }
    SAY => {
      if id == 0 then return
      if id == fresh.id then said () else if id == live.id then told ()
    }
    NAMED => if willing () && n > HEAD && n <= HEAD + NICK && decent note[HEAD..n] then {
      let new = there.len == 0
      trim there
      for b in note[HEAD..n] { push there b }
      thereuntil = monotime () + 3 * HERE
      if new then show ()
    }
    BYE => {
      if id == 0 then return
      if id == fresh.id then over Ended false else if id == live.id then part ()
    }
    _ => { }
  }
}

fn decent text str -> bool = {
  for b in text { if b < 32 || b > 126 then return false }
  true
}

-- Whether a person here waits to meet somebody.
fn willing -> bool = (page == Waiting || page == Calling) && tries < TRIES

-- Somebody may know the symbols of this meeting, so no other may take its place.
fn held -> bool = fresh.id != 0 && fresh.meet && fresh.p.stage != std.pair.CALLING && fresh.p.stage != std.pair.COMMITTED

-- If both ends call at once, a person's call goes before one that nobody
-- pressed for, and then the lower number. Ours may have been lost, so it goes
-- out again.
fn called = {
  use std.pair
  let id = asked
  let meet = askedmeet
  asked = 0
  if held () || (if meet then !willing () else saved.entries.len == 0) then return
  if fresh.id != 0 && fresh.meet && !meet || fresh.p.stage == pair.CALLING && fresh.meet == meet && fresh.id < id then {
    owecall = true
    ring SPEAK
    return
  }
  fresh = Conn { id = id, called = true, meet = meet, until = monotime () + ANSWER }
  if meet then why = Fine
  if !pair.listen (ref fresh.p) reply[0..pair.COMMIT] then return over Ended false
  post SAY id reply[0..pair.COMMIT]
  ring CLOCK
}

fn call meet bool = {
  var id = arr 8 byte
  if !randombytes id then return
  fresh = Conn { id = load u64 id 0 | 1, meet = meet, until = monotime () + (if meet then ANSWER else wait) }
  if !std.pair.call (ref fresh.p) meet then return over Ended false
  owecall = true
  ring SPEAK
}

-- What this end may prove. Until the vault has everything that is nothing. The
-- other end would forget the secret before a new one, which this end may have to
-- go back to. A meeting needs none of them.
fn proven -> slice std.pair.Pairing = keys[0..(if dirty || saving then 0 else saved.entries.len)]

-- The other end can know the symbols from here on.
fn said = {
  use std.pair
  let ok = pair.take (ref fresh.p) (proven ()) (willing ()) note[HEAD..note.len] reply
  if fresh.called && ok then fresh.meet = fresh.p.shown
  if !fresh.counted && (fresh.p.shown || fresh.meet && fresh.p.stage == pair.ANSWERED) then {
    fresh.counted = true
    tries = tries + 1
  }
  if !ok then return over Ended true
  if fresh.p.reply > 0 then post SAY fresh.id reply[0..fresh.p.reply]
  fresh.until = monotime () + (if fresh.p.stage == pair.ASKING then COMPARE else ANSWER)
  if fresh.p.stage == pair.READY then return ready ()
  if fresh.p.stage == pair.ASKING && page != Pressed && page != Compare then page = Compare
  show ()
}

-- The handshake is over without a connection. Say so to the other end if it
-- should not have to wait. A call that came in and got nowhere is no news to
-- the person here. If the person has seen symbols, no others may come before a
-- press. Somebody could end a meeting and put another in its place while a hand
-- is on its way to They Match.
fn over reason Why, bye bool = {
  if bye then post BYE fresh.id ""
  let counted = fresh.counted
  std.pair.forget (ref fresh.p)
  fresh = Conn { }
  let seen = page == Compare || page == Pressed
  if seen || page == Calling || page == Waiting && counted then {
    why = reason
    page = if seen then Stopped else Waiting
    if tries >= TRIES then {
      why = TooMany
      page = Closed
    }
  }
  show ()
}

-- Both ends are sure of each other. A connection that was there before is over.
fn ready = {
  let made = std.pair.pairing (ref fresh.p)
  for i in 0..tracks.len { halt i }
  theirs = arr projects.LIMIT Offer
  answered = false
  live = fresh
  live.heard = monotime ()
  live.counted = false
  live.newest = true
  fresh = Conn { }
  if let pairing = made then {
    live.friend = add pairing
    met = live.friend
    page = Met
    why = Fine
    keep Unkept
  } else {
    let who = live.p.who
    live.friend = saved.entries[who].id
    live.newest = last who
    confirm ()
    if live.newest then proved live.friend
  }
  show ()
}

fn last i int -> bool = {
  for k in i + 1..saved.entries.len {
    if saved.entries[k].id == saved.entries[i].id then return false
  }
  true
}

-- Pairing again adds a second secret beside the first (docs/pairing.md).
fn add pairing std.pair.Pairing -> u64 = {
  var e = Entry { id = again, secret = pairing.secret, side = pairing.side }
  let old = if again != 0 then find again else -1
  if old >= 0 then {
    e.name = saved.entries[old].name
    remove again Newer
  } else {
    var id = arr 8 byte
    let _ = randombytes id
    e.id = load u64 id 0 | 1
    for b in if there.len > 0 then there[0..there.len] else "Another Garden" { push e.name b }
  }
  push saved.entries e
  e.id
}

-- ---- A Garden that proved itself ----

-- Whoever stole the first of two secrets must not undo the second.
fn told = {
  if !std.pair.take (ref live.p) keys[0..0] false note[HEAD..note.len] reply then return part ()
  live.heard = monotime ()
  if !live.p.data then return
  if !live.counted then {
    live.counted = true
    if live.newest then proved live.friend
  }
  let end = note.len - 16
  let body = note[HEAD + 1..end]
  if body.len == 0 then return
  if body[0] == LIST then {
    if let named = decode Offers body[1..body.len] then {
      theirs = named
      answered = true
      arrange ()
      show ()
    }
    return
  }
  if body[0] != PROJECT || body.len < 17 then return
  for i in 0..tracks.len {
    if std.ap.equal tracks[i].offer.filesystem body[1..17] then deliver i body[17..body.len]
  }
}

-- A project whose cell takes nothing for a while also holds up the others.
fn deliver i int, bytes str = {
  let o = ref tracks[i]
  let held = o.tx
  if let tx = held then {
    o.tx = Some (clone tx)
    let _ = send tx (copy bytes)
  }
}

-- The connection is over. Look for its Garden again at once.
fn part = {
  for i in 0..tracks.len { halt i }
  std.pair.forget (ref live.p)
  live = Conn { }
  theirs = arr projects.LIMIT Offer
  answered = false
  wait = 1sec
  callat = monotime ()
  show ()
}

fn halt i int = {
  tracks[i].turn = tracks[i].turn + 1
  tracks[i].running = None
  tracks[i].tx = None
}

-- A project has a transport while both ends share it with each other.
fn arrange = {
  for i in 0..tracks.len {
    let t = ref tracks[i]
    var want = live.id != 0 && live.kept && has t.who live.friend
    if want then {
      want = false
      for o in theirs { if std.ap.equal o.filesystem t.offer.filesystem then want = true }
    }
    var going = false
    let held = t.running
    if let running = held then {
      t.running = Some running
      going = true
    }
    if going && !want then halt i
    if want && !going then {
      t.turn = t.turn + 1
      t.running = Some (spawn coro tend i t.turn live.id)
    }
  }
}

-- One project's transport, between this cell and the project's own.
type Wire = rec port fs.transport.Link, project fs.transport.Link

fn transport w Wire = fs.transport.run fs.transport.Link { clone w.port.tx, clone w.port.rx } fs.transport.Link { clone w.project.tx, clone w.project.rx } fs.transport.SHARED

-- A transport ends when its project's cell or it fails. Try another while
-- the project is there, which can have a new cell by then. Dropping this task
-- ends its transport, but not a coroutine that sleeps, so every wait is followed
-- by a look at turn.
fn tend i int, turn int, id u64 -> int = {
  while tracks[i].turn == turn {
    let tx, inbox = channel arr byte 16
    let outbox, sent = channel arr byte 4
    let asks, asked = channel arr byte 4
    let answers, answered = channel arr byte 4
    let there = hand i fs.peer.Ends { asked, answers }
    if tracks[i].turn != turn then return 0
    if there then {
      tracks[i].tx = Some tx
      select { send tracks[i].cargo Cargo { sent, id, turn } _ => { } }
      let child = spawn cell transport Wire { fs.transport.Link { outbox, inbox }, fs.transport.Link { asks, answered } }
      if let running = child then { let _ = await running }
      if tracks[i].turn != turn then return 0
      tracks[i].tx = None
    }
    let again = monotime () + 1sec
    select { until again => { } }
  }
  0
}

fn hand i int, ends fs.peer.Ends -> bool = {
  let t = ref tracks[i]
  let held = t.volume
  if let volume = held then {
    t.volume = Some (clone volume)
    return send volume ends
  }
  false
}

-- What one transport says, on the connection it was started for.
type Cargo = rec sent rchan arr byte, id u64, turn int

-- A canceled coroutine could stop in the middle of a frame, so this one stays
-- as long as the port and takes the transports in turn.
fn carry i int, loads rchan Cargo, way Way -> int = {
  var w = way
  for load in loads {
    let c = load
    for bytes in c.sent {
      if tracks[i].turn != c.turn || bytes.len > fs.transport.ROOM then break
      var body = buffer CARGO byte
      push body PROJECT
      for b in tracks[i].offer.filesystem { push body b }
      for b in bytes { push body b }
      if !sealed (ref w) c.id i c.turn body[0..body.len] then break
    }
  }
  0
}

-- ---- Time ----

fn sooner a MonoTime, b MonoTime -> MonoTime = if b < a then b else a

fn clock ticks rchan int = {
  loop {
    let next = due (monotime ())
    select {
      until next => { }
      recv ticks more => if let _ = more then { } else return
    }
  }
}

fn due now MonoTime -> MonoTime = {
  var next = now + 3600sec
  if fresh.id != 0 then {
    if now >= fresh.until then over (if fresh.p.stage == std.pair.CALLING then Silent else Ended) fresh.meet else next = sooner next fresh.until
  }
  if live.id != 0 then {
    if now >= live.heard + SILENCE then part () else {
      next = sooner next (live.heard + SILENCE)
      if now >= spoke + PING then {
        spoke = now
        oweping = true
        ring SPEAK
      }
      next = sooner next (spoke + PING)
    }
  }
  if willing () then {
    if fresh.id == 0 && now >= pageuntil then {
      page = Closed
      ring TELL
    }
    if now >= hereat then {
      hereat = now + HERE
      owename = true
      ring SPEAK
    }
    next = sooner next hereat
    if there.len > 0 then {
      if now >= thereuntil then {
        trim there
        ring TELL
      } else next = sooner next thereuntil
    }
  }
  if safe == Kept && live.id == 0 && fresh.id == 0 && saved.entries.len > 0 then {
    if now >= callat then {
      call false
      callat = now + wait
      if wait < AGAIN then wait = 2 * wait
    }
    next = sooner next callat
  }
  next
}

-- ---- What a person asks for ----

fn obey orders rchan Order = {
  for order in orders {
    var o = order
    match o.act {
      Carry => change (ref o)
      Enter => enter o.friend
      Leave => leave ()
      Choose => if willing () && !held () && there.len > 0 then {
        why = Fine
        page = Calling
        call true
      }
      Match => agree o.symbols
      Differ => if held () then over Ended true
      Rename => if find o.friend >= 0 then {
        for i in 0..saved.entries.len {
          if saved.entries[i].id == o.friend then saved.entries[i].name = o.name
        }
        if page == Met && met == o.friend then page = Closed
        why = Fine
        keep Unchanged
      }
      Forget => if find o.friend >= 0 then {
        remove o.friend Every
        why = Fine
        if live.id != 0 && live.friend == o.friend then {
          post BYE live.id ""
          part ()
        }
        keep Unforgotten
      }
      Look => if page == Stopped then {
        page = Waiting
        why = Fine
        hereat = monotime ()
        pageuntil = hereat + OPENED
      }
    }
    show ()
  }
}

-- The next secret takes the place of one that has not worked.
fn enter friend u64 = {
  if safe != Kept || page != Closed && page != Met then return
  var full = saved.entries.len
  let old = find friend
  if old >= 0 && !last old then full = full - 1
  why = Fine
  if full >= std.pair.LIMIT then {
    why = NoRoom
    page = Closed
    return
  }
  page = Waiting
  tries = 0
  again = friend
  met = 0
  trim there
  invent ()
  hereat = monotime ()
  pageuntil = hereat + OPENED
}

fn leave = {
  if fresh.id != 0 && fresh.meet then {
    page = Closed
    over Fine true
  }
  page = Closed
  why = Fine
  met = 0
  trim there
}

-- The symbols are those on the page at the press. No others can have been there
-- before them without a press on Look (over).
fn agree symbols arr 4 byte = {
  use std.pair
  if fresh.p.stage != pair.ASKING || page != Compare || !std.ap.equal symbols fresh.p.symbols then return
  var out = arr pair.FRAME byte
  if !pair.approve (ref fresh.p) out then return over Ended true
  page = Pressed
  post SAY fresh.id out
  if fresh.p.stage == pair.READY then ready ()
}

-- Say who has a project. Whoever loses it loses it at once. A Garden that this
-- does not concern must not notice it.
fn change o ref Order = {
  var i = -1
  for k in 0..tracks.len {
    if std.ap.equal tracks[k].offer.filesystem o.offer.filesystem then i = k
    if i < 0 && std.ap.equal tracks[k].offer.filesystem (arr 16 byte) then i = k
  }
  if i < 0 then return
  let before = list ()
  let t = ref tracks[i]
  t.offer = o.offer
  t.who = o.who
  t.volume = o.volume
  arrange ()
  if live.id != 0 && !std.ap.equal before (list ()) then {
    owelist = true
    ring SPEAK
  }
}

-- ---- Made-up names ----

fn invent = {
  var random = arr 2 byte
  let _ = randombytes random
  trim name
  for b in color (int random[0] % 16) { push name b }
  push name 32
  for b in bird (int random[1] % 16) { push name b }
}

fn color i int -> str = match i {
  0 => "Blue"
  1 => "Green"
  2 => "Red"
  3 => "Golden"
  4 => "Silver"
  5 => "White"
  6 => "Black"
  7 => "Purple"
  8 => "Orange"
  9 => "Pink"
  10 => "Brown"
  11 => "Gray"
  12 => "Yellow"
  13 => "Copper"
  14 => "Violet"
  _ => "Amber"
}

fn bird i int -> str = match i {
  0 => "Heron"
  1 => "Owl"
  2 => "Robin"
  3 => "Falcon"
  4 => "Swan"
  5 => "Wren"
  6 => "Crane"
  7 => "Finch"
  8 => "Raven"
  9 => "Puffin"
  10 => "Magpie"
  11 => "Pelican"
  12 => "Sparrow"
  13 => "Kestrel"
  14 => "Stork"
  _ => "Lark"
}

-- ---- In Home ----

global orders opt wchan Order
global heard opt rchan News
global cell opt cell

type Port = rec out opt std.gateway.Peer, pairs opt std.gateway.Peer

-- The port, for as long as Home runs, and whether that cell runs.
global given Port

global linked bool

-- What the cell said last.
global news News

-- The cell is not there while init waits for a build, or when it ended.
fn missing -> bool = if given.out then !linked else false

fn secrets -> opt wchan arr byte, opt rchan arr byte = {
  let g = ref given
  let pairs = g.pairs
  if let p = pairs then {
    g.pairs = Some std.gateway.Peer { clone p.out, clone p.inbox }
    return Some (clone p.out), Some (clone p.inbox)
  }
  None, None
}

fn start -> bool = {
  let g = ref given
  let port = g.out
  let safeout, safein = secrets ()
  if let p = port then {
    g.out = Some std.gateway.Peer { clone p.out, clone p.inbox }
    let tx, asks = channel Order 16
    let said, rx = channel News 1
    let give, link = channel Start 1
    let _, none = channel projects.Start 1
    let _ = send give Start { p, safeout, safein, asks, said }
    if let child = spawn prog projects.main projects.Job { none, link } then {
      cell = Some child
      linked = true
      orders = Some tx
      heard = Some rx
    }
  }
  linked
}

-- With no cell nothing is carried, so nobody has anything.
fn put order Order -> bool = {
  if !linked then return false
  select {
    send orders order ok => ok
    default => false
  }
}

-- A cell that hears nothing any more must not go on with old orders.
fn stop = take None

fn take message opt News = {
  std.ui.again ()
  if let latest = message then {
    news = latest
    return
  }
  news = News { }
  linked = false
  cell = None
  heard = None
  orders = None
  projects.soon projects.AGAIN
}

fn friend id u64 -> int = {
  for i in 0..news.friends.len { if news.friends[i].id == id then return i }
  -1
}

-- Whether that Garden is here now and does not have this project.
fn absent id arr 16 byte, who u64 -> bool = {
  if news.live != who || !news.answered then return false
  for o in news.offers { if std.ap.equal o.filesystem id then return false }
  true
}
