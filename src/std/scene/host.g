-- Scene protocol state and bounded snapshots shared by display owners.

-- Whether client k is one the home does not show: with a home, any other
-- client that no CELL node of the home's names (embeds). Its present is
-- taken, so that its tree is what it last put when it is shown, and is
-- told with the next frame drawn for another reason, but it draws
-- nothing: a client nobody sees does not make the display be drawn at
-- its rate, nor hold a frame, nor keep the desktop from coming to rest.
-- So it runs at the rate the display is drawn for others, and one that
-- steps at every FRAME stands still while nothing else changes. Its
-- first present alone has a frame drawn (listed): the frame writes the
-- inspector's tree, which then has the client's nodes, each said not
-- shown (garden tree, and garden load's first frame). The tree is
-- written by a frame and by nothing else, one writing a frame number,
-- which is what lets its reader know it read one whole (apps/gateway.c,
-- tree_reply): so what such a client puts later is in the tree at the
-- next frame drawn.
fn hidden k int -> bool = home >= 0 && k != home && shownby[k] == 0

-- The tiles may have changed, a client having come or gone, or the
-- display's size, scale or period: every client that has asked for its
-- tile's size and was told one that is no longer true is told the new
-- one in an INFO it did not ask for (cell/scene.h). One that has not
-- asked yet gets it as its reply, and one whose cell is gone none.
fn retile c ref PeerCaps = {
  for k in 0..CLIENTS {
    if clients[k].used && !clients[k].gone && !clients[k].dropped && !clients[k].leaving then {
      if let told = clients[k].told then {
        let i = info k
        if i.w != told.w || i.h != told.h || i.period != told.period then {
          tell c k (encode i) "its tile's new size"
          clients[k].told = i
        }
      }
    }
  }
}

-- Client k's tile's size and the period, as an INFO says them, with the
-- client's own cell. With a home, the home's tile is the whole display, a
-- client a CELL node of the home's shows has the node's size, and a
-- client the home does not show keeps the size it was told last, or is
-- told the display's.
fn info k int -> Info = {
  let cell = clients[k].cell
  if home >= 0 && k != home && shownby[k] != 0 then {
    let n = nodes[node home (u32 shownby[k])].n
    return Info { kind = MsgInfo, w = u32 n.w, h = u32 n.h, cell = cell, period = mode.period }
  }
  if home >= 0 && k != home then if let told = clients[k].told then return Info { kind = MsgInfo, w = told.w, h = told.h, cell = cell, period = mode.period }
  if home >= 0 then return Info { kind = MsgInfo, w = mode.w, h = mode.h, cell = cell, period = mode.period }
  Info { kind = MsgInfo, w = mode.w / u32 (tiles ()), h = mode.h, cell = cell, period = mode.period }
}

-- The tiles: one for each live client, side by side in the order of
-- their slots, each the display's width over their number; one, the
-- whole display, when there is none, and when there is a home, which is
-- then the one client with a tile.
fn tiles -> int = {
  let n = live ()
  if n == 0 || home >= 0 then 1 else n
}

-- Whether client k has a tile its tree is drawn into: every live client,
-- or, with a home, the home alone.
fn tiled k int -> bool = clients[k].used && !clients[k].gone && !clients[k].dropped && (home < 0 || k == home)

-- Client k's tile, by its place among the live clients, rank.
fn tileof k int -> canvas.Clip = {
  let r = rank k
  let w = int mode.w / tiles ()
  canvas.Clip { f32 (r * w), 0, f32 ((r + 1) * w), f32 mode.h, 0 }
}

fn rank k int -> int = {
  if home >= 0 then return 0
  var r = 0
  for i in 0..k { if clients[i].used && !clients[i].gone then r = r + 1 }
  r
}

-- ---- The home's CELL nodes ----

-- Which of the home's CELL nodes shows each client, by slot: its id, 0
-- for none (embeds).
global shownby arr 7 u16 = arr 7 u16

-- The live client of cell, not the home, -1 for none.
fn clientof cell u32 -> int = {
  for k in 0..CLIENTS {
    if k != home && clients[k].used && !clients[k].gone && !clients[k].dropped && clients[k].cell == cell then return k
  }
  -1
}

-- The client node id of client k shows, -1 for none: a CELL node of the
-- home's that names a client.
fn embedded k int, id u32 -> int = {
  if k != home then return -1
  let s = clientof nodes[node k id].n.cell
  if s >= 0 && u32 shownby[s] == id then s else -1
}

-- Which client each CELL node of the home's shows, found anew whenever
-- the home's tree changed or a client came or went: a node that names a
-- cell that is no client shows nothing, and a client no node names is
-- not drawn and takes no input, losing the pointer and the keys when it
-- is shown no more (forget). Each client whose tile's size so changed is
-- told (retile), and the pointer finds what is under it again.
fn embeds c ref PeerCaps = {
  var found = arr 7 u16
  if home >= 0 && !clients[home].dropped then {
    for j in 0..NODES {
      let i = home * NODES + j
      if nodes[i].used && nodes[i].n.kind == Cell then {
        let s = clientof nodes[i].n.cell
        if s >= 0 then found[s] = u16 (j + 1)
      }
    }
  }
  var changed = false
  for k in 0..CLIENTS {
    if found[k] != shownby[k] then {
      changed = true
      shownby[k] = found[k]
    }
  }
  retile c
  if changed then dirty = true
}

fn fail what str = {
  print "compositor: FAILED: " what "\n"
  exit 1
}

-- The boot messages init sends, struct sys_boot_message (cell/sys.h): its
-- fields, then the capability in the slot of its kind; a client's Channel
-- as the end that sends to it and the end its messages come on.
type Boot = rec
  kind u32,
  cell u32,
  clientincarnation u64,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  send opt wchan Msg,
  recv opt rchan Up,
  gpusend opt wchan wgpu.Note,
  gpurecv opt rchan wgpu.Note

const BOOT_CLIENT_HOME u32 = 1

-- What DISPLAY_INFO says, struct sys_display_info.
type Mode = rec
  w u32,
  h u32,
  pitch u32,
  format u32,
  period u64,
  frame u64,
  shown u64

-- A frame event: the frame, when it was shown, the period.
type Shown = rec frame u64, when u64, period u64

-- The protocol of cell/scene.h, its numbers under the header's names.
const CLIENTS int = 7

const NODES int = 4096
const TEXT_MAX int = 256
const RESOURCES int = 192
const RESOURCE_SIZE_MAX u64 = 0x4000000
const IMAGE_SIDE_MAX u32 = 8192
const TREE_NODES_MAX int = 8192

-- A ring's record header, struct scene_record.
type RecordHead = rec size u32, kind u32, seq u64

-- struct scene_resource: the image or the font atlas, named by the
-- SHA-256 of its bytes.
type Resource = rec
  kind u32,
  w u32,
  h u32,
  cellw u32,
  cellh u32,
  first u32,
  count u32,
  format u32,
  size u64,
  hash arr 32 byte

-- What a client sends, struct scene_msg_client: every kind in one layout,
-- the object of a RING or a RESOURCE in the slot, the cell of a KEYS.
type Up = rec
  kind u32,
  cell u32,
  resource Resource,
  object opt cap Memory

-- A client's message as its forwarder hands it on: the client's slot, the
-- slot's generation then, so that a gone client's last messages are not
-- taken for its successor's, and the message; or, end, that the client is
-- gone and what sv held of it was handed on.
type Fwd = rec
  slot int,
  gen int,
  m Up,
  end bool

-- The tree for the inspector (docs/m6.md 6): struct scene_tree_header and
-- struct scene_tree_node.
type TreeHeader = rec
  frame u64,
  count u32,
  truncated u32,
  w u32,
  h u32,
  tiles u32,
  clients u32,
  pointerx f32,
  pointery f32,
  cursorshown u32,
  buttons u32,
  modifiers u32,
  undercell u32,
  undernode u32,
  focuscell u32,
  focusnode u32,
  grabcell u32,
  grabnode u32,
  writeus u32,
  pad arr 48 byte

type TreeNode = rec
  cell u32,
  tile u32,
  x f32,
  y f32,
  visx f32,
  visy f32,
  visw f32,
  vish f32,
  depth u32,
  scrollx f32,
  scrolly f32,
  reserved u32,
  node scene.Node,
  text arr 256 byte,
  incarnation u64

-- ---- The state: globals, but for the handles, which are main's ----

-- The handles of the clients and of what they sent, by slot: the end
-- that sends to each, the task that forwards its messages, its ring; the
-- object of each resource each client sent, at resource * CLIENTS +
-- slot; the Input, held so that its records come; the tree object; the
-- Display; what the events come on, init's messages, the frames shown
-- and the Input's records; and the channel the forwarders put the
-- clients' messages into, with the end a new forwarder gets a clone of.
type PeerCaps = rec
  txs arr 7 opt wchan Msg,
  fw arr 7 opt task int,
  stops arr 7 opt wchan bool,
  rings arr 7 opt Mapped,
  res arr 1344 opt Mapped,
  fwdtx wchan Fwd

-- A Memory object kept mapped: its handle and its view, which go
-- together (docs/lang.md 2, "Binding and references"). A map asks sv
-- and installs the object's pages, so what the compositor reads again
-- it maps once and keeps so: a client's ring, read at every present; the
-- tree object, written at every frame; a resource's object, hashed when
-- it comes and made a texture after.
type Mapped = rec mem cap Memory, bytes view byte in mem

-- A node of a client's tree: the record as the client put it, its place
-- among its siblings, the resource it draws from, and where a motion has
-- it (docs/m4.md 8 step 6).
type Node = rec
  n scene.Node,
  lifetime u64,
  firstchild u16,
  nextsibling u16,
  resource u16,
  used bool,
  moving bool,
  curx f32,
  cury f32,
  cursx f32,
  cursy f32,
  fromx f32,
  fromy f32,
  fromsx f32,
  fromsy f32,
  startframe u64,
  frames u32,
  text arr 256 byte

-- A client: its slot, which orders its tile among the others'; inframe
-- that the frame in flight holds its present or a motion of its nodes,
-- so that it is told of the frame, and presentin that it holds a
-- present; heard that the last tick showed its present and it has not
-- presented since (waits); listed that a present of its has had a frame
-- drawn, and so its nodes written to the inspector's tree (hidden); held
-- is the bytes of the resources it sent, and told is the last INFO reply.
type Client = rec
  used bool,
  gone bool,
  dropped bool,
  presented bool,
  heard bool,
  listed bool,
  moved bool,
  hasring bool,
  leaving bool,
  told opt Info,
  goneno int,
  cell u32,
  incarnation u64,
  gen int,
  tail u64,
  held u64,
  rootfirst u16

-- A resource, one however many clients sent it, held while one of them
-- is there; sent says which. serial tells it from every other resource
-- its place in the table held or will hold, which is how the GPU's
-- renderer knows whose texture it has (sys.desktop.gpu.sync).
-- Base glyph IDs are 16-bit. Admission uses this bitset without retaining a second font handle.
global colorbases arr RESOURCES arr 8192 byte

type Res = rec
  used bool,
  r Resource,
  sent arr 7 bool,
  face text.color.Face,
  serial int

-- A client's node under the pointer, held or focused: slot -1 for none.
-- ox, oy is the node's origin on the display, and ux, uy how many units
-- of its frame a pixel of the pointer's is (Snapshot).
type Hit = rec
  slot int,
  node u32,
  ox f32,
  oy f32,
  lifetime u64,
  ux f32,
  uy f32

global mode Mode = Mode { }

-- The home's slot, -1 for none: the client init named the home
-- (cell/scene.h, SCENE_CLIENT_HOME), which has the whole display.
global home int = -1

global clients arr 7 Client = arr 7 Client
global seen int = 0

-- A node keeps its lifetime across same-kind PUTs. A new occupant of its ID gets a fresh one.
global lastlifetime u64 = 0

global gones int = 0
global nodes buffer 28672 Node = buffer 28672 Node
global resources arr 192 Res = arr 192 Res
global resourcecount int = 0
global resourcesheld int = 0
global resourcecaps int = 0
global resourceserial int = 0
global composited int = 0
global dirty bool = false
global refusals int = 0
global stillmoving int = 0

fn us t int -> int = t * 1000000 / cpuHz ()

fn live -> int = {
  var n = 0
  for i in 0..CLIENTS { if clients[i].used && !clients[i].gone then n = n + 1 }
  n
}

fn node k int, id u32 -> int = k * NODES + int id - 1

-- ---- Clients ----

-- A message to client k, never a wait: a queue with no room, or a closed
-- Channel, loses it with a line. The language's send says only that it
-- did not go, so the line says that.
fn tell c ref PeerCaps, k int, bytes arr byte, what str = {
  if let t = c.txs[k] then {
    if !send t bytes then print "compositor: cell " clients[k].cell ": " what " did not go: its queue is full or its Channel closed\n"
    c.txs[k] = Some t
  }
}

fn refuse c ref PeerCaps, k int, what RefusalKind, seq u64, reason RefusalReason = {
  refusals = refusals + 1
  tell c k (encode Refused { kind = MsgRefused, what = what, seq = seq, reason = reason }) "a refusal"
}

-- CLIENT and GONE come only from init on the owner's boot endpoint.
fn attach c ref PeerCaps, m ref Boot = {
  if m.kind == u32 sys.BootClient then {
    var k = -1
    for i in 0..seen { if k < 0 && clients[i].used && clients[i].gone then k = i }
    if k < 0 && seen == CLIENTS then {
      print "compositor: client cell " m.cell " refused: every tile has a client\n"
      return
    }
    if k < 0 then {
      k = seen
      seen = seen + 1
      for _ in 0..NODES { push nodes Node { n = scene.Node { kind = Group } } }
    }
    if let t = m.send then c.txs[k] = Some t else fail "a client without its Channel's end, as a SEND and a RECV handle"
    if m.flags & (0xFFFFFFFF ^ BOOT_CLIENT_HOME) != 0 then fail "a CLIENT message of a flag that is not one"
    if m.flags & BOOT_CLIENT_HOME != 0 && home >= 0 then fail "a second home: init names one"
    clients[k] = Client { used = true, cell = m.cell, incarnation = m.clientincarnation, gen = clients[k].gen + 1 }
    if m.flags & BOOT_CLIENT_HOME != 0 then home = k
    let stx, srx = channel bool 1
    c.stops[k] = Some stx
    if let r = m.recv then c.fw[k] = Some (spawn coro forward k clients[k].gen r srx (clone c.fwdtx)) else fail "a client without its Channel's end, as a SEND and a RECV handle"
    var n = 0
    while n < 232 && m.path[n] != 0 { n = n + 1 }
    print "compositor: client cell " m.cell ", " m.path[0..n] "\n"
    embeds c
    return
  }
  if m.kind == u32 sys.BootGone then {
    gones = gones + 1
    var leaving = false
    for i in 0..CLIENTS {
      if clients[i].used && !clients[i].gone && !clients[i].leaving && clients[i].cell == m.cell then {
        clients[i].leaving = true
        revoked[i] = true
        clients[i].goneno = gones
        leaving = true
        if let s = c.stops[i] then {
          try send s true
          c.stops[i] = Some s
        }
      }
    }
    if !leaving then {
      dirty = true
      print "compositor: client cell " m.cell " is gone\n"
    }
    return
  }
  fail "a boot message of an unknown kind"
}

-- A client's messages into the one channel main takes them from, tagged
-- with its slot and the slot's generation, until main says the client is
-- gone (stop); then what sv still holds of it, taken without a wait, and
-- a last Fwd that says it ended. A closed Channel makes no case of a
-- select ready, so the GONE, not the close, ends the loop.
fn forward k int, gen int, rx rchan Up, stop rchan bool, out wchan Fwd -> int = {
  var on = true
  while on {
    select {
      recv rx m => if !send out Fwd { k, gen, m, false } then return 0
      recv stop _ => on = false
    }
  }
  var n = 0
  while n < DRAIN {
    select {
      recv rx m => {
        if !send out Fwd { k, gen, m, false } then return 0
        n = n + 1
      }
      default => n = DRAIN
    }
  }
  if !send out Fwd { k, gen, Up { }, true } then return 0
  0
}

-- What a forwarder takes once its client is gone, at most: what the
-- client sent before its end is in sv's queue, whose 16 slots
-- (SYS_CHANNEL_DEPTH) a send cannot overfill, or already in the runtime's
-- stash for the channel, which holds no more; a cell the client gave its
-- end to can send past that, and is not waited for.
const DRAIN int = 32

fn clearnodes k int = {
  for i in 0..NODES { nodes[k * NODES + i] = Node { n = scene.Node { kind = Group } } }
}

-- sv said the client's cell is gone: its tile goes, the others widening
-- over it (retile), and what it gave is given back. Its tree goes first, so that no node names a
-- resource; then its handles: its Channel's end, the task that forwards
-- its messages, its ring and its own object of every resource it sent.
-- A home that goes leaves the display to the other clients' tiles.
fn gone c ref PeerCaps, k int = {
  clients[k].gone = true
  if home == k then home = -1
  clients[k].presented = false
  revoked[k] = true
  clients[k].rootfirst = 0
  clearnodes k
  clients[k].hasring = false
  c.txs[k] = None
  c.fw[k] = None
  c.stops[k] = None
  c.rings[k] = None
  for i in 0..resourcecount { if resources[i].used && resources[i].sent[k] then unsent c i k }
}

-- The client's own object of a resource goes with the client; with no
-- sender left the resource is no more.
fn unsent c ref PeerCaps, i int, k int = {
  c.res[i * CLIENTS + k] = None
  resources[i].sent[k] = false
  resourcecaps = resourcecaps - 1
  var any = false
  for j in 0..CLIENTS { if resources[i].sent[j] then any = true }
  if !any then resources[i] = Res { }
}

global revoked arr 7 bool
global keyrequest opt u32

fn receive c ref PeerCaps, w ref Fwd = {
  let k = w.slot
  if w.end then {
    if w.gen == clients[k].gen && clients[k].leaving && !clients[k].gone then {
      gone c k
      var last = true
      for i in 0..CLIENTS {
        if clients[i].leaving && !clients[i].gone && clients[i].goneno == clients[k].goneno then last = false
      }
      if last then {
        dirty = true
        print "compositor: client cell " clients[k].cell " is gone\n"
      }
      embeds c
    }
    return
  }
  if w.gen != clients[k].gen || clients[k].gone || clients[k].dropped then {
    print "compositor: a message from a client that is gone\n"
    return
  }
  let kind = w.m.kind
  if kind == u32 MsgRing then {
    if clients[k].hasring then {
      refuse c k RefusedRing 0 NoReason
      return
    }
    if let h = w.m.object then {
      if let v = map h then {
        if v.len >= RING_SIZE then {
          c.rings[k] = Some Mapped { mem = h, bytes = v }
          clients[k].hasring = true
          return
        }
      }
    }
    refuse c k RefusedRing 0 NoReason
    return
  }
  if kind == u32 MsgPresent then {
    if !clients[k].hasring then {
      refuse c k RefusedRing 0 NoReason
      return
    }
    drain c k
    if k == home then embeds c
    if !clients[k].dropped then {
      clients[k].presented = true
      clients[k].heard = false
      if !hidden k || !clients[k].listed then dirty = true
      clients[k].listed = true
    }
    return
  }
  if kind == u32 MsgInfo then {
    let i = info k
    clients[k].told = i
    tell c k (encode i) "the info reply"
    return
  }
  if kind == u32 MsgResource then {
    resource c k w
    return
  }
  if kind == u32 MsgKeys then {
    if k != home then refuse c k RefusedKeys 0 NoReason else keyrequest = Some w.m.cell
    return
  }
  print "compositor: cell " clients[k].cell ": a message of an unknown kind, dropped\n"
}

-- ---- The ring ----

-- The client's ring read to its head.
fn drain c ref PeerCaps, k int = {
  if let o = c.rings[k] then {
    drainring c k o.bytes
    c.rings[k] = Some o
  }
}

fn drainring c ref PeerCaps, k int, v view byte = {
  if load u32 v 0 != RING_MAGIC || load u32 v 4 != u32 RING_SIZE then {
    dropclient c k
    return
  }
  let head = load u64 v 8
  let room = u64 (RING_SIZE - RING_HEADER)
  var tail = clients[k].tail
  if head < tail || head - tail > room || (head - tail) % 16 != 0 then {
    dropclient c k
    return
  }
  while tail != head {
    let off = int (tail % room)
    let r = try decode RecordHead v[RING_HEADER + off..RING_HEADER + off + 16]
    if r.size < 16 || r.size % 16 != 0 || u64 r.size > head - tail || off + int r.size > int room then {
      dropclient c k
      return
    }
    apply c k r v (RING_HEADER + off + 16) (int r.size - 16)
    tail = tail + u64 r.size
  }
  clients[k].tail = tail
}

-- A ring that is not what a client makes: the client is dropped with its
-- tree, told so, and heard no more; the other clients notice nothing.
fn dropclient c ref PeerCaps, k int = {
  print "compositor: cell " clients[k].cell " dropped: its ring is corrupt\n"
  refuse c k RefusedRing 0 NoReason
  clients[k].dropped = true
  clients[k].rootfirst = 0
  revoked[k] = true
  clearnodes k
  dirty = true
  embeds c
}

-- One record, its body of size bytes at off, applied or refused.
fn apply c ref PeerCaps, k int, r RecordHead, v view byte, off int, size int = {
  if r.kind == u32 NodePut then {
    if size < NODE_BYTES then {
      refuse c k RefusedRecord r.seq BadText
      return
    }
    if let n = decode scene.Node v[off..off + NODE_BYTES] then {
      if NODE_BYTES + int n.textsize > size then {
        refuse c k RefusedRecord r.seq BadText
        return
      }
      let reason = put k n v (off + NODE_BYTES)
      if reason != NoReason then refuse c k RefusedRecord r.seq reason
    } else refuse c k RefusedRecord r.seq BadKind
    return
  }
  if r.kind == u32 NodeDelete then {
    if size < 4 then {
      refuse c k RefusedRecord r.seq BadText
      return
    }
    if !delete k (load u32 v off) then refuse c k RefusedRecord r.seq BadId
    return
  }
  if r.kind == u32 Pad then return
  refuse c k RefusedRecord r.seq BadKind
}

-- ---- The tree ----

-- The index of client k's node id in nodes, when id names a node of it,
-- else -1.
fn nodeof k int, id u32 -> int = {
  if id == 0 || int id > NODES then return -1
  let i = node k id
  if nodes[i].used then i else -1
}

-- The first of parent's children; parent 0 is the root.
fn first k int, parent u32 -> u32 = if parent == 0 then u32 clients[k].rootfirst else u32 nodes[node k parent].firstchild

fn setfirst k int, parent u32, id u32 = if parent == 0 then clients[k].rootfirst = u16 id else nodes[node k parent].firstchild = u16 id

fn unlink k int, id u32 = {
  let parent = nodes[node k id].n.parent
  var prev = u32 0
  var cur = first k parent
  while cur != 0 && cur != id {
    prev = cur
    cur = u32 nodes[node k cur].nextsibling
  }
  if cur == id then {
    let next = u32 nodes[node k id].nextsibling
    if prev == 0 then setfirst k parent next else nodes[node k prev].nextsibling = u16 next
  }
  nodes[node k id].nextsibling = 0
}

-- Into its parent's list by order, then id.
fn link k int, id u32 = {
  let parent = nodes[node k id].n.parent
  let order = nodes[node k id].n.order
  var prev = u32 0
  var cur = first k parent
  while cur != 0 {
    let o = nodes[node k cur].n.order
    if o > order || o == order && cur > id then break
    prev = cur
    cur = u32 nodes[node k cur].nextsibling
  }
  nodes[node k id].nextsibling = u16 cur
  if prev == 0 then setfirst k parent id else nodes[node k prev].nextsibling = u16 id
}

-- How many nodes from id up to a child of the root, both included: 0 for
-- the root itself.
fn depthof k int, id u32 -> int = {
  var d = 0
  var a = id
  while a != 0 && d <= DEPTH_MAX {
    d = d + 1
    a = nodes[node k a].n.parent
  }
  d
}

-- The walks' stack of node ids, and of their depths.
global stack arr 4096 u16 = arr 4096 u16

global stackdepth arr 4096 u16 = arr 4096 u16

-- The longest chain from id down, id included.
fn heightof k int, id u32 -> int = {
  var sp = 1
  var h = 0
  stack[0] = u16 id
  stackdepth[0] = 1
  while sp != 0 {
    sp = sp - 1
    let n = u32 stack[sp]
    let d = int stackdepth[sp]
    if d > h then h = d
    var ch = u32 nodes[node k n].firstchild
    while ch != 0 {
      stack[sp] = u16 ch
      stackdepth[sp] = u16 (d + 1)
      sp = sp + 1
      ch = u32 nodes[node k ch].nextsibling
    }
  }
  h
}

-- The subtree under id, id included, freed; id is already unlinked.
fn freesubtree k int, id u32 = {
  var sp = 1
  stack[0] = u16 id
  while sp != 0 {
    sp = sp - 1
    let i = node k (u32 stack[sp])
    var ch = u32 nodes[i].firstchild
    while ch != 0 {
      stack[sp] = u16 ch
      sp = sp + 1
      ch = u32 nodes[node k ch].nextsibling
    }
    nodes[i].used = false
    nodes[i].firstchild = 0
    nodes[i].nextsibling = 0
  }
}

-- The resource this client named by that hash, or -1.
fn resourceof k int, hash arr 32 byte -> int = {
  for i in 0..resourcecount {
    if resources[i].sent[k] && samename resources[i].r.hash hash then return i
  }
  -1
}

-- A put, with the record's text at textat in v: NoReason or the reason it is
-- refused for, the tree untouched.
-- The submission ring belongs to the client. Check and retain the same
-- private bytes, leaving the previous node intact on any refusal.
fn put k int, r scene.Node, v slice byte, textat int -> RefusalReason = {
  if r.id == 0 || int r.id > NODES then return BadId
  if !numbers r then return BadNumber
  if !plain r then return BadKind
  if r.kind == Cell then {
    let reason = cellcheck k r
    if reason != NoReason then return reason
  }
  var resource = 0
  if r.kind == Box && r.paint == ImagePaint then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 ImageResource then return BadResource
    let s = r.source
    if s[0] < 0 || s[1] < 0 || s[2] <= 0 || s[3] <= 0 || s[0] + s[2] > f32 resources[ri].r.w || s[1] + s[3] > f32 resources[ri].r.h then return BadSource
    resource = ri + 1
  }
  if r.kind == Outline then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 OutlineResource then return BadResource
    resource = ri + 1
  }
  if r.kind == Text then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 FontResource then return BadResource
    resource = ri + 1
  }
  if !finitecolor r.color || !finitecolor r.bordercolor then return BadColor
  if r.flags & (0xFFFFFFFF ^ (NODE_INPUT | NODE_SCROLL | NODE_DIM)) != 0 then return BadKind
  if r.flags & NODE_DIM != 0 && r.kind != Cell then return BadKind
  if int r.textsize > TEXT_MAX || r.kind != Text && r.kind != GlyphRun && r.textsize != 0 then return BadText
  var payload = arr TEXT_MAX byte
  if r.textsize != 0 then {
    if textat < 0 || textat > v.len - int r.textsize then return BadText
    for t in 0..int r.textsize { payload[t] = v[textat + t] }
  }
  if r.kind == GlyphRun then {
    text.fontinit ()
    let color = !samename r.resource text.fontname
    if color then {
      let ri = resourceof k r.resource
      if ri < 0 || resources[ri].r.kind != u32 ColorFontResource then return BadResource
      if r.weight != 0 then return BadSource
      resource = ri + 1
    }
    if r.em < 1 || r.em > 256 || r.weight > u32 (2 * text.variation.ONE) then return BadSource
    if r.textsize == 0 || int r.textsize % PLACEMENT != 0 then return BadText
    for j in 0..int r.textsize / PLACEMENT {
      let p = j * PLACEMENT
      let glyph = try decode Placement payload[p..p + PLACEMENT]
      if color then {
        if glyph.id > 65535 || colorbases[resource - 1][int glyph.id / 8] & byte 1 << byte (glyph.id % 8) == 0 then return BadSource
      } else if glyph.id >= u32 text.inter.GLYPHS then return BadSource
    }
  }
  if r.flags & NODE_SCROLL != 0 && (r.kind != Group || r.w == 0 || r.h == 0) then return BadKind
  if r.parent == r.id || r.parent != 0 && nodeof k r.parent < 0 then return BadParent
  if r.parent != 0 && nodes[node k r.parent].n.kind == Cell then return BadParent
  var steps = 0
  var a = r.parent
  while a != 0 {
    steps = steps + 1
    if a == r.id || steps > DEPTH_MAX then return BadParent
    a = nodes[node k a].n.parent
  }
  let i = node k r.id
  let below = if nodes[i].used then heightof k r.id else 1
  if depthof k r.parent + below > DEPTH_MAX then return BadParent
  if nodes[i].used then unlink k r.id
  let frames = (u64 r.duration * 1000000 + mode.period - 1) / mode.period
  if nodes[i].used && r.curve != NoCurve && frames != 0 then {
    nodes[i].fromx = nodes[i].curx
    nodes[i].fromy = nodes[i].cury
    nodes[i].fromsx = nodes[i].cursx
    nodes[i].fromsy = nodes[i].cursy
    nodes[i].startframe = u64 composited
    nodes[i].frames = u32 frames
    nodes[i].moving = true
  } else {
    nodes[i].curx = r.x
    nodes[i].cury = r.y
    nodes[i].cursx = r.scrollx
    nodes[i].cursy = r.scrolly
    nodes[i].moving = false
  }
  if !nodes[i].used || nodes[i].n.kind != r.kind then {
    lastlifetime = lastlifetime + 1
    nodes[i].lifetime = lastlifetime
  }
  nodes[i].n = r
  nodes[i].resource = u16 resource
  if r.textsize != 0 then nodes[i].text = payload
  nodes[i].used = true
  link k r.id
  NoReason
}

