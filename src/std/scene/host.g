-- std.scene.host: a scene of std.scene.store for each client of a display
-- owner, and the protocol of cell/scene.h with them: their rings and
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
-- which is what lets its reader know it read one whole (apps/gateway.c,
-- tree_reply): so what such a client puts later is in the tree at the
-- next frame drawn.
fn hidden k int -> bool = home >= 0 && k != home && store.mounts[k].node == 0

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

-- The protocol of cell/scene.h, its numbers under the header's names: a
-- client has a scene of the store's.
const CLIENTS int = store.SCENES

const TREE_NODES_MAX int = 8192

-- A ring's record header, struct scene_record.
type RecordHead = rec size u32, kind u32, seq u64

-- What a client sends, struct scene_msg_client: every kind in one layout,
-- the object of a RING or a RESOURCE in the slot, the cell of a KEYS.
type Up = rec
  kind u32,
  cell u32,
  resource store.Resource,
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

-- The tree for the inspector (docs/m6.md 6): struct scene_tree_header,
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
  rings arr 7 opt paint.Mapped,
  res store.Objects,
  fwdtx wchan Fwd

-- A client: its slot, which orders its tile among the others';
-- presented that it presented since the last frame was drawn, and asked
-- that it asked for the next one (NEXT), either of which has it told of
-- the frame drawn next; heard that the last tick showed a frame that held
-- a present of its and it has not presented since (waits); listed that a present of its has had a frame
-- drawn, and so its nodes written to the inspector's tree (hidden); held
-- is the bytes of the resources it sent, and told is the last INFO reply.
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
  held u64

-- A client's node under the pointer, held or focused: slot -1 for none.
-- ox, oy is the node's origin on the display, and ux, uy how many units
-- of its frame a pixel of the pointer's is (Snapshot). quiet is whether
-- the node, or a node over it, said QUIET in the frame the hit was
-- found in, which is when a host decides whether to tell it of the
-- pointer's coming. With bar not 0 the hit is the scene's own bar of
-- that node, a scroll group, along the axis bar is one more than, and
-- ox, oy the origin of the band along the group's edge that takes the
-- pointer for it. above is whether the node is a surface or under one,
-- and field whether it is a field.
type Hit = rec
  slot int,
  node u32,
  ox f32,
  oy f32,
  lifetime u64,
  ux f32,
  uy f32,
  quiet bool,
  bar int,
  above bool,
  field bool

global mode Mode = Mode { }

-- The home's slot, -1 for none: the client init named the home
-- (cell/scene.h, SCENE_CLIENT_HOME), which has the whole display.
global home int = -1

global clients arr 7 Client = arr 7 Client
global seen int = 0
global gones int = 0
global resourcecaps int = 0
global dirty bool = false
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
  store.clearnodes k
  clients[k].hasring = false
  untake k
  c.txs[k] = None
  c.fw[k] = None
  c.stops[k] = None
  c.rings[k] = None
  for i in 0..store.resourcecount {
    if store.resources[i].used && store.resources[i].sent[k] then unsent c i k
  }
}

