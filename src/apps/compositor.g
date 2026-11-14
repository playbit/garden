-- apps.compositor: the compositor (docs/m4.md 4, docs/m5.md 4, docs/m7.md 7)
-- in the app language, the twin of apps/compositor.c, which B4 deletes: it
-- prints what the C one prints and its frames hash the same (docs/m7.md 8,
-- acceptance 6), but for a number more in its last line, how long input
-- took to the present of the frame that shows it, and with a window a
-- line that says when its first frame was presented (docs/m7.md 8,
-- acceptance 10). It holds the Display, the Input and every client's
-- Channel and nothing else. Each client's tree is a table indexed by node
-- id, its children in lists ordered by (order, id). On a PRESENT the
-- client's ring is read to its head and every record applied, the bad ones
-- refused with a message and the tree left as it was; a ring whose header
-- or records are not what a client makes drops the client. A frame is
-- every client's root composited into its tile of the display, side by
-- side in the order the clients appeared, painted back to front with
-- alpha, groups clipping their children; it is presented when something
-- changed and the previous frame is on screen, and when it is on screen
-- every client whose present it holds gets a frame message.
--
-- On a line with a GPU's cell, init makes the compositor that cell's
-- client (cell/sys.h, SYS_BOOT_GPU_CELL) and the frames are drawn by the
-- GPU, through wgpu (apps.compositor.gpu); on a line without one they
-- are drawn here, in software, which B4 deletes with the C one.
--
-- Its handles are main's, in a Caps: the Display, the Input, the tree
-- object, what its events come on, and the tables of the clients'
-- Channels, rings and resource objects, found by index (docs/lang.md 4,
-- a take). Each
-- client's messages come through a coroutine of its own that forwards
-- them into one channel; main lets those run and takes what has come
-- until a turn brings nothing, as the C one takes every event that is
-- there before a composite: its own events first, then init's, then the
-- clients'.
-- The rest of the state is globals.
-- ./run.sh compositor=0 frames=2 _build/apps/compositor.g.bin _build/tests/rects.bin

fn main = {
  let out, boot = endpoint Boot;
  var first = try recv boot;
  if first.kind != BOOT_DISPLAY then fail "the first boot message is not the Display: run with compositor=<this cell>";
  stay = first.flags & BOOT_DISPLAY_STAY != 0;
  let fwdtx, fwdrx = channel Fwd FORWARDED;
  if let d = first.display then {
    var caps = Caps { display = d, boot = boot, shown = frames Shown, records = inputs Record, fwd = fwdrx, fwdtx = fwdtx };
    if first.flags & BOOT_DISPLAY_GPU == 0 then { run caps; return; };
    var second = try recv caps.boot;
    while second.kind != BOOT_GPU_CELL { bootmsg caps second; second = try recv caps.boot; };
    if let tx = second.gpusend then {
      if let rx = second.gpurecv then wgpu.runsurfaceon tx rx { g s =>
        rungpu caps g s;
      } else fail "the Channel to the GPU's cell";
    } else fail "the Channel to the GPU's cell";
  } else fail "the Display";
};

-- What the compositor does once it holds the Display, on a line with no
-- GPU's cell: its buffers mapped, then every event until the last client
-- is gone, each frame drawn here, in software.
fn run c ref Caps = {
  mode = try displayinfo Mode c.display;
  displayw = int mode.w;
  displayh = int mode.h;
  let b0 = try displaymap c.display 0;
  let b1 = try displaymap c.display 1;
  print "compositor: the display is " mode.w "x" mode.h "\n";
  loop {
    wait c;
    turn c;
    if dirty && !inflight then {
      let k = composited % BUFFERS;
      let t0 = ticks ();
      if k == 0 then render b0 c (composited + 1) else render b1 c (composited + 1);
      let t1 = ticks ();
      let presented = try displaypresent c.display k;
      composited = composited + 1;
      composite c t0 t1;
    };
    if seen != 0 && live () == 0 && !dirty && !inflight && !stay then { summary (); return; };
  };
};

-- The same on a line with a GPU's cell, g the connection to it: each
-- frame drawn by the GPU (apps.compositor.gpu, docs/m7.md 7).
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
-- after it, so one frame a tick at most: a client that presents when it
-- hears of its frame is drawn in the refresh it heard in, and input on a
-- desktop at rest is drawn when it comes, not at the next tick. Of two
-- such clients the one whose present comes first is drawn alone, and
-- the other at the next tick: each is then drawn every other refresh,
-- as both were when frames were drawn only at a tick, and as two are
-- on the Display's path (docs/m7.md 7). The Display is held and nothing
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
-- Without a window each frame is drawn into a texture of the Display's
-- size, whose bytes arrive in the Display's frame buffer, which is
-- presented as one drawn here is; the Display's frame event is the
-- clock, as it is in software.
fn rungpu c ref Caps, g ref wgpu.Gpu, s opt wgpu.Surface = {
  mode = try displayinfo Mode c.display;
  displayw = int mode.w;
  displayh = int mode.h;
  let b0 = try displaymap c.display 0;
  let b1 = try displaymap c.display 1;
  print "compositor: the display is " mode.w "x" mode.h "\n";
  let window = g.window.width != 0;
  if !window && (int mode.pitch != int mode.w * 4 || mode.pitch % 256 != 0) then fail "a Display whose rows are not a multiple of 256 bytes, which a copy of a texture to a buffer wants";
  gpu.start g s;
  if window then {
    print "compositor: drawing with the GPU, on the window's surface\n";
    onwindow g;
    if g.window.asleep then print "compositor: the display sleeps\n";
  } else print "compositor: drawing with the GPU, into a texture read back to the Display\n";
  var ready = false;
  loop {
    if gpu.fit g && window then {
      let was = mode;
      onwindow g;
      dirty = true;
      ready = false;
      print "compositor: the surface is " g.window.width "x" g.window.height " pixels, " g.window.scale " to a unit, a tick every " g.window.periodns " ns: the display is " mode.w "x" mode.h "\n";
      if mode.w != was.w || mode.h != was.h || mode.period != was.period then retile c;
      if treeheld && !fits () then {
        print "compositor: a display of " mode.w "x" mode.h " is more than a picture holds: no picture of it\n";
        nopicture c;
      };
    };
    let owed = window && treeheld && fits () && captured != composited;
    if window && (inflight || dirty && !ready || owed) then wgpu.asktick g;
    let slept = g.window.asleep;
    waitgpu c g;
    turn c;
    var rest = false;
    if window && slept != g.window.asleep then {
      ready = false;
      if slept then {
        dirty = true;
        print "compositor: the display is awake\n";
      } else {
        print "compositor: the display sleeps\n";
        rest = true;
      };
    };
    var draw = !window && dirty && !inflight;
    if window then {
      if let t = wgpu.ticked g then {
        quiet = if dirty || inflight then 0 else quiet + 1;
        if inflight then onframe c Shown { u64 composited, u64 (clock ()), mode.period };
        ready = t.drawable;
        if u64 quiet * mode.period >= REST then rest = true;
      };
      draw = dirty && ready && !inflight && !g.window.asleep;
    };
    let capturing = owed && rest && !dirty;
    if draw || capturing then {
      let k = composited % BUFFERS;
      let t0 = ticks ();
      if capturing then gpu.maketarget g mode.w mode.h;
      gpu.frame g c (if capturing then composited else composited + 1) (window && !capturing);
      if capturing then takepicture c g else if !window then gpu.capture g (if k == 0 then b0 else b1);
      let t1 = ticks ();
      if capturing then pictured t0 t1 else {
        if !window then { let presented = try displaypresent c.display k; };
        composited = composited + 1;
        ready = false;
        composite c t0 t1;
        if window && composited == 1 then print "compositor: frame 1 presented " (us t1) " us after the cell's start\n";
      };
    };
    gpu.said g;
    if seen != 0 && live () == 0 && !stay && (!dirty && !inflight || window && g.window.asleep) then {
      summary ();
      return;
    };
  };
};

-- The display the compositor lays its tiles out on is the window's
-- surface as vzrun last said it: its size in units and the screen's
-- period. From the start, before the surface is fitted, so that a
-- client that asks for its tile's size while a window that opened
-- covered still sleeps is told the size it will have.
fn onwindow g ref wgpu.Gpu = {
  mode.w = g.window.width / g.window.scale;
  mode.h = g.window.height / g.window.scale;
  mode.period = u64 g.window.periodns;
};

-- The display's size or period changed: every client that has asked for
-- its tile's size, and so has one that is no longer true, is told the
-- new one in an INFO it did not ask for (cell/scene.h). One that has
-- not asked yet gets it as its reply, and one whose cell is gone none.
fn retile c ref Caps = {
  let tiles = if seen == 0 then 1 else seen;
  for k in 0..CLIENTS {
    if clients[k].used && clients[k].informed && !clients[k].gone && !clients[k].dropped && !clients[k].leaving then tell c k (encode Info { kind = MSG_INFO, w = mode.w / u32 tiles, h = mode.h, period = mode.period }) "its tile's new size";
  };
};

-- The next event, waited for, the gpu cell's notes among them and first,
-- so that a tick is not kept waiting by whatever else comes.
fn waitgpu c ref Caps, g ref wgpu.Gpu = select {
  recv g.rx n => wgpu.heard g n;
  recv c.shown f => onframe c f;
  recv c.records r => oninput c r;
  recv c.boot b => { var m = b; bootmsg c m; };
  recv c.fwd w => { var x = w; clientmsg c x; };
};