-- The largest position or size a node may carry, each way (cell/scene.h,
-- SCENE_UNIT_MAX): past it a binary32 no longer tells one unit from the
-- next, and within it no sum of a walk leaves what a float holds exactly.
const UNIT_MAX f32 = 16777216

-- A position, and a size: finite, within UNIT_MAX, and a size not below
-- zero. A NaN is neither, comparing false.
fn position v f32 -> bool = v >= -UNIT_MAX && v <= UNIT_MAX

fn extent v f32 -> bool = v >= 0 && v <= UNIT_MAX

-- Whether every number of a node's is one it may carry.
fn numbers r scene.Node -> bool = {
  if !position r.x || !position r.y || !extent r.w || !extent r.h || !position r.scrollx || !position r.scrolly then return false
  if !extent r.contentw || !extent r.contenth || !extent r.border || !extent r.em then return false
  for i in 0..4 { if !extent r.radii[i] || !position r.source[i] then return false }
  true
}

-- Whether every field the node's kind does not name is zero (cell/scene.h,
-- struct scene_node), a duration without a curve and a resource's name
-- on a node that draws none among them: what a later kind or flag gives
-- a meaning to was never set by a client that did not know it.
fn plain r scene.Node -> bool = {
  let box = r.kind == Box
  let image = box && r.paint == ImagePaint
  for i in 0..7 { if r.reserved[i] != 0 then return false }
  for i in 0..4 {
    if !image && r.source[i] != 0 then return false
    if !box && r.kind != Cell && r.radii[i] != 0 then return false
  }
  if !box && (r.bordercolor != 0 || r.border != 0 || r.paint != ColorPaint) then return false
  if (r.kind == Group || r.kind == Cell || image) && r.color != 0 then return false
  if r.kind != Group && (r.scrollx != 0 || r.scrolly != 0) then return false
  if r.flags & NODE_SCROLL == 0 && (r.contentw != 0 || r.contenth != 0) then return false
  if r.kind != GlyphRun && (r.em != 0 || r.weight != 0) then return false
  if r.kind == Text && (r.w != 0 || r.h != 0) then return false
  if r.curve == NoCurve && r.duration != 0 then return false
  if r.kind == Group || r.kind == Cell || box && !image then {
    for i in 0..32 { if r.resource[i] != 0 then return false }
  }
  r.kind == Cell || r.cell == 0
}

