-- sys.compositor: the compositor (docs/m4.md 4, docs/m5.md 4, docs/m7.md 7).
-- It holds the Display, the Input, every client's Channel and its own to
-- the GPU's cell, and nothing else. Each client's tree is a table indexed by node
-- id, its children in lists ordered by (order, id). On a PRESENT the
-- client's ring is read to its head and every record applied, the bad ones
-- refused with a message and the tree left as it was; a ring whose header
-- or records are not what a client makes drops the client. A frame is
-- every client's root composited into its tile of the display, side by
-- side in the order of their slots, a tile for each live client (tiles),
-- or, while there is a home, the client init names so (cell/scene.h,
-- SCENE_CLIENT_HOME), the home's alone, the whole display,
-- painted back to front with alpha, groups clipping their children; it
-- is presented when something changed and the previous frame is on
-- screen, and when it is on screen every client whose present it holds
-- gets a frame message.
--
-- The frames are drawn by the GPU, through wgpu (sys.compositor.gpu):
-- init makes the compositor a client of the GPU's cell (cell/sys.h,
-- SYS_BOOT_GPU_CELL), and on a line without one the compositor says so
-- and ends.
--
-- Its handles are main's, in a Caps: the Display, the Input, the tree
-- object, what its events come on, and the tables of the clients'
-- Channels, rings and resource objects, found by index (docs/lang.md 4,
-- a take); each object mapped once, kept with its view (Mapped). Each
-- client's messages come through a coroutine of its own that forwards
-- them into one channel; main lets those run and takes what has come
-- until a turn brings nothing, so that every event that is there is
-- taken before a composite: its own events first, then init's, then the
-- clients'.
-- The rest of the state is globals.
-- ./run.sh compositor=0 gpu=2 frames=2 _build/apps/compositor.g.bin _build/tests/rects.bin _build/apps/gpu.bin

fn main = {
  let out, boot = endpoint Boot
  var first = try recv boot
  if first.kind != u32 BootDisplay then fail "the first boot message is not the Display: run with compositor=<this cell>"
  stay = first.flags & BOOT_DISPLAY_STAY != 0
  let fwdtx, fwdrx = channel Fwd
  if let d = first.display then {
    var caps = Caps { display = d, boot = boot, ready = out, shown = frames Shown, records = inputs InputRecord, fwd = fwdrx, fwdtx = fwdtx }
    if first.flags & BOOT_DISPLAY_GPU == 0 then fail "no GPU's cell on the line, and the compositor draws with it: run with gpu=<its cell> and _build/apps/gpu.bin"
    var second = try recv caps.boot
    while second.kind != u32 BootGpuCell {
      bootmsg caps second
      second = try recv caps.boot
    }
    if let tx = second.gpusend then {
      if let rx = second.gpurecv then std.wgpu.runsurfaceon tx rx { g s =>
        rungpu caps g s
      } else fail "the Channel to the GPU's cell"
    } else fail "the Channel to the GPU's cell"
  } else fail "the Display"
}

-- What the compositor does once it holds the Display and g, the
-- connection to the GPU's cell: its buffers mapped, then every event
-- until the last client is gone, each frame drawn by the GPU
-- (sys.compositor.gpu, docs/m7.md 7).
--
-- With a window, s is its surface, and the screen is the clock: while
-- a frame is presented that is not known to be shown, or there is one
-- to draw and no drawable known to be there for it, the compositor asks
-- for the screen's next tick. At the tick the clients whose present the
-- last frame holds hear that it is on screen, and the tick says whether
-- a drawable is there for the next frame, which holds until that frame
-- is drawn or the surface configured (cell/gpu.h, struct gpu_vsync):
-- ready. A frame is drawn and presented as soon as there is one to draw
-- and its drawable is there, at the tick or whenever something changes
-- after it, but not before the clients the tick told have presented
-- (waits), or the next tick, so one frame a tick at most: a client that
-- presents when it hears of its frame is drawn in the refresh it heard
-- in, whatever else moves, and input on a desktop at rest is drawn when
-- it comes, not at the next tick. Such a
-- frame may be drawn while a tick is asked for, the one a picture that
-- is owed counts the rest by, and that tick may be said before vzrun
-- has the frame: its drawable is the frame's own, and it says nothing
-- of the screen with the frame on it. std.wgpu.ticked gives no tick then,
-- the frame stays in flight, and the tick asked for next is of it. The
-- Display's path does not wait, having no clock but a present's frame
-- event: there a client that presents when it hears of its frame is
-- drawn every other refresh while the pointer moves or beside another
-- such client (docs/m7.md 7). The Display is held and nothing
-- is presented on it. The first frame says how long after the cell's
-- start it was presented: a cell's counter starts when sv makes its
-- vCPU (KVM sets the virtual counter's offset then: Linux,
-- arch/arm64/kvm/arch_timer.c, kvm_timer_vcpu_init), so ticks () is the
-- time since. It is drawn at the first tick that says a drawable, with
-- whatever a client has presented by then, which on a desktop booted
-- with no client is nothing; in a window that opens covered, that tick
-- comes at the wake.
--
-- The window's size is the desktop's (docs/m7.md 7): when the surface
-- was fitted to a new one (gpu.fit), the display the compositor lays its
-- tiles out on is the surface's size in units, the picture is drawn
-- anew, and when that size is another than before every client that
-- knows its tile's is told the new one in an INFO it did not ask for
-- (retile). While the display sleeps no tick comes, so
-- nothing is drawn and no client hears a frame; at the wake the picture
-- is drawn anew. A compositor whose last client went while the display
-- sleeps ends without the frame that would show the empty tile.
--
-- On the surface the compositor keeps the desktop's picture for the
-- inspector in the tree object (takepicture), since the Display shows
-- nothing of it: when the scene comes to rest after a frame, at a tick
-- REST after the last at which a frame was in flight or one was to
-- draw, or as the display falls asleep, the scene is drawn once more
-- into a texture of the display's size, a pixel a unit, and read back.
-- Never while frames flow, so a picture taken in motion is of the last
-- rest.
--
-- Without a window each frame is drawn into a linear P3 texture. The
-- final pass converts it to the SDR Display, whose frame event is the clock.
fn rungpu c ref Caps, g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  mode = try displayinfo Mode c.display
  displayw = int mode.w
  displayh = int mode.h
  pixelw = displayw
  pixelh = displayh
  let b0 = try displaymap c.display 0
  let b1 = try displaymap c.display 1
  print "compositor: the display is " mode.w "x" mode.h "\n"
  let window = g.window.width != 0
  if !window && (int mode.pitch != int mode.w * 4 || mode.pitch % 256 != 0) then fail "a Display whose rows are not a multiple of 256 bytes, which a copy of a texture to a buffer wants"
  gpu.start g s
  if window then {
    print "compositor: drawing with the GPU, on the window's surface\n"
    onwindow g
    if g.window.asleep then print "compositor: the display sleeps\n"
  } else print "compositor: drawing with the GPU, into a texture read back to the Display\n"
  var ready = false
  loop {
    if gpu.fit g && window then {
      onwindow g
      dirty = true
      ready = false
      print "compositor: the surface is " g.window.width "x" g.window.height " pixels, " g.window.scale " to a point, a tick every " g.window.periodns " ns: at a scale of " (halves / 2) "." (halves % 2 * 5) " the display is " mode.w "x" mode.h "\n"
      retile c
      if treeheld && !fits () then {
        print "compositor: a display of " mode.w "x" mode.h " is more than a picture holds: no picture of it\n"
        nopicture c
      }
    }
    let owed = window && treeheld && fits () && captured != composited
    if window && (inflight || dirty && (!ready || waits ()) || owed) then std.wgpu.asktick g
    let slept = g.window.asleep
    waitgpu c g
    turn c
    var rest = false
    if window && slept != g.window.asleep then {
      ready = false
      if slept then {
        dirty = true
        print "compositor: the display is awake\n"
      } else {
        print "compositor: the display sleeps\n"
        rest = true
      }
    }
    var draw = !window && dirty && !inflight
    if window then {
      if let t = std.wgpu.ticked g then {
        quiet = if dirty || inflight then 0 else quiet + 1
        for k in 0..CLIENTS { clients[k].heard = false }
        if inflight then onframe c Shown { u64 composited, u64 (clock ()), mode.period }
        ready = t.drawable
        if u64 quiet * mode.period >= REST then rest = true
      }
      draw = dirty && ready && !inflight && !g.window.asleep && !waits ()
    }
    let capturing = owed && rest && !dirty
    if draw || capturing then {
      let k = composited % BUFFERS
      let offscreenpicture = !window && treeheld && fits ()
      if capturing || offscreenpicture then beginpicture c
      let t0 = ticks ()
      if capturing then gpu.maketarget g gpu.PictureTarget mode.w mode.h
      gpu.frame g c (if capturing then composited else composited + 1) (if capturing then gpu.PictureTarget else if window then gpu.SurfaceTarget else gpu.DisplayTarget)
      if capturing then takepicture c g gpu.PictureTarget else if !window then gpu.display g (if k == 0 then b0 else b1)
      let t1 = ticks ()
      if capturing then pictured t0 t1 else {
        if !window then { let presented = try displaypresent c.display k }
        composited = composited + 1
        if composited == 1 then { let sent = send c.ready Boot { } }
        ready = false
        composite c t0 t1
        if window && composited == 1 then print "compositor: frame 1 presented " (us t1) " us after the cell's start\n"
        if offscreenpicture then {
          let t2 = ticks ()
          if halves == 2 then takepicture c g gpu.DisplayTarget else {
            gpu.maketarget g gpu.PictureTarget mode.w mode.h
            gpu.frame g c composited gpu.PictureTarget
            takepicture c g gpu.PictureTarget
          }
          pictured t2 (ticks ())
        }
      }
    }
    gpu.said g
    if seen != 0 && live () == 0 && !stay && (!dirty && !inflight || window && g.window.asleep) then {
      summary ()
      return
    }
  }
}

