-- K4. One peer, one turn at a time. Bedrock enforces writer exclusion
-- when the direct path maps a store. All other sessions read snapshots.
type Id = arr 16 byte

type Hash = arr 32 byte

type Store = rec
  live bool,
  id Id,
  seen bool,
  generation opt u64,
  tree bool,
  root Hash,
  hinted Hash,
  remote Hash,
  pulled Hash,
  known bool,
  synced bool,
  want bool,
  absent bool

type Owner = rec
  live bool,
  cell u32,
  id Id,
  batch opt cap Memory,
  port opt cap Mailbox,
  tx opt wchan arr byte,
  rx opt rchan arr byte

-- Boot messages and Space records of cell/sys.h.
const EXITED u32 = 5

const INSTANCE u32 = 7
const PEER u32 = 9
const OWNER u32 = 10
const REPLACE u32 = 1

-- NEW, DELETING or PRIVATE
const EXCLUDED u32 = 0x16

const ARM_SPACES u64 = 1
const LIMIT int = 64

global stores arr LIMIT Store
global owners arr LIMIT Owner

type Handles = rec instance opt cap Instance, peer opt wchan arr byte

global handles Handles
global page arr 32768 byte
global identity Id
global incoming arr std.kvts.FRAME_MAX byte
global outgoing arr std.kvts.FRAME_MAX byte
global have int

const HELLO u16 = 100
const OPEN u16 = 101
const HAVE u16 = 102
const NONE u16 = 103
const OVER u16 = 104
const CHANGED u16 = 105

type Turn = enum#u32 Idle#0 | Mine#1 | Theirs#2
type Work = enum#u32 Free#0 | Opening#1 | Pulling#2 | Serving#3

global turn Turn
global work Work
global heard bool
global lead bool
global wanted bool
global cursor int
global active int
global target Hash
global started int
global frames int
global bytes int
global failed bool
global declined bool

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn short data str -> arr 16 byte = {
  var result = arr 16 byte
  for i in 0..8 {
    result[i * 2] = "0123456789abcdef"[int (data[i] >> 4)]
    result[i * 2 + 1] = "0123456789abcdef"[int (data[i] & 15)]
  }
  result
}

fn refuse why str = {
  print "replicator: " why "\n"
  failed = true
}

fn takepeer h ref Handles -> opt wchan arr byte = h.peer

fn emit data str = {
  if failed then return
  var tx = try takepeer (ref handles)
  if account then {
    if data.len > 4000 then {
      if !large tx data then refuse "large frame send failed"
    } else if std.mailbox.submit tx data < 0 then refuse "peer send failed"
  } else {
    var pos = 0
    while pos < data.len {
      var end = pos + 4000
      if end > data.len then end = data.len
      if !send tx (copy data[pos..end]) then {
        refuse "peer send failed"
        break
      }
      pos = end
    }
  }
  handles.peer = Some tx
}

fn sendframe kind u16, payload str = {
  var buf = arr 56 byte
  store buf 0 (u32 (payload.len + 8))
  store buf 4 kind
  std.blit buf[8..8 + payload.len] payload
  emit buf[0..8 + payload.len]
}

fn find id str -> int = {
  for i in 0..LIMIT { if stores[i].live && same id stores[i].id then return i }
  -1
}

fn ownerof id str -> int = {
  for i in 0..LIMIT { if owners[i].live && same owners[i].id id then return i }
  -1
}

-- Each paired hint makes the leader run a round. Until the peer's
-- next OVER, keep later roots in the table instead of filling AP's
-- Channel. A Retry can require another hint even for the same root.
fn hint i int, repeat bool = {
  if !repeat && same stores[i].root stores[i].hinted then return
  if account then {
    if admission.notice != Clear then {
      admission.notice = Again
      return
    }
    admission.notice = Sent
  }
  stores[i].hinted = stores[i].root
  var data = arr 48 byte
  store data 0 stores[i].id
  store data 16 stores[i].root
  sendframe CHANGED data
}

