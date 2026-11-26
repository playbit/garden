-- The display owner selects input targets from the shown snapshot and drives presentation.

fn run = {
  let out, boot = endpoint std.scene.host.Boot
  let idle, unused = channel std.scene.Msg
  drive boot out None unused
}

type Local = rec replies wchan std.scene.Msg, font std.ui.Asset, icons std.ui.Asset

fn drive boot rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, local opt Local, commands rchan std.scene.Msg = {
  var first = try recv boot
  if first.kind != u32 BootDisplay then std.scene.host.fail "the first boot message is not the Display: run with compositor=<this cell>"
  stay = first.flags & BOOT_DISPLAY_STAY != 0
  let fwdtx, fwdrx = channel std.scene.host.Fwd
  if let d = first.display then {
    var caps = Caps { display = d, boot = boot, ready = ready, shown = frames std.scene.host.Shown, records = inputs InputRecord, fwd = fwdrx, peers = std.scene.host.PeerCaps { fwdtx = fwdtx }, commands = commands }
    if first.flags & BOOT_DISPLAY_GPU == 0 then std.scene.host.fail "no GPU's cell on the line, and the compositor draws with it: run with gpu=<its cell> and _build/apps/gpu.bin"
    if let grants = local then {
      var ui = grants
      std.scene.host.home = 0
      std.scene.host.seen = 1
      std.scene.host.clients[0] = std.scene.host.Client { used = true, cell = first.cell, gen = 1 }
      for i in 0..std.scene.host.NODES {
        push std.scene.host.nodes std.scene.host.Node { n = std.scene.Node { kind = std.scene.Group } }
      }
      caps.peers.txs[0] = Some (clone ui.replies)
      install caps.peers ui.font
      install caps.peers ui.icons
    }
    var second = try recv caps.boot
    while second.kind != u32 BootGpuCell {
      bootmsg caps second
      second = try recv caps.boot
    }
    if let tx = second.gpusend then {
      if let rx = second.gpurecv then std.wgpu.runsurfaceon tx rx { g s =>
        rungpu caps g s
      } else std.scene.host.fail "the Channel to the GPU's cell"
    } else std.scene.host.fail "the Channel to the GPU's cell"
  } else std.scene.host.fail "the Display"
}