-- A CELL node put by client k: NoReason or its refusal reason. Only
-- the home's, and of a cell that is not the home's own nor another of
-- its CELL nodes'; and never over children, since it has none of its
-- own (cell/scene.h).
fn cellcheck k int, r scene.Node -> RefusalReason = {
  if k != home || r.cell == clients[k].cell then return BadCell
  for j in 0..NODES {
    let o = k * NODES + j
    if j + 1 != int r.id && nodes[o].used && nodes[o].n.kind == Cell && nodes[o].n.cell == r.cell then return BadCell
  }
  if nodes[node k r.id].used && nodes[node k r.id].firstchild != 0 then return BadParent
  NoReason
}

fn delete k int, id u32 -> bool = {
  if nodeof k id < 0 then return false
  unlink k id
  freesubtree k id
  true
}

-- ---- Resources ----

-- A binary16 exponent of all ones denotes infinity or NaN.
fn finitecolor v u64 -> bool = v & 0x7C00 != 0x7C00 && v >> 16 & 0x7C00 != 0x7C00 && v >> 32 & 0x7C00 != 0x7C00

-- Clamp the alpha word before any floating-point operation. Positive
-- binary16 values sort by their bits. Negative values and NaNs map to zero.
fn clampalpha v u64 -> u64 = {
  let a = v >> 48
  if a <= 0x3C00 then return v
  let rgb = v & 0x0000FFFFFFFFFFFF
  if a <= 0x7C00 then rgb | 0x3C00000000000000 else rgb
}