-- A raw follower hints immediately to wake an idle leader. An unknown
-- store gets no reply, so later hints must not wait for one.
fn changed i int = {
  wanted = true
  if account || !lead then hint i false
}

fn update i int, root Hash, initial bool -> bool = {
  if stores[i].tree && same stores[i].root root then return false
  if !stores[i].tree then {
    stores[i].tree = true
    stores[i].want = true
    let label = short stores[i].id
    let digest = short root
    if initial then print "replicator: store " label[0..16] " is a tree, root " digest[0..16] "\n" else print "replicator: store " label[0..16] " is a tree now\n"
  }
  stores[i].root = root
  true
}

-- An unfinished exchange still names its slot after retirement.
fn slot -> int = {
  for i in 0..LIMIT { if !stores[i].live && (work == Free || i != active) then return i }
  -1
}

global aftersession bool
global retryread bool

-- Cache only the generation we read. Zero is a valid first generation.
-- Wait for the final owner ACK before comparing the merged result.
-- Echo no hint for an exact match. Include any concurrent local edits.
fn discover i int, generation u64 = {
  stores[i].seen = true
  var initial = true
  if let last = stores[i].generation then {
    if last == generation then return
    initial = false
  }
  if work == Pulling && active == i && owner >= 0 then {
    aftersession = true
    return
  }
  var root = arr 32 byte
  let r, actual = std.replica.root stores[i].id root
  if r < 0 then {
    retryread = true
    return
  }
  stores[i].generation = Some actual
  if r == 0 then {
    stores[i].tree = false
    return
  }
  if !update i root initial || !heard then return
  if stores[i].synced && same root stores[i].pulled then stores[i].hinted = root else changed i
}

-- Consume the wake before arming page zero. A publication behind the
-- cursor now queues another pass. Match by ID, never by row.
-- A slot may have been freed only at the end of the pass.
fn spaces h ref Handles, arm bool = {
  let capslot = h.instance
  var grant = try capslot
  for pass in 0..2 {
    var full = false
    retryread = false
    var start = u64 0
    var flags = if arm && pass == 0 then ARM_SPACES else u64 0
    while start <= 0xffffffff {
      let n = std.instance.inspect grant std.instance.SPACES start flags page
      flags = 0
      assert n >= 0
      if n == 0 then break
      for row in 0..n {
        let p = row * 64
        start = u64 (load u32 page (p + 36)) + 1
        if load u32 page (p + 32) & EXCLUDED != 0 then continue
        var i = find page[p..p + 16]
        if i < 0 then {
          i = slot ()
          if i < 0 then {
            full = true
            continue
          }
          stores[i] = Store { live = true }
          std.blit stores[i].id page[p..p + 16]
        }
        discover i (load u64 page (p + 24))
      }
    }
    for i in 0..LIMIT {
      if !stores[i].seen then stores[i].live = false
      stores[i].seen = false
    }
    if !full || slot () < 0 then {
      if full then print "replicator: the table of stores is full\n"
      if work != Free && (retryread || full && !stores[active].live) then aftersession = true
      break
    }
  }
  h.instance = Some grant
}

-- One batch is owned by the receiver until ACK. A leaf which did not
-- fit stays in outgoing until the batch is free.
const BATCH int = 2097152

global count int
global used int
global pending int
global waiting bool
global finished bool
global winners int
global applied int
global owner int
global ownercell u32
global lost bool

-- Keep idle owners as Mailbox grants. Only the active session
-- needs a G channel record, even at the 64-owner limit.
-- A replaced reader may still hold the old bytes, even after EOF.
-- Allocate lazily, and reuse only within this binding after ACK.
-- An ACK with attachments must wake the waiter on rejection.
fn helloowner dest ref Owner -> bool = {
  if let heldport = dest.port then {
    var port = heldport
    let duplicate = std.mailbox.duplicate port
    dest.port = Some port
    if let endpointcopy = duplicate then {
      let tx, rx = std.mailbox.open endpointcopy
      var input = rx
      if !std.mailbox.valid input then return false
      dest.tx = Some tx
      dest.rx = Some input
    } else return false
  }
  if dest.batch then return true
  if let gift = memcreate BATCH then {
    var mem = gift
    var msg = arr 32 byte
    store msg 0 (u32 1)
    let sender = dest.tx
    var tx = try sender
    let ok = std.mailbox.share tx msg mem >= 0
    dest.tx = Some tx
    if ok then dest.batch = Some mem
    return ok
  }
  false
}