-- On the surface, whether the frame to draw waits for a present: a
-- client that heard at this tick that its last one is shown has not
-- presented since. Only a present makes a client one that heard: a
-- client told of a frame that holds a motion of its nodes alone, which
-- the compositor draws by itself (ANIMATE), presents nothing for it, and
-- a wait for it would draw the motion every other refresh. A client that
-- presents when it hears of its frame is
-- so drawn in the refresh it heard in, with whatever else changed, the
-- cursor, a motion or another client's present: a frame drawn off the
-- tick without it would hold the refresh's drawable, and its present
-- the next one, so that it heard of a frame every other refresh while
-- the pointer moved, or beside another such client. The wait ends at
-- the last of those presents or at the next tick, which draws whatever
-- there is, so a client that heard of its last frame delays the rest a
-- refresh once.
fn waits -> bool = {
  for k in 0..CLIENTS {
    if clients[k].heard && !clients[k].gone && !clients[k].dropped && !clients[k].leaving && !hidden k then return true
  }
  false
}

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

-- The display the compositor lays its tiles out on is the window's
-- surface as vzrun last said it: its size in units and the screen's
-- period. From the start, before the surface is fitted, so that a
-- client that asks for its tile's size while a window that opened
-- covered still sleeps is told the size it will have.
fn onwindow g ref std.wgpu.Gpu = {
  if g.window.scale != screenscale then {
    screenscale = g.window.scale
    halves = int g.window.scale * 2
  }
  pixelw = int g.window.width
  pixelh = int g.window.height
  layout ()
  mode.period = u64 g.window.periodns
}

-- The display in units: its pixels over the scale, rounded up, so that
-- where the scale does not divide them the last unit is cut by the
-- screen's edge, and no pixel of the screen is left that nothing draws.
fn layout = {
  mode.w = u32 ((pixelw * 2 + halves - 1) / halves)
  mode.h = u32 ((pixelh * 2 + halves - 1) / halves)
}