-- Whether a resource's header describes bytes of its size: NoReason or its refusal reason.
fn resourcecheck r Resource -> RefusalReason = {
  if r.kind == u32 ColorFontResource then {
    if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w != 0 || r.h != 0 || r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 || r.format != 0 then return BadKind
    return NoReason
  }
  if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w == 0 || r.h == 0 || r.w > IMAGE_SIDE_MAX || r.h > IMAGE_SIDE_MAX then return BadKind
  let bytes = if r.format == FORMAT_RGBA8 then 4 else if r.format == FORMAT_RGBA16F then 8 else 0
  if r.size != u64 r.w * u64 r.h * u64 bytes then return BadKind
  if r.kind == u32 ImageResource || r.kind == u32 OutlineResource then {
    if r.kind == u32 OutlineResource && (r.format != FORMAT_RGBA8 || r.w != u32 outline.WIDTH || r.h > u32 outline.MAX_ROWS) then return BadKind
    if r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 then return BadKind
    return NoReason
  }
  if r.kind == u32 FontResource then {
    if r.format != FORMAT_RGBA8 || r.cellw == 0 || r.cellh == 0 || r.count == 0 || r.cellw > r.w || r.count > r.w || r.cellw * r.count != r.w || r.cellh != r.h then return BadKind
    return NoReason
  }
  BadKind
}