fn apply dest ref Owner = {
  var msg = arr 32 byte
  store msg 0 (u32 2)
  store msg 4 (u32 count)
  store msg 8 used
  let sender = dest.tx
  let tx = try sender
  waiting = sendraw tx msg None
  dest.tx = Some tx
  if !waiting then { if account then failed = true else lost = true }
}

fn append h ref Owner, n int = {
  let held = h.batch
  let mem = try held
  if let dst = map mem then {
    std.blit dst[used..used + n] outgoing[0..n]
    used = used + n
    count = count + 1
  } else lost = true
  h.batch = Some mem
}

-- A direct commit needs no hint of its own. Keep any local
-- change waiting for the leader's next turn.
fn complete result int = {
  if !account && work == Pulling && owner >= 0 then {
    owners[owner].tx = None
    owners[owner].rx = None
  }
  let id = short stores[active].id
  let elapsed = (cpuTicks () - started) * 1000000 / cpuHz ()
  if work == Serving then {
    print "replicator: served " frames " frames, " bytes " bytes\n"
  } else if result < 0 || lost || applied < 0 then {
    stores[active].want = true
    if result < 0 then {
      print "replicator: pull failed, error " result ", kept for the next change\n"
    } else print "replicator: pull failed, kept for the next change\n"
  } else {
    stores[active].synced = true
    stores[active].pulled = target
    stores[active].want = !same target stores[active].remote
    if owner >= 0 then {
      print "replicator: pulled " result " entries of " id[0..16] " through cell " ownercell ", " applied " applied there, in " frames " frames, " bytes " bytes, " elapsed " us from OPEN to the last ACK\n"
    } else {
      let quiet = !stores[active].tree || same stores[active].root stores[active].hinted
      stores[active].tree = true
      std.blit stores[active].root outgoing[0..32]
      if quiet then stores[active].hinted = stores[active].root
      let digest = short stores[active].root
      print "replicator: pulled " result " entries of " id[0..16] " in " frames " frames, " bytes " bytes, root " digest[0..16] ", " elapsed " us from OPEN to the commit\n"
    }
  }
  work = Free
}

fn drain = {
  while !waiting && !failed {
    use std.kvts
    if finished then {
      complete winners
      return
    }
    if pending > 0 then {
      if !lost then append (ref owners[owner]) pending
      pending = 0
    }
    let tag, n = kvts.next outgoing
    match tag {
      kvts.INPUT => return
      kvts.OUTPUT => {
        if work == Serving then {
          declined = n > 8 && load u16 outgoing 4 == 2 && outgoing[8] == 4
          frames = frames + 1
          bytes = bytes + n
        }
        emit outgoing[0..n]
      }
      kvts.LEAF => {
        if lost then continue
        if admission.stale then {
          pending = n
          return
        }
        if used + n > BATCH then {
          pending = n
          apply (ref owners[owner])
        } else append (ref owners[owner]) n
      }
      kvts.DONE => {
        finished = true
        winners = n
        if work == Pulling && !lost && count > 0 then apply (ref owners[owner])
      }
      _ => {
        if account then failed = true
        complete tag
        return
      }
    }
  }
}

-- Only a valid ACK releases the bytes. A late ACK on a broken
-- binding must never be mistaken for the reply to another batch.
fn ack data str = {
  if !account && (data.len != 32 || load u32 data 0 != 3 || load u32 data 4 > 1 || load u64 data 8 != 0 || load int data 16 > count) then {
    ownerended owner
    return
  }
  let n = load int data 16
  if n < 0 then {
    applied = n
    print "replicator: cell " ownercell " refused a batch, error " n "\n"
  } else if applied >= 0 && n <= count then applied = applied + n else if n > count then lost = true
  waiting = false
  used = 0
  count = 0
  drain ()
}