-- What the compositor does once it holds the Display and g, the
-- connection to the GPU's cell: its buffers mapped, then every event
-- until the last client is gone, each frame drawn by the GPU
-- (sys.desktop.gpu, docs/m7.md 7).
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
  std.scene.host.mode = try displayinfo std.scene.host.Mode c.display
  displayw = int std.scene.host.mode.w
  displayh = int std.scene.host.mode.h
  pixelw = displayw
  pixelh = displayh
  let b0 = try displaymap c.display 0
  let b1 = try displaymap c.display 1
  print "compositor: the display is " std.scene.host.mode.w "x" std.scene.host.mode.h "\n"
  let window = g.window.width != 0
  if !window && (int std.scene.host.mode.pitch != int std.scene.host.mode.w * 4 || std.scene.host.mode.pitch % 256 != 0) then std.scene.host.fail "a Display whose rows are not a multiple of 256 bytes, which a copy of a texture to a buffer wants"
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
      std.scene.host.dirty = true
      ready = false
      print "compositor: the surface is " g.window.width "x" g.window.height " pixels, " g.window.scale " to a point, a tick every " g.window.periodns " ns: at a scale of " (halves / 2) "." (halves % 2 * 5) " the display is " std.scene.host.mode.w "x" std.scene.host.mode.h "\n"
      std.scene.host.retile c.peers
      if treeheld && !fits () then {
        print "compositor: a display of " std.scene.host.mode.w "x" std.scene.host.mode.h " is more than a picture holds: no picture of it\n"
        nopicture c
      }
    }
    let owed = window && treeheld && captured != std.scene.host.snapshots[std.scene.host.visible].id && fits ()
    if window && (inflight || std.scene.host.dirty && (!ready || waits ()) || owed) then std.wgpu.asktick g
    let slept = g.window.asleep
    waitgpu c g
    turn c
    var rest = false
    if window && slept != g.window.asleep then {
      ready = false
      if slept then {
        std.scene.host.dirty = true
        print "compositor: the display is awake\n"
      } else {
        print "compositor: the display sleeps\n"
        rest = true
      }
    }
    var draw = !window && std.scene.host.dirty && !inflight
    if window then {
      if let t = std.wgpu.ticked g then {
        quiet = if std.scene.host.dirty || inflight then 0 else quiet + 1
        for k in 0..std.scene.host.CLIENTS { std.scene.host.clients[k].heard = false }
        if inflight then onframe c std.scene.host.Shown { u64 std.scene.host.composited, u64 (clock ()), std.scene.host.mode.period }
        ready = t.drawable
        if u64 quiet * std.scene.host.mode.period >= REST then rest = true
      }
      draw = std.scene.host.dirty && ready && !inflight && !g.window.asleep && !waits ()
    }
    let visible = ref std.scene.host.snapshots[std.scene.host.visible]
    let capturing = window && treeheld && rest && !draw && captured != visible.id && int (gpu.pitchof visible.w) * int visible.h <= PICTURE_MAX && (g.window.asleep || !inflight && !std.scene.host.dirty)
    if draw || capturing then {
      let k = std.scene.host.composited % BUFFERS
      let offscreenpicture = !window && treeheld && fits ()
      if capturing then beginpicture c visible.w visible.h else if offscreenpicture then beginpicture c std.scene.host.mode.w std.scene.host.mode.h
      let t0 = ticks ()
      if draw then {
        gpu.sync g c.peers ((std.scene.host.composited + 1) % 2)
        std.scene.host.compose (std.scene.host.composited + 1) (rawx * int std.scene.host.mode.w / displayw) (rawy * int std.scene.host.mode.h / displayh) cursorshown (u32 halves) treeheld
        if treeheld then {
          let next = (std.scene.host.composited + 1) % 2
          headers[next] = routingheader std.scene.host.snapshots[next]
        }
      }
      if capturing then gpu.maketarget g gpu.PictureTarget visible.w visible.h
      gpu.frame g std.scene.host.snapshots[if capturing then std.scene.host.visible else (std.scene.host.composited + 1) % 2] (if capturing then gpu.PictureTarget else if window then gpu.SurfaceTarget else gpu.DisplayTarget)
      if capturing then takepicture c g gpu.PictureTarget visible.id else if !window then gpu.display g (if k == 0 then b0 else b1)
      let t1 = ticks ()
      if capturing then pictured visible.id t0 t1 else {
        if !window then { let presented = try displaypresent c.display k }
        std.scene.host.composited = std.scene.host.composited + 1
        if std.scene.host.composited == 1 then { let sent = send c.ready std.scene.host.Boot { } }
        ready = false
        composite c t0 t1
        if window && std.scene.host.composited == 1 then print "compositor: frame 1 presented " (std.scene.host.us t1) " us after the cell's start\n"
        if offscreenpicture then {
          let t2 = ticks ()
          if halves == 2 then takepicture c g gpu.DisplayTarget std.scene.host.composited else {
            gpu.maketarget g gpu.PictureTarget std.scene.host.mode.w std.scene.host.mode.h
            gpu.frame g std.scene.host.snapshots[std.scene.host.composited % 2] gpu.PictureTarget
            takepicture c g gpu.PictureTarget std.scene.host.composited
          }
          pictured std.scene.host.composited t2 (ticks ())
        }
      }
    }
    gpu.said g
    if std.scene.host.seen != 0 && std.scene.host.live () == 0 && !stay && (!std.scene.host.dirty && !inflight || window && g.window.asleep) then {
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
  for k in 0..std.scene.host.CLIENTS {
    if std.scene.host.clients[k].heard && !std.scene.host.clients[k].gone && !std.scene.host.clients[k].dropped && !std.scene.host.clients[k].leaving && !std.scene.host.hidden k then return true
  }
  false
}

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
  std.scene.host.mode.period = u64 g.window.periodns
}

-- The display in units: its pixels over the scale, rounded up, so that
-- where the scale does not divide them the last unit is cut by the
-- screen's edge, and no pixel of the screen is left that nothing draws.
fn layout = {
  std.scene.host.mode.w = u32 ((pixelw * 2 + halves - 1) / halves)
  std.scene.host.mode.h = u32 ((pixelh * 2 + halves - 1) / halves)
}