-- A RESOURCE message: the object mapped, and refused unless it holds the
-- bytes its header describes (hold).
-- Validate and upload the same private copy of the half-float samples.
fn resource c ref PeerCaps, k int, w ref Fwd = {
  let r = w.m.resource
  if let h = w.m.object then {
    let reason = resourcecheck r
    if reason != NoReason then {
      refuse c k RefusedResource 0 reason
      return
    }
    if let v = map h then {
      if u64 v.len >= r.size then {
        if r.format == FORMAT_RGBA16F || r.kind == u32 OutlineResource || r.kind == u32 ColorFontResource then {
          let n = int r.size
          if let snapshot = memcreate ((n + 4095) / 4096 * 4096) then {
            if let bytes = map snapshot then {
              wgpu.blit bytes 0 v 0 n
              hold c k r Mapped { mem = snapshot, bytes = bytes }
              return
            }
          }
          refuse c k RefusedResource 0 BadFull
          return
        }
        hold c k r Mapped { mem = h, bytes = v }
        return
      }
    }
  }
  refuse c k RefusedResource 0 BadKind
}

-- A resource's object o, mapped: its bytes hashed and the hash checked
-- against the name before any node may use it, then one resource however
-- many clients send it, each sender's object held, for as long as one of
-- them is there (gone). A client's resources hold RESOURCE_SIZE_MAX bytes
-- in all, at most (cell/scene.h): one more is refused as no room.
fn hold c ref PeerCaps, k int, r Resource, o Mapped = {
  use text.color
  let t0 = cpuTicks ()
  let hash = sha256 o.bytes[0..int r.size]
  let took = us (cpuTicks () - t0)
  print "compositor: cell " clients[k].cell " resource " (hex16 r.hash)
  if !samename hash r.hash then {
    print ": the bytes do not hash to the name, refused\n"
    refuse c k RefusedResource 0 BadHash
    return
  }
  var held = -1
  for i in 0..resourcecount {
    if !resources[i].used || !samename resources[i].r.hash hash then continue
    let other = resources[i].r
    let matches = other.kind == r.kind && other.format == r.format && other.w == r.w && other.h == r.h && other.cellw == r.cellw && other.cellh == r.cellh && other.first == r.first && other.count == r.count
    if resources[i].sent[k] then {
      if matches then print ": already held\n" else {
        print ": conflicting resource description, refused\n"
        refuse c k RefusedResource 0 BadResource
      }
      return
    }
    if matches then held = i
  }
  if resourcecaps == RESOURCES || clients[k].held + r.size > RESOURCE_SIZE_MAX then {
    print ": no room, refused\n"
    refuse c k RefusedResource 0 BadFull
    return
  }
  var face = color.Face { }
  if r.kind == u32 ColorFontResource && held < 0 then {
    if let parsed = color.open o.bytes[0..int r.size] then face = parsed else {
      refuse c k RefusedResource 0 BadResource
      return
    }
  }
  if r.kind == u32 OutlineResource && !outline.valid o.bytes[0..int r.size] then {
    print ": invalid curve bands, refused\n"
    refuse c k RefusedResource 0 BadResource
    return
  }
  if r.format == FORMAT_RGBA16F then {
    for i in 0..int (r.size / 8) {
      let v = load u64 o.bytes (i * 8)
      if !finitecolor v then {
        print ": non-finite RGB, refused\n"
        refuse c k RefusedResource 0 BadColor
        return
      }
      if v >> 48 > 0x3C00 then store o.bytes (i * 8) (clampalpha v)
    }
  }
  if held >= 0 then {
    print ": already held\n"
    c.res[held * CLIENTS + k] = Some o
    resources[held].sent[k] = true
    resourcecaps = resourcecaps + 1
    clients[k].held = clients[k].held + r.size
  } else {
    var i = 0
    while i < resourcecount && resources[i].used { i = i + 1 }
    if i == RESOURCES then fail "more resources than capabilities to them"
    if i == resourcecount then resourcecount = resourcecount + 1
    resourceserial = resourceserial + 1
    if r.kind == u32 ColorFontResource then {
      let d = o.bytes[face.colr.off..face.colr.off + face.colr.len]
      colorbases[i] = arr 8192 byte
      for j in 0..color.u d face.bases 4 {
        let gid = color.u d (face.bases + 4 + 6 * j) 2
        colorbases[i][gid / 8] = colorbases[i][gid / 8] | byte 1 << byte (gid % 8)
      }
    }
    resources[i] = Res { used = true, r = r, face = face, serial = resourceserial }
    resources[i].sent[k] = true
    c.res[i * CLIENTS + k] = Some o
    resourcecaps = resourcecaps + 1
    resourcesheld = resourcesheld + 1
    clients[k].held = clients[k].held + r.size
    if r.kind == u32 ColorFontResource then {
      print ": a COLRv1 font, " r.size " bytes, hashed in " took " us\n"
      return
    }
    if r.kind == u32 ImageResource then print ": an image " else if r.kind == u32 OutlineResource then print ": an outline " else print ": a font "
    print r.w "x" r.h ", hashed in " took " us\n"
  }
}