-- Detach before reusing the slot. Drain the old exchange to its
-- normal boundary, discarding winners and leaving the root wanted.
fn ownerended k int = {
  let i = find owners[k].id
  if i >= 0 && stores[i].want then wanted = true
  owners[k] = Owner { }
  if owner != k || work != Pulling then return
  owner = -1
  lost = true
  if waiting then {
    waiting = false
    drain ()
  }
}

-- Only the current pull opens an ordinary G reader. Poll the other
-- counted mailboxes once per sweep with no standing receive credit.
-- No owner message is valid before APPLY or after its one ACK.
fn idle dest ref Owner -> bool = {
  let held = dest.port
  var port = try held
  var buf = arr 32 byte
  let n, _ = std.mailbox.read port buf
  dest.port = Some port
  n == -7
}

global sweep opt MonoTime

fn reap = {
  var live = false
  for i in 0..LIMIT {
    if !owners[i].live then continue
    if waiting && owner == i || idle (ref owners[i]) then live = true else ownerended i
  }
  sweep = if live then Some (monotime () + 1sec) else None
}

fn register id Id, cell u32, flags u32, port cap Mailbox = {
  var k = ownerof id
  if k >= 0 then {
    if flags != REPLACE then {
      print "replicator: duplicate owner refused\n"
      return
    }
    ownerended k
  } else {
    for i in 0..LIMIT {
      if !owners[i].live then {
        k = i
        break
      }
    }
    if k < 0 then {
      print "replicator: the table of owners is full\n"
      return
    }
  }
  owners[k] = Owner { live = true, id = id, cell = cell, port = Some port }
  if sweep then { } else sweep = Some (monotime () + 1sec)
}

fn bootmessage msg std.replica.Boot = {
  var b = msg
  if b.kind == OWNER then {
    let flags = load u32 b.body 8
    if flags > REPLACE then return
    if let grant = b.grant then if let port = b.port then {
      if let id = std.replica.identify grant then {
        reap ()
        register id b.cell flags port
      } else print "replicator: invalid owner store\n"
    }
  } else if b.kind == EXITED then {
    reap ()
    print "replicator: cell " b.cell " ended; its stores may be pulled now\n"
    wanted = true
  } else return
  if retryread then spaces (ref handles) false
  for i in 0..LIMIT { if stores[i].live && stores[i].want then wanted = true }
}

-- Start a round only on a change. A refused pull stays wanted without
-- spinning. Choose the binding only when the peer answers HAVE.
-- KVTS already bounds replies to one request. Bound unsolicited
-- output in this direction too, so both writers can't fill up.
fn advance = {
  if aftersession && work == Free then {
    aftersession = false
    spaces (ref handles) false
  }
  if failed || !heard || work != Free || account && !admission.said then return
  if lead && turn == Idle && wanted then {
    wanted = false
    turn = Mine
    cursor = 0
    if !account then {
      for i in 0..LIMIT {
        if stores[i].live && stores[i].tree then hint i false
        if failed then return
      }
    }
  }
  if turn != Mine then return
  while cursor < LIMIT {
    let i = cursor
    cursor = cursor + 1
    if !stores[i].live || !stores[i].want || stores[i].absent || !stores[i].tree && !stores[i].known then continue
    if account && !stores[i].tree then continue
    lost = false
    active = i
    work = Opening
    started = cpuTicks ()
    sendframe OPEN stores[i].id
    return
  }
  if admission.full then {
    print "replicator: selected owner full; catch-up pending\n"
    admission.full = false
  }
  sendframe OVER ""
  turn = if lead then Theirs else Idle
}

fn session kind Work = {
  work = kind
  frames = 0
  bytes = 0
  pending = 0
  finished = false
  count = 0
  used = 0
  applied = 0
  waiting = false
}