-- A KEYS of the home's (cell/scene.h): the keys to the client of cell
-- from now on, as a press on its root would give them, or back to the
-- home; to a client that is not there yet when it comes (keysto), unless a
-- press gave them elsewhere first.
fn givekeys cell u32 = {
  if treeheld then std.scene.host.dirty = true
  keyswanted = false
  let s = if cell == std.scene.KEYS_HOME || cell == std.scene.host.clients[std.scene.host.home].cell then std.scene.host.home else std.scene.host.clientof cell
  if s >= 0 then {
    focus = std.scene.host.Hit { slot = s }
    grantafter = std.scene.host.composited
  } else {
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
  recv c.commands m => localcommand c m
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
        recv c.commands m => localcommand c m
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

const BOOT_DISPLAY_STAY u32 = 1
const BOOT_DISPLAY_GPU u32 = 2
const BUTTON_RIGHT u32 = 3

type Caps = rec
  peers std.scene.host.PeerCaps,
  input opt cap Input,
  tree opt std.scene.host.Mapped,
  display cap Display,
  boot rchan std.scene.host.Boot,
  ready wchan std.scene.host.Boot,
  shown rchan std.scene.host.Shown,
  records rchan InputRecord,
  commands rchan std.scene.Msg,
  fwd rchan std.scene.host.Fwd

type Stat = rec
  min int,
  max int,
  sum int,
  n int

-- The Display's own size, which sv scales the pointer to, whatever the
-- size of the display the compositor lays its tiles out on is: mode's,
-- which on a window's surface is the surface's (rungpu).
global displayw int = 1

global displayh int = 1
global stay bool = false
global inflight bool = false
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
global target std.scene.host.Hit = std.scene.host.Hit { slot = -1 }
global grab std.scene.host.Hit = std.scene.host.Hit { slot = -1 }
global focus std.scene.host.Hit = std.scene.host.Hit { slot = -1 }

-- An explicit grant made after submission survives that frame hiding its previous focus.
global grantafter int = -1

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

-- A pointer, key or scroll message to client k, never a wait: a full
-- queue loses it, counted.
fn tellinput c ref Caps, k int, bytes arr byte = {
  inputsent = inputsent + 1
  if let t = c.peers.txs[k] then {
    if !send t bytes then inputlost = inputlost + 1
    c.peers.txs[k] = Some t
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
fn bootmsg c ref Caps, m ref std.scene.host.Boot = {
  if m.kind == u32 BootInput then {
    if let i = m.input then c.input = Some i else std.scene.host.fail "the Input"
    return
  }
  if m.kind == u32 BootTree then {
    if let t = m.memory then {
      if let v = map t then {
        if v.len >= TREE_SIZE then {
          c.tree = Some std.scene.host.Mapped { mem = t, bytes = v }
          treeheld = true
          std.scene.host.dirty = true
          return
        }
      }
    }
    std.scene.host.fail "the tree object"
  }
  std.scene.host.attach c.peers m
  routes ()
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

-- A disconnect revokes every route immediately. A shown hide revokes only
-- grants that preceded that frame.
fn forget k int, hiddenframe int = {
  if target.slot == k then target = std.scene.host.Hit { slot = -1 }
  if grab.slot == k then grab = std.scene.host.Hit { slot = -1 }
  if focus.slot == k && (hiddenframe == 0 || grantafter < hiddenframe) then focus = std.scene.host.Hit { slot = -1 }
}

-- A client's message: its ring, a resource, a present, an info request;
-- or its forwarder's end, which makes a leaving client gone, and says so
-- with the last of the clients one GONE made leaving.
-- One whose type is not struct scene_msg_client the runtime drops and
-- counts before it is a value (docs/lang.md 3).
fn clientmsg c ref Caps, w ref std.scene.host.Fwd = {
  std.scene.host.receive c.peers w
  routes ()
}

fn routes = {
  for k in 0..std.scene.host.CLIENTS {
    if std.scene.host.revoked[k] then {
      forget k 0
      std.scene.host.revoked[k] = false
    }
  }
  if let wanted = std.scene.host.keyrequest then {
    givekeys wanted
    std.scene.host.keyrequest = None
  }
  if keyswanted && std.scene.host.clientof keysto >= 0 then givekeys keysto
}

-- The cursor: an arrow of 11 x 19, '#' black, '.' white, drawn last over
-- every tile at the pointer, so that a scripted frame has it too.
const CURSOR str = "#          ##         #.#        #..#       #...#      #....#     #.....#    #......#   #.......#  #........# #.....######..#..#    #.# #..#   ##  #..#   #    #..#       #..#        ##                                "

-- The wheel over a scroll group that scrolls along its axis: moved by
-- delta units, clamped so that the content's far edge never passes the
-- clip's, and its client told when it moved. What it cannot take goes
-- nowhere: a group at its end moves no other.
fn wheel c ref Caps, h std.scene.host.Hit, axis u32, delta int = {
  let i = std.scene.host.scrollnode h
  if i < 0 then return
  let cur = if axis == 0 then int std.scene.host.nodes[i].cursy else int std.scene.host.nodes[i].cursx
  let clip = if axis == 0 then int std.scene.host.nodes[i].n.h else int std.scene.host.nodes[i].n.w
  let content = if axis == 0 then int std.scene.host.nodes[i].n.srch else int std.scene.host.nodes[i].n.srcw
  let got = std.scene.host.min (std.scene.host.max (cur + delta) (clip - content)) 0
  if got == cur then return
  if axis == 0 then std.scene.host.nodes[i].cursy = std.scene.host.wrap got else std.scene.host.nodes[i].cursx = std.scene.host.wrap got
  std.scene.host.nodes[i].moving = false
  std.scene.host.dirty = true
  tellinput c h.slot (encode std.scene.Scrolled { kind = std.scene.MsgScrolled, node = h.node, scrollx = std.scene.host.nodes[i].cursx, scrolly = std.scene.host.nodes[i].cursy })
}

-- A wheel record's pixels of the screen as units of the display, at
-- halves halves of a pixel to a unit; what is less than a unit waits for
-- the next record along the axis, in wheelrest, in halves of a pixel.
fn wheelunits axis u32, pixels i32 -> int = {
  let a = int axis
  let n = wheelrest[a] + int pixels * 2
  let scale = int std.scene.host.snapshots[std.scene.host.visible].scale
  if scale == 0 then return 0
  let units = n / scale
  wheelrest[a] = n - units * scale
  units
}

fn samehit a std.scene.host.Hit, b std.scene.host.Hit -> bool = a.slot == b.slot && a.node == b.node && a.lifetime == b.lifetime

-- Physical motion and the shown frame both route to the grab or the hit.
fn pointerhit -> std.scene.host.Hit = {
  if grab.slot >= 0 then return grab
  let t0 = ticks ()
  let h = std.scene.host.pick pointerx pointery (-1)
  add hitus (std.scene.host.us (ticks () - t0))
  h
}

fn repoint c ref Caps, h std.scene.host.Hit, time u64, motion bool = {
  let changed = !samehit h target
  if changed then {
    pointer c target std.scene.PointerLeave 0 0 time
    target = h
    pointer c target std.scene.PointerEnter 0 0 time
  } else target = h
  if motion || changed then pointer c target std.scene.PointerMove 0 0 time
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
  let to = if bit == 1 then std.scene.host.min (halves + 1) HALVES_MAX else std.scene.host.max (halves - 1) HALVES_MIN
  if to != halves then rescale c to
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
fn rescale c ref Caps, to int = {
  halves = to
  layout ()
  wheelrest[0] = 0
  wheelrest[1] = 0
  print "compositor: the scale is " (halves / 2) "." (halves % 2 * 5) ": the display is " std.scene.host.mode.w "x" std.scene.host.mode.h "\n"
  std.scene.host.dirty = true
  std.scene.host.retile c.peers
  if treeheld && !fits () then {
    print "compositor: a display of " std.scene.host.mode.w "x" std.scene.host.mode.h " is more than a picture holds: no picture of it\n"
    nopicture c
  }
}

fn mapinput = {
  let f = ref std.scene.host.snapshots[std.scene.host.visible]
  pointerx = rawx * int f.w / displayw
  pointery = rawy * int f.h / displayh
}

fn localx h std.scene.host.Hit -> int = rawx * int h.framew / displayw - h.ox
fn localy h std.scene.host.Hit -> int = rawy * int h.frameh / displayh - h.oy

fn pointer c ref Caps, h std.scene.host.Hit, what std.scene.PointerAction, button u32, value i32, time u64 = {
  if h.slot < 0 then return
  tellinput c h.slot (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = h.node, button = button, x = std.scene.host.wrap (localx h), y = std.scene.host.wrap (localy h), value = value, buttons = buttonsheld, time = time })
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
  if !cursorshown || rawx != int r.x || rawy != int r.y then std.scene.host.dirty = true
  cursorshown = true
  rawx = int r.x
  rawy = int r.y
  mapinput ()
  if r.kind == Move then {
    std.scene.host.dirty = true
    if inputdirtyns == 0 then inputdirtyns = r.time
    repoint c (pointerhit ()) r.time true
    return
  }
  if r.kind == Button then {
    if treeheld then std.scene.host.dirty = true
    if r.code < std.scene.BUTTON_LEFT || r.code > BUTTON_RIGHT then std.scene.host.fail "a button that is not one"
    if r.value != 0 then {
      buttonsheld = buttonsheld | u32 1 << r.code
      if grab.slot < 0 then {
        grab = std.scene.host.pick pointerx pointery (-1)
        target = grab
      }
      if grab.slot >= 0 then {
        focus = grab
        grantafter = -1
        keyswanted = false
      }
      pointer c grab std.scene.PointerDown r.code 0 r.time
    } else {
      buttonsheld = buttonsheld & (0xFFFFFFFF ^ u32 1 << r.code)
      pointer c grab std.scene.PointerUp r.code 0 r.time
      if buttonsheld == 0 then {
        grab = std.scene.host.Hit { slot = -1 }
        repoint c (pointerhit ()) r.time false
      }
    }
    return
  }
  if r.kind == Wheel then {
    if r.code > 1 then std.scene.host.fail "a wheel of no axis"
    let units = wheelunits r.code r.value
    if units == 0 then return
    let sc = std.scene.host.pick pointerx pointery (int r.code)
    if sc.slot >= 0 then {
      wheel c sc r.code units
      if std.scene.host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    let h = if grab.slot >= 0 then grab else std.scene.host.pick pointerx pointery (-1)
    pointer c h std.scene.PointerWheel r.code (std.scene.host.wrap units) r.time
    return
  }
  if r.kind == Key then {
    let before = modifiers
    modifier r.code (r.value != 0)
    if treeheld && modifiers != before then std.scene.host.dirty = true
    if scalekey c r then return
    if !std.scene.host.onscreen std.scene.host.snapshots[std.scene.host.visible] focus.slot then return
    let action = if r.value == 0 then std.scene.KeyUp else if r.value == 1 then std.scene.KeyDown else std.scene.KeyRepeat
    tellinput c focus.slot (encode std.scene.Key { kind = std.scene.MsgKey, node = focus.node, code = r.code, value = action, modifiers = modifiers, gesture = r.gesture, time = r.time })
    return
  }
  std.scene.host.fail "an input record of no kind"
}

-- ---- Frames ----

-- A late frame for an old client cannot revoke a replacement's routes.
fn hiddenroutes previous ref std.scene.host.Snapshot, displayed ref std.scene.host.Snapshot = {
  for k in 0..std.scene.host.CLIENTS {
    if std.scene.host.onscreen previous k && !displayed.showing[k] then forget k displayed.id
  }
}

-- The frame in flight is on screen: every client whose present it holds
-- hears.
fn onframe c ref Caps, f std.scene.host.Shown = {
  let now = u64 (clock ())
  let turn = if now > f.when then int ((now - f.when) / 1000) else 0
  add turnus turn
  if frameinputns != 0 then {
    add inputscreenus (if f.when > frameinputns then int ((f.when - frameinputns) / 1000) else 0)
    frameinputns = 0
  }
  let bin = if turn < 500 then 0 else if turn < 1000 then 1 else if turn < 2000 then 2 else if turn < 4000 then 3 else 4
  turnbins[bin] = turnbins[bin] + 1
  if !inflight then return
  inflight = false
  let previous = ref std.scene.host.snapshots[std.scene.host.visible]
  std.scene.host.visible = std.scene.host.composited % 2
  let displayed = ref std.scene.host.snapshots[std.scene.host.visible]
  hiddenroutes previous displayed
  mapinput ()
  if cursorshown then {
    let before = target
    if grab.slot >= 0 then grab = std.scene.host.relocate displayed grab
    let h = pointerhit ()
    if target.slot >= 0 && !samehit target h then target = std.scene.host.relocate displayed target
    repoint c h lastinput (localx before != localx h || localy before != localy h)
  }
  if let t = c.tree then {
    treewrite t.bytes displayed
    c.tree = Some t
  }
  std.scene.host.shown c.peers displayed f (u64 framecompositens)
}

-- What follows a present of frame composited: how long the input it
-- shows took to it, the tree for the inspector, the frame in flight and
-- the clients whose present it holds; t0 to t1 is what it took to draw.
fn composite c ref Caps, t0 int, t1 int = {
  if inputdirtyns != 0 then {
    let now = u64 (clock ())
    add inputpresentus (if now > inputdirtyns then int ((now - inputdirtyns) / 1000) else 0)
  }
  inflight = true
  frameinputns = inputdirtyns
  inputdirtyns = 0
  std.scene.host.dirty = std.scene.host.stillmoving != 0
  let took = std.scene.host.us (t1 - t0)
  framecompositens = (t1 - t0) * 1000000000 / hz ()
  add compositeus took
  if std.scene.host.composited <= REPORTED then print "compositor: frame " std.scene.host.composited " composited in " took " us\n"
}

-- Invalidate the old frame before changing dimensions. The nonzero width
-- tells the gateway to wait for HDR even before the first SDR present.
fn beginpicture c ref Caps, w u32, h u32 = {
  if let t = c.tree then {
    store t.bytes PICTURE (u64 0)
    store t.bytes PICTURE Picture { w = w, h = h, pitch = gpu.pitchof w }
    c.tree = Some t
  }
}

-- Publish the frame number after every row of that frame is in the tree.
fn takepicture c ref Caps, g ref std.wgpu.Gpu, kind gpu.TargetKind, id int = {
  if let t = c.tree then {
    let target = gpu.targets[int (u32 kind)]
    gpu.capture g target t.bytes[PICTURE_ROWS..PICTURE_ROWS + int target.pitch * int target.h]
    store t.bytes PICTURE (u64 id)
    c.tree = Some t
  }
}

-- What follows a picture: it is of frame composited, and t0 to t1 is
-- what it took to draw and read back.
fn pictured id int, t0 int, t1 int = {
  captured = id
  let took = std.scene.host.us (t1 - t0)
  add captureus took
  if captureus.n <= REPORTED then print "compositor: frame " id " pictured in " took " us\n"
}

-- Whether the picture of the display fits the tree object.
fn fits -> bool = int (gpu.pitchof std.scene.host.mode.w) * int std.scene.host.mode.h <= PICTURE_MAX

-- No picture: the inspector's shot is the Display's again.
fn nopicture c ref Caps = {
  if let t = c.tree then {
    store t.bytes PICTURE Picture { }
    c.tree = Some t
  }
}

-- ---- The tree for the inspector (docs/m6.md 6) ----

-- A pending frame can outlive another input event. Keep the inspector's
-- cursor, targets, buttons and modifiers with the pixels of that frame.
global headers arr 2 std.scene.host.TreeHeader

fn routingheader f ref std.scene.host.Snapshot -> std.scene.host.TreeHeader = {
  let none = std.scene.host.Hit { slot = -1 }
  let keys = if std.scene.host.onscreen f focus.slot then focus else none
  let held = if std.scene.host.onscreen f grab.slot then grab else none
  let over = if held.slot >= 0 then held else if f.cursor then std.scene.host.pickframe f f.px f.py (-1) else none
  std.scene.host.TreeHeader { w = f.w, h = f.h, tiles = f.tiles, clients = f.clients, pointerx = i32 f.px, pointery = i32 f.py, cursorshown = (if f.cursor then 1 else 0), buttons = buttonsheld, modifiers = modifiers, undercell = std.scene.host.cellof over, undernode = over.node, focuscell = std.scene.host.cellof keys, focusnode = keys.node, grabcell = std.scene.host.cellof held, grabnode = held.node }
}

-- The scene into the tree object (cell/scene.h, the tree): the frame
-- zeroed while the records are written, every node of every live client
-- in the renderer's order with its origin and its visible part on the
-- display, the frame as the trailer, then the frame in the header; store
-- puts a barrier before each, since the reader is another cell. With a
-- home, the clients it does not show come after its tree, each node not
-- visible and of no tile (TREE_NO_TILE).
fn treewrite v view byte, f ref std.scene.host.Snapshot = {
  let t0 = ticks ()
  store v 0 (u64 0)
  let count = std.scene.host.min f.rows.len std.scene.host.TREE_NODES_MAX
  for i in 0..count { store v (128 + i * 424) f.rows[i].tree }
  store v (128 + count * 424) (u64 f.id)
  let took = std.scene.host.us (ticks () - t0)
  var header = headers[f.id % 2]
  header.count = u32 count
  header.truncated = if count < f.rows.len then 1 else 0
  header.writeus = u32 took
  store v 0 header
  store v 0 (u64 f.id)
  add treeus took
}

-- The run's numbers, in one line. Input to screen ends where the frame
-- is known to be shown: at the Display's frame event, and on the
-- window's surface at the tick after the frame's present, which is not
-- the glass (docs/m7.md 7). Input to its frame's present ends where the
-- frame left this cell, on either path: from there to the glass is
-- vzrun's to say.
fn summary = {
  print "compositor: " std.scene.host.composited " frames from " std.scene.host.seen " clients, all gone; composites: min " compositeus.min ", mean " (mean compositeus) ", max " compositeus.max " us; turns after a vblank: min " turnus.min ", mean " (mean turnus) ", max " turnus.max " us (under 0.5, 1, 2, 4 ms and from 4: "
  print turnbins[0] ", " turnbins[1] ", " turnbins[2] ", " turnbins[3] ", " turnbins[4] "); " std.scene.host.refusals " refusals, " std.scene.host.resourcesheld " resources, " inputrecords " input records, " inputsent " pointer and key messages, " inputlost " lost to full queues; "
  print "hit tests: min " hitus.min ", mean " (mean hitus) ", max " hitus.max " us over " hitus.n "; input to screen: min " inputscreenus.min ", mean " (mean inputscreenus) ", max " inputscreenus.max " us over " inputscreenus.n "; input to its frame's present: min " inputpresentus.min ", mean " (mean inputpresentus) ", max " inputpresentus.max " us over " inputpresentus.n
  if treeus.n != 0 then print "; tree: min " treeus.min ", mean " (mean treeus) ", max " treeus.max " us over " treeus.n " writes"
  if captureus.n != 0 then print "; pictures: min " captureus.min ", mean " (mean captureus) ", max " captureus.max " us over " captureus.n
  print "\n"
}

fn install peers ref std.scene.host.PeerCaps, asset ref std.ui.Asset = {
  let a = asset.desc
  let r = std.scene.host.Resource { kind = u32 a.kind, w = a.w, h = a.h, cellw = a.cellw, cellh = a.cellh, first = a.first, count = a.count, format = a.format, size = a.size, hash = a.hash }
  let object = clone asset.object
  let bytes = try map object
  std.scene.host.hold peers 0 r std.scene.host.Mapped { object, bytes }
}

-- Local commands originate from Home's own UI coroutine.
fn localcommand c ref Caps, m std.scene.Msg = {
  let cmd = try decode std.scene.Up m
  if cmd.kind == std.scene.MsgPresent then {
    std.ui.changes { remove id n bytes =>
      if remove then assert std.scene.host.delete 0 id else assert std.scene.host.put 0 n bytes 0 == std.scene.NoReason
    }
    std.scene.host.embeds c.peers
    routes ()
    std.scene.host.clients[0].presented = true
    std.scene.host.clients[0].heard = false
    std.scene.host.dirty = true
  } else if cmd.kind == std.scene.MsgKeys then givekeys cmd.cell else if cmd.kind == std.scene.MsgInfo then {
    let i = std.scene.host.info 0
    std.scene.host.clients[0].told = i
    std.scene.host.tell c.peers 0 (encode i) "the local window size"
  } else panic "desktop: invalid local scene command"
}