-- The tiles may have changed, a client having come or gone, or the
-- display's size, scale or period: every client that has asked for its
-- tile's size and was told one that is no longer true is told the new
-- one in an INFO it did not ask for (cell/scene.h). One that has not
-- asked yet gets it as its reply, and one whose cell is gone none.
fn retile c ref Caps = {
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
fn info k int -> std.scene.Info = {
  let cell = clients[k].cell
  if home >= 0 && k != home && shownby[k] != 0 then {
    let n = nodes[node home (u32 shownby[k])].n
    return std.scene.Info { kind = std.scene.MsgInfo, w = n.w, h = n.h, cell = cell, period = mode.period }
  }
  if home >= 0 && k != home then if let told = clients[k].told then return std.scene.Info { kind = std.scene.MsgInfo, w = told.w, h = told.h, cell = cell, period = mode.period }
  if home >= 0 then return std.scene.Info { kind = std.scene.MsgInfo, w = mode.w, h = mode.h, cell = cell, period = mode.period }
  std.scene.Info { kind = std.scene.MsgInfo, w = mode.w / u32 (tiles ()), h = mode.h, cell = cell, period = mode.period }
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
fn tileof k int -> Clip = {
  let r = rank k
  let w = int mode.w / tiles ()
  Clip { r * w, 0, (r + 1) * w, int mode.h }
}

fn rank k int -> int = {
  if home >= 0 then return 0
  var r = 0
  for i in 0..k { if clients[i].used && !clients[i].gone then r = r + 1 }
  r
}

-- The live client whose tile has column x, -1 for none: with a home, the
-- home.
fn clientat x int -> int = {
  if home >= 0 && x >= 0 && x < int mode.w then return home
  if home >= 0 then return -1
  let w = int mode.w / tiles ()
  if x < 0 || w == 0 || x >= w * tiles () then return -1
  let r = x / w
  var n = 0
  for k in 0..CLIENTS {
    if clients[k].used && !clients[k].gone then {
      if n == r then return k
      n = n + 1
    }
  }
  -1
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
fn embeds c ref Caps = {
  var found = arr 7 u16
  if home >= 0 && !clients[home].dropped then {
    for j in 0..NODES {
      let i = home * NODES + j
      if nodes[i].used && nodes[i].n.kind == std.scene.Cell then {
        let s = clientof nodes[i].n.cell
        if s >= 0 then found[s] = u16 (j + 1)
      }
    }
  }
  var changed = false
  for k in 0..CLIENTS {
    if found[k] != shownby[k] then {
      changed = true
      if found[k] == 0 then forget k
      shownby[k] = found[k]
    }
  }
  retile c
  if changed then moved c lastinput
}

-- A KEYS of the home's (cell/scene.h): the keys to the client of cell
-- from now on, as a press on its root would give them, or back to the
-- home; to a client that is not there yet when it comes (keysto), unless a
-- press gave them elsewhere first.
fn givekeys cell u32 = {
  keyswanted = false
  if cell == std.scene.KEYS_HOME || cell == clients[home].cell then {
    focus = Hit { slot = home }
    return
  }
  let s = clientof cell
  if s >= 0 then focus = Hit { slot = s } else {
    keysto = cell
    keyswanted = true
  }
}

global keysto u32 = 0
global keyswanted bool = false

-- The next event, waited for, the gpu cell's notes among them and first,
-- so that a tick is not kept waiting by whatever else comes.
fn waitgpu c ref Caps, g ref std.wgpu.Gpu = select {
  recv g.rx n => std.wgpu.heard g n
  recv c.shown f => onframe c f
  recv c.records r => oninput c r
  recv c.boot b => {
    var m = b
    bootmsg c m
  }
  recv c.fwd w => {
    var x = w
    clientmsg c x
  }
}

-- Every event that is there, taken, the forwarders let run first, until
-- a turn brings no message of init's or a client's.
fn turn c ref Caps = {
  var more = true
  while more {
    yield ()
    more = false
    var any = true
    while any {
      select {
        recv c.shown f => onframe c f
        recv c.records r => oninput c r
        recv c.boot b => {
          var m = b
          bootmsg c m
          more = true
        }
        recv c.fwd w => {
          var x = w
          clientmsg c x
          more = true
        }
        default => any = false
      }
    }
  }
}

-- The forwarders' channel is unbuffered: a message forwarded and not
-- taken holds a capability until it is taken, in its forwarder's hand,
-- which is the compositor's table too. At most RESOURCES of the
-- resources' objects, three a client (its two ends and its ring) and its
-- own ten (the boot endpoint, the heap's and the store's spaces, the
-- Display, the Input, the tree, the two ends of its Channel to the GPU's
-- cell and the two queues it shares with that cell, std.wgpu.connect) are
-- held; what is on its way is these, the 16 entries of the completion
-- queue, one more for a CLIENT's second end, and a message in each
-- forwarder's hand and one asked for by each, since a forwarder parked
-- in recv asks for one at a time (docs/lang.md 4): 192 + 21 + 10 + 17 +
-- 14 = 254 capabilities, two steps of a table, which grows a step at a
-- time to SYS_CAP_SLOTS where its slot's share of RAM has room.

-- Every coroutine that is ready runs before this returns: the forwarders
-- woken by what the completion queue brought put it into the one channel
-- main takes it from, the run queue being first in, first out (lang.md 4).
fn yield = {
  let t = go nothing ()
  let done = await t
}

fn nothing -> int = 0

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
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  send opt wchan arr byte,
  recv opt rchan Up,
  gpusend opt wchan std.wgpu.Note,
  gpurecv opt rchan std.wgpu.Note

const BOOT_DISPLAY_STAY u32 = 1
const BOOT_DISPLAY_GPU u32 = 2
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

const BUTTON_RIGHT u32 = 3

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
  pointerx i32,
  pointery i32,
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
  x i32,
  y i32,
  visx i32,
  visy i32,
  visw u32,
  vish u32,
  depth u32,
  scrollx i32,
  scrolly i32,
  reserved u32,
  node std.scene.Node,
  text arr 256 byte

-- ---- The state: globals, but for the handles, which are main's ----

-- The handles of the clients and of what they sent, by slot: the end
-- that sends to each, the task that forwards its messages, its ring; the
-- object of each resource each client sent, at resource * CLIENTS +
-- slot; the Input, held so that its records come; the tree object; the
-- Display; what the events come on, init's messages, the frames shown
-- and the Input's records; and the channel the forwarders put the
-- clients' messages into, with the end a new forwarder gets a clone of.
type Caps = rec
  txs arr 7 opt wchan arr byte,
  fw arr 7 opt task int,
  stops arr 7 opt wchan bool,
  rings arr 7 opt Mapped,
  res arr 1344 opt Mapped,
  input opt cap Input,
  tree opt Mapped,
  display cap Display,
  boot rchan Boot,
  ready wchan Boot,
  shown rchan Shown,
  records rchan InputRecord,
  fwd rchan Fwd,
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
  n std.scene.Node,
  firstchild u16,
  nextsibling u16,
  resource u16,
  used bool,
  moving bool,
  curx i32,
  cury i32,
  cursx i32,
  cursy i32,
  fromx i32,
  fromy i32,
  fromsx i32,
  fromsy i32,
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
  inframe bool,
  presentin bool,
  heard bool,
  listed bool,
  moved bool,
  hasring bool,
  leaving bool,
  told opt std.scene.Info,
  goneno int,
  cell u32,
  gen int,
  tail u64,
  held u64,
  rootfirst u16

-- A resource, one however many clients sent it, held while one of them
-- is there; sent says which. serial tells it from every other resource
-- its place in the table held or will hold, which is how the GPU's
-- renderer knows whose texture it has (sys.compositor.gpu.sync).
type Res = rec
  used bool,
  r Resource,
  sent arr 7 bool,
  serial int

type Stat = rec
  min int,
  max int,
  sum int,
  n int

-- A client's node under the pointer, held or focused: slot -1 for none.
type Hit = rec
  slot int,
  node u32,
  ox int,
  oy int

global mode Mode = Mode { }

-- The Display's own size, which sv scales the pointer to, whatever the
-- size of the display the compositor lays its tiles out on is: mode's,
-- which on a window's surface is the surface's (rungpu).
global displayw int = 1

global displayh int = 1
global stay bool = false

-- The home's slot, -1 for none: the client init named the home
-- (cell/scene.h, SCENE_CLIENT_HOME), which has the whole display.
global home int = -1

global clients arr 7 Client = arr 7 Client
global seen int = 0
global gones int = 0
global nodes buffer 28672 Node = buffer 28672 Node
global resources arr 192 Res = arr 192 Res
global resourcecount int = 0
global resourcesheld int = 0
global resourcecaps int = 0
global resourceserial int = 0
global composited int = 0
global inflight bool = false
global dirty bool = false
global refusals int = 0
global stillmoving int = 0
global framecompositens int = 0
global inputrecords int = 0
global inputsent int = 0
global inputlost int = 0
global cursorshown bool = false
global pointerx int = 0
global pointery int = 0

-- The pointer as sv last said it, in the Display's pixels: pointerx and
-- pointery are it in units, anew when the scale changes.
global rawx int = 0

global rawy int = 0

-- The keys of the scale's that are down: a bit for = and one for -, so
-- that their release goes to no client either.
global scaledown u32 = 0

global buttonsheld u32 = 0

-- The display's scale: halves of a pixel to a unit, HALVES_MIN to
-- HALVES_MAX, which Command with = or - steps (scalekey). It starts at
-- 2 on the Display, and at as many as the screen has to a point on a
-- window's surface, screenscale, and starts there again when the window
-- is on a screen of another (onwindow). pixelw and pixelh are the
-- Display's size or the surface's, in pixels; mode the display's, in
-- units (layout). Of each axis of the wheel, what was less than a unit,
-- in halves of a pixel (wheelunits).
global halves int = 2

global screenscale u32 = 0
global pixelw int = 1
global pixelh int = 1

const HALVES_MIN int = 1
const HALVES_MAX int = 8

global wheelrest arr 2 int = arr 2 int
global modifiers u32 = 0
global target Hit = Hit { slot = -1 }
global grab Hit = Hit { slot = -1 }
global focus Hit = Hit { slot = -1 }
global inputdirtyns u64 = 0
global frameinputns u64 = 0
global turnbins arr 5 int = arr 5 int
global turnus Stat = Stat { }
global compositeus Stat = Stat { }
global hitus Stat = Stat { }
global inputscreenus Stat = Stat { }
global inputpresentus Stat = Stat { }
global treeus Stat = Stat { }

-- The picture (rungpu): whether there is a tree object to keep it in,
-- the frame it is of, the ticks in a row that drew no frame and showed
-- none, and what each took.
global treeheld bool = false

global captured int = 0
global quiet int = 0
global captureus Stat = Stat { }

-- How long the scene stays as it is before its picture is taken: longer
-- than a client that draws a frame each time it hears of one takes
-- between two, so that no frame of it is read back, and short beside
-- what a person takes to look.
const REST u64 = 50000000

-- Two buffers; the first REPORTED frames are reported one by one, the
-- rest in the summary.
const BUFFERS int = 2

const REPORTED int = 3

fn add s ref Stat, v int = {
  if s.n == 0 || v < s.min then s.min = v
  if v > s.max then s.max = v
  s.sum = s.sum + v
  s.n = s.n + 1
}

fn mean s Stat -> int = if s.n == 0 then 0 else s.sum / s.n
fn us t int -> int = t * 1000000 / hz ()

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
fn tell c ref Caps, k int, bytes arr byte, what str = {
  if let t = c.txs[k] then {
    if !send t bytes then print "compositor: cell " clients[k].cell ": " what " did not go: its queue is full or its Channel closed\n"
    c.txs[k] = Some t
  }
}

fn refuse c ref Caps, k int, what std.scene.RefusalKind, seq u64, reason std.scene.RefusalReason = {
  refusals = refusals + 1
  tell c k (encode std.scene.Refused { kind = std.scene.MsgRefused, what = what, seq = seq, reason = reason }) "a refusal"
}

-- A pointer, key or scroll message to client k, never a wait: a full
-- queue loses it, counted.
fn tellinput c ref Caps, k int, bytes arr byte = {
  inputsent = inputsent + 1
  if let t = c.txs[k] then {
    if !send t bytes then inputlost = inputlost + 1
    c.txs[k] = Some t
  } else inputlost = inputlost + 1
}

-- A message init sent on the boot endpoint: the Input, the tree object, a
-- client, a client gone. A client's slot is a gone client's first, so its
-- place among the tiles too (docs/m6.md 5), else the next; every other
-- client's tile narrows, and each is told (retile); its forwarder takes
-- its end with RECV, and the slot's generation tells its messages from a
-- successor's.
-- A GONE makes each of the cell's clients leaving and stops its
-- forwarder, which hands on what sv still holds of the client and then
-- its end; at the end the client is gone, after its last message.
-- Nothing waits for the end, and the forwarder's drain is bounded
-- (forward).
fn bootmsg c ref Caps, m ref Boot = {
  if m.kind == u32 BootInput then {
    if let i = m.input then c.input = Some i else fail "the Input"
    return
  }
  if m.kind == u32 BootTree then {
    if let t = m.memory then {
      if let v = map t then {
        if v.len >= TREE_SIZE then {
          c.tree = Some Mapped { mem = t, bytes = v }
          treeheld = true
          return
        }
      }
    }
    fail "the tree object"
  }
  if m.kind == u32 BootClient then {
    var k = -1
    for i in 0..seen { if k < 0 && clients[i].used && clients[i].gone then k = i }
    if k < 0 && seen == CLIENTS then {
      print "compositor: client cell " m.cell " refused: every tile has a client\n"
      return
    }
    if k < 0 then {
      k = seen
      seen = seen + 1
      for i in 0..NODES { push nodes Node { n = std.scene.Node { kind = std.scene.Group } } }
    }
    if let t = m.send then c.txs[k] = Some t else fail "a client without its Channel's end, as a SEND and a RECV handle"
    if m.flags & (0xFFFFFFFF ^ BOOT_CLIENT_HOME) != 0 then fail "a CLIENT message of a flag that is not one"
    if m.flags & BOOT_CLIENT_HOME != 0 && home >= 0 then fail "a second home: init names one"
    clients[k] = Client { used = true, cell = m.cell, gen = clients[k].gen + 1 }
    if m.flags & BOOT_CLIENT_HOME != 0 then home = k
    if keyswanted && k != home && m.cell == keysto then {
      focus = Hit { slot = k }
      keyswanted = false
    }
    let stx, srx = channel bool 1
    c.stops[k] = Some stx
    if let r = m.recv then c.fw[k] = Some (go forward k clients[k].gen r srx (clone c.fwdtx)) else fail "a client without its Channel's end, as a SEND and a RECV handle"
    var n = 0
    while n < 232 && m.path[n] != 0 { n = n + 1 }
    print "compositor: client cell " m.cell ", " m.path[0..n] "\n"
    embeds c
    moved c lastinput
    return
  }
  if m.kind == u32 BootGone then {
    gones = gones + 1
    var leaving = false
    for i in 0..CLIENTS {
      if clients[i].used && !clients[i].gone && !clients[i].leaving && clients[i].cell == m.cell then {
        clients[i].leaving = true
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

const TREE_SIZE int = 37748736

-- The picture in the tree object (cell/scene.h, "The picture"): its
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
      recv stop s => on = false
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

-- A client that goes takes its target, grab and focus with it.
fn forget k int = {
  if target.slot == k then target = Hit { slot = -1 }
  if grab.slot == k then grab = Hit { slot = -1 }
  if focus.slot == k then focus = Hit { slot = -1 }
}

fn clearnodes k int = {
  for i in 0..NODES {
    nodes[k * NODES + i] = Node { n = std.scene.Node { kind = std.scene.Group } }
  }
}

-- sv said the client's cell is gone: its tile goes, the others widening
-- over it (retile), and what it gave is given back. Its tree goes first, so that no node names a
-- resource; then its handles: its Channel's end, the task that forwards
-- its messages, its ring and its own object of every resource it sent.
-- A home that goes leaves the display to the other clients' tiles.
fn gone c ref Caps, k int = {
  clients[k].gone = true
  if home == k then home = -1
  clients[k].presented = false
  clients[k].inframe = false
  clients[k].presentin = false
  forget k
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
fn unsent c ref Caps, i int, k int = {
  c.res[i * CLIENTS + k] = None
  resources[i].sent[k] = false
  resourcecaps = resourcecaps - 1
  var any = false
  for j in 0..CLIENTS { if resources[i].sent[j] then any = true }
  if !any then resources[i] = Res { }
}

-- A client's message: its ring, a resource, a present, an info request;
-- or its forwarder's end, which makes a leaving client gone, and says so
-- with the last of the clients one GONE made leaving.
-- One whose type is not struct scene_msg_client the runtime drops and
-- counts before it is a value (docs/lang.md 3).
fn clientmsg c ref Caps, w ref Fwd = {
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
      moved c lastinput
    }
    return
  }
  if w.gen != clients[k].gen || clients[k].gone || clients[k].dropped then {
    print "compositor: a message from a client that is gone\n"
    return
  }
  let kind = w.m.kind
  if kind == u32 std.scene.MsgRing then {
    if clients[k].hasring then {
      refuse c k std.scene.RefusedRing 0 std.scene.NoReason
      return
    }
    if let h = w.m.object then {
      if let v = map h then {
        if v.len >= std.scene.RING_SIZE then {
          c.rings[k] = Some Mapped { mem = h, bytes = v }
          clients[k].hasring = true
          return
        }
      }
    }
    refuse c k std.scene.RefusedRing 0 std.scene.NoReason
    return
  }
  if kind == u32 std.scene.MsgPresent then {
    if !clients[k].hasring then {
      refuse c k std.scene.RefusedRing 0 std.scene.NoReason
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
  if kind == u32 std.scene.MsgInfo then {
    let i = info k
    clients[k].told = i
    tell c k (encode i) "the info reply"
    return
  }
  if kind == u32 std.scene.MsgResource then {
    resource c k w
    return
  }
  if kind == u32 std.scene.MsgKeys then {
    if k != home then refuse c k std.scene.RefusedKeys 0 std.scene.NoReason else givekeys w.m.cell
    return
  }
  print "compositor: cell " clients[k].cell ": a message of an unknown kind, dropped\n"
}

-- ---- The ring ----

-- The client's ring read to its head.
fn drain c ref Caps, k int = {
  if let o = c.rings[k] then {
    drainring c k o.bytes
    c.rings[k] = Some o
  }
}

fn drainring c ref Caps, k int, v view byte = {
  if load u32 v 0 != std.scene.RING_MAGIC || load u32 v 4 != u32 std.scene.RING_SIZE then {
    dropclient c k
    return
  }
  let head = load u64 v 8
  let room = u64 (std.scene.RING_SIZE - std.scene.RING_HEADER)
  var tail = clients[k].tail
  if head < tail || head - tail > room || (head - tail) % 16 != 0 then {
    dropclient c k
    return
  }
  while tail != head {
    let off = int (tail % room)
    let r = try decode RecordHead v[std.scene.RING_HEADER + off..std.scene.RING_HEADER + off + 16]
    if r.size < 16 || r.size % 16 != 0 || u64 r.size > head - tail || off + int r.size > int room then {
      dropclient c k
      return
    }
    apply c k r v (std.scene.RING_HEADER + off + 16) (int r.size - 16)
    tail = tail + u64 r.size
  }
  clients[k].tail = tail
}

-- A ring that is not what a client makes: the client is dropped with its
-- tree, told so, and heard no more; the other clients notice nothing.
fn dropclient c ref Caps, k int = {
  print "compositor: cell " clients[k].cell " dropped: its ring is corrupt\n"
  refuse c k std.scene.RefusedRing 0 std.scene.NoReason
  clients[k].dropped = true
  clients[k].rootfirst = 0
  forget k
  clearnodes k
  dirty = true
  embeds c
}

-- One record, its body of size bytes at off, applied or refused.
fn apply c ref Caps, k int, r RecordHead, v view byte, off int, size int = {
  if r.kind == u32 std.scene.NodePut then {
    if size < std.scene.NODE_BYTES then {
      refuse c k std.scene.RefusedRecord r.seq std.scene.BadText
      return
    }
    if let n = decode std.scene.Node v[off..off + std.scene.NODE_BYTES] then {
      if std.scene.NODE_BYTES + int n.textsize > size then {
        refuse c k std.scene.RefusedRecord r.seq std.scene.BadText
        return
      }
      let reason = put c k n v (off + std.scene.NODE_BYTES)
      if reason != std.scene.NoReason then refuse c k std.scene.RefusedRecord r.seq reason
    } else refuse c k std.scene.RefusedRecord r.seq std.scene.BadKind
    return
  }
  if r.kind == u32 std.scene.NodeDelete then {
    if size < 4 then {
      refuse c k std.scene.RefusedRecord r.seq std.scene.BadText
      return
    }
    if !delete k (load u32 v off) then refuse c k std.scene.RefusedRecord r.seq std.scene.BadId
    return
  }
  if r.kind == u32 std.scene.Pad then return
  refuse c k std.scene.RefusedRecord r.seq std.scene.BadKind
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
  while a != 0 && d <= std.scene.DEPTH_MAX {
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
    if resources[i].sent[k] && same resources[i].r.hash hash then return i
  }
  -1
}

fn same a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

-- A put, with the record's text at textat in v: NoReason or the reason it is
-- refused for, the tree untouched.
fn put c ref Caps, k int, r std.scene.Node, v view byte, textat int -> std.scene.RefusalReason = {
  if r.id == 0 || int r.id > NODES then return std.scene.BadId
  if r.reserved != 0 then return std.scene.BadKind
  if r.kind != std.scene.Cell && r.cell != 0 then return std.scene.BadKind
  if r.kind == std.scene.Cell then {
    let reason = cellcheck k r
    if reason != std.scene.NoReason then return reason
  }
  var resource = 0
  if r.kind == std.scene.Image then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 std.scene.ImageResource then return std.scene.BadResource
    let rw = resources[ri].r.w
    let rh = resources[ri].r.h
    if r.srcw == 0 || r.srch == 0 || r.srcw > rw || r.srch > rh || r.srcx > rw - r.srcw || r.srcy > rh - r.srch then return std.scene.BadSource
    resource = ri + 1
  }
  if r.kind == std.scene.Text then {
    let ri = resourceof k r.resource
    if ri < 0 || resources[ri].r.kind != u32 std.scene.FontResource then return std.scene.BadResource
    resource = ri + 1
  }
  if !finitecolor r.color then return std.scene.BadColor
  if r.flags & (0xFFFFFFFF ^ (std.scene.NODE_ANIMATE | std.scene.NODE_INPUT | std.scene.NODE_SCROLL | std.scene.NODE_DIM)) != 0 then return std.scene.BadKind
  if r.flags & std.scene.NODE_DIM != 0 && r.kind != std.scene.Cell then return std.scene.BadKind
  if int r.textsize > TEXT_MAX || r.kind != std.scene.Text && r.textsize != 0 then return std.scene.BadText
  if r.flags & std.scene.NODE_SCROLL != 0 && (r.kind != std.scene.Group || r.w == 0 || r.h == 0) then return std.scene.BadKind
  if r.parent == r.id || r.parent != 0 && nodeof k r.parent < 0 then return std.scene.BadParent
  if r.parent != 0 && nodes[node k r.parent].n.kind == std.scene.Cell then return std.scene.BadParent
  var steps = 0
  var a = r.parent
  while a != 0 {
    steps = steps + 1
    if a == r.id || steps > std.scene.DEPTH_MAX then return std.scene.BadParent
    a = nodes[node k a].n.parent
  }
  let i = node k r.id
  let below = if nodes[i].used then heightof k r.id else 1
  if depthof k r.parent + below > std.scene.DEPTH_MAX then return std.scene.BadParent
  if nodes[i].used then unlink k r.id
  let frames = (u64 r.duration * 1000000 + mode.period - 1) / mode.period
  if nodes[i].used && r.flags & std.scene.NODE_ANIMATE != 0 && frames != 0 then {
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
  nodes[i].n = r
  nodes[i].resource = u16 resource
  for t in 0..int r.textsize { nodes[i].text[t] = v[textat + t] }
  nodes[i].used = true
  link k r.id
  std.scene.NoReason
}

-- A CELL node put by client k: NoReason or its refusal reason. Only
-- the home's, and of a cell that is not the home's own nor another of
-- its CELL nodes'; and never over children, since it has none of its
-- own (cell/scene.h).
fn cellcheck k int, r std.scene.Node -> std.scene.RefusalReason = {
  if k != home || r.cell == clients[k].cell then return std.scene.BadCell
  for j in 0..NODES {
    let o = k * NODES + j
    if j + 1 != int r.id && nodes[o].used && nodes[o].n.kind == std.scene.Cell && nodes[o].n.cell == r.cell then return std.scene.BadCell
  }
  if nodes[node k r.id].used && nodes[node k r.id].firstchild != 0 then return std.scene.BadParent
  std.scene.NoReason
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
fn resourcecheck r Resource -> std.scene.RefusalReason = {
  if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w == 0 || r.h == 0 || r.w > IMAGE_SIDE_MAX || r.h > IMAGE_SIDE_MAX then return std.scene.BadKind
  let bytes = if r.format == std.scene.FORMAT_RGBA8 then 4 else if r.format == std.scene.FORMAT_RGBA16F then 8 else 0
  if r.size != u64 r.w * u64 r.h * u64 bytes then return std.scene.BadKind
  if r.kind == u32 std.scene.ImageResource then {
    if r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 then return std.scene.BadKind
    return std.scene.NoReason
  }
  if r.kind == u32 std.scene.FontResource then {
    if r.format != std.scene.FORMAT_RGBA8 || r.cellw == 0 || r.cellh == 0 || r.count == 0 || r.cellw > r.w || r.count > r.w || r.cellw * r.count != r.w || r.cellh != r.h then return std.scene.BadKind
    return std.scene.NoReason
  }
  std.scene.BadKind
}

-- A RESOURCE message: the object mapped, and refused unless it holds the
-- bytes its header describes (hold).
-- A sender may still write its object. Check and upload the same
-- private copy of its half-float samples.
fn resource c ref Caps, k int, w ref Fwd = {
  let r = w.m.resource
  if let h = w.m.object then {
    let reason = resourcecheck r
    if reason != std.scene.NoReason then {
      refuse c k std.scene.RefusedResource 0 reason
      return
    }
    if let v = map h then {
      if u64 v.len >= r.size then {
        if r.format == std.scene.FORMAT_RGBA16F then {
          let n = int r.size
          if let snapshot = memcreate ((n + 4095) / 4096 * 4096) then {
            if let bytes = map snapshot then {
              std.wgpu.blit bytes 0 v 0 n
              hold c k r Mapped { mem = snapshot, bytes = bytes }
              return
            }
          }
          refuse c k std.scene.RefusedResource 0 std.scene.BadFull
          return
        }
        hold c k r Mapped { mem = h, bytes = v }
        return
      }
    }
  }
  refuse c k std.scene.RefusedResource 0 std.scene.BadKind
}

-- A resource's object o, mapped: its bytes hashed and the hash checked
-- against the name before any node may use it, then one resource however
-- many clients send it, each sender's object held, for as long as one of
-- them is there (gone). A client's resources hold RESOURCE_SIZE_MAX bytes
-- in all, at most (cell/scene.h): one more is refused as no room.
fn hold c ref Caps, k int, r Resource, o Mapped = {
  let t0 = ticks ()
  let hash = sha256 o.bytes[0..int r.size]
  let took = us (ticks () - t0)
  print "compositor: cell " clients[k].cell " resource " (hex16 r.hash)
  if !same hash r.hash then {
    print ": the bytes do not hash to the name, refused\n"
    refuse c k std.scene.RefusedResource 0 std.scene.BadHash
    return
  }
  var held = -1
  for i in 0..resourcecount {
    if !resources[i].used || !same resources[i].r.hash hash then continue
    let other = resources[i].r
    let matches = other.kind == r.kind && other.format == r.format && other.w == r.w && other.h == r.h && other.cellw == r.cellw && other.cellh == r.cellh && other.first == r.first && other.count == r.count
    if resources[i].sent[k] then {
      if matches then print ": already held\n" else {
        print ": conflicting resource description, refused\n"
        refuse c k std.scene.RefusedResource 0 std.scene.BadResource
      }
      return
    }
    if matches then held = i
  }
  if resourcecaps == RESOURCES || clients[k].held + r.size > RESOURCE_SIZE_MAX then {
    print ": no room, refused\n"
    refuse c k std.scene.RefusedResource 0 std.scene.BadFull
    return
  }
  if r.format == std.scene.FORMAT_RGBA16F then {
    for i in 0..int (r.size / 8) {
      let v = load u64 o.bytes (i * 8)
      if !finitecolor v then {
        print ": non-finite RGB, refused\n"
        refuse c k std.scene.RefusedResource 0 std.scene.BadColor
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
    resources[i] = Res { used = true, r = r, serial = resourceserial }
    resources[i].sent[k] = true
    c.res[i * CLIENTS + k] = Some o
    resourcecaps = resourcecaps + 1
    resourcesheld = resourcesheld + 1
    clients[k].held = clients[k].held + r.size
    if r.kind == u32 std.scene.ImageResource then print ": an image " else print ": a font "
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

-- [x0, x1) x [y0, y1) on the display.
type Clip = rec
  x0 int,
  y0 int,
  x1 int,
  y1 int

-- A node to visit and what its parent gives it: its origin, scroll
-- included, the clip, whether an ancestor asked for input, its depth,
-- and the client whose node it is: the home's or, under a CELL node of
-- the home's, the client it shows, dimmed when the node asks.
type Walk = rec
  id u16,
  ox int,
  oy int,
  k Clip,
  input bool,
  depth int,
  slot int,
  dim bool

-- The walks' stack: a node's next sibling and its first child per level.
global walks arr 68 Walk = arr 68 Walk

fn max a int, b int -> int = if a > b then a else b

-- v as C's int32_t conversion has it, its low 32 bits: a position a
-- client's nodes can carry past an i32 must not end the compositor (a
-- checked conversion would).
fn wrap v int -> i32 = {
  var r = v % 4294967296
  if r < 0 then r = r + 4294967296
  if r >= 2147483648 then r = r - 4294967296
  i32 r
}

fn min a int, b int -> int = if a < b then a else b
fn clipto k Clip, x int, y int, w int, h int -> Clip = Clip { max k.x0 x, max k.y0 y, min k.x1 (x + w), min k.y1 (y + h) }

-- The code point at byte b of node i's text, UTF-8, and how many bytes it
-- took; a byte that starts no sequence, or a sequence cut short, is one
-- byte of the glyph the font lacks.
fn codepoint i int, b int -> u32, int = {
  let size = int nodes[i].n.textsize
  let c = nodes[i].text[b]
  let n = if c < 0x80 then 1 else if c & 0xE0 == 0xC0 then 2 else if c & 0xF0 == 0xE0 then 3 else if c & 0xF8 == 0xF0 then 4 else 0
  if n == 0 || b + n > size then return 0xFFFFFFFF, 1
  var cp = if n == 1 then u32 c else if n == 2 then u32 (c & 0x1F) else if n == 3 then u32 (c & 0x0F) else u32 (c & 0x07)
  for j in 1..n {
    let t = nodes[i].text[b + j]
    if t & 0xC0 != 0x80 then return 0xFFFFFFFF, 1
    cp = cp << 6 | u32 (t & 0x3F)
  }
  cp, n
}

-- The cursor: an arrow of 11 x 19, '#' black, '.' white, drawn last over
-- every tile at the pointer, so that a scripted frame has it too.
const CURSOR str = "#          ##         #.#        #..#       #...#      #....#     #.....#    #......#   #.......#  #........# #.....######..#..#    #.# #..#   ##  #..#   #    #..#       #..#        ##                                "

-- Where t of the motion is, in 16.16: linear, or ease-out, 1 - (1 - t)^2.
fn eased easing std.scene.Easing, t int -> int = if easing == std.scene.EaseOut then 65536 - (65536 - t) * (65536 - t) / 65536 else t

fn between a i32, b i32, e int -> i32 = i32 (int a + (int b - int a) * e / 65536)

-- Every moving node of the client at frame f: its position and scroll
-- from where the motion started towards the record's, by the easing; at
-- the motion's last frame they are the record's exactly, and the motion
-- is over. Frames are the clock, so a boot draws the same frames.
fn advance k int, f int = {
  for j in 0..NODES {
    let i = k * NODES + j
    if nodes[i].used && nodes[i].moving then {
      var t = int ((u64 f - nodes[i].startframe) * 65536 / u64 nodes[i].frames)
      if t >= 65536 then {
        t = 65536
        nodes[i].moving = false
      } else stillmoving = stillmoving + 1
      let e = eased nodes[i].n.easing t
      nodes[i].curx = between nodes[i].fromx nodes[i].n.x e
      nodes[i].cury = between nodes[i].fromy nodes[i].n.y e
      nodes[i].cursx = between nodes[i].fromsx nodes[i].n.scrollx e
      nodes[i].cursy = between nodes[i].fromsy nodes[i].n.scrolly e
      clients[k].moved = true
    }
  }
}

-- ---- Input (docs/m5.md 4) ----

-- The width of a node for the hit test: text by its glyphs' cells.
fn hitw i int -> int = if nodes[i].n.kind == std.scene.Text then int nodes[i].n.textsize * int resources[int nodes[i].resource - 1].r.cellw else int nodes[i].n.w

fn hith i int -> int = if nodes[i].n.kind == std.scene.Text then int resources[int nodes[i].resource - 1].r.cellh else int nodes[i].n.h

-- The topmost node under (x, y) that takes input, and its origin: the
-- last such hit in drawing order, through the clips; none when there is
-- none. A node takes input when it or an ancestor has the flag; a group
-- is hit by its box when it has one, text by its glyphs' cells. Over
-- what is visible of a CELL node of the home's the pointer is the shown
-- client's, as over its tile: the hit is a node of its tree, or none.
fn hittest x int, y int -> Hit = {
  var h = Hit { slot = -1 }
  if y < 0 || y >= int mode.h then return h
  let k = clientat x
  if k < 0 || clients[k].dropped then return h
  let tile = tileof k
  var sp = 1
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile, slot = k }
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    let nx = e.ox + int nodes[i].curx
    let ny = e.oy + int nodes[i].cury
    let input = e.input || nodes[i].n.flags & std.scene.NODE_INPUT != 0
    let w = hitw i
    let hh = hith i
    if input && x >= nx && y >= ny && x < nx + w && y < ny + hh && x >= e.k.x0 && x < e.k.x1 && y >= e.k.y0 && y < e.k.y1 then h = Hit { e.slot, u32 e.id, nx, ny }
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == std.scene.Group then {
      var cl = e.k
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl nx ny (int nodes[i].n.w) (int nodes[i].n.h)
      walks[sp] = Walk { id = nodes[i].firstchild, ox = nx + int nodes[i].cursx, oy = ny + int nodes[i].cursy, k = cl, input = input, slot = e.slot }
      sp = sp + 1
    }
    if nodes[i].n.kind == std.scene.Cell then {
      let s = embedded e.slot (u32 e.id)
      let b = clipto e.k nx ny w hh
      if s >= 0 && x >= b.x0 && x < b.x1 && y >= b.y0 && y < b.y1 then {
        h = Hit { slot = -1 }
        walks[sp] = Walk { id = clients[s].rootfirst, ox = nx, oy = ny, k = b, slot = s }
        sp = sp + 1
      }
    }
  }
  h
}

-- The innermost scroll group under (x, y) that scrolls along axis, 0
-- vertical and 1 horizontal, its content longer than its clip that way:
-- the deepest in its tile that has the pointer in its box, the topmost of
-- those; its slot and node, slot -1 for none. Over what is visible of a
-- CELL node of the home's, a group of the shown client's, as over its
-- tile, and none of the home's around it.
fn scrolltest x int, y int, axis u32 -> int, u32 = {
  if y < 0 || y >= int mode.h then return -1, 0
  let k = clientat x
  if k < 0 || clients[k].dropped then return -1, 0
  let tile = tileof k
  var best = -1
  var bestnode = u32 0
  var bestdepth = 0
  var sp = 1
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile, depth = 1, slot = k }
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    let nx = e.ox + int nodes[i].curx
    let ny = e.oy + int nodes[i].cury
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == std.scene.Cell then {
      let s = embedded e.slot (u32 e.id)
      let b = clipto e.k nx ny (int nodes[i].n.w) (int nodes[i].n.h)
      if s >= 0 && x >= b.x0 && x < b.x1 && y >= b.y0 && y < b.y1 then {
        best = -1
        bestnode = 0
        bestdepth = e.depth + 1
        walks[sp] = Walk { id = clients[s].rootfirst, ox = nx, oy = ny, k = b, depth = e.depth + 1, slot = s }
        sp = sp + 1
      }
    }
    if nodes[i].n.kind != std.scene.Group then continue
    var cl = e.k
    if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl nx ny (int nodes[i].n.w) (int nodes[i].n.h)
    let along = if axis == 0 then nodes[i].n.srch > nodes[i].n.h else nodes[i].n.srcw > nodes[i].n.w
    if nodes[i].n.flags & std.scene.NODE_SCROLL != 0 && along && x >= cl.x0 && x < cl.x1 && y >= cl.y0 && y < cl.y1 && e.depth >= bestdepth then {
      best = e.slot
      bestnode = u32 e.id
      bestdepth = e.depth
    }
    walks[sp] = Walk { id = nodes[i].firstchild, ox = nx + int nodes[i].cursx, oy = ny + int nodes[i].cursy, k = cl, depth = e.depth + 1, slot = e.slot }
    sp = sp + 1
  }
  best, bestnode
}

-- The wheel over a scroll group that scrolls along its axis: moved by
-- delta units, clamped so that the content's far edge never passes the
-- clip's, and its client told when it moved. What it cannot take goes
-- nowhere: a group at its end moves no other.
fn wheel c ref Caps, k int, id u32, axis u32, delta int = {
  let i = node k id
  let cur = if axis == 0 then int nodes[i].cursy else int nodes[i].cursx
  let clip = if axis == 0 then int nodes[i].n.h else int nodes[i].n.w
  let content = if axis == 0 then int nodes[i].n.srch else int nodes[i].n.srcw
  let got = min (max (cur + delta) (clip - content)) 0
  if got == cur then return
  if axis == 0 then nodes[i].cursy = wrap got else nodes[i].cursx = wrap got
  nodes[i].moving = false
  dirty = true
  tellinput c k (encode std.scene.Scrolled { kind = std.scene.MsgScrolled, node = id, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy })
}

-- A wheel record's pixels of the screen as units of the display, at
-- halves halves of a pixel to a unit; what is less than a unit waits for
-- the next record along the axis, in wheelrest, in halves of a pixel.
fn wheelunits axis u32, pixels i32 -> int = {
  let a = int axis
  let n = wheelrest[a] + int pixels * 2
  let units = n / halves
  wheelrest[a] = n - units * halves
  units
}

fn samehit a Hit, b Hit -> bool = a.slot == b.slot && a.node == b.node

-- The pointer is somewhere else in units: the grab hears it, or the
-- node under it does, after a leave and an enter when it is another.
fn moved c ref Caps, time u64 = {
  if grab.slot >= 0 then {
    pointer c grab std.scene.PointerMove 0 0 time
    return
  }
  let t0 = ticks ()
  let h = hittest pointerx pointery
  add hitus (us (ticks () - t0))
  if !samehit h target then {
    pointer c target std.scene.PointerLeave 0 0 time
    target = h
    pointer c target std.scene.PointerEnter 0 0 time
  } else target = h
  pointer c target std.scene.PointerMove 0 0 time
}

-- Command with = (and so +, its shift) raises the display's scale a
-- half, and with - lowers it a half, within HALVES_MIN and HALVES_MAX;
-- a held key's repeats step on while Command is held. Whose a key is is
-- decided at its press: one pressed with Command is the compositor's,
-- its repeats and its release too, whatever Command does meanwhile, and
-- go to no client; one pressed without is the client's, its repeats and
-- its release too, and steps nothing when Command comes down after it.
-- True when r was the compositor's.
fn scalekey c ref Caps, r InputRecord -> bool = {
  let bit = if r.code == KEY_EQUAL then u32 1 else if r.code == KEY_MINUS then u32 2 else 0
  if bit == 0 then return false
  if r.value == 0 then {
    if scaledown & bit == 0 then return false
    scaledown = scaledown & (0xFFFFFFFF ^ bit)
    return true
  }
  if r.value == 1 then {
    if modifiers & std.scene.MOD_META == 0 then return false
    scaledown = scaledown | bit
  } else if scaledown & bit == 0 then return false
  if modifiers & std.scene.MOD_META == 0 then return true
  let to = if bit == 1 then min (halves + 1) HALVES_MAX else max (halves - 1) HALVES_MIN
  if to != halves then rescale c to r.time
  true
}

const KEY_MINUS u32 = 12
const KEY_EQUAL u32 = 13

-- When the last record of the Input came: the time of a pointer message
-- the compositor sends for a reason of its own, the tiles having moved
-- under a pointer that did not.
global lastinput u64 = 0

-- The display at another scale: its size in units anew, every client
-- whose tile changed told (retile), the pointer where it is on the
-- screen, in units, and the frame drawn again. On both paths the tree's
-- picture always has one pixel per unit.
fn rescale c ref Caps, to int, time u64 = {
  halves = to
  layout ()
  wheelrest[0] = 0
  wheelrest[1] = 0
  print "compositor: the scale is " (halves / 2) "." (halves % 2 * 5) ": the display is " mode.w "x" mode.h "\n"
  dirty = true
  retile c
  pointerx = rawx * int mode.w / displayw
  pointery = rawy * int mode.h / displayh
  moved c time
  if treeheld && !fits () then {
    print "compositor: a display of " mode.w "x" mode.h " is more than a picture holds: no picture of it\n"
    nopicture c
  }
}

fn pointer c ref Caps, h Hit, what std.scene.PointerAction, button u32, value i32, time u64 = {
  if h.slot < 0 then return
  tellinput c h.slot (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = h.node, button = button, x = wrap (pointerx - h.ox), y = wrap (pointery - h.oy), value = value, buttons = buttonsheld, time = time })
}

-- The modifiers from the keys held: the kernel's codes for the shifts,
-- controls, alts and metas.
fn modifier code u32, down bool = {
  let bit = if code == 42 || code == 54 then std.scene.MOD_SHIFT else if code == 29 || code == 97 then std.scene.MOD_CTRL else if code == 56 || code == 100 then std.scene.MOD_ALT else if code == 125 || code == 126 then std.scene.MOD_META else 0
  if down then modifiers = modifiers | bit else modifiers = modifiers & (0xFFFFFFFF ^ bit)
}

-- A record from the Input: the pointer moved, so the cursor and the
-- target follow; a button makes the target the grab and the focus; a key
-- goes to the focus; the wheel to the target.
fn oninput c ref Caps, r InputRecord = {
  lastinput = r.time
  inputrecords = inputrecords + 1
  cursorshown = true
  rawx = int r.x
  rawy = int r.y
  pointerx = rawx * int mode.w / displayw
  pointery = rawy * int mode.h / displayh
  if r.kind == Move then {
    dirty = true
    if inputdirtyns == 0 then inputdirtyns = r.time
    moved c r.time
    return
  }
  if r.kind == Button then {
    if r.code < std.scene.BUTTON_LEFT || r.code > BUTTON_RIGHT then fail "a button that is not one"
    if r.value != 0 then {
      buttonsheld = buttonsheld | u32 1 << r.code
      if grab.slot < 0 then {
        grab = hittest pointerx pointery
        target = grab
      }
      if grab.slot >= 0 then {
        focus = grab
        keyswanted = false
      }
      pointer c grab std.scene.PointerDown r.code 0 r.time
    } else {
      buttonsheld = buttonsheld & (0xFFFFFFFF ^ u32 1 << r.code)
      pointer c grab std.scene.PointerUp r.code 0 r.time
      if buttonsheld == 0 then grab = Hit { slot = -1 }
    }
    return
  }
  if r.kind == Wheel then {
    if r.code > 1 then fail "a wheel of no axis"
    let units = wheelunits r.code r.value
    if units == 0 then return
    let sk, sn = scrolltest pointerx pointery r.code
    if sk >= 0 then {
      wheel c sk sn r.code units
      if dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    let h = if grab.slot >= 0 then grab else target
    pointer c h std.scene.PointerWheel r.code (wrap units) r.time
    return
  }
  if r.kind == Key then {
    modifier r.code (r.value != 0)
    if scalekey c r then return
    if focus.slot < 0 || home >= 0 && focus.slot != home && shownby[focus.slot] == 0 then return
    let action = if r.value == 0 then std.scene.KeyUp else if r.value == 1 then std.scene.KeyDown else std.scene.KeyRepeat
    tellinput c focus.slot (encode std.scene.Key { kind = std.scene.MsgKey, node = focus.node, code = r.code, value = action, modifiers = modifiers, gesture = r.gesture, time = r.time })
    return
  }
  fail "an input record of no kind"
}

-- ---- Frames ----

-- The frame in flight is on screen: every client whose present it holds
-- hears.
fn onframe c ref Caps, f Shown = {
  let now = u64 (clock ())
  let turn = if now > f.when then int ((now - f.when) / 1000) else 0
  add turnus turn
  if frameinputns != 0 then {
    add inputscreenus (if f.when > frameinputns then int ((f.when - frameinputns) / 1000) else 0)
    frameinputns = 0
  }
  let bin = if turn < 500 then 0 else if turn < 1000 then 1 else if turn < 2000 then 2 else if turn < 4000 then 3 else 4
  turnbins[bin] = turnbins[bin] + 1
  inflight = false
  for k in 0..CLIENTS {
    if clients[k].inframe then {
      clients[k].inframe = false
      clients[k].heard = clients[k].presentin
      clients[k].presentin = false
      tell c k (encode std.scene.Frame { kind = std.scene.MsgFrame, frame = f.frame, shown = f.when, period = f.period, composite = u64 framecompositens, tail = clients[k].tail }) "a frame message"
    }
  }
}

-- What follows a present of frame composited: how long the input it
-- shows took to it, the tree for the inspector, the frame in flight and
-- the clients whose present it holds; t0 to t1 is what it took to draw.
fn composite c ref Caps, t0 int, t1 int = {
  if inputdirtyns != 0 then {
    let now = u64 (clock ())
    add inputpresentus (if now > inputdirtyns then int ((now - inputdirtyns) / 1000) else 0)
  }
  if let t = c.tree then {
    treewrite t.bytes (u64 composited)
    c.tree = Some t
  }
  inflight = true
  frameinputns = inputdirtyns
  inputdirtyns = 0
  dirty = stillmoving != 0
  for k in 0..CLIENTS {
    if clients[k].presented || clients[k].moved then {
      if clients[k].presented then clients[k].presentin = true
      clients[k].presented = false
      clients[k].moved = false
      clients[k].inframe = true
    }
  }
  let took = us (t1 - t0)
  framecompositens = (t1 - t0) * 1000000000 / hz ()
  add compositeus took
  if composited <= REPORTED then print "compositor: frame " composited " composited in " took " us\n"
}

-- Invalidate the old frame before changing dimensions. The nonzero width
-- tells the gateway to wait for HDR even before the first SDR present.
fn beginpicture c ref Caps = {
  if let t = c.tree then {
    store t.bytes PICTURE (u64 0)
    store t.bytes PICTURE Picture { w = mode.w, h = mode.h, pitch = gpu.pitchof mode.w }
    c.tree = Some t
  }
}

-- Publish the frame number after every row of that frame is in the tree.
fn takepicture c ref Caps, g ref std.wgpu.Gpu, kind gpu.TargetKind = {
  if let t = c.tree then {
    let target = gpu.targets[int (u32 kind)]
    gpu.capture g target t.bytes[PICTURE_ROWS..PICTURE_ROWS + int target.pitch * int target.h]
    store t.bytes PICTURE (u64 composited)
    c.tree = Some t
  }
}

-- What follows a picture: it is of frame composited, and t0 to t1 is
-- what it took to draw and read back.
fn pictured t0 int, t1 int = {
  captured = composited
  let took = us (t1 - t0)
  add captureus took
  if captureus.n <= REPORTED then print "compositor: frame " composited " pictured in " took " us\n"
}

-- Whether the picture of the display fits the tree object.
fn fits -> bool = int (gpu.pitchof mode.w) * int mode.h <= PICTURE_MAX

-- No picture: the inspector's shot is the Display's again.
fn nopicture c ref Caps = {
  if let t = c.tree then {
    store t.bytes PICTURE Picture { }
    c.tree = Some t
  }
}

-- ---- The tree for the inspector (docs/m6.md 6) ----

-- The scene into the tree object (cell/scene.h, the tree): the frame
-- zeroed while the records are written, every node of every live client
-- in the renderer's order with its origin and its visible part on the
-- display, the frame as the trailer, then the frame in the header; store
-- puts a barrier before each, since the reader is another cell. With a
-- home, the clients it does not show come after its tree, each node not
-- visible and of no tile (TREE_NO_TILE).
fn treewrite v view byte, frame u64 = {
  let t0 = ticks ()
  store v 0 (u64 0)
  treecount = 0
  treetruncated = 0
  for k in 0..CLIENTS { if tiled k then treeclient v k (tileof k) (u32 (rank k)) }
  for k in 0..CLIENTS {
    if home >= 0 && k != home && clients[k].used && !clients[k].gone && !clients[k].dropped && shownby[k] == 0 then treeclient v k Clip { } TREE_NO_TILE
  }
  let count = treecount
  store v (128 + count * 424) frame
  let took = us (ticks () - t0)
  store v 0 TreeHeader { count = u32 count, truncated = treetruncated, w = mode.w, h = mode.h, tiles = u32 (tiles ()), clients = u32 (live ()), pointerx = i32 pointerx, pointery = i32 pointery, cursorshown = (if cursorshown then 1 else 0), buttons = buttonsheld, modifiers = modifiers, undercell = cellof target, undernode = target.node, focuscell = cellof focus, focusnode = focus.node, grabcell = cellof grab, grabnode = grab.node, writeus = u32 took }
  store v 0 frame
  add treeus took
}

-- The records treewrite has written, and whether the scene had more.
global treecount int = 0

global treetruncated u32 = 0

-- A tree record's tile for a client the home does not show.
const TREE_NO_TILE u32 = 0xFFFFFFFF

-- Client k's tree into the tree object's records after those written,
-- from the origin of the clip tile, which is what is visible of it; under
-- a CELL node of the home's, the tree of the client it shows, a level
-- deeper, as the frame draws it.
fn treeclient v view byte, k int, tile Clip, tileno u32 = {
  var sp = 1
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile, slot = k }
  while sp != 0 {
    sp = sp - 1
    let e = walks[sp]
    if e.id == 0 then continue
    let i = node e.slot (u32 e.id)
    let x = e.ox + int nodes[i].curx
    let y = e.oy + int nodes[i].cury
    let w = if nodes[i].n.kind == std.scene.Text && nodes[i].resource != 0 then hitw i else int nodes[i].n.w
    let h = if nodes[i].n.kind == std.scene.Text && nodes[i].resource != 0 then hith i else int nodes[i].n.h
    if treecount < TREE_NODES_MAX then {
      var tr = TreeNode { cell = clients[e.slot].cell, tile = tileno, x = wrap x, y = wrap y, depth = u32 e.depth, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy, node = nodes[i].n }
      let vx0 = max x e.k.x0
      let vy0 = max y e.k.y0
      let vx1 = min (x + w) e.k.x1
      let vy1 = min (y + h) e.k.y1
      if vx1 > vx0 && vy1 > vy0 then {
        tr.visx = i32 vx0
        tr.visy = i32 vy0
        tr.visw = u32 (vx1 - vx0)
        tr.vish = u32 (vy1 - vy0)
      }
      for t in 0..int nodes[i].n.textsize { tr.text[t] = nodes[i].text[t] }
      store v (128 + treecount * 424) tr
      treecount = treecount + 1
    } else treetruncated = 1
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp] = next
    sp = sp + 1
    if nodes[i].n.kind == std.scene.Group then {
      var cl = e.k
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl x y (int nodes[i].n.w) (int nodes[i].n.h)
      walks[sp] = Walk { id = nodes[i].firstchild, ox = x + int nodes[i].cursx, oy = y + int nodes[i].cursy, k = cl, depth = e.depth + 1, slot = e.slot }
      sp = sp + 1
    }
    if nodes[i].n.kind == std.scene.Cell then {
      let s = embedded e.slot (u32 e.id)
      if s >= 0 then {
        walks[sp] = Walk { id = clients[s].rootfirst, ox = x, oy = y, k = clipto e.k x y w h, depth = e.depth + 1, slot = s }
        sp = sp + 1
      }
    }
  }
}

fn cellof h Hit -> u32 = if h.slot >= 0 then clients[h.slot].cell else 0

-- The run's numbers, in one line. Input to screen ends where the frame
-- is known to be shown: at the Display's frame event, and on the
-- window's surface at the tick after the frame's present, which is not
-- the glass (docs/m7.md 7). Input to its frame's present ends where the
-- frame left this cell, on either path: from there to the glass is
-- vzrun's to say.
fn summary = {
  print "compositor: " composited " frames from " seen " clients, all gone; composites: min " compositeus.min ", mean " (mean compositeus) ", max " compositeus.max " us; turns after a vblank: min " turnus.min ", mean " (mean turnus) ", max " turnus.max " us (under 0.5, 1, 2, 4 ms and from 4: "
  print turnbins[0] ", " turnbins[1] ", " turnbins[2] ", " turnbins[3] ", " turnbins[4] "); " refusals " refusals, " resourcesheld " resources, " inputrecords " input records, " inputsent " pointer and key messages, " inputlost " lost to full queues; "
  print "hit tests: min " hitus.min ", mean " (mean hitus) ", max " hitus.max " us over " hitus.n "; input to screen: min " inputscreenus.min ", mean " (mean inputscreenus) ", max " inputscreenus.max " us over " inputscreenus.n "; input to its frame's present: min " inputpresentus.min ", mean " (mean inputpresentus) ", max " inputpresentus.max " us over " inputpresentus.n
  if treeus.n != 0 then print "; tree: min " treeus.min ", mean " (mean treeus) ", max " treeus.max " us over " treeus.n " writes"
  if captureus.n != 0 then print "; pictures: min " captureus.min ", mean " (mean captureus) ", max " captureus.max " us over " captureus.n
  print "\n"
}