-- The next event, waited for.
fn wait c ref Caps = select {
  recv c.shown f => onframe c f;
  recv c.records r => oninput c r;
  recv c.boot b => { var m = b; bootmsg c m; };
  recv c.fwd w => { var x = w; clientmsg c x; };
};

-- Every event that is there, taken, the forwarders let run first, until
-- a turn brings no message of init's or a client's.
fn turn c ref Caps = {
  var more = true;
  while more {
    yield ();
    more = false;
    var any = true;
    while any {
      select {
        recv c.shown f => onframe c f;
        recv c.records r => oninput c r;
        recv c.boot b => { var m = b; bootmsg c m; more = true; };
        recv c.fwd w => { var x = w; clientmsg c x; more = true; };
        default => any = false;
      };
    };
  };
};

-- The messages forwarded and not taken, held in the channel: few, since
-- each holds a capability until it is taken, and the compositor's table
-- has SYS_CAP_SLOTS. At most RESOURCES of the resources' objects, three a
-- client (its two ends and its ring) and its own six (the boot endpoint,
-- the heap's and the store's spaces, the Display, the Input, the tree)
-- are held; what is on its way is these, the 16 entries of the
-- completion queue, one more for a CLIENT's second end, and a message in
-- each forwarder's hand and one asked for by each, since a forwarder
-- parked in recv asks for one at a time (docs/lang.md 4): 192 + 21 + 6 +
-- 4 + 17 + 14 = 254, below the table's 256, as the C one's are
-- (apps/compositor.c).
const FORWARDED int = 4;

-- Every coroutine that is ready runs before this returns: the forwarders
-- woken by what the completion queue brought put it into the one channel
-- main takes it from, the run queue being first in, first out (lang.md 4).
fn yield = { let t = go nothing (); let done = await t; };

fn nothing -> int = 0;
fn fail what view byte = { print "compositor: FAILED: " what "\n"; exit 1; };

-- The boot messages init sends, struct sys_boot_message (cell/sys.h): its
-- fields, then the capability in the slot of its kind; a client's Channel
-- as the end that sends to it and the end its messages come on.
type Boot = rec
  kind u32,
  cell u32,
  code int,
  flags u32,
  incarnation u32,
  path fix 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  send opt wchan arr byte,
  recv opt rchan Up,
  gpusend opt wchan wgpu.Note,
  gpurecv opt rchan wgpu.Note;

const BOOT_DISPLAY u32 = 1;
const BOOT_CLIENT u32 = 2;
const BOOT_GONE u32 = 3;
const BOOT_INPUT u32 = 4;
const BOOT_TREE u32 = 8;
const BOOT_GPU_CELL u32 = 17;
const BOOT_DISPLAY_STAY u32 = 1;
const BOOT_DISPLAY_GPU u32 = 2;

-- What DISPLAY_INFO says, struct sys_display_info.
type Mode = rec
  w u32,
  h u32,
  pitch u32,
  format u32,
  period u64,
  frame u64,
  shown u64;

-- A frame event: the frame, when it was shown, the period.
type Shown = rec frame u64, when u64, period u64;

-- An input record, struct sys_input.
type Record = rec
  kind u32,
  code u32,
  value i32,
  x i32,
  y i32,
  reserved u32,
  time u64;

const INPUT_MOVE u32 = 1;
const INPUT_BUTTON u32 = 2;
const INPUT_WHEEL u32 = 3;
const INPUT_KEY u32 = 4;
const BUTTON_LEFT u32 = 1;
const BUTTON_RIGHT u32 = 3;

-- The protocol of cell/scene.h, its numbers under the header's names.
const CLIENTS int = 7;

const NODES int = 4096;
const TEXT_MAX int = 256;
const DEPTH_MAX int = 32;
const RING_SIZE int = 1048576;
const RING_HEADER int = 64;
const RESOURCES int = 192;
const RESOURCE_SIZE_MAX u64 = 0x4000000;
const RING_MAGIC u32 = 0x474E4952;
const NODE_GROUP u32 = 1;
const NODE_RECT u32 = 2;
const NODE_IMAGE u32 = 3;
const NODE_TEXT u32 = 4;
const NODE_ANIMATE u32 = 1;
const NODE_INPUT u32 = 2;
const NODE_SCROLL u32 = 4;
const WHEEL_PIXELS int = 40;
const EASE_OUT u32 = 1;
const RECORD_NODE_PUT u32 = 1;
const RECORD_NODE_DELETE u32 = 2;
const RECORD_PAD u32 = 3;
const RESOURCE_IMAGE u32 = 1;
const RESOURCE_FONT u32 = 2;
const IMAGE_SIDE_MAX u32 = 8192;
const MSG_RING u32 = 1;
const MSG_RESOURCE u32 = 2;
const MSG_PRESENT u32 = 3;
const MSG_INFO u32 = 4;
const MSG_FRAME u32 = 5;
const MSG_REFUSED u32 = 6;
const MSG_POINTER u32 = 7;
const MSG_KEY u32 = 8;
const MSG_SCROLLED u32 = 9;
const POINTER_ENTER u32 = 1;
const POINTER_LEAVE u32 = 2;
const POINTER_MOVE u32 = 3;
const POINTER_DOWN u32 = 4;
const POINTER_UP u32 = 5;
const POINTER_WHEEL u32 = 6;
const MOD_SHIFT u32 = 1;
const MOD_CTRL u32 = 2;
const MOD_ALT u32 = 4;
const MOD_META u32 = 8;
const REFUSED_RECORD u32 = 1;
const REFUSED_RESOURCE u32 = 2;
const REFUSED_RING u32 = 3;
const REASON_ID u32 = 1;
const REASON_PARENT u32 = 2;
const REASON_KIND u32 = 3;
const REASON_RESOURCE u32 = 4;
const REASON_TEXT u32 = 5;
const REASON_HASH u32 = 6;
const REASON_FULL u32 = 7;
const REASON_SOURCE u32 = 8;
const TREE_NODES_MAX int = 8192;

-- A node record, struct scene_node: 112 bytes, then text_size bytes of
-- text for a TEXT node.
type SNode = rec
  id u32,
  parent u32,
  kind u32,
  order u32,
  x i32,
  y i32,
  w u32,
  h u32,
  color u32,
  flags u32,
  duration u32,
  easing u32,
  scrollx i32,
  scrolly i32,
  srcx u32,
  srcy u32,
  srcw u32,
  srch u32,
  textsize u32,
  reserved u32,
  resource fix 32 byte;

-- A ring's record header, struct scene_record.
type RecordHead = rec size u32, kind u32, seq u64;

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
  reserved u32,
  size u64,
  hash fix 32 byte;

-- What a client sends, struct scene_msg_client: every kind in one layout,
-- the object of a RING or a RESOURCE in the slot.
type Up = rec
  kind u32,
  reserved u32,
  resource Resource,
  object opt cap Memory;

-- A client's message as its forwarder hands it on: the client's slot, the
-- slot's generation then, so that a gone client's last messages are not
-- taken for its successor's, and the message; or, end, that the client is
-- gone and what sv held of it was handed on.
type Fwd = rec
  slot int,
  gen int,
  m Up,
  end bool;

-- What the compositor sends a client, each the C struct's layout.
type Info = rec
  kind u32,
  w u32,
  h u32,
  reserved u32,
  period u64;

type Frame = rec
  kind u32,
  reserved u32,
  frame u64,
  shown u64,
  period u64,
  composite u64,
  tail u64;

type Refused = rec
  kind u32,
  what u32,
  seq u64,
  reason u32,
  reserved u32;

type Pointer = rec
  kind u32,
  what u32,
  node u32,
  button u32,
  x i32,
  y i32,
  value i32,
  buttons u32,
  time u64;

type Key = rec
  kind u32,
  node u32,
  code u32,
  value u32,
  modifiers u32,
  reserved u32,
  time u64;

type Scrolled = rec
  kind u32,
  node u32,
  scrollx i32,
  scrolly i32;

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
  pad fix 48 byte;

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
  node SNode,
  text fix 256 byte;

-- ---- The state: globals, but for the handles, which are main's ----

-- The handles of the clients and of what they sent, by slot: the end
-- that sends to each, the task that forwards its messages, its ring; the
-- object of each resource each client sent, at resource * CLIENTS +
-- slot; the Input, held so that its records come; the tree object; the
-- Display; what the events come on, init's messages, the frames shown
-- and the Input's records; and the channel the forwarders put the
-- clients' messages into, with the end a new forwarder gets a clone of.
type Caps = rec
  txs fix 7 opt wchan arr byte,
  fw fix 7 opt task int,
  stops fix 7 opt wchan bool,
  rings fix 7 opt cap Memory,
  res fix 1344 opt cap Memory,
  input opt cap Input,
  tree opt cap Memory,
  display cap Display,
  boot rchan Boot,
  shown rchan Shown,
  records rchan Record,
  fwd rchan Fwd,
  fwdtx wchan Fwd;

-- A node of a client's tree: the record as the client put it, its place
-- among its siblings, the resource it draws from, and where a motion has
-- it (docs/m4.md 8 step 6).
type Node = rec
  n SNode,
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
  text fix 256 byte;

