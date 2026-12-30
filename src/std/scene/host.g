-- std.scene.host: a scene of std.scene.store for each client of a display
-- owner, and the std.scene protocol with them: their rings and
-- messages, which CELL node of the home's shows which client, the
-- resources a client sends admitted against its budget, refusals, the
-- bounded snapshots of frames, and which client the pointer and the keys
-- go to. It knows nothing of the display or window it draws on.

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
-- which is what lets its reader know it read one whole (src/sys/gateway/inspect.g,
-- snap): so what such a client puts later is in the tree at the
-- next frame drawn. While an effect's frames flow that is the next of
-- them (unseen): it writes the tree and is no change of the pixels, so
-- the desktop rests through it as through the others.
fn hidden k int -> bool = home >= 0 && k != home && store.mounts[k].node == 0

-- The tiles may have changed, a client having come or gone, or the
-- display's size, scale or period: every client that has asked for its
-- tile's size and was told one that is no longer true is told the new
-- one in an INFO it did not ask for. One that has not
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
  if home >= 0 && k != home && store.mounts[k].node != 0 then {
    let n = store.nodes[store.node home (u32 store.mounts[k].node)].n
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
fn tileof k int -> paint.Clip = {
  let r = rank k
  let w = int mode.w / tiles ()
  paint.Clip { f32 (r * w), 0, f32 ((r + 1) * w), f32 mode.h, 0 }
}

fn rank k int -> int = {
  if home >= 0 then return 0
  var r = 0
  for i in 0..k { if clients[i].used && !clients[i].gone then r = r + 1 }
  r
}

-- ---- The home's CELL nodes ----

-- The live client of cell, not the home, -1 for none.
fn clientof cell u32 -> int = {
  for k in 0..CLIENTS {
    if k != home && clients[k].used && !clients[k].gone && !clients[k].dropped && clients[k].cell == cell then return k
  }
  -1
}

-- Which client each CELL node of the home's shows, found anew whenever
-- the home's tree changed or a client came or went, into the store's
-- mounts, which the walk follows: a node that names a cell that is no
-- client shows nothing, and a client no node names is not drawn and
-- takes no input, losing the pointer and the keys when it is shown no
-- more (forget). Each client whose tile's size so changed is told
-- (retile), and the pointer finds what is under it again.
fn embeds c ref PeerCaps = {
  var found = arr 7 u16
  if home >= 0 && !clients[home].dropped then {
    for j in 0..store.NODES {
      let i = home * store.NODES + j
      if store.nodes[i].used && store.nodes[i].n.kind == Cell then {
        let s = clientof store.nodes[i].n.cell
        if s >= 0 then found[s] = u16 (j + 1)
      }
    }
  }
  var changed = false
  for k in 0..CLIENTS {
    if found[k] != store.mounts[k].node then changed = true
    store.mounts[k] = store.Mount { home, found[k] }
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
  gpurecv opt rchan wgpu.Note,
  clipboardgrant opt rchan clipboard.Grant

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

-- Each client has one scene in the store.
const CLIENTS int = store.SCENES

-- The desktop writes TreeHeader, one store.TreeNode per row, then the
-- frame number again. The gateway copies these bytes for the Mac inspector.
-- Init clears TreeHeader and Picture before lending the object again.
const TREE_HEADER_BYTES int = 128

const TREE_NODE_BYTES int = 504
const PICTURE_HEADER_BYTES int = 32
const TREE_NODES_MAX int = 8192
const TREE_SIZE int = 37748736

-- The picture in the tree object: its
-- header, where its rows start and how many bytes of them it holds.
type Picture = rec
  frame u64,
  w u32,
  h u32,
  pitch u32,
  reserved u32,
  pad u64

const PICTURE int = 4194304
const PICTURE_ROWS int = 4198400
const PICTURE_MAX int = TREE_SIZE - PICTURE_ROWS

-- A ring's record header. The host reads the kind as a raw word to refuse unknown tags.
type RecordHead = rec size u32, kind u32, seq u64

-- What a client sends (the receiving side of scene.Up): every kind in one layout,
-- the object of a RING or a RESOURCE in the slot, the cell of a KEYS,
-- the channel a GPU's answer goes on in the reply slot.
type Up = rec
  kind u32,
  cell u32,
  resource store.Resource,
  object opt cap Memory,
  reply opt wchan wgpu.Grant,
  caret Caret

-- A client's message as its forwarder hands it on: the client's slot, the
-- slot's generation then, so that a gone client's last messages are not
-- taken for its successor's, and the message; or, end, that the client is
-- gone and what Bedrock held of it was handed on.
type Fwd = rec
  slot int,
  gen int,
  m Up,
  end bool

-- The tree for the inspector (docs/m6.md 6),
-- before a store.TreeNode for each row.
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

-- ---- The state: globals, but for the handles, which are main's ----

-- The handles of the clients and of what they sent, by slot: the end
-- that sends to each, the task that forwards its messages, the task that
-- sends what waits for it (deliver), its ring; the objects pending or
-- held for resources (store.Objects); the Input, held so that its records
-- come; the tree object; the Display; what the events come on, init's
-- messages, the frames shown and the Input's records; and the channel the
-- forwarders put the clients' messages into, with the end a new forwarder
-- gets a clone of.
type PeerCaps = rec
  txs arr 7 opt wchan Msg,
  fw arr 7 opt task int,
  stops arr 7 opt wchan bool,
  senders arr 7 opt task int,
  rings arr 7 opt paint.Mapped,
  res store.Objects,
  fwdtx wchan Fwd,
  mint opt wchan wgpu.Note

-- A client: its slot, which orders its tile among the others';
-- presented that it presented since the last frame was drawn, and asked
-- that it asked for the next one (NEXT), either of which has it told of
-- the frame drawn next; heard that the last tick showed a frame that held
-- a present of its and it has not presented since (waits); listed that a present of its has had a frame
-- drawn, and so its nodes written to the inspector's tree (hidden); held
-- is the bytes of the resources it sent, letgo how many of them it has
-- let go (RELEASE) that a node of its still names, which a present
-- looks at again (shed), and told is the last INFO reply. gpuasked is
-- that it asked for a GPU stream, and gpuname the name the host gave
-- the one it was vouched for, 0 for none (gpu).
type Client = rec
  used bool,
  gone bool,
  dropped bool,
  presented bool,
  heard bool,
  listed bool,
  asked bool,
  hasring bool,
  leaving bool,
  told opt Info,
  goneno int,
  cell u32,
  incarnation u64,
  gen int,
  tail u64,
  held u64,
  letgo int,
  gpuasked bool,
  gpuname u32,
  caret Caret

-- A client's node under the pointer, held or focused: slot -1 for none.
-- ox, oy is the node's origin on the display, and ux, uy how many units
-- of its frame a pixel of the pointer's is (Snapshot). quiet is whether
-- the node, or a node over it, said QUIET in the frame the hit was
-- found in, which is when a host decides whether to tell it of the
-- pointer's coming. With bar not 0 the hit is the scene's own bar of
-- that node, a scroll group, along the axis bar is one more than, and
-- ox, oy the origin of the band along the group's edge that takes the
-- pointer for it. above is whether the node is a surface or under one.
type Hit = rec
  slot int,
  node u32,
  ox f32,
  oy f32,
  lifetime u64,
  ux f32,
  uy f32,
  scale f32,
  quiet bool,
  touch bool,
  bar int,
  above bool

global mode Mode = Mode { }

-- The home's slot, -1 for none: the client init named the home
-- (BOOT_CLIENT_HOME), which has the whole display.
global home int = -1

-- The slot whose channel is one of this cell's and no other cell's: the
-- window of a Home that owns the display (sys.desktop.own). -1 when
-- every client is a cell.
global own int = -1

global clients arr 7 Client = arr 7 Client

-- The names given to clients' GPU streams so far: each is one more than
-- the last, so no client has the name one before it had.
global gpunames u32 = 0

global seen int = 0
global gones int = 0
global resourcecaps int = 0
global dirty bool = false

-- A client the home does not show presented since whoever draws last
-- looked (and cleared it): the next frame has rows of its for the
-- inspector's tree though nothing on the display changed.
global unseen bool = false

global refusals int = 0

-- Ticks of the cell's counter as microseconds: the whole seconds and the
-- rest apart, so that a count of days does not pass what an int holds.
fn us t int -> int = {
  let hz = cpuHz ()
  t / hz * 1000000 + t % hz * 1000000 / hz
}

fn live -> int = {
  var n = 0
  for i in 0..CLIENTS { if clients[i].used && !clients[i].gone then n = n + 1 }
  n
}

-- ---- Clients ----

-- A message that waits for room in its client's Channel. The largest a
-- host sends is a Composition.
type Held = rec size int, bytes arr 224 byte

-- The messages that wait for one client, oldest first from first on, in
-- a ring of places. Its sender (deliver) offers the oldest, so that one
-- is never changed.
type Line = rec first int, n int, held arr PLACES Held

global lines arr 7 Line

-- How many messages of input wait for a client at most: as many as Bedrock
-- holds for the display's owner (SYS_INPUT_QUEUE), so that a burst that
-- fits there fits here. The eight places after them are for what input
-- must not crowd out: a client that takes nothing, and presents again only
-- when it heard its FRAME, can be owed two frames, its new size beside the
-- one its sender offers, and an end for each of its four surfaces.
const INPUTS int = 256

const PLACES int = INPUTS + 8

-- Set by a compositor whose cell holds a window (own): rung when nothing
-- waits for that window any more (sys.desktop.hold).
global drained opt wchan bool

-- Sends bytes to client k and never waits for it: what its Channel has no
-- room for now waits in the client's line, and so does what comes after
-- it, so a client hears all that its host says in the order it was said.
-- Each client has a line of its own, so one that takes nothing costs the
-- others nothing. False when the message is lost: the line is full, or
-- the client closed its Channel or is gone. The window of a Home that owns
-- the display (own) is not waited for either. It is a coroutine of this
-- cell, and it waits in its sends to the compositor until they are taken:
-- a compositor that waited in a send to it could leave both asleep. While
-- its line holds something no input is read, any client's
-- (sys.desktop.hold).
fn post c ref PeerCaps, k int, bytes Msg -> bool = {
  var went = false
  if let t = c.txs[k] then {
    let idle = lines[k].n == 0
    var full = !idle
    if idle then went = select {
      send t bytes ok => ok
      default => {
        full = true
        false
      }
    }
    if full then went = wait k bytes
    if full && idle then c.senders[k] = Some (spawn coro deliver k clients[k].gen (clone t))
    c.txs[k] = Some t
  }
  went
}

-- Puts bytes at the end of client k's line, or in the place of the last
-- message there when they make it out of date. False when there is no
-- place for them. This cell's window has an answer for each time it asks
-- for its size.
fn wait k int, bytes Msg -> bool = {
  let line = ref lines[k]
  assert bytes.len <= line.held[0].bytes.len
  let what = try kind bytes
  if what == MsgInfo && k != own then dropinfo line
  let last = line.n - 1
  var spot = line.n
  if last > 0 && replaces what bytes line.held[(line.first + last) % PLACES] then spot = last else {
    let kept = what == MsgFrame || what == MsgInfo || what == MsgEnded
    if line.n >= (if kept then PLACES else INPUTS) then return false
    line.n = line.n + 1
  }
  let h = ref line.held[(line.first + spot) % PLACES]
  h.size = bytes.len
  for i in 0..bytes.len { h.bytes[i] = bytes[i] }
  true
}

-- Takes the tile's size that waits out of a line, for a newer one goes to
-- its end: a client that asked for its size has heard all that was said
-- before the answer once that comes.
fn dropinfo line ref Line = {
  var to = 1
  for i in 1..line.n {
    let h = ref line.held[(line.first + i) % PLACES]
    if try decode MessageKind h.bytes[0..4] == MsgInfo then continue
    if to != i then line.held[(line.first + to) % PLACES] = line.held[(line.first + i) % PLACES]
    to = to + 1
  }
  if line.n > 1 then line.n = to
}

-- Whether a message of kind what says all that h does, which waits: the
-- pointer's place over the same node or the same group's offset.
fn replaces what MessageKind, bytes Msg, h ref Held -> bool = {
  let old = h.bytes[0..h.size]
  let before = try decode MessageKind old[0..4]
  if before != what then return false
  if what == MsgScrolled then return (try decode Scrolled old).node == (try decode Scrolled bytes).node
  if what != MsgPointer then return false
  let p = try decode Pointer old
  let q = try decode Pointer bytes
  p.what == PointerMove && q.what == PointerMove && p.node == q.node
}

-- Sends what waits for client k, each message when the Channel has room
-- for it, which Bedrock says (docs/lang.md 4, "Limits"), until nothing
-- waits. The slot may have gone to another client meanwhile (gen). What
-- waits for a client that closed its Channel is dropped.
fn deliver k int, gen int, t wchan Msg -> int = {
  let line = ref lines[k]
  while line.n != 0 {
    let h = ref line.held[line.first]
    let went = send t (copy h.bytes[0..h.size])
    if clients[k].gone || clients[k].gen != gen then return 0
    line.first = (line.first + 1) % PLACES
    line.n = if went then line.n - 1 else 0
  }
  if k == own then select {
    send drained true _ => { }
    default => { }
  }
  0
}

-- A message to client k, never a wait (post): one that is lost has a line
-- that says so.
fn tell c ref PeerCaps, k int, bytes arr byte, what str = {
  if !post c k bytes then print "compositor: cell " clients[k].cell ": " what " did not go: too much waits for it or it closed its Channel\n"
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
      store.make k
    }
    if let t = m.send then c.txs[k] = Some t else fail "a client without its Channel's end, as a SEND and a RECV handle"
    if m.flags & (0xFFFFFFFF ^ BOOT_CLIENT_HOME) != 0 then fail "a CLIENT message of a flag that is not one"
    if m.flags & BOOT_CLIENT_HOME != 0 && home >= 0 then fail "a second home: init names one"
    clients[k] = Client { used = true, cell = m.cell, incarnation = m.clientincarnation, gen = clients[k].gen + 1 }
    store.stamps[k] = store.Stamp { m.cell, m.clientincarnation, clients[k].gen }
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
-- gone (stop); then what Bedrock still holds of it, taken without a wait, and
-- a last Fwd that says it ended. EOF alone does not revoke a living
-- client's resources. Wait for the independent cell exit notification.
fn forward k int, gen int, rx rchan Up, stop rchan bool, out wchan Fwd -> int = {
  loop {
    select {
      recv stop _ => break
      recv rx message => if let m = message then {
        if !send out Fwd { k, gen, m, false } then return 0
      } else {
        let _ = recv stop
        break
      }
    }
  }
  for _ in 0..DRAIN {
    select {
      recv rx message => if let m = message then {
        if !send out Fwd { k, gen, m, false } then return 0
      } else break
      default => break
    }
  }
  if !send out Fwd { k, gen, Up { }, true } then return 0
  0
}

-- What a forwarder takes once its client is gone, at most: what the
-- client sent before its end is in Bedrock's queue, whose 16 slots
-- (SYS_CHANNEL_DEPTH) a send cannot overfill, or already in the runtime's
-- stash for the channel, which holds no more; a cell the client gave its
-- end to can send past that, and is not waited for.
const DRAIN int = 32

-- Bedrock said the client's cell is gone: its tile goes, the others widening
-- over it (retile), and what it gave is given back. Its tree goes first, so that no node names a
-- resource; then its handles: its Channel's end, the task that forwards
-- its messages, its ring and its own object of every resource it sent.
-- A home that goes leaves the display to the other clients' tiles.
fn gone c ref PeerCaps, k int = {
  clients[k].gone = true
  if home == k then home = -1
  if own == k then own = -1
  clients[k].presented = false
  revoked[k] = true
  store.clearnodes k
  clients[k].hasring = false
  c.txs[k] = None
  c.fw[k] = None
  c.stops[k] = None
  c.senders[k] = None
  lines[k].n = 0
  c.rings[k] = None
  for i in 0..store.resourcecount {
    if store.resources[i].used && store.resources[i].sent[k] then unsent c i k
  }
}

-- A pending outline upload survives the departure of its first sender
-- until the last hold goes. Other resources have one object per sender.
fn unsent c ref PeerCaps, i int, k int = {
  let shared = store.resources[i].r.kind == u32 OutlineResource
  resourcecaps = resourcecaps - 1
  store.unsend i k
  if !shared then c.res[i * CLIENTS + k] = None else if !store.resources[i].used then c.res[i * CLIENTS] = None
}

global revoked arr 7 bool
global keyrequest opt u32

-- A report belongs to its channel's client. Invalid reports withdraw the
-- caret so a host cannot continue a composition with obsolete geometry.
fn reportcaret k int, a Caret = {
  clients[k].caret = Caret { }
  if a.field != TextInput && a.field != MultiInput && a.field != SecretInput then return
  if a.node == 0 || a.generation == 0 || !store.position a.x || !store.position a.y then return
  if a.w <= 0 || a.h <= 0 || !store.extent a.w || !store.extent a.h then return
  clients[k].caret = a
}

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
          c.rings[k] = Some paint.Mapped { mem = h, bytes = v }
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
    if clients[k].letgo != 0 then shed c k
    if k == home then embeds c
    if !clients[k].dropped then {
      clients[k].presented = true
      clients[k].heard = false
      if !hidden k || !clients[k].listed then dirty = true else unseen = true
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
  if kind == u32 MsgRelease then {
    release c k w.m.resource.hash
    return
  }
  if kind == u32 MsgCaret then {
    reportcaret k w.m.caret
    return
  }
  if kind == u32 MsgKeys then {
    if k != home then refuse c k RefusedKeys 0 NoReason else keyrequest = Some w.m.cell
    return
  }
  if kind == u32 MsgNext then {
    clients[k].asked = true
    if !hidden k then dirty = true
    return
  }
  if kind == u32 MsgExitFullscreen then return
  if kind == u32 MsgGpu then {
    gpu c k w
    return
  }
  print "compositor: cell " clients[k].cell ": a message of an unknown kind, dropped\n"
}

-- A client asks for a GPU stream of its own (std.scene.MsgGpu): its message
-- brought the channel the answer goes on.
-- The host vouches for it to the gpu cell on c.mint, a handle of the
-- compositor's own Channel to that cell, and the gpu cell makes the
-- stream and answers the client (cell/gpu.h, GPU_NOTE_MINT): the host
-- never holds the stream. The note gives the stream a name of the
-- host's, by which the store shows a texture the client draws
-- (std.scene.store.texture) and nobody else's. One ask in a client's life goes on, so that
-- the gpu cell's places are not one client's to take. The host answers
-- itself, with the reason and no stream, when the client asked before,
-- when it has no gpu cell to ask, as a worker's host has none, or when
-- the note did not go. That answer is never a wait, as no message of
-- the host's to a client is (tell): the channel is the client's own,
-- and a send that waited for a client to take it would keep every
-- other client's frames and input waiting with it. A client that is
-- not there to take it loses it, with a line.
fn gpu c ref PeerCaps, k int, w ref Fwd = {
  if let reply = w.m.reply then {
    if !clients[k].gpuasked then {
      clients[k].gpuasked = true
      if let tx = c.mint then {
        gpunames = gpunames + 1
        let went = sendraw tx (wgpu.mintnote gpunames) (clone reply)
        c.mint = Some tx
        if went then {
          clients[k].gpuname = gpunames
          return
        }
      }
    }
    select {
      send reply wgpu.Grant { reason = wgpu.GONE_NO_SERVICE } _ => { }
      default => print "compositor: cell " clients[k].cell ": the refusal of a GPU stream did not go: nobody takes it on the channel it asked with\n"
    }
  } else print "compositor: cell " clients[k].cell ": asked for a GPU stream with no channel to answer on, dropped\n"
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
  revoked[k] = true
  store.clearnodes k
  dirty = true
  embeds c
}

-- One record, its body of size bytes at off, applied or refused.
fn apply c ref PeerCaps, k int, r RecordHead, v view byte, off int, size int = {
  let reason = applied k r v off size
  if reason != NoReason then refuse c k RefusedRecord r.seq reason
}

-- What record r of client k's ring does to its scene: a node put, a
-- node deleted, a node's look in a state, a canvas's list or its
-- texture, or nothing for the ring's padding. NoReason, or why it
-- was not taken. A function of its own, which sends nothing, so that
-- apply has one refusal to send: a function that sends is compiled
-- into each place that calls it.
fn applied k int, r RecordHead, v view byte, off int, size int -> RefusalReason = {
  if r.kind == u32 NodePut then {
    if size < NODE_BYTES then return BadText
    if let n = decode Node v[off..off + NODE_BYTES] then {
      if NODE_BYTES + int n.textsize > size then return BadText
      return store.put k n v (off + NODE_BYTES) (cellcheck k n)
    }
    return BadKind
  }
  if r.kind == u32 NodeDelete then {
    if size < 4 then return BadText
    return if store.delete k (load u32 v off) then NoReason else BadId
  }
  if r.kind == u32 NodeState then {
    if size < STATE_BYTES then return BadText
    if let st = decode State v[off..off + STATE_BYTES] then return store.state k st
    return BadKind
  }
  if r.kind == u32 NodeList then {
    if size < LIST_BYTES then return BadText
    if let l = decode List v[off..off + LIST_BYTES] then {
      if int l.size > size - LIST_BYTES then return BadText
      return store.list k l.id v (off + LIST_BYTES) (int l.size)
    }
    return BadKind
  }
  if r.kind == u32 NodeTexture then {
    if size < TEXTURE_BYTES then return BadText
    if let t = decode CanvasTexture v[off..off + TEXTURE_BYTES] then return store.texture k t clients[k].gpuname
    return BadKind
  }
  if r.kind == u32 Pad then return NoReason
  BadKind
}

-- The node a hit names, when it is still that node and the hit is not
-- of a bar of it: its index in the store, or -1.
fn hitnode h Hit -> int = {
  if h.slot < 0 || h.bar != 0 then return -1
  let i = store.nodeof h.slot h.node
  if i >= 0 && store.nodes[i].lifetime == h.lifetime then i else -1
}

-- A CELL node put by client k: NoReason or its refusal reason, which
-- store.put returns where its checks reach a CELL node. Only the home's,
-- and of a cell that is not the home's own nor another of its CELL
-- nodes'. NoReason for a node of another kind, or of an
-- id the put refuses before.
fn cellcheck k int, r Node -> RefusalReason = {
  if r.kind != Cell || r.id == 0 || int r.id > store.NODES then return NoReason
  if k != home || r.cell == clients[k].cell then return BadCell
  for j in 0..store.NODES {
    let o = k * store.NODES + j
    if j + 1 != int r.id && store.nodes[o].used && store.nodes[o].n.kind == Cell && store.nodes[o].n.cell == r.cell then return BadCell
  }
  NoReason
}

-- ---- Resources ----

-- A RESOURCE message: the object mapped, and refused unless it holds the
-- bytes its header describes (hold).
-- Validate and upload the same private copy of the half-float samples.
fn resource c ref PeerCaps, k int, w ref Fwd = {
  let r = w.m.resource
  if let h = w.m.object then {
    let reason = store.resourcecheck r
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
              blit bytes[0..n] v[0..n]
              hold c k r { mem = snapshot, bytes = bytes }
              return
            }
          }
          refuse c k RefusedResource 0 BadFull
          return
        }
        hold c k r { mem = h, bytes = v }
        return
      }
    }
  }
  refuse c k RefusedResource 0 BadKind
}