-- SYS_E_BUSY, SYS_E_FULL and their KV counterparts.
fn temporary r int -> bool = r == -7 || r == -5 || r == -68 || r == -67

fn pull = {
  target = stores[active].remote
  owner = if account then 0 else ownerof stores[active].id
  if owner >= 0 then ownercell = owners[owner].cell
  var r = -7
  if !lost && stores[active].live then {
    if owner < 0 then r = std.kvts.pull stores[active].id else if stores[active].tree then r = snapshot (ref binding) stores[active].id true
  }
  if r < 0 then {
    sendframe 7 "\0\0"
    if temporary r then retrylater PULL_AGAIN else {
      stores[active].want = false
      stores[active].tree = false
    }
    print "replicator: pull refused, error " r "\n"
    work = Free
    return
  }
  session Pulling
  if owner >= 0 && !helloowner (ref owners[owner]) then {
    if account then failed = true else lost = true
  }
  drain ()
}

fn serve id str = {
  let i = find id
  if i < 0 || !stores[i].tree then {
    sendframe NONE ""
    return
  }
  let r = snapshot (ref binding) id false
  if r < 0 then {
    if temporary r then retrylater HINT_AGAIN
    sendframe NONE ""
    return
  }
  active = i
  admission.served = false
  session Serving
  sendframe HAVE ""
  drain ()
}

-- A hint can predate the snapshot. Record the ROOT we actually pull,
-- preserving a different hint that arrived after HAVE for another turn.
-- ROOT(REFUSED) is terminal at the server. Consume it as a peer
-- error locally so the engine cannot send ERROR into the next turn.
-- ROOT(SNAPSHOT) is followed by LEAVES in the same answer.
fn engine kind u16, data str = {
  if waiting || pending > 0 || work != Pulling && work != Serving then {
    refuse "unexpected engine frame"
    return
  }
  if work == Pulling then {
    frames = frames + 1
    bytes = bytes + data.len
  }
  let refused = kind == 2 && data.len > 8 && data[8] == 4
  if account && work == Serving then {
    if !admission.served && kind == 7 && load u16 data 8 == 0 then {
      std.kvts.cancel ()
      work = Free
      return
    }
    if kind != 7 && kind == 1 == admission.served then {
      refuse "out-of-turn paired request"
      return
    }
    if kind == 1 && data.len >= 20 && data[11] != 0 && load u64 data 12 == 0 then {
      refuse "uninitialized paired puller"
      return
    }
    admission.served = true
  }
  if !stores[active].live || work == Pulling && refused then {
    if work == Pulling && kind == 2 && data.len > 8 && data[8] == 3 then return
    if kind != 6 && kind != 7 && !refused then sendframe 7 "\0\0"
    var stop = arr 10 byte
    stop[0] = 10
    stop[4] = 7
    let _ = std.kvts.feed stop
  } else if std.kvts.feed data < 0 then {
    refuse "invalid engine frame"
    return
  } else if !account && work == Pulling && kind == 2 && data.len == 88 then {
    let unchanged = same target stores[active].remote
    std.blit target data[16..48]
    if unchanged then stores[active].remote = target
  }
  drain ()
}

-- Existing pullers can acknowledge ROOT(REFUSED) with ERROR(E_KEY).
fn sayhello version byte = {
  var hello = arr 18 byte
  store hello 0 identity
  hello[16] = version
  sendframe HELLO hello
}

fn rounds remote str = {
  for i in 0..16 {
    if identity[i] == remote[i] then continue
    lead = identity[i] < remote[i]
    break
  }
  if lead then print "replicator: the lower identity: leading the rounds\n" else print "replicator: the higher identity: following\n"
  wanted = true
  for i in 0..LIMIT {
    stores[i].want = stores[i].tree
    if !account && lead then stores[i].hinted = stores[i].root
  }
}