-- A client: its slot is its tile, for the rest of the run; held is the
-- bytes of the resources it sent, and informed that it has asked for
-- its tile's size.
type Client = rec
  used bool,
  gone bool,
  dropped bool,
  presented bool,
  inframe bool,
  moved bool,
  hasring bool,
  leaving bool,
  informed bool,
  goneno int,
  cell u32,
  gen int,
  tail u64,
  held u64,
  rootfirst u16;

-- A resource, one however many clients sent it, held while one of them
-- is there; sent says which. serial tells it from every other resource
-- its place in the table held or will hold, which is how the GPU's
-- renderer knows whose texture it has (apps.compositor.gpu.sync).
type Res = rec
  used bool,
  r Resource,
  sent fix 7 bool,
  serial int;

type Stat = rec
  min int,
  max int,
  sum int,
  n int;

-- A client's node under the pointer, held or focused: slot -1 for none.
type Hit = rec
  slot int,
  node u32,
  ox int,
  oy int;

global mode Mode = Mode { };

-- The Display's own size, which sv scales the pointer to, whatever the
-- size of the display the compositor lays its tiles out on is: mode's,
-- which on a window's surface is the surface's (rungpu).
global displayw int = 1;

global displayh int = 1;
global stay bool = false;
global clients fix 7 Client = fix 7 Client;
global seen int = 0;
global gones int = 0;
global nodes fix 28672 Node = fix 28672 Node;
global resources fix 192 Res = fix 192 Res;
global resourcecount int = 0;
global resourcesheld int = 0;
global resourcecaps int = 0;
global resourceserial int = 0;
global composited int = 0;
global inflight bool = false;
global dirty bool = false;
global refusals int = 0;
global stillmoving int = 0;
global framecompositens int = 0;
global inputrecords int = 0;
global inputsent int = 0;
global inputlost int = 0;
global cursorshown bool = false;
global pointerx int = 0;
global pointery int = 0;
global buttonsheld u32 = 0;
global modifiers u32 = 0;
global target Hit = Hit { slot = -1 };
global grab Hit = Hit { slot = -1 };
global focus Hit = Hit { slot = -1 };
global inputdirtyns u64 = 0;
global frameinputns u64 = 0;
global turnbins fix 5 int = fix 5 int;
global turnus Stat = Stat { };
global compositeus Stat = Stat { };
global hitus Stat = Stat { };
global inputscreenus Stat = Stat { };
global inputpresentus Stat = Stat { };
global treeus Stat = Stat { };

-- The picture (rungpu): whether there is a tree object to keep it in,
-- the frame it is of, the ticks in a row that drew no frame and showed
-- none, and what each took.
global treeheld bool = false;

global captured int = 0;
global quiet int = 0;
global captureus Stat = Stat { };

-- How long the scene stays as it is before its picture is taken: longer
-- than a client that draws a frame each time it hears of one takes
-- between two, so that no frame of it is read back, and short beside
-- what a person takes to look.
const REST u64 = 50000000;

-- Two buffers; the first REPORTED frames are reported one by one, the
-- rest in the summary.
const BUFFERS int = 2;

const REPORTED int = 3;

fn add s ref Stat, v int = {
  if s.n == 0 || v < s.min then s.min = v;
  if v > s.max then s.max = v;
  s.sum = s.sum + v;
  s.n = s.n + 1;
};

fn mean s Stat -> int = if s.n == 0 then 0 else s.sum / s.n;
fn us t int -> int = t * 1000000 / hz ();

fn live -> int = {
  var n = 0;
  for i in 0..CLIENTS { if clients[i].used && !clients[i].gone then n = n + 1; };
  n;
};

fn node k int, id u32 -> int = k * NODES + int id - 1;

-- ---- Clients ----

-- A message to client k, never a wait: a queue with no room, or a closed
-- Channel, loses it with a line. The language's send says only that it
-- did not go, so the line says that.
fn tell c ref Caps, k int, bytes arr byte, what view byte = {
  if let t = c.txs[k] then {
    if !send t bytes then print "compositor: cell " clients[k].cell ": " what " did not go: its queue is full or its Channel closed\n";
    c.txs[k] = Some t;
  };
};

fn refuse c ref Caps, k int, what u32, seq u64, reason u32 = {
  refusals = refusals + 1;
  tell c k (encode Refused { kind = MSG_REFUSED, what = what, seq = seq, reason = reason }) "a refusal";
};

-- A pointer, key or scroll message to client k, never a wait: a full
-- queue loses it, counted.
fn tellinput c ref Caps, k int, bytes arr byte = {
  inputsent = inputsent + 1;
  if let t = c.txs[k] then {
    if !send t bytes then inputlost = inputlost + 1;
    c.txs[k] = Some t;
  } else inputlost = inputlost + 1;
};

-- A message init sent on the boot endpoint: the Input, the tree object, a
-- client, a client gone. A client's slot is a gone client's first, so its
-- tile too (docs/m6.md 5), else the next; its forwarder takes its end with
-- RECV, and the slot's generation tells its messages from a successor's.
-- A GONE makes each of the cell's clients leaving and stops its
-- forwarder, which hands on what sv still holds of the client and then
-- its end; at the end the client is gone, after its last message, which
-- is the order the C one takes them in. Nothing waits for the end, and
-- the forwarder's drain is bounded (forward).
fn bootmsg c ref Caps, m ref Boot = {
  if m.kind == BOOT_INPUT then {
    if let i = m.input then c.input = Some i else fail "the Input";
    return;
  };
  if m.kind == BOOT_TREE then {
    if let t = m.memory then {
      var ok = false;
      if let v = map t then ok = v.len >= TREE_SIZE;
      if !ok then fail "the tree object";
      c.tree = Some t;
      treeheld = true;
    } else fail "the tree object";
    return;
  };
  if m.kind == BOOT_CLIENT then {
    var k = -1;
    for i in 0..seen { if k < 0 && clients[i].used && clients[i].gone then k = i; };
    if k < 0 && seen == CLIENTS then {
      print "compositor: client cell " m.cell " refused: every tile has a client\n";
      return;
    };
    if k < 0 then { k = seen; seen = seen + 1; };
    if let t = m.send then c.txs[k] = Some t else fail "a client without its Channel's end, as a SEND and a RECV handle";
    clients[k] = Client { used = true, cell = m.cell, gen = clients[k].gen + 1 };
    let stx, srx = channel bool 1;
    c.stops[k] = Some stx;
    if let r = m.recv then c.fw[k] = Some (go forward k clients[k].gen r srx (clone c.fwdtx)) else fail "a client without its Channel's end, as a SEND and a RECV handle";
    var n = 0;
    while n < 232 && m.path[n] != 0 { n = n + 1; };
    print "compositor: client cell " m.cell ", " m.path[0..n] "\n";
    return;
  };
  if m.kind == BOOT_GONE then {
    gones = gones + 1;
    var leaving = false;
    for i in 0..CLIENTS {
      if clients[i].used && !clients[i].gone && !clients[i].leaving && clients[i].cell == m.cell then {
        clients[i].leaving = true;
        clients[i].goneno = gones;
        leaving = true;
        if let s = c.stops[i] then { try send s true; c.stops[i] = Some s; };
      };
    };
    if !leaving then { dirty = true; print "compositor: client cell " m.cell " is gone\n"; };
    return;
  };
  fail "a boot message of an unknown kind";
};

const TREE_SIZE int = 20971520;

-- The picture in the tree object (cell/scene.h, "The picture"): its
-- header, where its rows start and how many bytes of them it holds.
type Picture = rec
  frame u64,
  w u32,
  h u32,
  pitch u32,
  reserved u32,
  pad u64;

const PICTURE int = 4194304;
const PICTURE_ROWS int = 4198400;
const PICTURE_MAX int = 16773120;

-- A client's messages into the one channel main takes them from, tagged
-- with its slot and the slot's generation, until main says the client is
-- gone (stop); then what sv still holds of it, taken without a wait, and
-- a last Fwd that says it ended. A closed Channel makes no case of a
-- select ready, so the GONE, not the close, ends the loop.
fn forward k int, gen int, rx rchan Up, stop rchan bool, out wchan Fwd -> int = {
  var on = true;
  while on {
    select {
      recv rx m => if !send out Fwd { k, gen, m, false } then return 0;
      recv stop s => on = false;
    };
  };
  var n = 0;
  while n < DRAIN {
    select {
      recv rx m => { if !send out Fwd { k, gen, m, false } then return 0; n = n + 1; };
      default => n = DRAIN;
    };
  };
  if !send out Fwd { k, gen, Up { }, true } then return 0;
  0;
};

-- What a forwarder takes once its client is gone, at most: what the
-- client sent before its end is in sv's queue, whose 16 slots
-- (SYS_CHANNEL_DEPTH) a send cannot overfill, or already in the runtime's
-- stash for the channel, which holds no more; a cell the client gave its
-- end to can send past that, and is not waited for.
const DRAIN int = 32;

-- A client that goes takes its target, grab and focus with it.
fn forget k int = {
  if target.slot == k then target = Hit { slot = -1 };
  if grab.slot == k then grab = Hit { slot = -1 };
  if focus.slot == k then focus = Hit { slot = -1 };
};

fn clearnodes k int = { for i in 0..NODES { nodes[k * NODES + i] = Node { }; }; };

