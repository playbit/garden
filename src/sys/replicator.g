-- K4. One peer, one turn at a time. Bedrock enforces writer exclusion
-- when the direct path maps a store. All other sessions read snapshots.
type Boot = rec
  kind u32,
  cell u32,
  body arr 248 byte,
  instance opt cap Instance,
  pad arr 64 byte,
  port opt cap Mailbox,
  tail arr 32 byte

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

fn emit data str = write (ref handles) data

fn write h ref Handles, data str = {
  if failed then return
  let sender = h.peer
  var tx = try sender
  var pos = 0
  while pos < data.len {
    var end = pos + 4000
    if end > data.len then end = data.len
    if std.mailbox.submit tx data[pos..end] < 0 then {
      refuse "peer send failed"
      break
    }
    pos = end
  }
  h.peer = Some tx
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

fn hint i int, repeat bool = {
  if !repeat && same stores[i].root stores[i].hinted then return
  stores[i].hinted = stores[i].root
  var data = arr 48 byte
  store data 0 stores[i].id
  store data 16 stores[i].root
  sendframe CHANGED data
}

fn refresh i int, initial bool -> int = {
  var root = arr 32 byte
  let result = std.replica.watch i stores[i].id root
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
    } else if rc > 0 && heard then {
      wanted = true
      hint i false
    }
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
  if !waiting then lost = true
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

fn complete result int = {
  if work == Pulling && owner >= 0 && owners[owner].cell == ownercell then {
    owners[owner].tx = None
    owners[owner].rx = None
  }
  let id = short stores[active].id
  let elapsed = (cpuTicks () - started) * 1000000 / cpuHz ()
  if work == Serving then {
    print "replicator: served " frames " frames, " bytes " bytes\n"
  } else if result < 0 || lost || applied < 0 then {
    stores[active].want = true
    print "replicator: pull failed, kept for the next change\n"
  } else {
    stores[active].synced = true
    stores[active].pulled = target
    stores[active].want = !same target stores[active].remote
    if owner >= 0 then {
      print "replicator: pulled " result " entries of " id[0..16] " through cell " ownercell ", " applied " applied there, in " frames " frames, " bytes " bytes, " elapsed " us from OPEN to the last ACK\n"
    } else {
      copybytes stores[active].root outgoing[0..32]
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

fn bootmessage msg Boot = {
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
fn advance = {
  if failed || !heard || work != Free then return
  if lead && turn == Idle && wanted then {
    wanted = false
    turn = Mine
    cursor = 0
  }
  if turn != Mine then return
  var looked = false
  var checked = false
  while cursor < LIMIT {
    let i = cursor
    cursor = cursor + 1
    if !stores[i].live || !stores[i].want || stores[i].absent || !stores[i].tree && !stores[i].known then continue
    if !looked then {
      holders ()
      looked = true
    }
    owner = -1
    if stores[i].holds > 0 then {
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
    if owner < 0 then r = std.kvts.pull stores[active].id else r = std.kvts.snapshot stores[active].id true
  }
  if r < 0 then {
    sendframe 7 "\0\0"
    if !temporary r then {
      stores[active].want = false
      stores[active].tree = false
    }
    print "replicator: pull refused, error " r "\n"
    work = Free
    return
  }
  session Pulling
  if owner >= 0 && !helloowner (ref handles) (ref owners[owner]) then lost = true
  drain ()
}

fn serve id str = {
  let i = find id
  if i < 0 || !stores[i].tree || std.kvts.snapshot id false < 0 then {
    sendframe NONE ""
    return
  }
  active = i
  session Serving
  sendframe HAVE ""
  drain ()
}

-- ROOT(SNAPSHOT) is followed by LEAVES in the same answer.
-- ROOT(REFUSED) is terminal at the server. Consume it as a peer
-- error locally so the engine cannot send ERROR into the next turn.
fn engine kind u16, data str = {
  if waiting || work != Pulling && work != Serving then {
    refuse "unexpected engine frame"
    return
  }
  if work == Pulling then {
    frames = frames + 1
    bytes = bytes + data.len
  }
  let refused = kind == 2 && data.len > 8 && data[8] == 4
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
    if heard || body.len != 18 || load u16 body 16 != 1 || same identity body[0..16] then {
      refuse "invalid HELLO"
      return
    }
    heard = true
    for i in 0..16 {
      if identity[i] == body[i] then continue
      lead = identity[i] < body[i]
      break
    }
    if lead then print "replicator: the lower identity: leading the rounds\n" else print "replicator: the higher identity: following\n"
    wanted = true
    for i in 0..LIMIT { stores[i].want = stores[i].tree }
  } else if !heard then refuse "frame before HELLO" else if kind == CHANGED && body.len == 48 then {
    let i = find body[0..16]
    if i < 0 then return
    copybytes stores[i].remote body[16..48]
    stores[i].known = true
    stores[i].absent = false
    stores[i].want = !stores[i].synced || !same stores[i].remote stores[i].pulled
    wanted = wanted || stores[i].want
  } else if (kind == HAVE || kind == NONE) && body.len == 0 && work == Opening then {
    if kind == HAVE then pull () else {
      stores[active].absent = true
      stores[active].want = false
      work = Free
    }
  } else if work != Free || turn != (if lead then Theirs else Idle) then refuse "frame out of turn" else if kind == OPEN && body.len == 16 then serve body else if kind == OVER && body.len == 0 then {
    turn = if lead then Idle else Mine
    cursor = 0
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
    if r > 0 && heard then {
      hint i false
      wanted = true
    }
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

fn main = {
  let _, boots = endpoint Boot
  var first = try recv boots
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
  var hello = arr 18 byte
  store hello 0 identity
  hello[16] = 1
  sendframe HELLO hello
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