-- A follower can regain capacity without changing its root. Grant
-- it a turn even when we have nothing to pull. Repeats coalesce.
fn frame data str = {
  let kind = load u16 data 4
  let body = data[8..data.len]
  if declined && kind != CHANGED then {
    declined = false
    if kind == 7 && body.len == 2 && load u16 body 0 == 80 then return
  }
  if kind >= 1 && kind <= 8 then {
    engine kind data
    return
  }
  if kind == HELLO then {
    let version = if account then u16 2 else u16 1
    if heard || body.len != 18 || load u16 body 16 != version || same identity body[0..16] || account && !same admission.remote body[0..16] then {
      refuse "invalid HELLO"
      return
    }
    heard = true
    if !account || admission.said then rounds body[0..16]
  } else if !heard || account && !admission.said then refuse "frame before HELLO" else if kind == CHANGED && body.len == 48 then {
    let i = find body[0..16]
    if i < 0 then return
    std.blit stores[i].remote body[16..48]
    stores[i].known = true
    stores[i].absent = false
    stores[i].want = !stores[i].synced || !same stores[i].remote stores[i].pulled
    wanted = true
  } else if (kind == HAVE || kind == NONE) && body.len == 0 && work == Opening then {
    if kind == HAVE then pull () else {
      stores[active].absent = true
      stores[active].want = false
      work = Free
    }
  } else if work != Free || turn != (if lead then Theirs else Idle) then refuse "frame out of turn" else if kind == OPEN && body.len == 16 then serve body else if kind == OVER && body.len == 0 then {
    turn = if lead then Idle else Mine
    cursor = 0
    if account then {
      let again = admission.notice == Again
      admission.notice = Clear
      if again && stores[0].live then hint 0 true
    }
  } else refuse "invalid peer frame"
}

fn feed chunk str = {
  var pos = 0
  while pos < chunk.len && !failed {
    var end = 4
    if have >= 4 then {
      end = int (load u32 incoming 0)
      if end < 8 || end > incoming.len then {
        refuse "invalid frame size"
        return
      }
    }
    let n = if chunk.len - pos < end - have then chunk.len - pos else end - have
    std.blit incoming[have..have + n] chunk[pos..pos + n]
    pos = pos + n
    have = have + n
    if have == end && end > 4 then {
      have = 0
      frame incoming[0..end]
      advance ()
    }
  }
}

fn refresh initial bool -> int = {
  var root = arr 32 byte
  let r = selectedwatch (ref binding) root
  if r == -1 then stores[0].live = false
  if r <= 0 then return r
  if update 0 root initial then 1 else 0
}

fn revision = {
  if !stores[0].live then return
  let r = refresh false
  if temporary r then retrylater HINT_AGAIN
  if r > 0 && heard && admission.said then changed 0
}

fn reader src ref Owner -> opt rchan arr byte = {
  if let rx = src.rx then {
    let r = clone rx
    src.rx = Some rx
    return Some r
  }
  None
}

type Notice = enum#u32 Clear#0 | Sent#1 | Again#2

-- A Pair and a Select travel on independent mailboxes. A future Pair
-- may already have received HELLO while the old owner is going away.
type Admission = rec
  selected u64,
  generation u64,
  pair u64,
  logical Id,
  remote Id,
  notice Notice,
  said bool,
  stale bool,
  served bool,
  retry int,
  full bool,
  selectionclosed bool,
  controlclosed bool

type Binding = rec
  grant opt cap Space,
  selection opt rchan std.replica.Control,
  control opt rchan std.replica.Control,
  peerreader opt rchan std.mailbox.Packet,
  ownerreader opt rchan std.mailbox.Packet

global account bool
global admission Admission
global binding Binding

const SELECT u32 = 1
const PAIR u32 = 2
const END u32 = 3
const RETRY u32 = 4
const HINT_AGAIN int = 1
const PULL_AGAIN int = 2

fn large tx ref wchan arr byte, data str -> bool = {
  if let gift = memcreate ((data.len + 4095) / 4096 * 4096) then {
    var mem = gift
    var pos = 0
    while pos < data.len {
      let end = if data.len - pos > 65536 then pos + 65536 else data.len
      if !memwrite mem pos data[pos..end] then return false
      pos = end
    }
    var header = arr 4 byte
    store header 0 (u32 data.len)
    return std.mailbox.share tx header mem >= 0
  }
  false
}