-- sv said the client's cell is gone: its tile stays, empty, and what it
-- gave is given back. Its tree goes first, so that no node names a
-- resource; then its handles: its Channel's end, the task that forwards
-- its messages, its ring and its own object of every resource it sent.
fn gone c ref Caps, k int = {
  clients[k].gone = true;
  clients[k].presented = false;
  clients[k].inframe = false;
  forget k;
  clients[k].rootfirst = 0;
  clearnodes k;
  clients[k].hasring = false;
  c.txs[k] = None;
  c.fw[k] = None;
  c.stops[k] = None;
  c.rings[k] = None;
  for i in 0..resourcecount { if resources[i].used && resources[i].sent[k] then unsent c i k; };
};

-- The client's own object of a resource goes with the client; with no
-- sender left the resource is no more.
fn unsent c ref Caps, i int, k int = {
  c.res[i * CLIENTS + k] = None;
  resources[i].sent[k] = false;
  resourcecaps = resourcecaps - 1;
  var any = false;
  for j in 0..CLIENTS { if resources[i].sent[j] then any = true; };
  if !any then resources[i] = Res { };
};

-- A client's message: its ring, a resource, a present, an info request;
-- or its forwarder's end, which makes a leaving client gone, and says so
-- with the last of the clients one GONE made leaving.
-- One whose type is not struct scene_msg_client the runtime drops and
-- counts before it is a value (docs/lang.md 3); the C twin says a line.
fn clientmsg c ref Caps, w ref Fwd = {
  let k = w.slot;
  if w.end then {
    if w.gen == clients[k].gen && clients[k].leaving && !clients[k].gone then {
      gone c k;
      var last = true;
      for i in 0..CLIENTS {
        if clients[i].leaving && !clients[i].gone && clients[i].goneno == clients[k].goneno then last = false;
      };
      if last then { dirty = true; print "compositor: client cell " clients[k].cell " is gone\n"; };
    };
    return;
  };
  if w.gen != clients[k].gen || clients[k].gone || clients[k].dropped then {
    print "compositor: a message from a client that is gone\n";
    return;
  };
  let kind = w.m.kind;
  if kind == MSG_RING then {
    if clients[k].hasring then { refuse c k REFUSED_RING 0 0; return; };
    if let h = w.m.object then {
      var ok = false;
      if let v = map h then ok = v.len >= RING_SIZE;
      if !ok then { refuse c k REFUSED_RING 0 0; return; };
      c.rings[k] = Some h;
      clients[k].hasring = true;
    } else refuse c k REFUSED_RING 0 0;
    return;
  };
  if kind == MSG_PRESENT then {
    if !clients[k].hasring then { refuse c k REFUSED_RING 0 0; return; };
    drain c k;
    if !clients[k].dropped then { clients[k].presented = true; dirty = true; };
    return;
  };
  if kind == MSG_INFO then {
    let tiles = if seen == 0 then 1 else seen;
    clients[k].informed = true;
    tell c k (encode Info { kind = MSG_INFO, w = mode.w / u32 tiles, h = mode.h, period = mode.period }) "the info reply";
    return;
  };
  if kind == MSG_RESOURCE then { resource c k w; return; };
  print "compositor: cell " clients[k].cell ": a message of an unknown kind, dropped\n";
};

-- ---- The ring ----

-- The client's ring read to its head.
fn drain c ref Caps, k int = {
  if let h = c.rings[k] then { if let v = map h then drainring c k v; c.rings[k] = Some h; };
};

fn drainring c ref Caps, k int, v view byte = {
  if load u32 v 0 != RING_MAGIC || load u32 v 4 != u32 RING_SIZE then { dropclient c k; return; };
  let head = load u64 v 8;
  let room = u64 (RING_SIZE - RING_HEADER);
  var tail = clients[k].tail;
  if head < tail || head - tail > room || (head - tail) % 16 != 0 then { dropclient c k; return; };
  while tail != head {
    let off = int (tail % room);
    let r = try decode RecordHead v[RING_HEADER + off..RING_HEADER + off + 16];
    if r.size < 16 || r.size % 16 != 0 || u64 r.size > head - tail || off + int r.size > int room then {
      dropclient c k;
      return;
    };
    apply c k r v (RING_HEADER + off + 16) (int r.size - 16);
    tail = tail + u64 r.size;
  };
  clients[k].tail = tail;
};

-- A ring that is not what a client makes: the client is dropped with its
-- tree, told so, and heard no more; the other clients notice nothing.
fn dropclient c ref Caps, k int = {
  print "compositor: cell " clients[k].cell " dropped: its ring is corrupt\n";
  refuse c k REFUSED_RING 0 0;
  clients[k].dropped = true;
  clients[k].rootfirst = 0;
  forget k;
  clearnodes k;
  dirty = true;
};

-- One record, its body of size bytes at off, applied or refused.
fn apply c ref Caps, k int, r RecordHead, v view byte, off int, size int = {
  if r.kind == RECORD_NODE_PUT then {
    if size < 112 then { refuse c k REFUSED_RECORD r.seq REASON_TEXT; return; };
    let n = try decode SNode v[off..off + 112];
    if 112 + int n.textsize > size then { refuse c k REFUSED_RECORD r.seq REASON_TEXT; return; };
    let reason = put c k n v (off + 112);
    if reason != 0 then refuse c k REFUSED_RECORD r.seq reason;
    return;
  };
  if r.kind == RECORD_NODE_DELETE then {
    if size < 4 then { refuse c k REFUSED_RECORD r.seq REASON_TEXT; return; };
    if delete k (load u32 v off) != 0 then refuse c k REFUSED_RECORD r.seq REASON_ID;
    return;
  };
  if r.kind == RECORD_PAD then return;
  refuse c k REFUSED_RECORD r.seq REASON_KIND;
};

-- ---- The tree ----

-- The index of client k's node id in nodes, when id names a node of it,
-- else -1.
fn nodeof k int, id u32 -> int = {
  if id == 0 || int id > NODES then return -1;
  let i = node k id;
  if nodes[i].used then i else -1;
};

-- The first of parent's children; parent 0 is the root.
fn first k int, parent u32 -> u32 = if parent == 0 then u32 clients[k].rootfirst else u32 nodes[node k parent].firstchild;

fn setfirst k int, parent u32, id u32 = if parent == 0 then clients[k].rootfirst = u16 id else nodes[node k parent].firstchild = u16 id;

fn unlink k int, id u32 = {
  let parent = nodes[node k id].n.parent;
  var prev = u32 0;
  var cur = first k parent;
  while cur != 0 && cur != id { prev = cur; cur = u32 nodes[node k cur].nextsibling; };
  if cur == id then {
    let next = u32 nodes[node k id].nextsibling;
    if prev == 0 then setfirst k parent next else nodes[node k prev].nextsibling = u16 next;
  };
  nodes[node k id].nextsibling = 0;
};

-- Into its parent's list by order, then id.
fn link k int, id u32 = {
  let parent = nodes[node k id].n.parent;
  let order = nodes[node k id].n.order;
  var prev = u32 0;
  var cur = first k parent;
  while cur != 0 {
    let o = nodes[node k cur].n.order;
    if o > order || o == order && cur > id then break;
    prev = cur;
    cur = u32 nodes[node k cur].nextsibling;
  };
  nodes[node k id].nextsibling = u16 cur;
  if prev == 0 then setfirst k parent id else nodes[node k prev].nextsibling = u16 id;
};

-- How many nodes from id up to a child of the root, both included: 0 for
-- the root itself.
fn depthof k int, id u32 -> int = {
  var d = 0;
  var a = id;
  while a != 0 && d <= DEPTH_MAX { d = d + 1; a = nodes[node k a].n.parent; };
  d;
};

-- The walks' stack of node ids, and of their depths.
global stack fix 4096 u16 = fix 4096 u16;

global stackdepth fix 4096 u16 = fix 4096 u16;

-- The longest chain from id down, id included.
fn heightof k int, id u32 -> int = {
  var sp = 1;
  var h = 0;
  stack[0] = u16 id;
  stackdepth[0] = 1;
  while sp != 0 {
    sp = sp - 1;
    let n = u32 stack[sp];
    let d = int stackdepth[sp];
    if d > h then h = d;
    var ch = u32 nodes[node k n].firstchild;
    while ch != 0 {
      stack[sp] = u16 ch;
      stackdepth[sp] = u16 (d + 1);
      sp = sp + 1;
      ch = u32 nodes[node k ch].nextsibling;
    };
  };
  h;
};

-- The subtree under id, id included, freed; id is already unlinked.
fn freesubtree k int, id u32 = {
  var sp = 1;
  stack[0] = u16 id;
  while sp != 0 {
    sp = sp - 1;
    let i = node k (u32 stack[sp]);
    var ch = u32 nodes[i].firstchild;
    while ch != 0 { stack[sp] = u16 ch; sp = sp + 1; ch = u32 nodes[node k ch].nextsibling; };
    nodes[i].used = false;
    nodes[i].firstchild = 0;
    nodes[i].nextsibling = 0;
  };
};

-- The resource of that hash, or -1.
fn resourceof hash fix 32 byte -> int = {
  for i in 0..resourcecount {
    if resources[i].used && same resources[i].r.hash hash then return i;
  };
  -1;
};

fn same a fix 32 byte, b fix 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false; };
  true;
};