-- A resource's object o, mapped, into the store's table
-- (store.admit), charged per sender until unsent. A client's resources
-- hold at most RESOURCE_SIZE_MAX bytes in all.
-- One pending upload per immutable outline, one charge per sender.
fn hold c ref PeerCaps, k int, r store.Resource, o paint.Mapped = {
  print "compositor: cell " clients[k].cell " resource " (hex16 r.hash)
  let a = store.admit k r o.bytes (resourcecaps != store.RESOURCES && clients[k].held + r.size <= store.RESOURCE_SIZE_MAX)
  let took = us a.ticks
  if a.how == store.BadName then {
    print ": the bytes do not hash to the name, refused\n"
    refuse c k RefusedResource 0 BadHash
    return
  }
  if a.how == store.Sent then {
    print ": already held\n"
    clients[k].letgo = left k
    return
  }
  if a.how == store.Conflicting then {
    print ": conflicting resource description, refused\n"
    refuse c k RefusedResource 0 BadResource
    return
  }
  if a.how == store.NoRoom then {
    print ": no room, refused\n"
    refuse c k RefusedResource 0 BadFull
    return
  }
  if a.how == store.BadFont then {
    refuse c k RefusedResource 0 BadResource
    return
  }
  if a.how == store.BadBands then {
    print ": invalid curve bands, refused\n"
    refuse c k RefusedResource 0 BadResource
    return
  }
  if a.how == store.BadRgb then {
    print ": non-finite RGB, refused\n"
    refuse c k RefusedResource 0 BadColor
    return
  }
  if a.how == store.Shared then print ": already held\n"
  if r.kind != u32 OutlineResource then c.res[a.i * CLIENTS + k] = Some o else if a.how == store.Entered then c.res[a.i * CLIENTS] = Some o
  resourcecaps = resourcecaps + 1
  clients[k].held = clients[k].held + r.size
  if a.how == store.Shared then return
  if r.kind == u32 ColorFontResource then {
    print ": a COLRv1 font, " r.size " bytes, hashed in " took " us\n"
    return
  }
  if r.kind == u32 ImageResource then print ": an image " else print ": an outline "
  print r.w "x" r.h ", hashed in " took " us\n"
}