-- The first 8 bytes of a hash in hexadecimal.
fn hex16 h arr 32 byte -> arr 16 byte = {
  let digits = "0123456789abcdef"
  var s = arr 16 byte
  for i in 0..8 {
    s[2 * i] = digits[int (h[i] >> 4)]
    s[2 * i + 1] = digits[int (h[i] & 0xF)]
  }
  s
}

-- ---- The renderer ----

-- A node to visit and what its parent gives it: its origin, scroll
-- included, the clip, whether an ancestor asked for input, its depth,
-- and the client whose node it is: the home's or, under a CELL node of
-- the home's, the client it shows, dimmed when the node asks.
type Walk = rec
  id u16,
  ox float,
  oy float,
  k canvas.Clip,
  scrollx int,
  scrolly int,
  input bool,
  depth int,
  slot int,
  dim bool

-- The walks' stack: a node's next sibling and its first child per level.
global walks arr 68 Walk = arr 68 Walk

fn max a int, b int -> int = if a > b then a else b
fn min a int, b int -> int = if a < b then a else b

-- How far along a motion is at t of it, 0 to 1: evenly, or easing out,
-- 1 - (1 - t)^2.
fn eased curve Curve, t float -> float = if curve == EaseOut then 1 - (1 - t) * (1 - t) else t