-- A put, with the record's text at textat in v: 0, or the REASON_ it is
-- refused for, the tree untouched.
fn put c ref Caps, k int, r SNode, v view byte, textat int -> u32 = {
  if r.id == 0 || int r.id > NODES then return REASON_ID;
  if r.kind != NODE_GROUP && r.kind != NODE_RECT && r.kind != NODE_IMAGE && r.kind != NODE_TEXT then return REASON_KIND;
  var resource = 0;
  if r.kind == NODE_IMAGE then {
    let ri = resourceof r.resource;
    if ri < 0 || !resources[ri].sent[k] || resources[ri].r.kind != RESOURCE_IMAGE then return REASON_RESOURCE;
    let rw = resources[ri].r.w;
    let rh = resources[ri].r.h;
    if r.srcw == 0 || r.srch == 0 || r.srcw > rw || r.srch > rh || r.srcx > rw - r.srcw || r.srcy > rh - r.srch then return REASON_SOURCE;
    resource = ri + 1;
  };
  if r.kind == NODE_TEXT then {
    let ri = resourceof r.resource;
    if ri < 0 || !resources[ri].sent[k] || resources[ri].r.kind != RESOURCE_FONT then return REASON_RESOURCE;
    resource = ri + 1;
  };
  if r.flags & (0xFFFFFFFF ^ (NODE_ANIMATE | NODE_INPUT | NODE_SCROLL)) != 0 || r.easing > EASE_OUT then return REASON_KIND;
  if int r.textsize > TEXT_MAX || r.kind != NODE_TEXT && r.textsize != 0 then return REASON_TEXT;
  if r.flags & NODE_SCROLL != 0 && (r.kind != NODE_GROUP || r.w == 0 || r.h == 0) then return REASON_KIND;
  if r.parent == r.id || r.parent != 0 && nodeof k r.parent < 0 then return REASON_PARENT;
  var steps = 0;
  var a = r.parent;
  while a != 0 {
    steps = steps + 1;
    if a == r.id || steps > DEPTH_MAX then return REASON_PARENT;
    a = nodes[node k a].n.parent;
  };
  let i = node k r.id;
  let below = if nodes[i].used then heightof k r.id else 1;
  if depthof k r.parent + below > DEPTH_MAX then return REASON_PARENT;
  if nodes[i].used then unlink k r.id;
  let frames = (u64 r.duration * 1000000 + mode.period - 1) / mode.period;
  if nodes[i].used && r.flags & NODE_ANIMATE != 0 && frames != 0 then {
    nodes[i].fromx = nodes[i].curx;
    nodes[i].fromy = nodes[i].cury;
    nodes[i].fromsx = nodes[i].cursx;
    nodes[i].fromsy = nodes[i].cursy;
    nodes[i].startframe = u64 composited;
    nodes[i].frames = u32 frames;
    nodes[i].moving = true;
  } else {
    nodes[i].curx = r.x;
    nodes[i].cury = r.y;
    nodes[i].cursx = r.scrollx;
    nodes[i].cursy = r.scrolly;
    nodes[i].moving = false;
  };
  nodes[i].n = r;
  nodes[i].resource = u16 resource;
  for t in 0..int r.textsize { nodes[i].text[t] = v[textat + t]; };
  nodes[i].used = true;
  link k r.id;
  0;
};

fn delete k int, id u32 -> u32 = {
  if nodeof k id < 0 then return REASON_ID;
  unlink k id;
  freesubtree k id;
  0;
};

-- ---- Resources ----

-- Whether a resource's header describes bytes of its size: 0, or the
-- REASON_ it is refused for.
fn resourcecheck r Resource -> u32 = {
  if r.size == 0 || r.size > RESOURCE_SIZE_MAX || r.w == 0 || r.h == 0 || r.w > IMAGE_SIDE_MAX || r.h > IMAGE_SIDE_MAX || r.size != u64 r.w * u64 r.h * 4 || r.reserved != 0 then return REASON_KIND;
  if r.kind == RESOURCE_IMAGE then {
    if r.cellw != 0 || r.cellh != 0 || r.first != 0 || r.count != 0 then return REASON_KIND;
    return 0;
  };
  if r.kind == RESOURCE_FONT then {
    if r.cellw == 0 || r.cellh == 0 || r.count == 0 || r.cellw > r.w || r.count > r.w || r.cellw * r.count != r.w || r.cellh != r.h then return REASON_KIND;
    return 0;
  };
  REASON_KIND;
};

-- A RESOURCE message: the object mapped, its bytes hashed and the hash
-- checked against the name before any node may use it, then one resource
-- however many clients send it, each sender's object held, for as long as
-- one of them is there (gone). A client's resources hold RESOURCE_SIZE_MAX
-- bytes in all, at most (cell/scene.h): one more is refused as no room.
fn resource c ref Caps, k int, w ref Fwd = {
  let r = w.m.resource;
  if let h = w.m.object then {
    let reason = resourcecheck r;
    if reason != 0 then { refuse c k REFUSED_RESOURCE 0 reason; return; };
    var ok = false;
    var hash = fix 32 byte;
    var took = 0;
    if let v = map h then {
      if u64 v.len >= r.size then {
        ok = true;
        let t0 = ticks ();
        hash = sha256 v[0..int r.size];
        took = us (ticks () - t0);
      };
    };
    if !ok then { refuse c k REFUSED_RESOURCE 0 REASON_KIND; return; };
    print "compositor: cell " clients[k].cell " resource " (hex16 r.hash);
    if !same hash r.hash then {
      print ": the bytes do not hash to the name, refused\n";
      refuse c k REFUSED_RESOURCE 0 REASON_HASH;
      return;
    };
    let held = resourceof hash;
    if held >= 0 && resources[held].sent[k] then { print ": already held\n"; return; };
    if resourcecaps == RESOURCES || clients[k].held + r.size > RESOURCE_SIZE_MAX then {
      print ": no room, refused\n";
      refuse c k REFUSED_RESOURCE 0 REASON_FULL;
      return;
    };
    if held >= 0 then {
      print ": already held\n";
      c.res[held * CLIENTS + k] = Some h;
      resources[held].sent[k] = true;
      resourcecaps = resourcecaps + 1;
      clients[k].held = clients[k].held + r.size;
    } else {
      var i = 0;
      while i < resourcecount && resources[i].used { i = i + 1; };
      if i == RESOURCES then fail "more resources than capabilities to them";
      if i == resourcecount then resourcecount = resourcecount + 1;
      resourceserial = resourceserial + 1;
      resources[i] = Res { used = true, r = r, serial = resourceserial };
      resources[i].sent[k] = true;
      c.res[i * CLIENTS + k] = Some h;
      resourcecaps = resourcecaps + 1;
      resourcesheld = resourcesheld + 1;
      clients[k].held = clients[k].held + r.size;
      if r.kind == RESOURCE_IMAGE then print ": an image " else print ": a font ";
      print r.w "x" r.h ", hashed in " took " us\n";
    };
  } else refuse c k REFUSED_RESOURCE 0 REASON_KIND;
};

-- The first 8 bytes of a hash in hexadecimal.
fn hex16 h fix 32 byte -> fix 16 byte = {
  let digits = "0123456789abcdef";
  var s = fix 16 byte;
  for i in 0..8 { s[2 * i] = digits[int (h[i] >> 4)]; s[2 * i + 1] = digits[int (h[i] & 0xF)]; };
  s;
};

-- ---- The renderer ----

-- [x0, x1) x [y0, y1) on the display.
type Clip = rec
  x0 int,
  y0 int,
  x1 int,
  y1 int;

-- A node to visit and what its parent gives it: its origin, scroll
-- included, the clip, whether an ancestor asked for input, its depth.
type Walk = rec
  id u16,
  ox int,
  oy int,
  k Clip,
  input bool,
  depth int;

-- The walks' stack: a node's next sibling and its first child per level.
global walks fix 68 Walk = fix 68 Walk;

fn max a int, b int -> int = if a > b then a else b;

-- v as C's int32_t conversion has it, its low 32 bits: a position a
-- client's nodes can carry past an i32, where the C twin wraps, must not
-- end the compositor (a checked conversion would).
fn wrap v int -> i32 = {
  var r = v % 4294967296;
  if r < 0 then r = r + 4294967296;
  if r >= 2147483648 then r = r - 4294967296;
  i32 r;
};

fn min a int, b int -> int = if a < b then a else b;
fn clipto k Clip, x int, y int, w int, h int -> Clip = Clip { max k.x0 x, max k.y0 y, min k.x1 (x + w), min k.y1 (y + h) };

-- The whole frame f: black, then every client's root in its tile, the
-- tiles side by side in the order the clients appeared, its motions
-- advanced to f first, then the cursor.
fn render px view byte, c ref Caps, f int = {
  let size = int mode.pitch * int mode.h;
  for i in 0..size { px[i] = 0; };
  let tiles = if seen == 0 then 1 else seen;
  let tilew = int mode.w / tiles;
  stillmoving = 0;
  for k in 0..CLIENTS {
    if clients[k].used && !clients[k].gone && !clients[k].dropped then {
      advance k f;
      walk px c k Clip { k * tilew, 0, (k + 1) * tilew, int mode.h };
    };
  };
  if cursorshown then drawcursor px;
};