-- How many resources client k let go and has yet, for its nodes.
fn left k int -> int = {
  var n = 0
  for i in 0..store.resourcecount {
    if store.resources[i].used && store.resources[i].sent[k] && store.resources[i].left[k] then n = n + 1
  }
  n
}

-- A RELEASE message: the client lets the resource of
-- that hash go, and one it did not send or has let go is refused. The
-- client's object of it and its room go when no node of the client's
-- names it (shed): now, or at a PRESENT of the client's after.
fn release c ref PeerCaps, k int, hash arr 32 byte = {
  if store.letgo k hash < 0 then {
    print "compositor: cell " clients[k].cell " resource " (hex16 hash) ": let go, and not the client's: refused\n"
    refuse c k RefusedResource 0 BadResource
    return
  }
  shed c k
}

-- What client k let go and no node of its names goes: its object of the
-- resource, and the room that held (hold). letgo is how many it let go
-- and has yet.
fn shed c ref PeerCaps, k int = {
  for i in 0..store.resourcecount {
    if store.resources[i].used && store.resources[i].sent[k] && store.resources[i].left[k] && store.unnamed k i then {
      clients[k].held = clients[k].held - store.resources[i].r.size
      unsent c i k
    }
  }
  clients[k].letgo = left k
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

fn max a int, b int -> int = if a > b then a else b
fn min a int, b int -> int = if a < b then a else b

-- ---- Input (docs/m5.md 4) ----

-- Both picking operations use the last frame the display reported shown.
fn pick x f32, y f32, axis int -> Hit = pickframe snapshots[visible] x y axis

-- A slot may already belong to the next client while the previous frame is on screen.
fn onscreen f ref Snapshot, k int -> bool = k >= 0 && f.showing[k] && f.ack[k].gen == clients[k].gen && !clients[k].gone && !clients[k].dropped && !clients[k].leaving

-- The client's node in frame f a pick at x, y finds (store.pick), when
-- that client is on screen.
fn pickframe f ref Snapshot, x f32, y f32, axis int -> Hit = {
  let best = store.pick f.frame x y axis
  if best >= 0 then { if onscreen f f.frame.rows[best].slot then return placedhit f best }
  Hit { slot = -1 }
}

-- Row i of frame f as a hit.
fn placedhit f ref Snapshot, i int -> Hit = {
  let r = ref f.frame.rows[i]
  Hit { r.slot, r.tree.node.id, r.tree.x, r.tree.y, r.lifetime, f.frame.ux, f.frame.uy, f.frame.scale, r.quiet, r.touch, int r.tree.bar, i >= f.frame.above }
}

-- Whether frame f shows a surface that is open still: one ended or
-- deleted since the frame was made is no chain's.
fn chainin f ref Snapshot -> bool = {
  for i in f.frame.above..f.frame.drawn {
    let r = ref f.frame.rows[i]
    if store.openrow r then return true
  }
  false
}

-- Whether the frame on screen shows an open surface: a chain is open,
-- and the pointer and the keys are its (docs/scene.md 3.9).
fn chain -> bool = chainin snapshots[visible]

-- The programs whose surfaces the store ended are told, once each
-- surface, and a frame is due without them. A host calls this after
-- what may have ended one: a ring's drain, where a new surface ends
-- others, a scene's own puts, and an input record that ended them all
-- (store.endall). The display's owner calls it before it takes its
-- next event, so that a program hears an end before what the next
-- input sends it. One whose surface its program deleted since has
-- nothing left to tell.
fn tellends c ref PeerCaps = {
  if store.endings != toldendings then {
    toldendings = store.endings
    dirty = true
  }
  for e in 0..store.nends {
    let k = store.ends[e].slot
    let id = store.ends[e].id
    if !clients[k].used || clients[k].gone || clients[k].dropped || !store.isended k id then continue
    tell c k (encode Ended { kind = MsgEnded, node = id }) "a surface's end"
  }
  store.nends = 0
}

-- store.endings as tellends last saw it.
global toldendings int = 0

-- Resolve the origin of a retained target even when it no longer wins
-- the hit test. If the node was removed, its last placement supplies
-- the coordinate space for the final leave or captured release.
fn relocate f ref Snapshot, h Hit -> Hit = {
  for i in 0..f.frame.drawn {
    let r = ref f.frame.rows[i]
    if r.slot == h.slot && r.tree.node.id == h.node && r.lifetime == h.lifetime && int r.tree.bar == h.bar then return placedhit f i
  }
  h
}

-- Scroll the same live group, using its current viewport and offset.
fn scrollnode h Hit -> int = {
  let i = store.nodeof h.slot h.node
  if i >= 0 && store.nodes[i].lifetime == h.lifetime && store.nodes[i].n.flags & NODE_SCROLL != 0 then i else -1
}

fn shown c ref PeerCaps, displayed ref Snapshot, f Shown, duration u64 = {
  for k in 0..CLIENTS {
    if displayed.ack[k].gen == clients[k].gen && displayed.ack[k].owes && !clients[k].gone && !clients[k].leaving && !clients[k].dropped then {
      clients[k].heard = displayed.ack[k].present && !clients[k].presented
      tell c k (encode Frame { kind = MsgFrame, frame = f.frame, shown = f.when, period = f.period, composite = duration, tail = displayed.ack[k].tail }) "a frame message"
    }
  }
}

type Ack = rec
  gen int,
  tail u64,
  owes bool,
  present bool

-- A frame of the store's and what the clients have to do with it: the
-- display's size in units, w by h, its tiles and live clients; whether
-- the cursor is drawn and where, px, py in units; which clients it shows
-- and what each is owed when it is shown (shown).
type Snapshot = rec
  frame store.Frame,
  zoom f32,
  tiles u32,
  clients u32,
  w u32,
  h u32,
  cursor bool,
  px f32,
  py f32,
  showing arr 7 bool,
  ack arr 7 Ack

-- The local display owner can zoom out without resizing its clients.
-- Freeze the zoom with the frame so input follows the last presentation.
global zoom f32 = 1

global snapshots arr 2 Snapshot
global visible int = 0

-- Frame id frozen (store.Frame): every tiled client's scene placed in
-- its tile, and under a CELL node of the home's the client it shows,
-- then the surfaces they hold, over them all on the whole display;
-- then, for the inspector, a client the home does not show. tick is
-- the display's tick the frame is shown at, where the scenes' motions
-- are advanced to; scale is the display's pixels to a unit; px, py the
-- pointer in units; and ux, uy how many units a pixel of the pointer's
-- own is each way. A client that presented or asked for the next frame
-- since the last one is told of this one, and no other.
fn compose id int, tick u64, px f32, py f32, cursor bool, scale f32, ux f32, uy f32, inspect bool = {
  let s = id % 2
  snapshots[s].zoom = zoom
  store.open snapshots[s].frame id (scale * zoom) (ux / zoom) (uy / zoom)
  snapshots[s].w = mode.w
  snapshots[s].h = mode.h
  snapshots[s].px = px
  snapshots[s].py = py
  snapshots[s].cursor = cursor
  snapshots[s].tiles = u32 (tiles ())
  snapshots[s].clients = u32 (live ())
  for k in 0..CLIENTS {
    if tiled k || store.mounts[k].node != 0 then store.advance k tick else store.barsdrop k
  }
  for k in 0..CLIENTS {
    if !tiled k then continue
    var clip = tileof k
    if k == own && zoom != 1 then {
      clip.x1 = clip.x1 / zoom
      clip.y1 = clip.y1 / zoom
    }
    store.place snapshots[s].frame k clip (u32 (rank k))
  }
  snapshots[s].frame.above = snapshots[s].frame.rows.len
  store.above snapshots[s].frame paint.Clip { 0, 0, f32 mode.w, f32 mode.h, 0 }
  snapshots[s].frame.drawn = snapshots[s].frame.rows.len
  for k in 0..CLIENTS {
    if inspect && clients[k].used && !clients[k].gone && !clients[k].dropped && hidden k then {
      store.place snapshots[s].frame k { } TREE_NO_TILE
      store.above snapshots[s].frame { }
    }
    snapshots[s].showing[k] = clients[k].used && !clients[k].gone && !clients[k].leaving && !clients[k].dropped && !hidden k
    let answers = clients[k].presented || clients[k].asked
    snapshots[s].ack[k] = Ack { clients[k].gen, clients[k].tail, answers, clients[k].presented }
    clients[k].presented = false
    clients[k].asked = false
  }
}

-- A tree record's tile for a client the home does not show.
const TREE_NO_TILE u32 = 0xFFFFFFFF

fn cellof h Hit -> u32 = if h.slot >= 0 then clients[h.slot].cell else 0