-- The client's own object of a resource goes with the client; with no
-- sender left the resource is no more.
fn unsent c ref PeerCaps, i int, k int = {
  c.res[i * CLIENTS + k] = None
  resourcecaps = resourcecaps - 1
  store.unsend i k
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
  if kind == u32 MsgNext then {
    clients[k].asked = true
    if !hidden k then dirty = true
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

-- What a present does to fields is taken by the text it has the scene
-- work over (applied, FIELD_WORK), counted from here.
fn drainring c ref PeerCaps, k int, v view byte = {
  if load u32 v 0 != RING_MAGIC || load u32 v 4 != u32 RING_SIZE then {
    dropclient c k
    return
  }
  let head = load u64 v 8
  let room = u64 (RING_SIZE - RING_HEADER)
  var tail = clients[k].tail
  field.work = 0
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
  untake k
  dirty = true
  embeds c
}

-- One record, its body of size bytes at off, applied or refused.
fn apply c ref PeerCaps, k int, r RecordHead, v view byte, off int, size int = {
  let reason = applied k r v off size
  if reason != NoReason then refuse c k RefusedRecord r.seq reason
}

-- What record r of client k's ring does to its scene: a node put, a
-- node deleted, a node's look in a state, or nothing for the ring's
-- padding. NoReason, or why it
-- was not taken. A function of its own, which sends nothing, so that
-- apply has one refusal to send: a function that sends is compiled
-- into each place that calls it.
-- The ring is the client's to write still: the bytes are checked
-- and used as they are in a copy of them here.
-- A FIELD's put and a FIELD record but a READ are refused (BadFull)
-- once the records of this present had FIELD_WORK bytes of field text
-- worked over (field.work, which drainring sets to 0): a put that
-- changes a field's room or look lays its text out again, and an edit
-- shapes the text it is in, so a ring of them is minutes of this cell
-- with no bound. The bytes shaped are counted where they are shaped,
-- and those stepped over a grapheme at a time where they are stepped
-- over (field.nextat, field.prevat): a secret's for its dots, and the
-- grapheme's before an end of the selection, to bring that end to an
-- edge after an edit, wherever in the text the edit was. That is a
-- few bytes in text of letters, wherever the selection is, which no
-- program knows; it is more only where a grapheme of the text is long,
-- or a run of regional indicators. A record counts a
-- 256th of its field's text and its own besides, for the bytes it
-- moves, moving one being about that much of shaping one
-- (docs/measurements/ui-fields.md). The put or record that passes the
-- bound is done whole: at the most an edit of field.ISLANDS + 2
-- changes, each laying out twice a field's most and stepping over as
-- much for each end of the selection. The bound is on what a ring
-- brings: the display owner's own puts and records come another way
-- (sys.desktop.localcommand) and are not counted.
fn applied k int, r RecordHead, v view byte, off int, size int -> RefusalReason = {
  if r.kind == u32 NodePut then {
    if size < NODE_BYTES then return BadText
    if let n = decode Node v[off..off + NODE_BYTES] then {
      if NODE_BYTES + int n.textsize > size then return BadText
      if n.kind == Field && field.work > FIELD_WORK then return BadFull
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
  if r.kind == u32 FieldOp then {
    if size < FIELD_BYTES then return BadText
    if let d = decode FieldDone v[off..off + FIELD_BYTES] then {
      let n = int d.size
      if n > field.TEXT || FIELD_BYTES + n > size then return BadText
      if d.verb != FieldRead then {
        if field.work > FIELD_WORK then return BadFull
        let e = field.of k d.id
        if e >= 0 then field.work = field.work + (field.fields[e].len + n) / 256
      }
      for i in 0..n { given[i] = v[off + FIELD_BYTES + i] }
      let reason = fielddone k d given[0..n]
      erasebytes given[0..n]
      return reason
    }
    return BadKind
  }
  if r.kind == u32 Pad then return NoReason
  BadKind
}

global given arr 65536 byte = arr 65536 byte

-- ---- Fields (cell/scene.h, "Fields") ----

-- A text a client is told in parts: what a submit took of a field of
-- its, all of the field's text, or a copy or a cut its selection, kept
-- here as it was then, in taken from k * field.TEXT. owed is that the
-- part at offset is to be sent: the first unasked, each one after it
-- when the client asks (FieldRead). A client has one at a time: it is
-- live until its last part went. serial counts the client's own texts,
-- so that it says nothing of another's.
type Transfer = rec
  live bool,
  owed bool,
  node u32,
  what u32,
  serial u32,
  revision u32,
  total int,
  offset int

global transfers arr 7 Transfer = arr 7 Transfer
global taken arr 458752 byte = arr 458752 byte

-- Something of the fields did not go, its program's queue being full:
-- tried again once a turn (tellfields).
global fieldskept bool = false

-- Client k is told text of its field e: what is TEXT_SUBMIT for all of
-- it, which a field that says TAKE is emptied of, TEXT_COPY for its
-- selection, and TEXT_CUT for its selection, taken out of it as a step
-- of the person's. While the client has not read the text before this
-- one to its end, a submit waits for that, and takes what the field
-- holds then (fieldtold); a copy or a cut is dropped with a line, and
-- false.
fn take k int, e int, what u32, time u64 -> bool = {
  let f = ref field.fields[e]
  if transfers[k].live then {
    if what == TEXT_SUBMIT then f.asked = true else print "compositor: cell " clients[k].cell ": a copy from field " f.node " dropped: the text before it is not read yet\n"
    return what == TEXT_SUBMIT
  }
  let whole = what == TEXT_SUBMIT
  let lo = if whole then 0 else field.least f.anchor f.head
  let hi = if whole then f.len else field.most f.anchor f.head
  for i in lo..hi { taken[k * field.TEXT + i - lo] = field.text[e * field.TEXT + i] }
  if whole && f.flags & field.TAKE != 0 then field.empty e
  if what == TEXT_CUT then { let _ = field.delete e f.head time }
  transfers[k] = Transfer { live = true, owed = true, node = f.node, what = what, serial = transfers[k].serial + 1, revision = f.revision, total = hi - lo }
  field.owed = true
  true
}

-- Client k is told no text: the one it was being told is erased.
fn untake k int = {
  erasebytes taken[k * field.TEXT..k * field.TEXT + transfers[k].total]
  transfers[k] = Transfer { }
}

-- What record d of client k's ring, and its bytes s, does to a field of
-- the client's (FieldVerb): NoReason, or why the record is refused. A
-- record is refused for what its program could have known was wrong: a
-- node that is no field of its, a part of a text it is not being told,
-- a revision its field never had, an edit's end before its start, an
-- edit's bytes that a field does not hold, a word its verb does not
-- read that is not zero. What it could not know is no refusal, and is
-- dropped with a line: an edit against a revision too old to follow,
-- one whose range is not on the text's code points, or one the field
-- has no room for, and an insert, whose bytes are a clipboard's, that
-- is not text the field holds.
fn fielddone k int, d FieldDone, s str -> RefusalReason = {
  let ranged = d.verb == FieldEdit
  let counted = ranged || d.verb == FieldRead
  let most = if counted then 0xFFFFFFFF else if d.verb == FieldFocus then FIELD_ALL else 0
  if !counted && d.revision != 0 || d.start > most || !ranged && d.end != 0 || ranged && d.end < d.start || !ranged && d.verb != FieldInsert && d.size != 0 then return BadNumber
  if d.verb == FieldRead then {
    let t = ref transfers[k]
    if !t.live || t.owed || t.serial != d.revision || int d.start != t.offset then return BadId
    t.owed = true
    field.owed = true
    return NoReason
  }
  let e = field.of k d.id
  if e < 0 then return BadId
  let f = ref field.fields[e]
  if !hidden k then dirty = true
  if d.verb == FieldBlur then {
    if field.chosen[k] - 1 == e then {
      field.blur e
      field.chosen[k] = 0
      field.owed = true
    }
    return NoReason
  }
  if d.verb == FieldEdit then {
    if d.revision > f.revision then return BadNumber
    if !field.holds e s then return BadText
    if !field.amend e d.revision (int d.start) (int d.end) s then print "compositor: cell " clients[k].cell ": an edit of field " d.id " dropped: its revision is too old to follow, its range was typed into in too many places since or is not on the text's code points, or the field has no room\n"
    return NoReason
  }
  if d.verb == FieldInsert then {
    if !field.paste e s 0 then print "compositor: cell " clients[k].cell ": text for field " d.id " dropped: not text the field holds\n"
    return NoReason
  }
  if d.verb == FieldFocus then {
    let had = field.chosen[k] - 1
    if had >= 0 && had != e then field.blur had
    field.chosen[k] = e + 1
    if d.start == FIELD_ALL then field.selectall e
    field.owed = true
    return NoReason
  }
  if d.verb == FieldSubmit then {
    let _ = take k e TEXT_SUBMIT 0
    return NoReason
  }
  BadKind
}

-- Whether client k is owed message j of its fields: 0 is the part of a
-- text it is being told, and j from 1 that field j - 1 of its is
-- another than it was told: it has the keys or not, text or none, or
-- another number of rows.
fn fieldowes k int, j int -> bool = {
  if j == 0 then return transfers[k].live && transfers[k].owed
  let e = k * field.FIELDS + j - 1
  let f = ref field.fields[e]
  f.used && (f.saidkeys != (field.keyed () == e) || f.saidfull != (f.len > 0) || f.saidrows != f.rows)
}

-- That message.
fn fieldmsg k int, j int -> arr byte = {
  if j == 0 then {
    let t = ref transfers[k]
    let n = min TEXT_PART (t.total - t.offset)
    var m = arr 3872 byte
    store m 0 TextSaid { kind = MsgText, node = t.node, what = t.what, serial = t.serial, revision = t.revision, total = u32 t.total, offset = u32 t.offset, size = u32 n }
    for b in 0..n { m[TEXT_BYTES + b] = taken[k * field.TEXT + t.offset + b] }
    return copy m[0..TEXT_BYTES + n]
  }
  let e = k * field.FIELDS + j - 1
  let f = ref field.fields[e]
  encode FieldSaid { kind = MsgField, node = f.node, revision = f.revision, len = u32 f.len, height = f32 (field.height e), flags = (if field.keyed () == e then FIELD_KEYS else 0) }
}

-- That message went. A text's last part has the text erased here, and
-- lets a submit that waited for it take its field's text, for the next
-- call to tell.
fn fieldtold k int, j int = {
  if j == 0 then {
    let t = ref transfers[k]
    t.offset = t.offset + min TEXT_PART (t.total - t.offset)
    t.owed = false
    if t.offset < t.total then return
    t.live = false
    erasebytes taken[k * field.TEXT..k * field.TEXT + t.total]
    for i in 0..field.FIELDS {
      let e = k * field.FIELDS + i
      if !field.fields[e].used || !field.fields[e].asked then continue
      field.fields[e].asked = false
      let _ = take k e TEXT_SUBMIT 0
      dirty = true
      break
    }
    return
  }
  let e = k * field.FIELDS + j - 1
  let f = ref field.fields[e]
  f.saidkeys = field.keyed () == e
  f.saidfull = f.len > 0
  f.saidrows = f.rows
}

-- The programs are told what they are owed of their fields (fieldowes),
-- a text's part before what its field became, and after a text's last
-- part the first of a submit's that waited for it. A host calls this where
-- it calls tellends, when field.owed says something may be owed or for
-- what did not go before: a message that did not go, its program's
-- queue being full, is kept and tried at the next call.
fn tellfields c ref PeerCaps = {
  field.owed = false
  fieldskept = false
  for i in 0..CLIENTS * (field.FIELDS + 1) {
    let k = i / (field.FIELDS + 1)
    let j = i % (field.FIELDS + 1)
    if !clients[k].used || clients[k].gone || clients[k].dropped then continue
    var parts = 0
    while fieldowes k j && parts <= field.FIELDS {
      parts = if j == 0 then parts + 1 else field.FIELDS + 1
      var went = false
      if let t = c.txs[k] then {
        went = send t (fieldmsg k j)
        c.txs[k] = Some t
      }
      if went then fieldtold k j else {
        fieldskept = true
        break
      }
    }
  }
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
-- nodes' (cell/scene.h). NoReason for a node of another kind, or of an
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
              wgpu.blit bytes 0 v 0 n
              hold c k r paint.Mapped { mem = snapshot, bytes = bytes }
              return
            }
          }
          refuse c k RefusedResource 0 BadFull
          return
        }
        hold c k r paint.Mapped { mem = h, bytes = v }
        return
      }
    }
  }
  refuse c k RefusedResource 0 BadKind
}