-- One client's tree into its tile: depth first, a node before its
-- children, the children in order, then the next sibling; a group moves
-- and scrolls its children and clips them when it has a size.
fn walk px view byte, c ref Caps, k int, tile Clip = {
  var sp = 1;
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile };
  while sp != 0 {
    sp = sp - 1;
    let e = walks[sp];
    if e.id == 0 then continue;
    let i = node k (u32 e.id);
    let x = e.ox + int nodes[i].curx;
    let y = e.oy + int nodes[i].cury;
    let kind = nodes[i].n.kind;
    if kind == NODE_RECT then fill px e.k x y (int nodes[i].n.w) (int nodes[i].n.h) nodes[i].n.color else if kind == NODE_IMAGE then image px c k e.k x y i else if kind == NODE_TEXT then text px c k e.k x y i;
    walks[sp] = Walk { id = nodes[i].nextsibling, ox = e.ox, oy = e.oy, k = e.k };
    sp = sp + 1;
    if kind == NODE_GROUP then {
      var cl = e.k;
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl x y (int nodes[i].n.w) (int nodes[i].n.h);
      walks[sp] = Walk { id = nodes[i].firstchild, ox = x + int nodes[i].cursx, oy = y + int nodes[i].cursy, k = cl };
      sp = sp + 1;
    };
  };
};

-- A pixel of the frame, XRGB8888: blue, green, red, then a byte nothing
-- reads, written 255 as the C twin's 0xFF000000 does.
fn pixel px view byte, o int, r u32, g u32, b u32 = {
  px[o] = byte b;
  px[o + 1] = byte g;
  px[o + 2] = byte r;
  px[o + 3] = 0xFF;
};

-- d's channel at shift under coverage ia, added to what is drawn over it,
-- as premultiplied alpha does.
fn under d u32, shift u32, ia u32 -> u32 = ((d >> shift & 0xFF) * ia + 127) / 255;

fn cap255 v u32 -> u32 = if v > 255 then 255 else v;

-- A rect of premultiplied color over what is there, within the clip.
fn fill px view byte, k Clip, x int, y int, w int, h int, color u32 = {
  let x0 = max x k.x0;
  let y0 = max y k.y0;
  let x1 = min (x + w) k.x1;
  let y1 = min (y + h) k.y1;
  let a = color >> 24;
  if x0 >= x1 || y0 >= y1 || a == 0 then return;
  let pitch = int mode.pitch;
  let cr = color >> 16 & 0xFF;
  let cg = color >> 8 & 0xFF;
  let cb = color & 0xFF;
  let ia = 255 - a;
  for yy in y0..y1 {
    let row = yy * pitch;
    if a == 255 then {
      for xx in x0..x1 {
        let o = row + xx * 4;
        px[o] = byte cb;
        px[o + 1] = byte cg;
        px[o + 2] = byte cr;
        px[o + 3] = byte a;
      };
    } else {
      for xx in x0..x1 {
        let o = row + xx * 4;
        let d = load u32 px o;
        pixel px o (cap255 (cr + under d 16 ia)) (cap255 (cg + under d 8 ia)) (cap255 (cb + under d 0 ia));
      };
    };
  };
};

-- The node's image: its client's own object of the resource, which holds
-- the same bytes as every other sender's, by the hash.
fn image px view byte, c ref Caps, k int, cl Clip, x int, y int, i int = {
  let ri = int nodes[i].resource - 1;
  if let h = c.res[ri * CLIENTS + k] then {
    if let v = map h then blit px cl x y nodes[i].n resources[ri].r v;
    c.res[ri * CLIENTS + k] = Some h;
  };
};

-- The node's source rectangle of the image, scaled to the node's size by
-- nearest neighbour, over what is there, within the clip. The image is
-- RGBA8 premultiplied, rows top down.
fn blit px view byte, k Clip, x int, y int, n SNode, r Resource, src view byte = {
  if n.w == 0 || n.h == 0 then return;
  let x0 = max x k.x0;
  let y0 = max y k.y0;
  let x1 = min (x + int n.w) k.x1;
  let y1 = min (y + int n.h) k.y1;
  if x0 >= x1 || y0 >= y1 then return;
  let pitch = int mode.pitch;
  let stepx = int n.srcw * 65536 / int n.w;
  let stepy = int n.srch * 65536 / int n.h;
  for yy in y0..y1 {
    let sy = int n.srcy + (yy - y) * stepy / 65536;
    let srow = sy * int r.w * 4;
    let row = yy * pitch;
    for xx in x0..x1 {
      let sx = int n.srcx + (xx - x) * stepx / 65536;
      let p = srow + sx * 4;
      let a = u32 src[p + 3];
      if a == 0 then continue;
      let o = row + xx * 4;
      if a == 255 then { pixel px o (u32 src[p]) (u32 src[p + 1]) (u32 src[p + 2]); continue; };
      let ia = 255 - a;
      let d = load u32 px o;
      pixel px o (cap255 (u32 src[p] + under d 16 ia)) (cap255 (u32 src[p + 1] + under d 8 ia)) (cap255 (u32 src[p + 2] + under d 0 ia));
    };
  };
};

-- The node's text in its font: its client's own object of the resource.
fn text px view byte, c ref Caps, k int, cl Clip, x int, y int, i int = {
  let ri = int nodes[i].resource - 1;
  if let h = c.res[ri * CLIENTS + k] then {
    if let v = map h then drawtext px cl x y i resources[ri].r v;
    c.res[ri * CLIENTS + k] = Some h;
  };
};

-- The code point at byte b of node i's text, UTF-8, and how many bytes it
-- took; a byte that starts no sequence, or a sequence cut short, is one
-- byte of the glyph the font lacks.
fn codepoint i int, b int -> u32, int = {
  let size = int nodes[i].n.textsize;
  let c = nodes[i].text[b];
  let n = if c < 0x80 then 1 else if c & 0xE0 == 0xC0 then 2 else if c & 0xF0 == 0xE0 then 3 else if c & 0xF8 == 0xF0 then 4 else 0;
  if n == 0 || b + n > size then return 0xFFFFFFFF, 1;
  var cp = if n == 1 then u32 c else if n == 2 then u32 (c & 0x1F) else if n == 3 then u32 (c & 0x0F) else u32 (c & 0x07);
  for j in 1..n {
    let t = nodes[i].text[b + j];
    if t & 0xC0 != 0x80 then return 0xFFFFFFFF, 1;
    cp = cp << 6 | u32 (t & 0x3F);
  };
  cp, n;
};

-- Node i's text, one glyph per code point from the font's atlas, cell
-- after cell from (x, y), each tinted by the node's color: the glyph's
-- alpha is the color's coverage. A code point the font lacks is its last
-- glyph.
fn drawtext px view byte, k Clip, x int, y int, i int, f Resource, atlas view byte = {
  let pitch = int mode.pitch;
  let color = nodes[i].n.color;
  let ca = color >> 24;
  let cr = color >> 16 & 0xFF;
  let cg = color >> 8 & 0xFF;
  let cb = color & 0xFF;
  var gx = x;
  var b = 0;
  while b < int nodes[i].n.textsize {
    let cp, len = codepoint i b;
    b = b + len;
    let g = if cp >= f.first && cp - f.first < f.count then cp - f.first else f.count - 1;
    let x0 = max gx k.x0;
    let y0 = max y k.y0;
    let x1 = min (gx + int f.cellw) k.x1;
    let y1 = min (y + int f.cellh) k.y1;
    for yy in y0..y1 {
      let srow = ((yy - y) * int f.w + int g * int f.cellw) * 4;
      let row = yy * pitch;
      for xx in x0..x1 {
        let ga = u32 atlas[srow + (xx - gx) * 4 + 3];
        if ga == 0 then continue;
        let a = ca * ga / 255;
        let ia = 255 - a;
        let o = row + xx * 4;
        let d = load u32 px o;
        pixel px o (cap255 (cr * ga / 255 + under d 16 ia)) (cap255 (cg * ga / 255 + under d 8 ia)) (cap255 (cb * ga / 255 + under d 0 ia));
      };
    };
    gx = gx + int f.cellw;
  };
};

-- The cursor: an arrow of 11 x 19, '#' black, '.' white, drawn last over
-- every tile at the pointer, so that a scripted frame has it too.
const CURSOR arr byte = "#          ##         #.#        #..#       #...#      #....#     #.....#    #......#   #.......#  #........# #.....######..#..#    #.# #..#   ##  #..#   #    #..#       #..#        ##                                ";

fn drawcursor px view byte = {
  let shape = CURSOR;
  let pitch = int mode.pitch;
  for r in 0..19 {
    let y = pointery + r;
    if y >= 0 && y < int mode.h then {
      for cc in 0..11 {
        let x = pointerx + cc;
        let ch = shape[r * 11 + cc];
        if ch != 32 && x >= 0 && x < int mode.w then {
          let v = if ch == 35 then u32 0 else u32 255;
          pixel px (y * pitch + x * 4) v v v;
        };
      };
    };
  };
};

-- Where t of the motion is, in 16.16: linear, or ease-out, 1 - (1 - t)^2.
fn eased easing u32, t int -> int = if easing == EASE_OUT then 65536 - (65536 - t) * (65536 - t) / 65536 else t;

fn between a i32, b i32, e int -> i32 = i32 (int a + (int b - int a) * e / 65536);