fn between a f32, b f32, e float -> f32 = f32 (float a + (float b - float a) * e)

-- Every moving node of the client at frame f: its position and scroll
-- from where the motion started towards the record's, by the curve; at
-- the motion's last frame they are the record's exactly, and the motion
-- is over. Frames are the clock, so a boot draws the same frames.
fn advance k int, f int = {
  for j in 0..NODES {
    let i = k * NODES + j
    if nodes[i].used && nodes[i].moving then {
      let t = float (u64 f - nodes[i].startframe) / float nodes[i].frames
      clients[k].moved = true
      if t >= 1 then {
        nodes[i].moving = false
        nodes[i].curx = nodes[i].n.x
        nodes[i].cury = nodes[i].n.y
        nodes[i].cursx = nodes[i].n.scrollx
        nodes[i].cursy = nodes[i].n.scrolly
        continue
      }
      stillmoving = stillmoving + 1
      let e = eased nodes[i].n.curve t
      nodes[i].curx = between nodes[i].fromx nodes[i].n.x e
      nodes[i].cury = between nodes[i].fromy nodes[i].n.y e
      nodes[i].cursx = between nodes[i].fromsx nodes[i].n.scrollx e
      nodes[i].cursy = between nodes[i].fromsy nodes[i].n.scrolly e
    }
  }
}

-- ---- Input (docs/m5.md 4) ----

-- The width of a node for the hit test: text by its glyphs' cells.
fn hitw i int -> f32 = if nodes[i].n.kind == Text then f32 (int nodes[i].n.textsize * int resources[int nodes[i].resource - 1].r.cellw) else nodes[i].n.w

fn hith i int -> f32 = if nodes[i].n.kind == Text then f32 resources[int nodes[i].resource - 1].r.cellh else nodes[i].n.h

-- Both picking operations use the last frame the display reported shown.
fn pick x f32, y f32, axis int -> Hit = pickframe snapshots[visible] x y axis

-- A slot may already belong to the next client while the previous frame is on screen.
fn onscreen f ref Snapshot, k int -> bool = k >= 0 && f.showing[k] && f.ack[k].gen == clients[k].gen && !clients[k].gone && !clients[k].dropped && !clients[k].leaving

-- Prefer the deepest eligible group within the layer. Reverse order breaks ties.
-- A row inside a rounded clip is not at a point the clip's corners cut
-- off, and neither is the CELL node whose clip it is: there the pointer
-- reaches what the home has behind the node.
fn pickframe f ref Snapshot, x f32, y f32, axis int -> Hit = {
  var best = -1
  var layer = -1
  var j = f.drawn
  while j > 0 {
    j = j - 1
    let row = ref f.rows[j]
    let t = ref row.tree
    if x < t.visx || y < t.visy || x >= t.visx + t.visw || y >= t.visy + t.vish then continue
    if row.clip.round != 0 && !inround f.rounds[row.clip.round - 1] x y then continue
    if row.embed || layer >= 0 && row.slot != layer then break
    if axis < 0 then {
      if !row.input then continue
      best = j
      break
    }
    let scroll = if axis == 0 then row.scrolly else row.scrollx
    if row.input || scroll != 0 then layer = row.slot
    if scroll != 0 && (best < 0 || f.rows[scroll - 1].tree.depth > f.rows[best].tree.depth) then best = scroll - 1
  }
  if best >= 0 then {
    let r = ref f.rows[best]
    if onscreen f r.slot then return placedhit f r
  }
  Hit { slot = -1 }
}

fn placedhit f ref Snapshot, r ref Placed -> Hit = Hit { r.slot, r.tree.node.id, r.x, r.y, r.lifetime, f.ux, f.uy }

-- Whether the point x, y is inside a rounded clip: inside its rectangle
-- and not in what a corner's arc cuts off.
fn inround c canvas.Round, x f32, y f32 -> bool = {
  if x < c.x0 || y < c.y0 || x >= c.x1 || y >= c.y1 then return false
  let right = x > (c.x0 + c.x1) / 2
  let low = y > (c.y0 + c.y1) / 2
  let r = c.radii[if right then if low then 2 else 1 else if low then 3 else 0]
  let dx = if right then x - (c.x1 - r) else c.x0 + r - x
  let dy = if low then y - (c.y1 - r) else c.y0 + r - y
  dx <= 0 || dy <= 0 || dx * dx + dy * dy <= r * r
}

-- Resolve the origin of a retained target even when it no longer wins
-- the hit test. If the node was removed, its last placement supplies
-- the coordinate space for the final leave or captured release.
fn relocate f ref Snapshot, h Hit -> Hit = {
  for i in 0..f.drawn {
    let r = ref f.rows[i]
    if r.slot == h.slot && r.tree.node.id == h.node && r.lifetime == h.lifetime then return placedhit f r
  }
  h
}

-- Scroll the same live group, using its current viewport and offset.
fn scrollnode h Hit -> int = {
  let i = nodeof h.slot h.node
  if i >= 0 && nodes[i].lifetime == h.lifetime && nodes[i].n.flags & NODE_SCROLL != 0 then i else -1
}

