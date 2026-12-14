-- K4. One peer, one turn at a time. Bedrock enforces writer exclusion
-- when the direct path maps a store. All other sessions read snapshots.
type Id = arr 16 byte

type Hash = arr 32 byte

type Store = rec
  live bool,
  id Id,
  tree bool,
  root Hash,
  hinted Hash,
  remote Hash,
  pulled Hash,
  known bool,
  synced bool,
  want bool,
  absent bool,
  object u32,
  holds int,
  owner int

type Owner = rec
  live bool,
  cell u32,
  hello bool,
  port opt cap Mailbox,
  tx opt wchan arr byte,
  rx opt rchan arr byte

-- Boot messages and Space records of cell/sys.h.
const EXITED u32 = 5

const INSTANCE u32 = 7
const PEER u32 = 9
const OWNER u32 = 10
const SPACE u32 = 3

-- NEW, DELETING or PRIVATE
const EXCLUDED u32 = 0x16

const LIMIT int = 64

global stores arr LIMIT Store
global owners arr LIMIT Owner

type Handles = rec instance opt cap Instance, peer opt wchan arr byte, batch opt cap Memory

global handles Handles
global myself u32
global page arr 16384 byte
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

fn copybytes dst view byte, src str = { for i in 0..src.len { dst[i] = src[i] } }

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
  copybytes buf[8..56] payload
  emit buf[0..8 + payload.len]
}

fn find id str -> int = {
  for i in 0..LIMIT { if stores[i].live && same id stores[i].id then return i }
  -1
}

fn ownerof cell u32 -> int = {
  for i in 0..LIMIT { if owners[i].live && owners[i].cell == cell then return i }
  -1
}

-- Each paired hint makes the leader run a round. Until the peer's
-- next OVER, keep later revisions in the watch instead of filling AP's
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

fn refresh i int, initial bool -> int = {
  var root = arr 32 byte
  let result = if account then selectedwatch (ref binding) root else std.replica.watch i stores[i].id root
  if result == -1 then stores[i].live = false
  if result <= 0 then return result
  if stores[i].tree && same stores[i].root root then return 0
  if !stores[i].tree then {
    stores[i].tree = true
    stores[i].want = true
    let label = short stores[i].id
    let digest = short root
    if initial then print "replicator: store " label[0..16] " is a tree, root " digest[0..16] "\n" else print "replicator: store " label[0..16] " is a tree now\n"
  }
  stores[i].root = root
  1
}

fn add id Id = {
  for i in 0..LIMIT {
    if stores[i].live || work != Free && i == active then continue
    stores[i] = Store { live = true, id = id }
    let rc = refresh i true
    if rc < 0 then {
      stores[i].live = false
      print "replicator: cannot watch store, error " rc "\n"
    } else if rc > 0 && heard && !account then changed i
    return
  }
  print "replicator: the table of stores is full\n"
}

fn inspect h ref Handles, what u32, which u64, offset u64 -> int = {
  let capslot = h.instance
  var grant = try capslot
  let n = std.instance.inspect grant what which offset page
  h.instance = Some grant
  assert n >= 0
  n
}

-- Join Space objects to capability tables. Subtract only our own
-- holdings. An in-flight grant still prevents a direct pull.
fn spaces discover bool = {
  var start = u64 0
  while start <= 0xffffffff {
    let n = inspect (ref handles) std.instance.SPACES start 0
    if n == 0 then break
    for row in 0..n {
      let p = row * 64
      start = u64 (load u32 page (p + 36)) + 1
      if load u32 page (p + 32) & EXCLUDED != 0 then continue
      let i = find page[p..p + 16]
      if discover && i < 0 then {
        var id = arr 16 byte
        copybytes id page[p..p + 16]
        add id
      } else if i >= 0 then {
        stores[i].object = load u32 page (p + 40)
        stores[i].holds = int (load u32 page (p + 44))
      }
    }
  }
}

fn capabilities cell u32, owner int = {
  var offset = u64 0
  while offset <= 65535 {
    let n = inspect (ref handles) std.instance.CAPS (u64 cell) offset
    if n == 0 then break
    for row in 0..n {
      let p = row * 48
      offset = u64 (load u32 page p) + 1
      if load u32 page (p + 4) != SPACE then continue
      let obj = load u32 page (p + 12)
      for i in 0..LIMIT {
        if !stores[i].live || stores[i].holds == 0 || stores[i].object != obj then continue
        if owner < 0 then stores[i].holds = stores[i].holds - 1 else {
          let old = stores[i].owner
          if old < 0 || cell < owners[old].cell then stores[i].owner = owner
        }
        break
      }
    }
  }
}