-- Every moving node of the client at frame f: its position and scroll
-- from where the motion started towards the record's, by the easing; at
-- the motion's last frame they are the record's exactly, and the motion
-- is over. Frames are the clock, so a boot draws the same frames.
fn advance k int, f int = {
  for j in 0..NODES {
    let i = k * NODES + j;
    if nodes[i].used && nodes[i].moving then {
      var t = int ((u64 f - nodes[i].startframe) * 65536 / u64 nodes[i].frames);
      if t >= 65536 then { t = 65536; nodes[i].moving = false; } else stillmoving = stillmoving + 1;
      let e = eased nodes[i].n.easing t;
      nodes[i].curx = between nodes[i].fromx nodes[i].n.x e;
      nodes[i].cury = between nodes[i].fromy nodes[i].n.y e;
      nodes[i].cursx = between nodes[i].fromsx nodes[i].n.scrollx e;
      nodes[i].cursy = between nodes[i].fromsy nodes[i].n.scrolly e;
      clients[k].moved = true;
    };
  };
};

-- ---- Input (docs/m5.md 4) ----

-- The width of a node for the hit test: text by its glyphs' cells.
fn hitw i int -> int = if nodes[i].n.kind == NODE_TEXT then int nodes[i].n.textsize * int resources[int nodes[i].resource - 1].r.cellw else int nodes[i].n.w;

fn hith i int -> int = if nodes[i].n.kind == NODE_TEXT then int resources[int nodes[i].resource - 1].r.cellh else int nodes[i].n.h;

-- The topmost node under (x, y) that takes input, and its origin: the
-- last such hit in drawing order, through the clips; none when there is
-- none. A node takes input when it or an ancestor has the flag; a group
-- is hit by its box when it has one, text by its glyphs' cells.
fn hittest x int, y int -> Hit = {
  var h = Hit { slot = -1 };
  let tiles = if seen == 0 then 1 else seen;
  let tilew = int mode.w / tiles;
  if x < 0 || y < 0 || x >= tilew * tiles || y >= int mode.h then return h;
  let k = x / tilew;
  if !clients[k].used || clients[k].gone || clients[k].dropped then return h;
  let tile = Clip { k * tilew, 0, (k + 1) * tilew, int mode.h };
  var sp = 1;
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile };
  while sp != 0 {
    sp = sp - 1;
    let e = walks[sp];
    if e.id == 0 then continue;
    let i = node k (u32 e.id);
    let nx = e.ox + int nodes[i].curx;
    let ny = e.oy + int nodes[i].cury;
    let input = e.input || nodes[i].n.flags & NODE_INPUT != 0;
    let w = hitw i;
    let hh = hith i;
    if input && x >= nx && y >= ny && x < nx + w && y < ny + hh && x >= e.k.x0 && x < e.k.x1 && y >= e.k.y0 && y < e.k.y1 then h = Hit { k, u32 e.id, nx, ny };
    walks[sp] = Walk { id = nodes[i].nextsibling, ox = e.ox, oy = e.oy, k = e.k, input = e.input };
    sp = sp + 1;
    if nodes[i].n.kind == NODE_GROUP then {
      var cl = e.k;
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl nx ny (int nodes[i].n.w) (int nodes[i].n.h);
      walks[sp] = Walk { id = nodes[i].firstchild, ox = nx + int nodes[i].cursx, oy = ny + int nodes[i].cursy, k = cl, input = input };
      sp = sp + 1;
    };
  };
  h;
};

-- The innermost scroll group under (x, y), the deepest in its tile that
-- has the pointer in its box, the topmost of those: its slot and node,
-- slot -1 for none.
fn scrolltest x int, y int -> int, u32 = {
  let tiles = if seen == 0 then 1 else seen;
  let tilew = int mode.w / tiles;
  if x < 0 || y < 0 || x >= tilew * tiles || y >= int mode.h then return -1, 0;
  let k = x / tilew;
  if !clients[k].used || clients[k].gone || clients[k].dropped then return -1, 0;
  let tile = Clip { k * tilew, 0, (k + 1) * tilew, int mode.h };
  var best = -1;
  var bestnode = u32 0;
  var bestdepth = 0;
  var sp = 1;
  walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile, depth = 1 };
  while sp != 0 {
    sp = sp - 1;
    let e = walks[sp];
    if e.id == 0 then continue;
    let i = node k (u32 e.id);
    let nx = e.ox + int nodes[i].curx;
    let ny = e.oy + int nodes[i].cury;
    walks[sp] = Walk { id = nodes[i].nextsibling, ox = e.ox, oy = e.oy, k = e.k, depth = e.depth };
    sp = sp + 1;
    if nodes[i].n.kind != NODE_GROUP then continue;
    var cl = e.k;
    if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl nx ny (int nodes[i].n.w) (int nodes[i].n.h);
    if nodes[i].n.flags & NODE_SCROLL != 0 && x >= cl.x0 && x < cl.x1 && y >= cl.y0 && y < cl.y1 && e.depth >= bestdepth then {
      best = k;
      bestnode = u32 e.id;
      bestdepth = e.depth;
    };
    walks[sp] = Walk { id = nodes[i].firstchild, ox = nx + int nodes[i].cursx, oy = ny + int nodes[i].cursy, k = cl, depth = e.depth + 1 };
    sp = sp + 1;
  };
  best, bestnode;
};

-- A wheel step over a scroll group: the innermost takes what it can, the
-- groups above it the rest, each clamped so that the content's far edge
-- never passes the clip's; every group that moved tells its client.
fn wheel c ref Caps, k int, inner u32, axis u32, steps i32 = {
  var delta = int steps * WHEEL_PIXELS;
  var id = inner;
  var up = 0;
  while id != 0 && delta != 0 && up <= DEPTH_MAX {
    up = up + 1;
    let i = node k id;
    let g = id;
    id = nodes[i].n.parent;
    if nodes[i].n.kind != NODE_GROUP || nodes[i].n.flags & NODE_SCROLL == 0 then continue;
    let cur = if axis == 0 then int nodes[i].cursy else int nodes[i].cursx;
    let clip = if axis == 0 then int nodes[i].n.h else int nodes[i].n.w;
    let content = if axis == 0 then int nodes[i].n.srch else int nodes[i].n.srcw;
    let low = if content > clip then clip - content else 0;
    let got = min (max (cur + delta) low) 0;
    let applied = got - cur;
    if applied != 0 then {
      if axis == 0 then nodes[i].cursy = wrap got else nodes[i].cursx = wrap got;
      nodes[i].moving = false;
      dirty = true;
      tellinput c k (encode Scrolled { kind = MSG_SCROLLED, node = g, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy });
    };
    delta = delta - applied;
  };
};

fn samehit a Hit, b Hit -> bool = a.slot == b.slot && a.node == b.node;

fn pointer c ref Caps, h Hit, what u32, button u32, value i32, time u64 = {
  if h.slot < 0 then return;
  tellinput c h.slot (encode Pointer { kind = MSG_POINTER, what = what, node = h.node, button = button, x = wrap (pointerx - h.ox), y = wrap (pointery - h.oy), value = value, buttons = buttonsheld, time = time });
};

-- The modifiers from the keys held: the kernel's codes for the shifts,
-- controls, alts and metas.
fn modifier code u32, down bool = {
  let bit = if code == 42 || code == 54 then MOD_SHIFT else if code == 29 || code == 97 then MOD_CTRL else if code == 56 || code == 100 then MOD_ALT else if code == 125 || code == 126 then MOD_META else 0;
  if down then modifiers = modifiers | bit else modifiers = modifiers & (0xFFFFFFFF ^ bit);
};

-- A record from the Input: the pointer moved, so the cursor and the
-- target follow; a button makes the target the grab and the focus; a key
-- goes to the focus; the wheel to the target.
fn oninput c ref Caps, r Record = {
  inputrecords = inputrecords + 1;
  cursorshown = true;
  pointerx = int r.x * int mode.w / displayw;
  pointery = int r.y * int mode.h / displayh;
  if r.kind == INPUT_MOVE then {
    dirty = true;
    if inputdirtyns == 0 then inputdirtyns = r.time;
    if grab.slot >= 0 then { pointer c grab POINTER_MOVE 0 0 r.time; return; };
    let t0 = ticks ();
    let h = hittest pointerx pointery;
    add hitus (us (ticks () - t0));
    if !samehit h target then {
      pointer c target POINTER_LEAVE 0 0 r.time;
      target = h;
      pointer c target POINTER_ENTER 0 0 r.time;
    } else target = h;
    pointer c target POINTER_MOVE 0 0 r.time;
    return;
  };
  if r.kind == INPUT_BUTTON then {
    if r.code < BUTTON_LEFT || r.code > BUTTON_RIGHT then fail "a button that is not one";
    if r.value != 0 then {
      buttonsheld = buttonsheld | u32 1 << r.code;
      if grab.slot < 0 then { grab = hittest pointerx pointery; target = grab; };
      if grab.slot >= 0 then focus = grab;
      pointer c grab POINTER_DOWN r.code 0 r.time;
    } else {
      buttonsheld = buttonsheld & (0xFFFFFFFF ^ u32 1 << r.code);
      pointer c grab POINTER_UP r.code 0 r.time;
      if buttonsheld == 0 then grab = Hit { slot = -1 };
    };
    return;
  };
  if r.kind == INPUT_WHEEL then {
    let sk, sn = scrolltest pointerx pointery;
    if sk >= 0 then {
      wheel c sk sn r.code r.value;
      if dirty && inputdirtyns == 0 then inputdirtyns = r.time;
      return;
    };
    let h = if grab.slot >= 0 then grab else target;
    pointer c h POINTER_WHEEL r.code r.value r.time;
    return;
  };
  if r.kind == INPUT_KEY then {
    modifier r.code (r.value != 0);
    if focus.slot < 0 then return;
    tellinput c focus.slot (encode Key { kind = MSG_KEY, node = focus.node, code = r.code, value = u32 r.value, modifiers = modifiers, time = r.time });
    return;
  };
  fail "an input record of no kind";
};