fn shown c ref PeerCaps, displayed ref Snapshot, f Shown, duration u64 = {
  for k in 0..CLIENTS {
    if displayed.ack[k].gen == clients[k].gen && displayed.ack[k].owes && !clients[k].gone && !clients[k].leaving && !clients[k].dropped then {
      clients[k].heard = displayed.ack[k].present && !clients[k].presented
      tell c k (encode Frame { kind = MsgFrame, frame = f.frame, shown = f.when, period = f.period, composite = duration, tail = displayed.ack[k].tail }) "a frame message"
    }
  }
}

-- A row is one retained node. Glyph instances are expanded only into the bounded canvas batch.
type Placed = rec
  tree TreeNode,
  slot int,
  lifetime u64,
  x f32,
  y f32,
  clip canvas.Clip,
  resource int,
  scrollx int,
  scrolly int,
  input bool,
  dim bool,
  embed bool

type Ack = rec
  gen int,
  tail u64,
  owes bool,
  present bool

type Snapshot = rec
  id int,
  rows buffer 28672 Placed,
  drawn int,
  tiles u32,
  clients u32,
  w u32,
  h u32,
  scale f32,
  ux f32,
  uy f32,
  cursor bool,
  px f32,
  py f32,
  showing arr 7 bool,
  ack arr 7 Ack,
  faces arr 192 text.Face,
  rounds arr 7 canvas.Round,
  roundn int

global snapshots arr 2 Snapshot
global visible int = 0

-- Frame id frozen: every client's nodes where their motions have them, in
-- the order they are drawn, each with its place on the display, its clip
-- and the rounded clip it is inside. scale is the display's pixels to a
-- unit; px, py the pointer in units; and ux, uy how many units a pixel of
-- the pointer's own is each way, by which the pointer is found in this
-- frame once it is shown, whatever the display's scale is by then.
fn compose id int, px f32, py f32, cursor bool, scale f32, ux f32, uy f32, inspect bool = {
  let f = ref snapshots[id % 2]
  f.id = id
  f.scale = scale
  f.ux = ux
  f.uy = uy
  f.roundn = 0
  f.w = mode.w
  f.h = mode.h
  f.px = px
  f.py = py
  f.cursor = cursor
  f.tiles = u32 (tiles ())
  f.clients = u32 (live ())
  trim f.rows
  stillmoving = 0
  for k in 0..CLIENTS { if tiled k || shownby[k] != 0 then advance k id }
  for k in 0..CLIENTS { if tiled k then placeclient f k (tileof k) (u32 (rank k)) }
  f.drawn = f.rows.len
  for k in 0..CLIENTS {
    if inspect && clients[k].used && !clients[k].gone && !clients[k].dropped && hidden k then placeclient f k canvas.Clip { } TREE_NO_TILE
    f.showing[k] = clients[k].used && !clients[k].gone && !clients[k].leaving && !clients[k].dropped && !hidden k
    f.ack[k] = Ack { clients[k].gen, clients[k].tail, clients[k].presented || clients[k].moved, clients[k].presented }
    clients[k].presented = false
    clients[k].moved = false
  }
  for i in 0..resourcecount {
    let r = resources[i].r
    if resources[i].used && r.kind == u32 FontResource then f.faces[i] = text.Face { int r.cellw, int r.cellh, int r.cellh, r.first, r.count }
  }
}

-- A tree record's tile for a client the home does not show.
const TREE_NO_TILE u32 = 0xFFFFFFFF

-- Client k's tree into the tree object's records after those written,
-- from the origin of the clip tile, which is what is visible of it; under
-- a CELL node of the home's, the tree of the client it shows, a level
-- deeper, as the frame draws it.
fn placeclient f ref Snapshot, k int, tile canvas.Clip, tileno u32 = {
  var sp = 1
  walks[0] = Walk { id = clients[k].rootfirst, ox = float tile.x0, oy = float tile.y0, k = tile, slot = k }
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    let px = e.ox + float nodes[i].curx
    let py = e.oy + float nodes[i].cury
    let x = f32 px
    let y = f32 py
    let w = if nodes[i].n.kind == Text && nodes[i].resource != 0 then hitw i else nodes[i].n.w
    let h = if nodes[i].n.kind == Text && nodes[i].resource != 0 then hith i else nodes[i].n.h
    var tr = TreeNode { cell = clients[e.slot].cell, incarnation = clients[e.slot].incarnation, tile = tileno, x = x, y = y, depth = u32 e.depth, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy, node = nodes[i].n }
    let vis = canvas.clipto e.k x y w h
    if vis.x1 > vis.x0 && vis.y1 > vis.y0 then {
      tr.visx = vis.x0
      tr.visy = vis.y0
      tr.visw = vis.x1 - vis.x0
      tr.vish = vis.y1 - vis.y0
    }
    for t in 0..int nodes[i].n.textsize { tr.text[t] = nodes[i].text[t] }
    let mount = nodes[i].n.kind == Cell && embedded e.slot (u32 e.id) >= 0
    let scroll = tr.node.flags & NODE_SCROLL != 0
    let sx = if scroll && tr.node.contentw > tr.node.w then f.rows.len + 1 else e.scrollx
    let sy = if scroll && tr.node.contenth > tr.node.h then f.rows.len + 1 else e.scrolly
    push f.rows Placed { scrollx = sx, scrolly = sy, tree = tr, slot = e.slot, lifetime = nodes[i].lifetime, x = x, y = y, clip = e.k, resource = int nodes[i].resource - 1, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, dim = e.dim, embed = mount }
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == Group then {
      var cl = e.k
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = canvas.clipto cl x y nodes[i].n.w nodes[i].n.h
      walks[sp] = Walk { scrollx = sx, scrolly = sy, id = nodes[i].firstchild, ox = px + float nodes[i].cursx, oy = py + float nodes[i].cursy, k = cl, depth = e.depth + 1, slot = e.slot, input = e.input || nodes[i].n.flags & NODE_INPUT != 0, dim = e.dim }
      sp = sp + 1
    }
    if nodes[i].n.kind == Cell then {
      let s = embedded e.slot (u32 e.id)
      if s >= 0 then {
        var cl = canvas.clipto e.k x y w h
        var radii = nodes[i].n.radii
        let most = canvas.low w h / 2
        for c in 0..4 { if radii[c] > most then radii[c] = most }
        if (radii[0] != 0 || radii[1] != 0 || radii[2] != 0 || radii[3] != 0) && f.roundn < f.rounds.len then {
          f.rounds[f.roundn] = canvas.Round { x, y, x + w, y + h, radii }
          f.roundn = f.roundn + 1
          cl.round = f.roundn
          f.rows[f.rows.len - 1].clip.round = f.roundn
        }
        walks[sp] = Walk { id = clients[s].rootfirst, ox = px, oy = py, k = cl, depth = e.depth + 1, slot = s, dim = e.dim || nodes[i].n.flags & NODE_DIM != 0 }
        sp = sp + 1
      }
    }
  }
}

fn cellof h Hit -> u32 = if h.slot >= 0 then clients[h.slot].cell else 0