fn selectedwatch b ref Binding, root view byte -> int = {
  let held = b.grant
  var space = try held
  let result = std.replica.selected space root
  b.grant = Some space
  result
}

fn snapshot b ref Binding, id str, collect bool -> int = {
  if !account then return std.kvts.snapshot id collect
  let held = b.grant
  var space = try held
  let result = std.kvts.selected space id collect
  b.grant = Some space
  result
}

fn retrylater what int = {
  if !account then return
  if admission.retry == 0 then {
    var tick = arr 1 byte
    tick[0] = 1
    emit tick
  }
  if admission.retry < what then admission.retry = what
}

fn retryround what int = {
  if !stores[0].live then return
  let r = refresh false
  if temporary r then retrylater what
  if r < 0 || !stores[0].tree || !heard || !admission.said then return
  if what == PULL_AGAIN then {
    stores[0].want = true
    stores[0].absent = false
  }
  hint 0 true
  wanted = true
}

fn endpair = {
  std.kvts.cancel ()
  std.replica.unwatch ()
  handles.peer = None
  binding.peerreader = None
  stores[0] = Store { }
  admission.generation = 0
  admission.stale = admission.stale || waiting
  admission.notice = Clear
  admission.retry = 0
  admission.full = false
  admission.said = false
  waiting = false
  pending = 0
  work = Free
  declined = false
  failed = false
  heard = false
  wanted = false
  lead = false
  turn = Idle
}

fn endselection = {
  if admission.generation <= admission.selected then endpair ()
  binding.grant = None
  binding.ownerreader = None
  owners[0] = Owner { }
  admission.stale = false
}

fn ready = {
  if admission.generation == 0 || !owners[0].live || admission.said then return
  if admission.generation < admission.selected then {
    endpair ()
    return
  }
  if admission.generation != admission.selected then return
  stores[0] = Store { live = true, id = admission.logical }
  if refresh true <= 0 then {
    endpair ()
    return
  }
  sayhello 2
  admission.said = true
  if heard then rounds admission.remote
}

-- Retiring a pair or owner drops its reader. No delivery from the old
-- binding can reach the next one, even for the same generation.
fn selectowner control std.replica.Control, generation u64 = {
  var msg = control
  if msg.kind == RETRY then {
    if generation == admission.selected && owners[0].live then retryround PULL_AGAIN
    return
  }
  if msg.kind != SELECT || generation < admission.selected then return
  let id = msg.body[8..24]
  if generation == admission.selected && !same id admission.logical then return
  if owners[0].live then endselection ()
  admission.selected = generation
  std.blit admission.logical id
  let grant = msg.grant
  let port = msg.port
  if let space = std.replica.restrict (try grant) then {
    binding.grant = Some space
    let tx, rx = std.mailbox.packets (try port)
    owners[0] = Owner { live = true, tx = Some tx }
    var reader = rx
    if std.mailbox.valid reader then binding.ownerreader = Some reader else {
      endselection ()
      return
    }
    ready ()
  } else endselection ()
}

fn pair control std.replica.Control, number u64 = {
  var msg = control
  if msg.kind == END then {
    if number == admission.pair then endpair ()
    return
  }
  if msg.kind != PAIR || number <= admission.pair || admission.selectionclosed then return
  let generation = load u64 msg.body 8
  if generation == 0 || generation < admission.selected then return
  endpair ()
  admission.pair = number
  let zero = arr 16 byte
  let local = msg.body[16..32]
  let remote = msg.body[32..48]
  if same local remote || same local zero || same remote zero then return
  std.blit identity local
  std.blit admission.remote remote
  admission.generation = generation
  let port = msg.port
  let tx, rx = std.mailbox.packets (try port)
  handles.peer = Some tx
  var reader = rx
  if std.mailbox.valid reader then binding.peerreader = Some reader else {
    endpair ()
    return
  }
  ready ()
}