-- ---- Frames ----

-- The frame in flight is on screen: every client whose present it holds
-- hears.
fn onframe c ref Caps, f Shown = {
  let now = u64 (clock ());
  let turn = if now > f.when then int ((now - f.when) / 1000) else 0;
  add turnus turn;
  if frameinputns != 0 then {
    add inputscreenus (if f.when > frameinputns then int ((f.when - frameinputns) / 1000) else 0);
    frameinputns = 0;
  };
  let bin = if turn < 500 then 0 else if turn < 1000 then 1 else if turn < 2000 then 2 else if turn < 4000 then 3 else 4;
  turnbins[bin] = turnbins[bin] + 1;
  inflight = false;
  for k in 0..CLIENTS {
    if clients[k].inframe then {
      clients[k].inframe = false;
      tell c k (encode Frame { kind = MSG_FRAME, frame = f.frame, shown = f.when, period = f.period, composite = u64 framecompositens, tail = clients[k].tail }) "a frame message";
    };
  };
};

-- What follows a present of frame composited: how long the input it
-- shows took to it, the tree for the inspector, the frame in flight and
-- the clients whose present it holds; t0 to t1 is what it took to draw.
fn composite c ref Caps, t0 int, t1 int = {
  if inputdirtyns != 0 then {
    let now = u64 (clock ());
    add inputpresentus (if now > inputdirtyns then int ((now - inputdirtyns) / 1000) else 0);
  };
  if let t = c.tree then { if let v = map t then treewrite v (u64 composited); c.tree = Some t; };
  inflight = true;
  frameinputns = inputdirtyns;
  inputdirtyns = 0;
  dirty = stillmoving != 0;
  for k in 0..CLIENTS {
    if clients[k].presented || clients[k].moved then {
      clients[k].presented = false;
      clients[k].moved = false;
      clients[k].inframe = true;
    };
  };
  let took = us (t1 - t0);
  framecompositens = (t1 - t0) * 1000000000 / hz ();
  add compositeus took;
  if composited <= REPORTED then print "compositor: frame " composited " composited in " took " us\n";
};

-- The scene, drawn as frame composited showed it into the renderer's own
-- target, read back into the tree object's picture (cell/scene.h, "The
-- picture"): its frame zero while the rows arrive, then the header, then
-- the frame, each store a barrier before it, since the reader is another
-- cell.
fn takepicture c ref Caps, g ref wgpu.Gpu = {
  if let t = c.tree then {
    if let v = map t then {
      store v PICTURE (u64 0);
      gpu.capture g v[PICTURE_ROWS..PICTURE_ROWS + int gpu.scene.pitch * int mode.h];
      store v PICTURE Picture { w = mode.w, h = mode.h, pitch = gpu.scene.pitch };
      store v PICTURE (u64 composited);
    };
    c.tree = Some t;
  };
};

-- What follows a picture: it is of frame composited, and t0 to t1 is
-- what it took to draw and read back.
fn pictured t0 int, t1 int = {
  captured = composited;
  let took = us (t1 - t0);
  add captureus took;
  if captureus.n <= REPORTED then print "compositor: frame " composited " pictured in " took " us\n";
};

-- Whether the picture of the display fits the tree object.
fn fits -> bool = int (gpu.pitchof mode.w) * int mode.h <= PICTURE_MAX;

-- No picture: the inspector's shot is the Display's again.
fn nopicture c ref Caps = {
  if let t = c.tree then { if let v = map t then store v PICTURE Picture { }; c.tree = Some t; };
};

-- ---- The tree for the inspector (docs/m6.md 6) ----

-- The scene into the tree object (cell/scene.h, the tree): the frame
-- zeroed while the records are written, every node of every live client
-- in the renderer's order with its origin and its visible part on the
-- display, the frame as the trailer, then the frame in the header; store
-- puts a barrier before each, since the reader is another cell.
fn treewrite v view byte, frame u64 = {
  let t0 = ticks ();
  store v 0 (u64 0);
  var count = 0;
  var truncated = u32 0;
  let tiles = if seen == 0 then 1 else seen;
  let tilew = int mode.w / tiles;
  for k in 0..CLIENTS {
    if clients[k].used && !clients[k].gone && !clients[k].dropped then {
      let tile = Clip { k * tilew, 0, (k + 1) * tilew, int mode.h };
      var sp = 1;
      walks[0] = Walk { id = clients[k].rootfirst, ox = tile.x0, oy = tile.y0, k = tile };
      while sp != 0 {
        sp = sp - 1;
        let e = walks[sp];
        if e.id == 0 then continue;
        let i = node k (u32 e.id);
        let x = e.ox + int nodes[i].curx;
        let y = e.oy + int nodes[i].cury;
        let w = if nodes[i].n.kind == NODE_TEXT && nodes[i].resource != 0 then hitw i else int nodes[i].n.w;
        let h = if nodes[i].n.kind == NODE_TEXT && nodes[i].resource != 0 then hith i else int nodes[i].n.h;
        if count < TREE_NODES_MAX then {
          var tr = TreeNode { cell = clients[k].cell, tile = u32 k, x = wrap x, y = wrap y, depth = u32 e.depth, scrollx = nodes[i].cursx, scrolly = nodes[i].cursy, node = nodes[i].n };
          let vx0 = max x e.k.x0;
          let vy0 = max y e.k.y0;
          let vx1 = min (x + w) e.k.x1;
          let vy1 = min (y + h) e.k.y1;
          if vx1 > vx0 && vy1 > vy0 then {
            tr.visx = i32 vx0;
            tr.visy = i32 vy0;
            tr.visw = u32 (vx1 - vx0);
            tr.vish = u32 (vy1 - vy0);
          };
          for t in 0..int nodes[i].n.textsize { tr.text[t] = nodes[i].text[t]; };
          store v (128 + count * 416) tr;
          count = count + 1;
        } else truncated = 1;
        walks[sp] = Walk { id = nodes[i].nextsibling, ox = e.ox, oy = e.oy, k = e.k, depth = e.depth };
        sp = sp + 1;
        if nodes[i].n.kind == NODE_GROUP then {
          var cl = e.k;
          if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl x y (int nodes[i].n.w) (int nodes[i].n.h);
          walks[sp] = Walk { id = nodes[i].firstchild, ox = x + int nodes[i].cursx, oy = y + int nodes[i].cursy, k = cl, depth = e.depth + 1 };
          sp = sp + 1;
        };
      };
    };
  };
  store v (128 + count * 416) frame;
  let took = us (ticks () - t0);
  store v 0 TreeHeader { count = u32 count, truncated = truncated, w = mode.w, h = mode.h, tiles = u32 tiles, clients = u32 (live ()), pointerx = i32 pointerx, pointery = i32 pointery, cursorshown = (if cursorshown then 1 else 0), buttons = buttonsheld, modifiers = modifiers, undercell = cellof target, undernode = target.node, focuscell = cellof focus, focusnode = focus.node, grabcell = cellof grab, grabnode = grab.node, writeus = u32 took };
  store v 0 frame;
  add treeus took;
};

fn cellof h Hit -> u32 = if h.slot >= 0 then clients[h.slot].cell else 0;

-- The run's numbers, in one line. Input to screen ends where the frame
-- is known to be shown: at the Display's frame event, and on the
-- window's surface at the tick after the frame's present, which is not
-- the glass (docs/m7.md 7). Input to its frame's present ends where the
-- frame left this cell, on either path: from there to the glass is
-- vzrun's to say.
fn summary = {
  print "compositor: " composited " frames from " seen " clients, all gone; composites: min " compositeus.min ", mean " (mean compositeus) ", max " compositeus.max " us; turns after a vblank: min " turnus.min ", mean " (mean turnus) ", max " turnus.max " us (under 0.5, 1, 2, 4 ms and from 4: ";
  print turnbins[0] ", " turnbins[1] ", " turnbins[2] ", " turnbins[3] ", " turnbins[4] "); " refusals " refusals, " resourcesheld " resources, " inputrecords " input records, " inputsent " pointer and key messages, " inputlost " lost to full queues; ";
  print "hit tests: min " hitus.min ", mean " (mean hitus) ", max " hitus.max " us over " hitus.n "; input to screen: min " inputscreenus.min ", mean " (mean inputscreenus) ", max " inputscreenus.max " us over " inputscreenus.n "; input to its frame's present: min " inputpresentus.min ", mean " (mean inputpresentus) ", max " inputpresentus.max " us over " inputpresentus.n;
  if treeus.n != 0 then print "; tree: min " treeus.min ", mean " (mean treeus) ", max " treeus.max " us over " treeus.n " writes";
  if captureus.n != 0 then print "; pictures: min " captureus.min ", mean " (mean captureus) ", max " captureus.max " us over " captureus.n;
  print "\n";
};