fn holders = {
  for i in 0..LIMIT {
    stores[i].holds = 0
    stores[i].owner = -1
  }
  spaces false
  capabilities myself (-1)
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
fn helloowner h ref Handles, dest ref Owner -> bool = {
  if let heldport = dest.port then {
    var port = heldport
    let duplicate = std.mailbox.duplicate port
    dest.port = Some port
    if let endpointcopy = duplicate then {
      let tx, rx = std.mailbox.open endpointcopy
      dest.tx = Some tx
      dest.rx = Some rx
    } else return false
  }
  if dest.hello then return true
  var held = h.batch
  if held then { } else held = memcreate BATCH
  if let gift = held then {
    var mem = gift
    var msg = arr 32 byte
    store msg 0 (u32 1)
    let sender = dest.tx
    var tx = try sender
    let ok = std.mailbox.share tx msg mem >= 0
    dest.tx = Some tx
    dest.hello = ok
    h.batch = Some mem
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

fn append h ref Handles, n int = {
  let held = h.batch
  let mem = try held
  if let dst = map mem then {
    copybytes dst[used..used + n] outgoing[0..n]
    used = used + n
    count = count + 1
  } else lost = true
  h.batch = Some mem
}

-- A direct commit needs no hint of its own. Keep any local
-- change waiting for the leader's next turn.
fn complete result int = {
  if !account && work == Pulling && owner >= 0 && owners[owner].cell == ownercell then {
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
      let quiet = same stores[active].root stores[active].hinted
      copybytes stores[active].root outgoing[0..32]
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
      if !lost then append (ref handles) pending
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
        } else append (ref handles) n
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

fn ack data str = {
  if data.len != 32 || load u32 data 0 != 3 then lost = true else {
    let n = load int data 16
    if n < 0 then {
      applied = n
      print "replicator: cell " ownercell " refused a batch, error " n "\n"
    } else if applied >= 0 && n <= count then applied = applied + n else if n > count then lost = true
  }
  waiting = false
  used = 0
  count = 0
  drain ()
}

fn ownerended k int = {
  owners[k] = Owner { }
  if owner != k || work != Opening && work != Pulling then return
  lost = true
  if waiting then {
    waiting = false
    drain ()
  }
}

fn bootmessage msg std.replica.Boot = {
  var b = msg
  let k = ownerof b.cell
  if k >= 0 then ownerended k
  if b.kind == OWNER then {
    var found = false
    for i in 0..LIMIT {
      if owners[i].live then continue
      owners[i] = Owner { live = true, cell = b.cell, port = b.port }
      found = true
      break
    }
    if !found then print "replicator: the table of owners is full\n"
  } else if b.kind == EXITED then {
    print "replicator: cell " b.cell " ended; its stores may be pulled now\n"
    wanted = true
  } else return
  spaces true
  if deferred != 0 then revision 0
  for i in 0..LIMIT { if stores[i].live && stores[i].want then wanted = true }
}

-- Start a round only on a change. A refused pull stays wanted without
-- spinning. Recheck holders after each session before choosing the next.
-- KVTS already bounds replies to one request. Bound unsolicited
-- output in this direction too, so both writers can't fill up.
fn advance = {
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
  var looked = false
  var checked = false
  while cursor < LIMIT {
    let i = cursor
    cursor = cursor + 1
    if !stores[i].live || !stores[i].want || stores[i].absent || !stores[i].tree && !stores[i].known then continue
    if !account && !looked then {
      holders ()
      looked = true
    }
    owner = -1
    if account then {
      if !stores[i].tree then continue
      owner = 0
      ownercell = 0
    } else if stores[i].holds > 0 then {
      if !checked then {
        for k in 0..LIMIT { if owners[k].live then capabilities owners[k].cell k }
        checked = true
      }
      owner = stores[i].owner
      if owner < 0 || !stores[i].tree then continue
      ownercell = owners[owner].cell
    }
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
  var r = -7
  if !lost && stores[active].live then {
    if owner < 0 then r = std.kvts.pull stores[active].id else r = snapshot (ref binding) stores[active].id true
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
  if owner >= 0 && !helloowner (ref handles) (ref owners[owner]) then {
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
    copybytes stores[i].remote body[16..48]
    stores[i].known = true
    stores[i].absent = false
    stores[i].want = !stores[i].synced || !same stores[i].remote stores[i].pulled
    wanted = wanted || stores[i].want || account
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
    copybytes incoming[have..have + n] chunk[pos..pos + n]
    pos = pos + n
    have = have + n
    if have == end && end > 4 then {
      have = 0
      frame incoming[0..end]
      advance ()
    }
  }
}

global deferred u64

fn revision mask u64 = {
  let dirty = mask | deferred
  deferred = 0
  for i in 0..LIMIT {
    let bit = u64 1 << u64 i
    if dirty & bit == 0 || !stores[i].live then continue
    let r = refresh i false
    if r < 0 && stores[i].live then {
      print "replicator: watch refresh failed, error " r ", retry on next change\n"
      deferred = deferred | bit
    }
    if temporary r then retrylater HINT_AGAIN
    if r > 0 && heard && (!account || admission.said) then changed i
  }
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
  ownerbinding u64,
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

type Binding = rec grant opt cap Space, peerreader opt task int, ownerreader opt task int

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
  let r = refresh 0 false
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
  std.replica.unwatch 0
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
  deferred = 0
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
  handles.batch = None
  admission.stale = false
}

fn ready = {
  if admission.generation == 0 || !owners[0].live || admission.said then return
  if admission.generation < admission.selected then {
    endpair ()
    return
  }
  if admission.generation != admission.selected then return
  add admission.logical
  if !stores[0].tree then {
    endpair ()
    return
  }
  sayhello 2
  admission.said = true
  if heard then rounds admission.remote
}

-- A cancelled reader can still finish one send, including a close.
-- Pair numbers never repeat. Select can rebind the same generation,
-- so each owner reader needs its own serial.
type Event = rec
  selection bool,
  control std.replica.Control,
  closed bool,
  peer bool,
  serial u64,
  data std.mailbox.Packet,
  input bool

fn controls input rchan std.replica.Control, selection bool, tx wchan Event -> int = {
  for msg in input { if !send tx Event { selection = selection, control = msg } then return 0 }
  let _ = send tx Event { selection = selection, closed = true }
  0
}

fn packets port rchan std.mailbox.Packet, peerdata bool, serial u64, tx wchan Event -> int = {
  var input = port
  if std.mailbox.valid input then {
    for msg in input {
      if !send tx Event { input = true, peer = peerdata, serial = serial, data = msg } then return 0
    }
  }
  let _ = send tx Event { input = true, peer = peerdata, serial = serial, closed = true }
  0
}

fn selectowner control std.replica.Control, generation u64, events wchan Event = {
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
  copybytes admission.logical id
  let grant = msg.grant
  let port = msg.port
  if let space = std.replica.restrict (try grant) then {
    binding.grant = Some space
    let tx, rx = std.mailbox.packets (try port)
    owners[0] = Owner { live = true, tx = Some tx }
    admission.ownerbinding = admission.ownerbinding + 1
    binding.ownerreader = Some (spawn coro packets rx false admission.ownerbinding events)
    ready ()
  } else endselection ()
}

fn pair control std.replica.Control, number u64, events wchan Event = {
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
  copybytes identity local
  copybytes admission.remote remote
  admission.generation = generation
  let port = msg.port
  let tx, rx = std.mailbox.packets (try port)
  handles.peer = Some tx
  binding.peerreader = Some (spawn coro packets rx true number events)
  ready ()
}

fn controlmessage event Event, events wchan Event = {
  var e = event
  if !e.closed then {
    let generation = load u64 e.control.body 0
    if e.control.reserved != 0 || generation == 0 then return
    let msg = std.replica.Control { kind = e.control.kind, body = e.control.body, grant = e.control.grant, port = e.control.port }
    if e.selection then selectowner msg generation events else pair msg generation events
  } else {
    if e.selection then {
      admission.selectionclosed = true
      endselection ()
    } else admission.controlclosed = true
    endpair ()
  }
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
    copybytes incoming msg.bytes[0..n]
  }
  if n < 8 || int (load u32 incoming 0) != n then return false
  let kind = load u16 incoming 4
  let flags = load u16 incoming 6
  if kind == 6 && n != 8 || kind == 7 && n != 10 then return false
  if flags != 0 && (flags != 1 || kind != 4 && kind != 5) then return false
  frame incoming[0..n]
  true
}

fn dispatch event Event, events wchan Event = {
  var e = event
  if e.input then {
    if e.peer then {
      if admission.generation == 0 || e.serial != admission.pair then return
    } else if !owners[0].live || e.serial != admission.ownerbinding then return
  }
  if !e.input then controlmessage e events else if e.closed then {
    if e.peer then endpair () else endselection ()
  } else {
    let msg = std.mailbox.Packet { size = e.data.size, gift = e.data.gift, bytes = e.data.bytes }
    if !e.peer then ownerpacket msg else if !receivepacket msg then refuse "invalid paired frame"
  }
}

fn paired selection rchan std.replica.Control, control rchan std.replica.Control = {
  account = true
  let revisions = std.replica.revisions ()
  let tx, rx = channel Event
  let _ = spawn coro controls selection true (clone tx)
  let _ = spawn coro controls control false (clone tx)
  while !admission.controlclosed || !admission.selectionclosed {
    select {
      recv rx event => dispatch event (clone tx)
      recv revisions mask => revision mask
    }
    advance ()
    if failed then endpair ()
  }
}

fn main = {
  let boots = std.replica.bootstrap ()
  var first = try recv boots
  if first.kind == 0 then {
    let selection = first.selection
    let control = first.pairs
    paired (try selection) (try control)
    return
  }
  if first.kind != PEER then return
  myself = first.cell
  let port = first.port
  let tx, rx = std.mailbox.open (try port)
  handles.peer = Some tx
  var second = try recv boots
  if second.kind != INSTANCE then return
  handles.instance = second.instance
  print "replicator: the peer port and the Instance are held\n"
  let revisions = std.replica.revisions ()
  spaces true
  identity = std.instance.identity ()
  sayhello 1
  let _, quiet = channel arr byte
  while !failed {
    var reply = clone quiet
    if waiting then { reply = try reader (ref owners[owner]) }
    select {
      recv boots msg => bootmessage msg
      recv revisions mask => revision mask
      recv reply data => ack data
      recv rx chunk => feed chunk
    }
    advance ()
  }
}