fn controlmessage msg std.replica.Control, selection bool = {
  let generation = load u64 msg.body 0
  if msg.reserved != 0 || generation == 0 then return
  if selection then selectowner msg generation else pair msg generation
}

-- This ACK releases the bytes even if its error ends the Pair.
fn ownerpacket msg std.mailbox.Packet = {
  if msg.size != 32 || load u32 msg.bytes 0 != 3 || !waiting && !admission.stale then {
    endselection ()
    return
  }
  if msg.gift then {
    endselection ()
    return
  }
  if admission.stale then {
    admission.stale = false
    if work == Pulling && pending > 0 then drain ()
    return
  }
  waiting = false
  if load u32 msg.bytes 4 != 0 then {
    admission.full = true
    applied = -5
  }
  let n = load int msg.bytes 16
  if n < 0 then {
    if n != -5 && n != -67 then {
      endpair ()
      return
    }
    admission.full = true
    retrylater PULL_AGAIN
  }
  ack msg.bytes[0..32]
}

fn receivepacket packet std.mailbox.Packet -> bool = {
  var msg = packet
  var n = msg.size
  if let gift = msg.gift then {
    if n != 4 then return false
    n = int (load u32 msg.bytes 0)
    if n <= 4000 || n > incoming.len then return false
    var pos = 0
    while pos < n {
      let end = if n - pos > 65536 then pos + 65536 else n
      if !memread gift pos incoming[pos..end] then return false
      pos = end
    }
  } else {
    if n == 1 && msg.bytes[0] == 1 && admission.retry != 0 then {
      let what = admission.retry
      admission.retry = 0
      retryround what
      return true
    }
    std.blit incoming[0..n] msg.bytes[0..n]
  }
  if n < 8 || int (load u32 incoming 0) != n then return false
  let kind = load u16 incoming 4
  let flags = load u16 incoming 6
  if kind == 6 && n != 8 || kind == 7 && n != 10 then return false
  if flags != 0 && (flags != 1 || kind != 4 && kind != 5) then return false
  frame incoming[0..n]
  true
}

fn paired selection rchan std.replica.Control, control rchan std.replica.Control = {
  account = true
  binding.selection = Some selection
  binding.control = Some control
  let changes = std.replica.changes ()
  while !admission.controlclosed || !admission.selectionclosed {
    select {
      recv binding.selection msg => if let update = msg then controlmessage update true else {
        binding.selection = None
        admission.selectionclosed = true
        endselection ()
        endpair ()
      }
      recv binding.control msg => if let update = msg then controlmessage update false else {
        binding.control = None
        admission.controlclosed = true
        endpair ()
      }
      recv binding.ownerreader msg => if let data = msg then ownerpacket data else endselection ()
      recv binding.peerreader msg => if let data = msg then {
        if !receivepacket data then refuse "invalid paired frame"
      } else endpair ()
      recv changes wake => if try wake then revision ()
    }
    advance ()
    if failed then endpair ()
  }
}

fn main input rchan std.replica.Boot = {
  let boots = std.replica.adapt input
  var first = try recv boots
  if first.kind == 0 then {
    let selection = first.selection
    let control = first.pairs
    paired (try selection) (try control)
    return
  }
  if first.kind != PEER then return
  let port = first.port
  let tx, rx = std.mailbox.open (try port)
  handles.peer = Some tx
  var second = try recv boots
  if second.kind != INSTANCE then return
  handles.instance = second.instance
  print "replicator: the peer port and the Instance are held\n"
  let changes = std.replica.changes ()
  spaces (ref handles) true
  identity = std.instance.identity ()
  sayhello 1
  while !failed {
    if let due = sweep then { if monotime () >= due then reap () }
    let reply = if waiting then reader (ref owners[owner]) else None
    select {
      until sweep => reap ()
      recv boots msg => bootmessage (try msg)
      recv changes wake => if try wake then spaces (ref handles) true
      recv reply data => if let bytes = data then ack bytes else ownerended owner
      recv rx chunk => if let bytes = chunk then feed bytes else return
    }
    advance ()
  }
}