-- A resource's object o, mapped, into the store's table
-- (store.admit), each sender's object held, for as long as one of them
-- is there (gone). A client's resources hold RESOURCE_SIZE_MAX bytes in
-- all, at most (cell/scene.h): one more is refused as no room.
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
  c.res[a.i * CLIENTS + k] = Some o
  resourcecaps = resourcecaps + 1
  clients[k].held = clients[k].held + r.size
  if a.how == store.Shared then return
  if r.kind == u32 ColorFontResource then {
    print ": a COLRv1 font, " r.size " bytes, hashed in " took " us\n"
    return
  }
  if r.kind == u32 ImageResource then print ": an image " else if r.kind == u32 OutlineResource then print ": an outline " else print ": a font "
  print r.w "x" r.h ", hashed in " took " us\n"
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
  Hit { r.slot, r.tree.node.id, r.x, r.y, r.lifetime, f.frame.ux, f.frame.uy, r.quiet, int r.tree.bar, i >= f.frame.above, r.tree.node.kind == Field }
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
-- and the pointer and the keys are its (cell/scene.h, "Surfaces").
fn chain -> bool = chainin snapshots[visible]

-- The programs whose surfaces the store ended are told, once each
-- surface, and a frame is due without them. A host calls this after
-- what may have ended one: a ring's drain, where a new surface ends
-- others, a scene's own puts, and an input record that ended them all
-- (store.endall). The display's owner calls it before it takes its
-- next event, so that a program hears an end before what the next
-- input sends it. An end is what its program has to know, where a
-- pointer's move is not: one that did not go, its program's queue being
-- full, is kept and told at the next call. One whose surface its program
-- deleted since has nothing left to tell.
fn tellends c ref PeerCaps = {
  if store.endings != toldendings then {
    toldendings = store.endings
    dirty = true
  }
  var kept = 0
  for e in 0..store.nends {
    let k = store.ends[e].slot
    let id = store.ends[e].id
    if !clients[k].used || clients[k].gone || clients[k].dropped || !store.isended k id then continue
    var went = true
    if let t = c.txs[k] then {
      went = send t (encode Ended { kind = MsgEnded, node = id })
      c.txs[k] = Some t
    }
    if went then continue
    store.ends[kept] = store.ends[e]
    kept = kept + 1
  }
  store.nends = kept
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
  tiles u32,
  clients u32,
  w u32,
  h u32,
  cursor bool,
  px f32,
  py f32,
  showing arr 7 bool,
  ack arr 7 Ack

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
  latest = s
  field.frame = field.frame + 1
  store.open snapshots[s].frame id scale ux uy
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
  for k in 0..CLIENTS { if tiled k then store.place snapshots[s].frame k (tileof k) (u32 (rank k)) }
  snapshots[s].frame.above = snapshots[s].frame.rows.len
  store.above snapshots[s].frame paint.Clip { 0, 0, f32 mode.w, f32 mode.h, 0 }
  snapshots[s].frame.drawn = snapshots[s].frame.rows.len
  for k in 0..CLIENTS {
    if inspect && clients[k].used && !clients[k].gone && !clients[k].dropped && hidden k then {
      store.place snapshots[s].frame k paint.Clip { } TREE_NO_TILE
      store.above snapshots[s].frame paint.Clip { }
    }
    snapshots[s].showing[k] = clients[k].used && !clients[k].gone && !clients[k].leaving && !clients[k].dropped && !hidden k
    let answers = clients[k].presented || clients[k].asked
    snapshots[s].ack[k] = Ack { clients[k].gen, clients[k].tail, answers, clients[k].presented }
    clients[k].presented = false
    clients[k].asked = false
  }
}

-- The snapshot composed last, whose rows the fields' places in a frame
-- are of (field.Field, order).
global latest int = 0

-- Client k's fields that nothing could press in the frame composed
-- last are out of Tab's way (store.covered): asked before a Tab is
-- given a field.
fn uncover k int = store.covered snapshots[latest].frame k

-- A tree record's tile for a client the home does not show.
const TREE_NO_TILE u32 = 0xFFFFFFFF

fn cellof h Hit -> u32 = if h.slot >= 0 then clients[h.slot].cell else 0
