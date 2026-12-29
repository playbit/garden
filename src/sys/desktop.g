-- The display owner selects input targets from the shown snapshot and drives presentation.

fn run startup cap Mailbox = {
  let out, boot = std.mailbox.split std.scene.host.Boot startup
  drive boot out None None
}

type PickKind = enum#u32 Press#0 | Typing#1 | Restore#2 | PreviousSpace#3 | NextSpace#4 | Swipe#5 | Lift#6 | AbortSwipe#7 | RestoreActive#8 | SkyVertical#9 | SkyHorizontal#10 | SkyMenu#11 | SkyOpen#12 | SkyDismiss#13

type Pick = rec
  scene u32,
  kind PickKind,
  delta f32,
  speed f32,
  x f32,
  y f32

type Local = rec
  replies wchan std.scene.Msg,
  images rchan std.ui.Asset,
  copies wchan bool,
  picked wchan Pick,
  issue opt wchan std.wgpu.Grant

fn drive boot rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, local opt Local, commands opt rchan std.scene.Msg = {
  own (try recv boot) boot ready local commands
}

fn own grant std.scene.host.Boot, boot rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, local opt Local, commands opt rchan std.scene.Msg = {
  use std.scene.host std.scene
  var first = grant
  if first.kind != u32 BootDisplay then host.fail "the first boot message is not the Display: run with compositor=<this cell>"
  stay = first.flags & BOOT_DISPLAY_STAY != 0
  let fwdtx, fwdrx = channel host.Fwd
  if let d = first.display then {
    var caps = Caps { display = d, boot = Some (clone boot), ready = ready, shown = std.display.frames host.Shown, records = Some (std.input.events InputRecord), fwd = fwdrx, peers = host.PeerCaps { fwdtx = fwdtx }, commands = commands }
    if let i = first.input then {
      caps.input = Some i
      sentcaret = None
      updatecaret caps
    }
    if let t = first.memory then inspect caps t
    if first.flags & BOOT_DISPLAY_GPU == 0 then host.fail "no GPU's cell on the line, and the compositor draws with it: run with gpu=<its cell> and _build/apps/gpu.g.bin"
    if let grants = local then {
      var ui = grants
      caps.copies = Some (clone ui.copies)
      caps.picked = Some (clone ui.picked)
      host.home = 0
      host.own = 0
      host.seen = 1
      host.clients[0] = host.Client { used = true, cell = first.cell, gen = 1 }
      scene.store.stamps[0] = scene.store.Stamp { cell = first.cell, gen = 1 }
      scene.store.make 0
      caps.peers.txs[0] = Some (clone ui.replies)
      let ring, rung = channel bool 1
      let pickring, pickrung = channel bool 1
      let took, taken = channel bool 1
      host.keptbell = Some ring
      pickbell = Some pickring
      caps.taken = Some taken
      caps.mail = Some (spawn coro host.deliver (clone ui.replies) rung (clone took))
      caps.pickmail = Some (spawn coro deliverpicks (clone ui.picked) pickrung took)
      caps.images = Some (clone ui.images)
      caps.issue = ui.issue
    }
    if first.flags & BOOT_DISPLAY_CLIPBOARD != 0 then {
      let _ = sendraw caps.ready (encode (u32 0x80000000)) None
    }
    var second = try recv boot
    while second.kind != u32 BootGpuCell {
      bootmsg caps second false
      second = try recv boot
    }
    if let tx = second.gpusend then {
      if let rx = second.gpurecv then std.wgpu.runsurfaceon tx rx { g s =>
        if let reply = caps.issue then { let _ = sendraw g.tx (std.wgpu.mintnote 0) reply }
        rungpu caps g s
      } else host.fail "the Channel to the GPU's cell"
    } else host.fail "the Channel to the GPU's cell"
  } else host.fail "the Display"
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
-- start it was presented: a cell's counter starts when Bedrock makes its
-- vCPU (KVM sets the virtual counter's offset then: Linux,
-- arch/arm64/kvm/arch_timer.c, kvm_timer_vcpu_init), so cpuTicks () is the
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
-- When the host supplies captures, publish only the tree. Otherwise
-- on the surface the compositor keeps the desktop's picture for the
-- inspector in the tree object (takepicture), since the Display shows
-- nothing of it: when the scene comes to rest after a frame, at a tick
-- REST after the last at which a frame was in flight or one was to
-- draw, or as the display falls asleep, the scene is drawn once more
-- into a texture of the display's size, a pixel a unit, and read back.
-- Never while frames flow for a change or a motion, so a picture taken
-- in motion is of the last rest. An effect that changes with time
-- (store.effects) keeps frames flowing for as long as it shows, which
-- is no end of them: the scene rests then when nothing but its effects
-- had a frame drawn for REST, and its picture is the next of those
-- frames, drawn a second time into the texture, once for each rest. So
-- a picture is of the scene as it stands, with its waves where they
-- were at that frame. The tree has nothing of an effect's time, and is
-- not written for a frame that only that made (onframe): its frame
-- stays the last one's that something else made, so a picture taken
-- since is not behind it.
--
-- A picture of a client's own drawing that came (std.wgpu.shared.fresh)
-- has the scene drawn anew. It is asked after the wait for an event,
-- and before a tick is asked for as well: one that came while the turn
-- before waited for the GPU, for the picture read back, is no event
-- that the wait ends at, and in a window is drawn at a tick asked for
-- then.
--
-- Without a window each frame is drawn into a linear P3 texture. The
-- final pass converts it to the SDR Display, whose frame event is the clock.
fn rungpu c ref Caps, g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  use std.scene.host std.scene std.scene.store std.display
  host.mode = try display.info host.Mode c.display
  store.setperiod host.mode.period
  displayw = int host.mode.w
  displayh = int host.mode.h
  pixelw = displayw
  pixelh = displayh
  let b0 = try display.map c.display 0
  let b1 = try display.map c.display 1
  print "compositor: the display is " host.mode.w "x" host.mode.h "\n"
  let window = g.window.width != 0
  if !window && (int host.mode.pitch != int host.mode.w * 4 || host.mode.pitch % 256 != 0) then host.fail "a Display whose rows are not a multiple of 256 bytes, which a copy of a texture to a buffer wants"
  gpu.start g s
  c.peers.mint = Some (clone g.tx)
  if window then {
    print "compositor: drawing with the GPU, on the window's surface\n"
    onwindow g
    if g.window.asleep then print "compositor: the display sleeps\n"
  } else print "compositor: drawing with the GPU, into a texture read back to the Display\n"
  var ready = false
  loop {
    if gpu.fit g && window then {
      onwindow g
      host.dirty = true
      ready = false
      print "compositor: the surface is " g.window.width "x" g.window.height " pixels, " g.window.scale " to a point, a tick every " g.window.periodns " ns: at a scale of " (halves / 2) "." (halves % 2 * 5) " the display is " host.mode.w "x" host.mode.h "\n"
      host.retile c.peers
      if treeheld && !fits () then {
        print "compositor: a display of " host.mode.w "x" host.mode.h " is more than a picture holds: no picture of it\n"
        nopicture c
      }
    }
    if window && u64 g.window.periodns != host.mode.period && g.window.periodns != 0 then {
      host.mode.period = u64 g.window.periodns
      store.setperiod host.mode.period
      host.retile c.peers
      print "compositor: a tick every " host.mode.period " ns, the screen says now\n"
    }
    if std.wgpu.shared.fresh g then {
      host.dirty = true
      ready = false
    }
    let pictures = window && treeheld && !g.window.hostcapture
    let owed = pictures && captured != host.snapshots[host.visible].frame.id && fits ()
    if window && (inflight || (host.dirty || movedcursor || waving) && (!ready || waits ()) || owed) then std.wgpu.asktick g
    let slept = g.window.asleep
    turn c g
    var rest = false
    if window && slept != g.window.asleep then {
      ready = false
      if slept then {
        host.dirty = true
        print "compositor: the display is awake\n"
      } else {
        print "compositor: the display sleeps\n"
        rest = true
      }
    }
    var draw = !window && (host.dirty || movedcursor || waving) && !inflight
    if window then {
      if let t = std.wgpu.ticked g then {
        tickheard = cpuTicks ()
        quiet = if host.dirty || movedcursor || inflight && !waved then 0 else quiet + 1
        for k in 0..host.CLIENTS { host.clients[k].heard = false }
        if inflight then onframe c host.Shown { u64 store.composited, u64 (monotime ()), host.mode.period }
        ready = t.drawable
        if u64 quiet * host.mode.period >= REST then rest = true
      }
      draw = (host.dirty || movedcursor || waving) && ready && !inflight && !g.window.asleep && !waits ()
    }
    let visible = ref host.snapshots[host.visible]
    let held = pictures && rest && int (std.paint.sdr.pitchof visible.w) * int visible.h <= host.PICTURE_MAX
    let capturing = held && !draw && captured != visible.frame.id && (g.window.asleep || !inflight && !host.dirty && !movedcursor && !waving)
    let wavepicture = held && draw && !host.dirty && !movedcursor && captured < changed
    if draw || capturing then {
      let k = store.composited % BUFFERS
      let offscreenpicture = !window && treeheld && fits ()
      if capturing || wavepicture then beginpicture c visible.w visible.h else if offscreenpicture then beginpicture c host.mode.w host.mode.h
      var t0 = cpuTicks ()
      let pointeronly = movedcursor && !host.dirty && !waving
      if draw then {
        waved = !host.dirty && !movedcursor
        movedcursor = false
        same = waved && !host.unseen
        host.unseen = false
        if !waved then changed = store.composited + 1
        store.sync g c.peers.res c.fonts ((store.composited + 1) % 2)
        let scale = f32 halves / 2
        let ux = f32 pixelw / f32 displayw / scale
        let uy = f32 pixelh / f32 displayh / scale
        host.compose (store.composited + 1) (if window then windowtick g.lasttick.count else displaytick ()) (coordinate rawx ux scale displayw) (coordinate rawy uy scale displayh) cursorshown scale ux uy treeheld
        if treeheld then {
          let next = (store.composited + 1) % 2
          headers[next] = routingheader host.snapshots[next]
        }
      }
      let snap = if capturing then host.visible else (store.composited + 1) % 2
      let passes = if offscreenpicture && halves != 2 || wavepicture then 2 else 1
      for pass in 0..passes {
        let picture = capturing || pass == 1
        let target = if picture then gpu.PictureTarget else if window then gpu.SurfaceTarget else gpu.DisplayTarget
        if picture then gpu.maketarget g target host.snapshots[snap].w host.snapshots[snap].h
        gpu.frame g c.fonts host.snapshots[snap] target pointeronly
        if picture then {
          takepicture c g target host.snapshots[snap].frame.id
          pictured host.snapshots[snap].frame.id t0 (cpuTicks ())
        } else {
          if !window then {
            if !std.paint.sdr.show g (if k == 0 then b0 else b1) then host.fail "the frame was not read back"
          }
          let t1 = cpuTicks ()
          if !window then { try display.present c.display k }
          store.composited = store.composited + 1
          ready = false
          composite c t0 t1
          if window && store.composited == 1 then print "compositor: frame 1 presented " (host.us t1) " us after the cell's start\n"
          if wavepicture then t0 = cpuTicks ()
          if offscreenpicture then {
            t0 = cpuTicks ()
            if halves == 2 then {
              takepicture c g gpu.DisplayTarget store.composited
              pictured store.composited t0 (cpuTicks ())
            }
          }
        }
      }
    }
    gpu.said g
    if host.seen != 0 && host.live () == 0 && !stay && (!host.dirty && !waving && !inflight || window && g.window.asleep) then {
      summary ()
      return
    }
  }
}

-- On the surface, whether the frame to draw waits for a present: a
-- client that heard at this tick that its last one is shown has not
-- presented since. A client hears of a frame that holds its present or
-- that it asked for (NEXT), and only one whose present the frame held is
-- waited for: one that asked may watch and present nothing. A frame that
-- holds only a motion, which the compositor draws
-- by itself, tells no client and waits for none. A client that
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
  use std.scene.host
  for k in 0..host.CLIENTS {
    if host.clients[k].heard && !host.clients[k].gone && !host.clients[k].dropped && !host.clients[k].leaving && !host.hidden k then return true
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
  if g.window.periodns != 0 then std.scene.host.mode.period = u64 g.window.periodns
  std.scene.store.setperiod std.scene.host.mode.period
}

-- The display in units: its pixels over the scale, rounded up, so that
-- where the scale does not divide them the last unit is cut by the
-- screen's edge, and no pixel of the screen is left that nothing draws.
fn layout = {
  std.scene.host.mode.w = u32 ((pixelw * 2 + halves - 1) / halves)
  std.scene.host.mode.h = u32 ((pixelh * 2 + halves - 1) / halves)
}

-- A KEYS of the home's (std.scene.MsgKeys): the keys to the client of cell
-- from now on, as a press on its root would give them, or back to the
-- home; to a client that is not there yet when it comes (keysto), unless a
-- press gave them elsewhere first.
fn givekeys cell u32 = {
  use std.scene.host
  keyswanted = false
  let s = if cell == std.scene.KEYS_HOME || cell == host.clients[host.home].cell then host.home else host.clientof cell
  if s >= 0 then {
    focus = host.Hit { slot = s }
    grantafter = std.scene.store.composited
  } else {
    keysto = cell
    keyswanted = true
  }
}

global keysto u32 = 0
global keyswanted bool = false

type Turn = rec
  shown opt std.scene.host.Shown,
  record opt InputRecord,
  boot opt std.scene.host.Boot,
  client opt std.scene.host.Fwd,
  command opt std.scene.Msg

-- While the window of this cell has not taken all that was sent it, the
-- input records are left unread, where they wait as they do for a
-- compositor that is busy: the runtime keeps the newest of them
-- (SYS_INPUT_QUEUE). So the window loses none of them here.
fn hold c ref Caps = {
  if std.scene.host.kept > 0 || pickskept > 0 then {
    if let records = c.records then c.heldrecords = Some records
  } else if let records = c.heldrecords then c.records = Some records
}

-- Wait for the first event with GPU notes first. Then drain without
-- waiting, giving the forwarders another turn after a boot or client
-- message. The G compiler expands each suspending call at its call site.
-- Sharing the handlers keeps Home within the guest compiler's memory limit.
-- Tell surface ends before the next event (docs/scene.md 3.9).
fn turn c ref Caps, g ref std.wgpu.Gpu = {
  var first = true
  var more = false
  var told = false
  loop {
    use std.scene.host
    hold c
    var e = Turn { }
    var forward = first
    if first then {
      select {
        recv g.rx n => std.wgpu.heard g (try n)
        recv c.shown f => e.shown = Some (try f)
        recv c.commands m => e.command = Some (try m)
        recv c.records r => e.record = Some (try r)
        recv c.boot m => e.boot = Some (try m)
        recv c.fwd m => e.client = Some (try m)
        recv c.taken _ => { }
      }
    } else {
      select {
        recv c.shown f => e.shown = Some (try f)
        recv c.commands m => e.command = Some (try m)
        recv c.records r => e.record = Some (try r)
        recv c.boot m => e.boot = Some (try m)
        recv c.fwd m => e.client = Some (try m)
        default => {
          if !more then break
          more = false
          forward = true
        }
      }
    }
    if let f = e.shown then onframe c f
    if let m = e.command then localcommand c m
    if let r = e.record then oninput c r
    if let event = e.boot then {
      var m = event
      bootmsg c m true
      if !first then more = true
    }
    if let event = e.client then {
      var m = event
      clientmsg c m
      if !first then more = true
    }
    if first && std.wgpu.shared.fresh g then host.dirty = true
    first = false
    if forward then yield ()
    if !told || std.scene.store.endings != host.toldendings then host.tellends c.peers
    told = true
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

const BOOT_DISPLAY_STAY u32 = 1
const BOOT_DISPLAY_GPU u32 = 2
const BOOT_DISPLAY_CLIPBOARD u32 = 4
const BUTTON_RIGHT u32 = 3

type Caps = rec
  fonts std.paint.emoji.Fonts,
  peers std.scene.host.PeerCaps,
  input opt cap Input,
  tree opt std.paint.Mapped,
  display cap Display,
  boot opt rchan std.scene.host.Boot,
  heldboot opt rchan std.scene.host.Boot,
  ready wchan std.scene.host.Boot,
  announced bool,
  shown rchan std.scene.host.Shown,
  records opt rchan InputRecord,
  heldrecords opt rchan InputRecord,
  taken opt rchan bool,
  commands opt rchan std.scene.Msg,
  images opt rchan std.ui.Asset,
  image opt arr 32 byte,
  copies opt wchan bool,
  picked opt wchan Pick,
  issue opt wchan std.wgpu.Grant,
  clipworker opt task int,
  mail opt task int,
  pickmail opt task int,
  fwd rchan std.scene.host.Fwd

type Stat = rec
  min int,
  max int,
  sum int,
  n int

-- The Display's own size, which Bedrock scales the pointer to, whatever the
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
global pointertime u64

-- Keep pointer motion separate from changes to the underlying scene.
-- Hover, selection, scrolling and client updates still dirty that scene.
global movedcursor bool = false

global pointerx f32 = 0
global pointery f32 = 0

-- The pointer as Bedrock last said it, in the Display's pixels: pointerx and
-- pointery are it in units, anew when the scale changes.
global rawx f32 = 0

global rawy f32 = 0

-- The scale step owned by each held physical key, through repeats and release.
global scaledown arr 768 i32 = arr 768 i32

global buttonsheld u32 = 0

-- The buttons whose press the grab was told of, a bit a button: the
-- release of one goes to the grab only then, and a new grab begins with
-- none. A press that fell on nothing, that ended a chain and went to
-- nobody, or whose grab went with its client, is released to nobody,
-- whatever a second button took hold of meanwhile.
global buttonstold u32 = 0

-- sys.BUTTON_WRITTEN once a program pressed or let go any button since
-- all of them were up. A grab lasts as long and gets every press, wherever
-- the pointer is, so a program that holds one button can lead a person's
-- press to a node. Until all are up again each press and release is the
-- program's too.
global heldwritten u32 = 0

-- The display's scale: halves of a pixel to a unit, HALVES_MIN to
-- HALVES_MAX, which Command with = or - steps (scalekey). It starts at
-- 2 on the Display, and at as many as the screen has to a point on a
-- window's surface, screenscale, and starts there again when the window
-- is on a screen of another (onwindow). pixelw and pixelh are the
-- Display's size or the surface's, in pixels; mode the display's, in
-- units (layout).
global halves int = 2

global screenscale u32 = 0
global pixelw int = 1
global pixelh int = 1

const HALVES_MIN int = 1
const HALVES_MAX int = 8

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
-- the frame it is of, the ticks in a row that had no frame to draw or
-- in flight but an effect's next, and what each took.
global treeheld bool = false

global captured int = 0
global quiet int = 0

-- Frames that flow for an effect alone: whether the frame composited
-- last showed an effect that changes with time, so that the next tick
-- has a frame to draw with nothing dirty; whether the frame drawn last
-- was such a one, no pixel of which but the effect's is another than
-- in the frame before; whether its tree is the same too, with no
-- present in it of a client the home does not show, whose rows are the
-- tree's alone; and the last frame that was not such a one, which is
-- the one a picture has to be as late as.
global waving bool = false

global waved bool = false
global same bool = false
global changed int = 0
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

-- A pointer, key or scroll message to client k, never a wait
-- (std.scene.host.offer): a full queue loses it, counted.
fn tellinput c ref Caps, k int, bytes arr byte = {
  inputsent = inputsent + 1
  if let t = c.peers.txs[k] then {
    if !std.scene.host.offer c.peers k t bytes then inputlost = inputlost + 1
  } else inputlost = inputlost + 1
}

-- ---- Picks ----

-- What the pointer and the keys ask of the window of this cell, beside its
-- messages. It is waited for no more than they are (std.scene.host.offer):
-- a pick its channel has no room for is refused, or, one that mustpick
-- sends (a swipe's lift or abort, the sky opened or dismissed,
-- Control-Escape), waits here for a coroutine to send it on. One record asks for two such at most, and no more records are
-- read while one waits (hold).
const PICKS int = 4

global keptpicks arr PICKS Pick
global pickfirst int = 0
global pickskept int = 0
global pickbell opt wchan bool

-- A pick, if the window has room for it now and none waits before it.
fn offerpick c ref Caps, p Pick -> bool = if pickskept > 0 then false else select {
  send c.picked p ok => ok
  default => false
}

-- A pick that must reach the window.
fn mustpick c ref Caps, p Pick = {
  if std.scene.host.own < 0 || offerpick c p then return
  if pickskept == PICKS then {
    print "compositor: a pick did not go: the window has taken none of the last ones\n"
    return
  }
  keptpicks[(pickfirst + pickskept) % PICKS] = p
  pickskept = pickskept + 1
  select {
    send pickbell true _ => { }
    default => { }
  }
}

fn deliverpicks tx wchan Pick, rung rchan bool, taken wchan bool -> int = {
  loop {
    while pickskept > 0 {
      if send tx keptpicks[pickfirst] then {
        pickfirst = (pickfirst + 1) % PICKS
        pickskept = pickskept - 1
      } else pickskept = 0
    }
    select {
      send taken true _ => { }
      default => { }
    }
    if let _ = recv rung then { } else return 0
  }
}

-- A one-slot signal wakes the cell's clipboard owner. The selected bytes
-- live here until the owner has taken its own copy; another chord replaces
-- a pending publication with the latest selection.
global copycode u32

global copyheld bool
global copymeta arr 768 bool
global copybytes arr std.scene.selection.SOURCE byte
global copysize int

fn copied -> arr byte = copy copybytes[0..copysize]

fn publishcopies grant rchan std.clipboard.Grant, requests rchan bool -> int = {
  var m = try recv grant
  if m.kind != u32 BootClient || m.flags != 0x80000000 then std.scene.host.fail "a clipboard reply of the wrong kind"
  if let tx = m.gpusend then if let rx = m.gpurecv then {
    var port = std.clipboard.Link { tx, rx }
    var id = u32 0
    loop {
      select {
        recv requests request => {
          if request then { } else return 0
          let s = copied ()
          id = id + 1
          if id == 0 then id = 1
          if !std.clipboard.publishtext (ref port) id s then {
            print "compositor: clipboard session closed\n"
            return 1
          }
        }
        recv port.inbox packet => if packet then { } else return 1
      }
    }
  }
  0
}

-- A message init sent on the boot endpoint: the Input, the tree object, a
-- client, a client gone. A client's slot is a gone client's first, so its
-- place among the tiles too (docs/m6.md 5), else the next; every other
-- client's tile narrows, and each is told (retile); its forwarder takes
-- its end with RECV, and the slot's generation tells its messages from a
-- successor's.
-- A GONE makes each of the cell's clients leaving and stops its
-- forwarder, which hands on what Bedrock still holds of the client and then
-- its end; at the end the client is gone, after its last message.
-- Nothing waits for the end, and the forwarder's drain is bounded
-- (forward).
-- At capacity a GONE may still be draining its last messages. Finish that
-- handoff before admitting the next CLIENT, in init's boot-channel order.
fn bootmsg c ref Caps, m ref std.scene.host.Boot, running bool = {
  use std.scene.host
  if m.kind == u32 BootClient && m.flags == 0x80000000 then {
    if let grant = m.clipboardgrant then {
      let copies, requests = channel bool 1
      c.copies = Some copies
      c.clipworker = Some (spawn coro publishcopies grant requests)
    } else {
      let code = int m.clientincarnation
      if code >= 0 then host.fail "a clipboard refusal without its error"
      print "compositor: clipboard session refused (" code ")\n"
    }
    return
  }
  if m.kind == u32 BootInput then {
    if let i = m.input then c.input = Some i else host.fail "the Input"
    sentcaret = None
    updatecaret c
    return
  }
  if m.kind == u32 BootTree then {
    if let t = m.memory then {
      inspect c t
      return
    }
    host.fail "the tree object"
  }
  host.attach c.peers m
  routes ()
  updatecaret c
  if running && host.live () == host.CLIENTS then {
    for k in 0..host.CLIENTS {
      if host.clients[k].leaving && !host.clients[k].gone then {
        c.heldboot = c.boot
        break
      }
    }
  }
}

fn inspect c ref Caps, t cap Memory = {
  use std.scene.host
  if let v = map t then {
    if v.len >= host.TREE_SIZE then {
      c.tree = Some std.paint.Mapped { mem = t, bytes = v }
      treeheld = true
      host.dirty = true
      return
    }
  }
  host.fail "the tree object"
}

-- A disconnect revokes every route immediately. A shown hide revokes only
-- grants that preceded that frame.
-- A hidden client's nodes can stay alive. Discard its remaining
-- gesture, including momentum, without retargeting the new space.
-- Keep the tracking ID until lift and the recipient for a final empty
-- report. A hidden node must never regain a stationary finger.
fn forget k int, hiddenframe int = {
  use std.scene std.scene.host
  if scene.selection.owner == k then scene.selection.clear ()
  for d in 0..panels.len {
    for i in 0..scene.TOUCH_SLOTS {
      let finger = ref panels[d].fingers[i]
      if finger.id != 0 && finger.hit.slot == k then finger.hit.node = 0
    }
  }
  for axis in 0..2 {
    let s = ref scrolls[axis]
    if s.hit.node == 0 || s.hit.slot != k then continue
    if scene.store.stretch[s.axis].lifetime == s.hit.lifetime then scene.store.stretch[s.axis] = scene.store.Stretch { }
    s.hit = host.Hit { slot = -1 }
    s.stopped = true
  }
  if target.slot == k then {
    target = host.Hit { slot = -1 }
    told = false
  }
  if grab.slot == k then {
    grab = host.Hit { slot = -1 }
    barheld = false
  }
  if focus.slot == k && (hiddenframe == 0 || grantafter < hiddenframe) then focus = host.Hit { slot = -1 }
}

-- A client's message: its ring, a resource, a present, an info request;
-- or its forwarder's end, which makes a leaving client gone, and says so
-- with the last of the clients one GONE made leaving.
-- The runtime drops a message that does not fit std.scene.host.Up and
-- counts before it is a value (docs/lang.md 3).
fn clientmsg c ref Caps, w ref std.scene.host.Fwd = {
  use std.scene.host
  if host.own >= 0 && !w.end && w.m.kind == u32 std.scene.MsgExitFullscreen && w.gen == host.clients[w.slot].gen && !host.clients[w.slot].gone && !host.clients[w.slot].dropped then {
    let _ = offerpick c { scene = host.clients[w.slot].cell, kind = Restore }
  }
  host.receive c.peers w
  if w.end && host.live () < host.CLIENTS then { if let boot = c.heldboot then c.boot = Some boot }
  routes ()
  updatecaret c
}

fn routes = {
  use std.scene.host
  for k in 0..host.CLIENTS {
    if host.revoked[k] then {
      forget k 0
      host.revoked[k] = false
    }
  }
  if let wanted = host.keyrequest then {
    givekeys wanted
    host.keyrequest = None
  }
  if keyswanted && host.clientof keysto >= 0 then givekeys keysto
}

-- Capture one vertical Option swipe through lift and its entire momentum tail.
-- A stationary contact can last indefinitely. Only unphased wheels use
-- the gap between records to delimit a gesture.
global swipetime u64

global swiped f32
global switched bool
global swiping bool
global swipetail bool
global speed f32

fn velocity previous f32, distance f32, last u64, now u64 -> f32 = {
  let dt = if now > last then f32 (now - last) / 1000000000 else 0
  if dt >= 0.1 then return 0
  if distance == 0 then previous * (1 - dt / 0.1) else (previous * 0.035 + distance) / (0.035 + dt)
}

fn finishswipe c ref Caps, cancel bool = {
  if swiping then {
    mustpick c { kind = (if cancel then AbortSwipe else Lift), delta = swiped, speed = speed }
  }
  swiping = false
  swipetime = 0
}

-- Filter velocity in display units per second at the source timestamps.
-- A pause before lift bleeds off the last flick, even with no events.
-- Preserve unsent distance under backpressure. Lift always delivers it.
fn swipe c ref Caps, r InputRecord, moved f32 -> bool = {
  let phase = r.gesture
  if phase == WHEEL_MOMENTUM then return swipetail
  if phase == WHEEL_BEGIN || phase == 0 && swiping then {
    finishswipe c true
    swipetail = false
  }
  if phase == 0 && swipetime != 0 && (r.time < swipetime || r.time - swipetime > 180000000) then swipetime = 0
  if !swiping && (phase != 0 || swipetime == 0) then {
    if phase == WHEEL_END || phase == WHEEL_CANCEL then return false
    if r.code != 0 || moved == 0 || modifiers != std.scene.MOD_ALT || phase == 0 && home.rail.nspaces == 0 || buttonsheld != 0 || home.dialog () || std.scene.host.chain () then return false
    swiped = 0
    switched = false
    swiping = phase != 0
    swipetail = swiping
    speed = 0
    swipetime = r.time
    panned = arr 2 u64
  }
  let dy = if r.code == 0 then moved else 0
  swiped = swiped + dy
  if !swiping then {
    swipetime = r.time
    if !switched && (swiped <= -64 || swiped >= 64) then {
      let step = if swiped < 0 then NextSpace else PreviousSpace
      if offerpick c { kind = step } then switched = true
    }
    return true
  }
  if dy != 0 || phase == WHEEL_END then speed = velocity speed dy swipetime r.time
  if phase == WHEEL_END || phase == WHEEL_CANCEL then finishswipe c (phase == WHEEL_CANCEL) else if dy != 0 then {
    swipetime = r.time
    if offerpick c { kind = Swipe, delta = swiped } then swiped = 0
  }
  true
}

-- Once the desktop takes an axis, keep it through the tail even across
-- a client boundary. A pause, press or replacement scroll group ends it.
global panned arr 2 u64

global panlife u64

fn pan r InputRecord, picked std.scene.host.Hit, moved f32 -> bool = {
  use std.scene.host std.scene std.scene.store home.rail std.ui
  if home.dialog () || host.chain () || barheld then return false
  let id = ui.find (ui.mix rail.scrollkey 2)
  if rail.fullscreen || rail.transition then return picked.slot == host.own && picked.node == id
  let i = store.nodeof host.own id
  if i < 0 then return false
  let n = ref store.nodes[i]
  if n.n.flags & scene.NODE_SCROLL == 0 || n.n.contentw <= n.n.w then return false
  if panlife != n.lifetime then {
    panned = arr 2 u64
    panlife = n.lifetime
  }
  let last = panned[int r.code]
  if last == 0 || r.time < last || r.time - last > 160000000 then {
    if r.code == 0 then {
      if picked.slot >= 0 || !rail.outside (pointerx - n.cur[store.SX]) pointery then return false
    } else if picked.slot >= 0 && (picked.slot != host.own || picked.node != id) then return false
  }
  panned[int r.code] = r.time
  wheel { slot = host.own, node = id, lifetime = n.lifetime } 1 moved r
  true
}

-- Capture each physical axis independently. The rail can map a vertical
-- gesture to a horizontal scroll. Keep the target through momentum, but
-- stop applying momentum once it meets an edge.
type Scroll = rec
  hit std.scene.host.Hit,
  axis int,
  time u64,
  speed f32,
  stopped bool

global scrolls arr 2 Scroll

fn releasepulls r InputRecord = {
  for a in 0..2 {
    use std.scene.store std.scene
    let s = ref scrolls[a]
    if s.hit.node == 0 then continue
    let i = scene.host.scrollnode s.hit
    let edge = ref store.stretch[s.axis]
    if edge.lifetime != s.hit.lifetime || edge.band.shift == 0 || s.stopped then continue
    if i < 0 then store.stretch[s.axis] = store.Stretch { } else {
      let v = if r.kind == Wheel && r.gesture == WHEEL_END then velocity s.speed 0 s.time r.time else 0
      scene.elastic.release (ref edge.band) v (if s.axis == 0 then store.nodes[i].n.h else store.nodes[i].n.w)
      s.stopped = true
      scene.host.dirty = true
    }
  }
}

-- Only the in-bounds distance goes to the client. Move the content
-- elastically by the excess and unwind that pull before scrolling back.
fn wheel h std.scene.host.Hit, axis int, delta f32, r InputRecord = {
  use std.scene.store std.scene std.scene.host
  let i = host.scrollnode h
  if i < 0 then return
  let cur = store.nodes[i].cur[if axis == 0 then store.SY else store.SX]
  let clip = if axis == 0 then store.nodes[i].n.h else store.nodes[i].n.w
  let content = if axis == 0 then store.nodes[i].n.contenth else store.nodes[i].n.contentw
  if content <= clip then return
  let s = ref scrolls[int r.code]
  if r.gesture != 0 then {
    if s.stopped then return
    s.hit = h
    s.axis = axis
    s.speed = velocity s.speed delta (if s.time == 0 then r.time else s.time) r.time
    s.time = r.time
  }
  let edge = ref store.stretch[axis]
  let shift = if edge.lifetime == h.lifetime then edge.band.shift else 0
  let wanted = cur + delta + shift * scene.elastic.RESISTANCE
  let got = std.paint.low (std.paint.high wanted (clip - content)) 0
  if wanted != got || shift != 0 then {
    edge.lifetime = h.lifetime
    edge.band = scene.elastic.pull (wanted - got) clip
    if r.gesture == WHEEL_MOMENTUM || r.gesture == 0 then {
      scene.elastic.release (ref edge.band) (if r.gesture == 0 then 0 else s.speed) clip
      s.stopped = true
    }
    host.dirty = true
  }
  if got != cur then scrolled h i axis got
  let scale = host.snapshots[host.visible].frame.scale
  if !((store.rail i 0 false scale).span > 0) && !((store.rail i 1 false scale).span > 0) then return
  if !samegroup h barsat then {
    if target.bar != 0 && samegroup target barsat then return
    unbar ()
    barsat = h
    barsat.bar = 0
  }
  store.barshow i
}

-- Scroll group i, which hit h names, is scrolled to got along axis, 0
-- for y: there at once, a frame due, and its client to be told
-- (scrolltell), which the record's handler does once, after: what
-- sends is compiled into each place that calls it.
fn scrolled h std.scene.host.Hit, i int, axis int, got f32 = {
  std.scene.store.scrollto i axis got
  std.scene.host.dirty = true
  scrolltold = h
}

-- The scroll group an input record scrolled, whose client is to hear
-- of it, slot -1 for none.
global scrolltold std.scene.host.Hit = std.scene.host.Hit { slot = -1 }

-- The client of the group the record scrolled is told where it is.
fn scrolltell c ref Caps = {
  use std.scene.store std.scene
  if scrolltold.slot < 0 then return
  let h = scrolltold
  scrolltold = scene.host.Hit { slot = -1 }
  let i = scene.host.scrollnode h
  if i >= 0 then tellinput c h.slot (encode scene.Scrolled { kind = scene.MsgScrolled, node = h.node, scrollx = store.nodes[i].cur[store.SX], scrolly = store.nodes[i].cur[store.SY] })
}

-- ---- Scrollbars (docs/scene.md 3.9) ----

-- The scroll group whose bars show, slot -1 for none: the one the wheel
-- last scrolled or whose bar the pointer came back onto as it went,
-- while the pointer stays on it.
-- Whether the left button holds the bar the grab is of, from its press
-- on the bar to its release, whatever other button is held by then.
-- And where on the thumb that drag holds it, in units from the thumb's
-- start.
global barsat std.scene.host.Hit = std.scene.host.Hit { slot = -1 }

global barheld bool = false
global bargrab f32 = 0

-- Whether two hits are of one node, a bar of it or not.
fn samegroup a std.scene.host.Hit, b std.scene.host.Hit -> bool = a.slot == b.slot && a.node == b.node && a.lifetime == b.lifetime

-- Whether h, the scroll group a pick found, is the group whose bars
-- show or one inside it: the pointer over a list in a list is on the
-- outer one still.
fn onbars h std.scene.host.Hit -> bool = h.slot == barsat.slot && std.scene.host.scrollnode h >= 0 && std.scene.store.inside h.slot barsat.node h.node

-- The bars that show go, and none shows.
fn unbar = {
  use std.scene.host
  if barsat.slot < 0 then return
  let i = host.scrollnode barsat
  if i >= 0 then std.scene.store.barhide i
  barsat = host.Hit { slot = -1 }
  host.dirty = true
}

-- The bars that show, after the pointer or what is under it changed:
-- they go when the pointer is no longer on their group and drags
-- neither, and say which of them the pointer is on and which it drags.
-- A bar that is going still takes the pointer, and the pointer on one
-- shows its group's bars again, in place of any that showed: a person
-- who went past the edge and came back finds the bar they reached for,
-- and one grabbed while it goes stays for its drag.
fn rebar = {
  use std.scene.host std.scene.store
  if target.bar != 0 && !samegroup target barsat && host.scrollnode target >= 0 then {
    unbar ()
    barsat = target
    barsat.bar = 0
    store.barshow (host.scrollnode target)
    host.dirty = true
  }
  if barsat.slot < 0 then return
  let i = host.scrollnode barsat
  if i < 0 then {
    barsat = host.Hit { slot = -1 }
    return
  }
  let held = if barheld && grab.bar != 0 && samegroup grab barsat then grab.bar else 0
  let hot = if target.bar != 0 && samegroup target barsat then target.bar else 0
  if held == 0 && hot == 0 && !onbars (chained (host.pick pointerx pointery 0)) && !onbars (chained (host.pick pointerx pointery 1)) then {
    unbar ()
    return
  }
  if store.barpoint i hot held then host.dirty = true
}

-- A press of the left button on a bar: the thumb is held where the
-- pointer is on it, which scrolls nothing, or by its middle when the
-- press is on the rail beside it, which brings the thumb there.
fn barpress = {
  use std.scene.host std.scene.store
  let i = host.scrollnode grab
  if i < 0 then return
  let axis = grab.bar - 1
  if store.stretch[axis].lifetime == grab.lifetime then {
    store.stretch[axis] = store.Stretch { }
    host.dirty = true
  }
  let r = store.rail i axis true host.snapshots[host.visible].frame.scale
  let p = if axis == 0 then localy grab else localx grab
  if p >= r.place && p < r.place + r.thumb then {
    bargrab = p - r.place
    return
  }
  bargrab = r.thumb / 2
  bardrag ()
}

-- The bar held is dragged to where the pointer is: its group scrolled
-- as far along what it may go as the thumb is along its rail, on whole
-- pixels, but at the rail's end to the end the wheel takes it to, which
-- need be no whole pixel, and never further than the wheel does, by
-- the record's size where the group's is in motion. A thumb with less
-- than a pixel of its rail to go along, a short edge's, scrolls nothing.
fn bardrag = {
  use std.scene.store std.scene std.scene.host std.paint
  let i = host.scrollnode grab
  if i < 0 then return
  let axis = grab.bar - 1
  let scale = host.snapshots[host.visible].frame.scale
  let r = store.rail i axis true scale
  if !(r.span > 0) then return
  let p = if axis == 0 then localy grab else localx grab
  let room = r.span - r.thumb
  if !(room * scale >= 1) then return
  let done = paint.low 1 (paint.high 0 ((p - bargrab - r.start) / room))
  let clip = if axis == 0 then store.nodes[i].n.h else store.nodes[i].n.w
  let content = if axis == 0 then store.nodes[i].n.contenth else store.nodes[i].n.contentw
  let most = paint.high 0 (paint.low r.more (content - clip))
  let got = if done < 1 then -paint.low most (store.snap (done * r.more) scale) else -most
  if got != store.nodes[i].cur[if axis == 0 then store.SY else store.SX] then scrolled grab i axis got
}

-- A wheel record's pixels of the screen as units of the display, at the
-- scale of the frame on screen: a pixel of the wheel moves what it
-- scrolls a pixel, at any scale.
fn wheelunits pixels i32 -> f32 = {
  let scale = std.scene.host.snapshots[std.scene.host.visible].frame.scale
  if scale == 0 then 0 else f32 pixels / scale
}

fn samehit a std.scene.host.Hit, b std.scene.host.Hit -> bool = a.slot == b.slot && a.node == b.node && a.lifetime == b.lifetime && a.bar == b.bar

-- Physical motion and the shown frame both route to the grab or the hit.
fn pointerhit -> std.scene.host.Hit = {
  if grab.slot >= 0 then return grab
  let t0 = cpuTicks ()
  let h = chained (std.scene.host.pick pointerx pointery (-1))
  add hitus (std.scene.host.us (cpuTicks () - t0))
  h
}

-- ---- Surfaces (docs/scene.md 3.9) ----

-- While the frame on screen shows a surface that is open still, a chain
-- is open, and the pointer and the keys are the chain's: a node that is no surface's
-- hears nothing of the pointer over it or of the wheel, a press on one
-- ends the chain and goes to nobody, its release too, and a key pressed
-- is the compositor's, which ends the chain at Escape. A grab taken
-- before the chain showed keeps the pointer until its buttons are up,
-- and a key pressed before it goes on to its program, its release too.

-- Hit h as an open chain leaves it: none when it is no surface's.
fn chained h std.scene.host.Hit -> std.scene.host.Hit = if std.scene.host.chain () && !h.above then std.scene.host.Hit { slot = -1 } else h

-- The chain is ended. Its programs are told, and a frame asked for
-- without it, before the next event is taken (turn).
fn endchain = std.scene.store.endall ()

-- The keys that were pressed while a chain was open, a bit a code: the
-- compositor's until they are up.
global chainkeys arr 12 u64 = arr 12 u64

const KEY_ESC u32 = std.scene.KEY_NAMED + 1

-- True when key record r is the compositor's for a chain: a key
-- pressed while one is open, and its repeats and its release, whether
-- the chain is open still or not.
fn chainkey r InputRecord -> bool = {
  if r.code >= 768 then return false
  let w = int r.code / 64
  let bit = u64 1 << u64 (r.code % 64)
  if r.value == 1 then {
    if std.scene.host.chain () then chainkeys[w] = chainkeys[w] | bit else chainkeys[w] = chainkeys[w] & (0xFFFFFFFFFFFFFFFF ^ bit)
  }
  if chainkeys[w] & bit == 0 then return false
  if r.value == 0 then chainkeys[w] = chainkeys[w] & (0xFFFFFFFFFFFFFFFF ^ bit)
  true
}

fn repoint c ref Caps, h std.scene.host.Hit, time u64, motion bool = {
  let changed = !samehit h target
  if changed then {
    if told then pointer c target std.scene.PointerLeave 0 0 time 0
    target = h
    told = target.slot >= 0 && !target.quiet && target.bar == 0
    if told then pointer c target std.scene.PointerEnter 0 0 time 0
  } else target = h
  if (motion || changed) && told then pointer c target std.scene.PointerMove 0 0 time 0
  restate ()
  rebar ()
}

-- Whether the target's client was told the pointer came onto it: one
-- that is quiet when the pointer comes (std.scene.NODE_QUIET)
-- is not, and then hears nothing of the pointer's moves or its going
-- either, whatever it says by then. One that was told hears of both.
global told bool = false

-- The nodes the scene last showed as hovered and as pressed (docs/scene.md
-- 3.9): the pointer's target, and the grab.
global hovered std.scene.host.Hit = std.scene.host.Hit { slot = -1 }

global pressed std.scene.host.Hit = std.scene.host.Hit { slot = -1 }

-- The scene shows the states the pointer and the buttons now give
-- (std.scene.store.point): each scene that had the node hovered or
-- pressed, or has it now, is told which of its nodes they are. The
-- scene moves their looks, and no client hears of it.
fn restate = {
  if samehit target hovered && samehit grab pressed then return
  let a = hovered.slot
  let b = pressed.slot
  hovered = target
  pressed = grab
  pointat a
  if b != a then pointat b
  if hovered.slot != a && hovered.slot != b then pointat hovered.slot
  if pressed.slot != a && pressed.slot != b && pressed.slot != hovered.slot then pointat pressed.slot
}

-- Scene k is told the node of its the pointer is on and the one a
-- button holds, none for one that is no longer that node. A frame is
-- due when something looks other than it did.
fn pointat k int = {
  use std.scene.host
  if k < 0 then return
  let h = if hovered.slot == k && host.hitnode hovered >= 0 then hovered.node else 0
  let p = if pressed.slot == k && host.hitnode pressed >= 0 then pressed.node else 0
  if std.scene.store.point k h p then host.dirty = true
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
  if r.code >= u32 scaledown.len then return false
  let physical = int r.code
  if r.value == 1 then {
    scaledown[physical] = 0
    if modifiers & std.scene.MOD_META == 0 then return false
    if r.logical == 61 || r.logical == 43 then scaledown[physical] = 1 else if r.logical == 45 then scaledown[physical] = -1
  }
  let step = scaledown[physical]
  if step == 0 then return false
  if r.value == 0 then {
    scaledown[physical] = 0
    return true
  }
  if modifiers & std.scene.MOD_META == 0 then return true
  let to = if step > 0 then std.scene.host.min (halves + 1) HALVES_MAX else std.scene.host.max (halves - 1) HALVES_MIN
  if to != halves then rescale c to
  true
}

-- Shortcuts and the map own presses through release. A key already
-- down when the map opened still owes its client a release.
type RailPress = rec held bool, action home.rail.Shortcut

global railheld arr 768 RailPress

-- A modifier pressed mid-repeat must not turn typing into a command.
fn railkey c ref Caps, r InputRecord -> bool = {
  use home.rail std.scene
  let press = ref railheld[int r.code]
  let action = rail.shortcut r.logical modifiers
  if r.value == 0 then {
    let held = press.held
    press.held = false
    return held
  }
  if r.value == 1 then {
    press.held = action != rail.Unbound || rail.overview ()
    press.action = action
    if action == rail.Unbound then return press.held
  } else if !press.held || press.action != action || action != rail.Step && action != rail.Browse then {
    return press.held || action != rail.Unbound || rail.overview ()
  }
  tellinput c scene.host.own (encode scene.Key { kind = scene.MsgKey, code = r.code, value = scene.KeyDown, modifiers = modifiers, logical = r.logical })
  true
}

-- When the last record of the Input came: the time of a pointer message
-- the compositor sends for a reason of its own, the tiles having moved
-- under a pointer that did not.
global lastinput u64 = 0

-- The display at another scale: its size in units anew, every client
-- whose tile changed told (retile), the pointer where it is on the
-- screen, in units, and the frame drawn again. On both paths the tree's
-- picture always has one pixel per unit.
fn rescale c ref Caps, to int = {
  use std.scene.host
  halves = to
  layout ()
  print "compositor: the scale is " (halves / 2) "." (halves % 2 * 5) ": the display is " host.mode.w "x" host.mode.h "\n"
  host.dirty = true
  host.retile c.peers
  if treeheld && !fits () then {
    print "compositor: a display of " host.mode.w "x" host.mode.h " is more than a picture holds: no picture of it\n"
    nopicture c
  }
}

-- The pointer in units of the frame on screen: Bedrock says it in the
-- Display's pixels, and a frame says how many of its units one is.
-- Snap once in raster space. The arrow, the hit test and a captured
-- control all use the scale of the frame they refer to. At the far
-- edge the last reachable hotspot is the final pixel, never past it.
fn coordinate pos f32, units f32, scale f32, extent int -> f32 = {
  if !(scale > 0) then return 0
  let last = int (f32 extent * units * scale + 0.5) - 1
  let px = int (pos * units * scale + 0.5)
  f32 (if px > last then last else px) / scale
}

fn mapinput = {
  let f = ref std.scene.host.snapshots[std.scene.host.visible]
  pointerx = coordinate rawx f.frame.ux f.frame.scale displayw
  pointery = coordinate rawy f.frame.uy f.frame.scale displayh
}

fn localx h std.scene.host.Hit -> f32 = coordinate rawx h.ux h.scale displayw - h.ox
fn localy h std.scene.host.Hit -> f32 = coordinate rawy h.uy h.scale displayh - h.oy

fn pointer c ref Caps, h std.scene.host.Hit, what std.scene.PointerAction, button u32, value f32, time u64, flags u32 = {
  if h.slot < 0 || h.bar != 0 then return
  tellinput c h.slot (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = h.node, button = button, x = localx h, y = localy h, value = value, buttons = buttonsheld, time = time, flags = flags })
}

-- Each physical key holds its logical modifier until that key goes up.
-- Recount only when a modifier changes; ordinary typing takes the fast return.
fn modifier code u32, logical u32, down bool = {
  use std.scene
  let key = if !down || logical < scene.KEY_NAMED then u32 0 else match logical - scene.KEY_NAMED {
    42 => scene.MOD_SHIFT
    54 => scene.MOD_SHIFT
    29 => scene.MOD_CTRL
    97 => scene.MOD_CTRL
    56 => scene.MOD_ALT
    100 => scene.MOD_ALT
    125 => scene.MOD_META
    126 => scene.MOD_META
    _ => u32 0
  }
  if u32 heldmods[int code] == key then return
  heldmods[int code] = byte key
  var all = u32 0
  for held in heldmods { all = all | u32 held }
  modifiers = all
}

global heldmods arr 768 byte

-- The input method addresses one displayed field by a host generation.
-- A client generation alone cannot distinguish two clients' first fields.
type InputCaret = rec
  generation u32,
  field std.scene.InputKind,
  x f32,
  y f32,
  w f32,
  h f32

type InputTarget = rec
  slot int,
  client int,
  node u32,
  generation u32,
  lifetime u64

global inputtarget InputTarget = InputTarget { slot = -1 }
global inputcaret InputCaret
global sentcaret opt InputCaret
global caretrow int = -1
global composing bool

-- Return the caret clipped to the shown field in top-left display fractions.
-- Try the row from the previous frame first. A scrolling or moving field
-- often stays at the same place in the traversal.
fn showncaret f ref std.scene.host.Snapshot, k int -> InputTarget, InputCaret = {
  use std.scene.host std.paint
  let none = InputTarget { slot = -1 }
  if home.rail.overview () || !host.onscreen f k then return none, InputCaret { }
  let a = host.clients[k].caret
  if a.field == std.scene.NoInput || host.chainin f then return none, InputCaret { }
  if caretrow < 0 || caretrow >= f.frame.drawn || f.frame.rows[caretrow].slot != k || f.frame.rows[caretrow].tree.node.id != a.node then {
    caretrow = -1
    for i in 0..f.frame.drawn {
      let r = ref f.frame.rows[i]
      if r.slot == k && r.tree.node.id == a.node && r.tree.bar == 0 then {
        caretrow = i
        break
      }
    }
  }
  if caretrow < 0 then return none, InputCaret { }
  let r = ref f.frame.rows[caretrow]
  let t = ref r.tree
  if t.bar != 0 || t.node.flags & std.scene.NODE_INPUT == 0 then return none, InputCaret { }
  let width = f.frame.ux * f32 displayw
  let height = f.frame.uy * f32 displayh
  let x0 = paint.high 0 (paint.high t.visx (t.x + a.x))
  let y0 = paint.high 0 (paint.high t.visy (t.y + a.y))
  let x1 = paint.low width (paint.low (t.visx + t.visw) (t.x + a.x + a.w))
  let y1 = paint.low height (paint.low (t.visy + t.vish) (t.y + a.y + a.h))
  if x1 <= x0 || y1 <= y0 then return none, InputCaret { }
  InputTarget { k, host.clients[k].gen, a.node, a.generation, r.lifetime }, InputCaret { field = a.field, x = x0 / width, y = y0 / height, w = (x1 - x0) / width, h = (y1 - y0) / height }
}

fn updatecaret c ref Caps = {
  use std.scene.host std.scene
  let next, box = showncaret host.snapshots[host.visible] focus.slot
  let old = inputtarget
  var generation = inputcaret.generation
  if next.slot != old.slot || next.client != old.client || next.node != old.node || next.generation != old.generation || next.lifetime != old.lifetime || box.field != inputcaret.field then {
    if composing && old.slot >= 0 && old.client == host.clients[old.slot].gen && !host.clients[old.slot].gone then {
      tellinput c old.slot (encode scene.Composition { kind = scene.MsgComposition, node = old.node, generation = old.generation, action = scene.CancelMark })
    }
    composing = false
    generation = generation + 1
    if generation == 0 then generation = 1
  }
  inputtarget = next
  inputcaret = box
  inputcaret.generation = generation
  if generation == 0 then return
  if let sent = sentcaret then {
    if sent.generation == generation && sent.field == box.field && sent.x == box.x && sent.y == box.y && sent.w == box.w && sent.h == box.h then return
  }
  if let device = c.input then {
    if std.input.caret device generation (u32 box.field) box.x box.y box.w box.h then sentcaret = Some inputcaret
    c.input = Some device
  }
}

-- Native marks carry the generation the host saw. The client receives
-- only its own field identifier and generation.
fn sendcomposition c ref Caps, generation u32, m std.scene.Composition = {
  use std.scene std.scene.selection
  if inputtarget.slot < 0 || generation != 0 && generation != inputcaret.generation then return
  if inputcaret.field != scene.TextInput && inputcaret.field != scene.MultiInput then return
  var event = m
  event.kind = scene.MsgComposition
  event.node = inputtarget.node
  event.generation = inputtarget.generation
  if event.action != scene.CancelMark && selection.owner >= 0 then {
    if selection.anchor != selection.head then scene.host.dirty = true
    selection.clear ()
  }
  tellinput c inputtarget.slot (encode event)
  composing = event.action == scene.Mark
}

-- A four-finger stroke belongs to Home even over a fullscreen
-- client. Send at most one command until all contacts lift.
global skytravel f32

global skytracking bool

fn skygesture c ref Caps, r InputRecord = {
  if r.gesture == WHEEL_BEGIN then {
    skytravel = 0
    skytracking = std.scene.host.own >= 0 && buttonsheld == 0 && !home.dialog () && !std.scene.host.chain ()
  }
  if r.gesture == WHEEL_CANCEL then skytracking = false
  if !skytracking then return
  skytravel = skytravel + wheelunits r.value
  if r.gesture == WHEEL_END then skytracking = false
  if skytravel > -48 && skytravel < 48 then return
  skytracking = false
  if skytravel < 0 && !home.rail.overview () || skytravel > 0 && home.rail.mapping then {
    mustpick c { kind = (if skytravel < 0 then SkyOpen else SkyDismiss) }
  }
}

-- A finger belongs to the displayed target where it landed. Keep the
-- tracking ID even for a miss so sliding onto a window never presses it.
type Finger = rec id u32, gen int, hit std.scene.host.Hit

type Panel = rec fingers arr std.scene.TOUCH_SLOTS Finger, direct bool

global panels arr 9 Panel

fn takefocus c ref Caps, h std.scene.host.Hit = {
  use std.scene.host
  focus = h
  if h.slot != host.home then { let _ = offerpick c { scene = host.cellof h, kind = Press } }
  grantafter = -1
  keyswanted = false
}

type TouchBatch = rec first std.scene.host.Hit, recipients arr std.scene.host.CLIENTS bool, began u32

-- Retire a capture on a lift, a new tracking ID or a change of owner.
-- The old client gets an empty snapshot on its last lift. A client
-- that inherited its slot gets nothing.
-- Replacing every tracking ID in a single report starts a new gesture.
fn touchframe panel ref Panel, samples TouchSamples -> TouchBatch = {
  use std.scene.host
  let frame = ref host.snapshots[host.visible]
  var batch = TouchBatch { first = host.Hit { slot = -1 } }
  var continued = false
  for i in 0..std.scene.TOUCH_SLOTS {
    let p = samples.points[i]
    let finger = ref panel.fingers[i]
    if finger.id != 0 && finger.hit.slot >= 0 then {
      let k = finger.hit.slot
      if host.clients[k].gen != finger.gen then finger.hit.slot = -1 else {
        batch.recipients[k] = true
        if !host.onscreen frame k || host.hitnode finger.hit < 0 then finger.hit.slot = -1
      }
    }
    let fresh = p.id != finger.id
    finger.id = p.id
    if p.id == 0 then continue
    if fresh then {
      let x = coordinate (f32 p.x) frame.frame.ux frame.frame.scale displayw
      let y = coordinate (f32 p.y) frame.frame.uy frame.frame.scale displayh
      let h = chained (host.pick x y (-1))
      finger.hit.slot = -1
      if !h.touch || host.hitnode h < 0 then continue
      finger.hit = h
      finger.gen = host.clients[h.slot].gen
      batch.recipients[h.slot] = true
      batch.began = batch.began | u32 1 << u32 i
      if batch.first.slot < 0 then batch.first = h
    } else {
      continued = true
      if finger.hit.slot >= 0 then finger.hit = host.relocate frame finger.hit
    }
  }
  if continued then batch.first.slot = -1 else panel.direct = batch.first.slot >= 0
  batch
}

-- One message per client. Never pass another client's coordinates
-- or the panel's tracking IDs to a scene.
fn touchmessage panel ref Panel, samples TouchSamples, k int, began u32 -> std.scene.Touches = {
  var msg = std.scene.Touches { kind = std.scene.MsgTouches }
  for i in 0..std.scene.TOUCH_SLOTS {
    let finger = ref panel.fingers[i]
    let h = finger.hit
    if finger.id == 0 || h.slot != k then continue
    let p = samples.points[i]
    msg.active = msg.active | u32 1 << u32 i
    msg.points[i] = std.scene.Touch { h.node, coordinate (f32 p.x) h.ux h.scale displayw - h.ox, coordinate (f32 p.y) h.uy h.scale displayh - h.oy }
  }
  msg.began = msg.active & began
  msg
}

fn touches c ref Caps, r InputRecord = {
  let samples = try decode TouchSamples (inputpayload r)
  let panel = ref panels[int r.code]
  let batch = touchframe panel samples
  if batch.first.slot >= 0 then {
    use std.scene.selection
    if selection.anchor != selection.head then std.scene.host.dirty = true
    selection.clear ()
    takefocus c batch.first
    updatecaret c
  }
  for k in 0..std.scene.host.CLIENTS {
    if !batch.recipients[k] then continue
    var msg = touchmessage panel samples k batch.began
    msg.device = r.code
    msg.time = r.time
    tellinput c k (encode msg)
  }
}

-- A record from the Input: the pointer moved, so the cursor and the
-- target follow; a button makes the target the grab and the focus; a key
-- goes to the focus; the wheel to the target.
-- A coalesced move may arrive after a newer queued button or wheel.
fn oninput c ref Caps, r InputRecord = {
  let pointing = r.kind == Move || r.kind == Button || r.kind == Wheel || r.kind == Touch
  if pointing && r.time >= pointertime then {
    pointertime = r.time
    let show = r.kind != Touch && r.logical == 0
    if show != cursorshown then {
      cursorshown = show
      movedcursor = true
      if inputdirtyns == 0 then inputdirtyns = r.time
    }
  }
  if r.kind == Touch then return touches c r
  if r.kind == Wheel && r.code == WHEEL_SKY then return skygesture c r
  if pointing && r.logical > POINTER_TOUCH && panels[int (r.logical - POINTER_TOUCH)].direct then return
  if r.kind == Button || r.kind == Wheel && (r.gesture == WHEEL_BEGIN || r.gesture == 0) then {
    releasepulls r
    scrolls = arr 2 Scroll
    if r.kind == Wheel && r.gesture == WHEEL_BEGIN then panned = arr 2 u64
  }
  input c r
  if r.kind == Wheel && (r.gesture == WHEEL_END || r.gesture == WHEEL_CANCEL) then releasepulls r
  if r.kind == Button then updatecaret c
  scrolltell c
}

-- oninput's record, but for telling a client of a scroll.
-- An unmodified selection owns the copy chord from its Meta down through
-- release. Other chords still carry the physical modifier state on the key.
-- Let the local shell follow presses inside embedded scenes.
-- The local title bars follow Alt even while a client has the keys.
-- Control-Escape always belongs to Home, even over a menu or dialog.
-- A third finger addresses the rail even over a nested scroller.
-- Normalize before indexing the two physical wheel axes.
fn input c ref Caps, r InputRecord = {
  use std.scene.host std.scene std.scene.selection home.rail
  lastinput = r.time
  inputrecords = inputrecords + 1
  if r.kind == Composition then {
    if rail.overview () then return
    let action = if r.code == 0 then scene.Mark else if r.code == 1 then scene.Decide else scene.CancelMark
    sendcomposition c r.gesture { kind = scene.MsgComposition, action = action, start = r.start, end = r.end, before = r.logical, textsize = r.textsize, text = inputpayload r }
    return
  }
  let x = f32 r.x + f32 r.start / 65536
  let y = f32 r.y + f32 r.end / 65536
  let oldx = pointerx
  let oldy = pointery
  rawx = x
  rawy = y
  mapinput ()
  if pointerx != oldx || pointery != oldy then {
    movedcursor = true
    if selection.dragging then host.dirty = true
    if inputdirtyns == 0 then inputdirtyns = r.time
  }
  if r.kind == Move then {
    if selection.dragging then {
      selection.move host.snapshots[host.visible].frame pointerx pointery
      return
    }
    if barheld then bardrag ()
    repoint c (pointerhit ()) r.time true
    return
  }
  if r.kind == Button then {
    finishswipe c true
    panned = arr 2 u64
    if r.code == BUTTON_RIGHT && rail.overview () && buttonsheld == 0 then {
      if r.value != 0 then { let _ = offerpick c { kind = SkyMenu, x = pointerx, y = pointery } }
      return
    }
    if r.code < scene.BUTTON_LEFT || r.code > BUTTON_RIGHT then host.fail "a button that is not one"
    if r.value != 0 then {
      heldwritten = (if buttonsheld == 0 then 0 else heldwritten) | r.gesture
      let frame = ref host.snapshots[host.visible]
      if selection.anchor != selection.head then host.dirty = true
      if buttonsheld == 0 && grab.slot < 0 && r.code == scene.BUTTON_LEFT then {
        let j = scene.store.pick frame.frame pointerx pointery scene.store.PICK_SELECT
        if j >= 0 && host.onscreen frame frame.frame.rows[j].slot && (!host.chain () || j >= frame.frame.above) && selection.start frame.frame j pointerx pointery r.time then {
          if selection.anchor != selection.head then host.dirty = true
          buttonsheld = buttonsheld | u32 1 << r.code
          return
        }
      }
      selection.clear ()
      buttonsheld = buttonsheld | u32 1 << r.code
      let free = grab.slot < 0
      if free then {
        buttonstold = 0
        grab = host.pick pointerx pointery (-1)
        if host.chain () && !grab.above then {
          grab = host.Hit { slot = -1 }
          endchain ()
        }
        repoint c grab r.time false
      }
      if grab.slot >= 0 && grab.bar == 0 then { takefocus c grab }
      if free && grab.bar != 0 && r.code == scene.BUTTON_LEFT then {
        barheld = true
        barpress ()
      }
      if grab.slot >= 0 then buttonstold = buttonstold | u32 1 << r.code
      pointer c grab scene.PointerDown r.code 0 r.time heldwritten
      restate ()
      rebar ()
    } else {
      buttonsheld = buttonsheld & (0xFFFFFFFF ^ u32 1 << r.code)
      if r.code == scene.BUTTON_LEFT && selection.dragging then {
        let before = selection.head
        selection.move host.snapshots[host.visible].frame pointerx pointery
        selection.dragging = false
        if before != selection.head then host.dirty = true
        return
      }
      if r.code == scene.BUTTON_LEFT then barheld = false
      heldwritten = heldwritten | r.gesture
      if buttonstold & u32 1 << r.code != 0 then pointer c grab scene.PointerUp r.code 0 r.time heldwritten
      buttonstold = buttonstold & (0xFFFFFFFF ^ u32 1 << r.code)
      if buttonsheld == 0 then {
        grab = host.Hit { slot = -1 }
        repoint c (pointerhit ()) r.time false
      } else rebar ()
    }
    return
  }
  if r.kind == Wheel then {
    if r.code == WHEEL_PAN then {
      if host.own < 0 || rail.overview () || buttonsheld != 0 || r.value == 0 then return
      var horizontal = r
      horizontal.code = 1
      let _ = pan horizontal { slot = -1 } (wheelunits r.value)
      if host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    if r.code > 1 then host.fail "a wheel of no axis"
    let moved = wheelunits r.value
    if rail.overview () then {
      if swiping then finishswipe c true
      if moved != 0 then {
        let _ = offerpick c { kind = (if r.code == 0 then SkyVertical else SkyHorizontal), x = pointerx, y = pointery, delta = moved }
      }
      return
    }
    if host.own >= 0 && swipe c r moved then return
    if moved == 0 then return
    let held = scrolls[int r.code]
    if held.stopped then return
    if held.hit.node != 0 then {
      if (chained held.hit).slot >= 0 then wheel held.hit held.axis moved r
      if host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    let sc = chained (host.pick pointerx pointery (int r.code))
    let panning = host.own >= 0 && pan r sc moved
    if panning || sc.slot >= 0 then {
      if !panning then wheel sc (int r.code) moved r
      if host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    let h = if grab.slot >= 0 then grab else chained (host.pick pointerx pointery (-1))
    pointer c h scene.PointerWheel r.code moved r.time 0
    return
  }
  if r.kind == Key then {
    let before = modifiers
    modifier r.code r.logical (r.value != 0)
    if host.own >= 0 && (before ^ modifiers) & scene.MOD_ALT != 0 then {
      tellinput c host.own (encode scene.Key { kind = scene.MsgKey, value = scene.KeyModifiers, modifiers = modifiers })
    }
    if copymeta[int r.code] then {
      if r.value == 0 then copymeta[int r.code] = false
      return
    }
    let shown = ref host.snapshots[host.visible]
    if r.value == 1 && u32 heldmods[int r.code] == scene.MOD_META && selection.permitted shown.frame (host.chain ()) then {
      copymeta[int r.code] = true
      return
    }
    if copycode == r.code && copyheld then {
      if r.value == 0 then copyheld = false
      return
    }
    if r.value == 1 && r.logical == 99 && modifiers == scene.MOD_META && selection.permitted shown.frame (host.chain ()) && host.onscreen shown selection.owner then {
      copycode = r.code
      copyheld = true
      if let tx = c.copies then {
        c.copies = Some (clone tx)
        let bytes = selection.bytes ()
        copysize = bytes.len
        for i in 0..copysize { copybytes[i] = bytes[i] }
        select {
          send tx true _ => { }
          default => { }
        }
      }
      return
    }
    if scalekey c r then return
    if rail.fullscreen && !rail.overview () && modifiers == scene.MOD_CTRL && r.logical == KEY_ESC && r.value == 1 then {
      if host.chain () then endchain ()
      railheld[int r.code] = RailPress { held = true }
      mustpick c { kind = RestoreActive }
      return
    }
    if chainkey r then {
      if r.value == 1 && r.logical == KEY_ESC then endchain ()
      return
    }
    if host.own >= 0 && railkey c r then return
    if !host.onscreen host.snapshots[host.visible] focus.slot then return
    if host.own >= 0 && focus.slot != host.own && r.value == 1 && heldmods[int r.code] == 0 then {
      let _ = offerpick c { scene = host.cellof focus, kind = Typing }
    }
    if selection.owner >= 0 && host.clients[focus.slot].caret.field != scene.NoInput then {
      if selection.anchor != selection.head then host.dirty = true
      selection.clear ()
    }
    let action = if r.value == 0 then scene.KeyUp else if r.value == 1 then scene.KeyDown else scene.KeyRepeat
    tellinput c focus.slot (encode scene.Key { kind = scene.MsgKey, node = focus.node, code = r.code, value = action, modifiers = modifiers, gesture = r.gesture, time = r.time, logical = r.logical, textsize = r.textsize, text = r.text })
    return
  }
  host.fail "an input record of no kind"
}

-- ---- Frames ----

-- A late frame for an old client cannot revoke a replacement's routes.
fn hiddenroutes previous ref std.scene.host.Snapshot, displayed ref std.scene.host.Snapshot = {
  for k in 0..std.scene.host.CLIENTS {
    if std.scene.host.onscreen previous k && !displayed.showing[k] then forget k displayed.frame.id
  }
}

-- When the Display last showed a frame, 0 before it has shown one, and
-- what the clock and the cell's counter said when that was heard: the
-- counter, a register, then tells the time since without a call to Bedrock.
global lastshown u64 = 0

global heardns u64 = 0
global heardticks int = 0

-- The tick of the Display that a frame drawn now is shown at, by which a
-- motion's time is counted (std.scene.store.advance): the Display's
-- ticks are a period apart from the frame it last showed, and this is
-- the first of them after now. So a frame drawn as soon as the last one
-- was shown is a tick after it, and one drawn late, or after a rest, as
-- many as went by. Before a frame was shown, the counter's own periods.
fn displaytick -> u64 = {
  let period = std.scene.host.mode.period
  let since = sincens heardticks
  if lastshown == 0 then return since / period + 1
  let now = heardns + since
  if now < lastshown then return (lastshown + period / 2) / period + 1
  let ticks = (now - lastshown + period - 1) / period
  (lastshown + period / 2) / period + (if ticks == 0 then 1 else ticks)
}

-- The nanoseconds since the cell's counter read ticks: the whole seconds
-- and the rest apart, so that no product passes what an int holds
-- however long the compositor rested.
fn sincens ticks int -> u64 = {
  let d = cpuTicks () - ticks
  let hz = cpuHz ()
  if d <= 0 then return 0
  u64 (d / hz * 1000000000 + d % hz * 1000000000 / hz)
}

-- The window's tick that a frame drawn now is shown at: the one after
-- the last tick heard, or, after a rest, as many on as periods went by
-- since it was heard, which is how the window counts them. So a motion
-- put after a rest starts at the tick its first frame is shown at, not
-- at the one the rest began with.
global tickheard int = 0

fn windowtick last u64 -> u64 = {
  let period = std.scene.host.mode.period
  let ticks = (sincens tickheard + period - 1) / period
  last + (if ticks == 0 then 1 else ticks)
}

-- The frame in flight is on screen: every client whose present it holds
-- hears.
-- The cursor can reach the screen before the local UI submits a frame.
-- Wait for a shown snapshot that acknowledges its own presentation.
fn onframe c ref Caps, f std.scene.host.Shown = {
  use std.scene.host std.scene
  let now = u64 (monotime ())
  lastshown = f.when
  heardns = now
  heardticks = cpuTicks ()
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
  let previous = ref host.snapshots[host.visible]
  host.visible = scene.store.composited % 2
  let displayed = ref host.snapshots[host.visible]
  scene.selection.displayed displayed.frame
  hiddenroutes previous displayed
  updatecaret c
  mapinput ()
  if pointertime != 0 && !scene.selection.dragging then {
    let before = target
    if grab.slot >= 0 then grab = host.relocate displayed grab
    let h = pointerhit ()
    if target.slot >= 0 && !samehit target h then target = host.relocate displayed target
    repoint c h lastinput (localx before != localx h || localy before != localy h)
  }
  if !same then {
    if let t = c.tree then {
      treewrite t.bytes displayed
      if waved && captured >= changed && captured != 0 && load u64 t.bytes host.PICTURE == u64 captured then {
        captured = displayed.frame.id
        store t.bytes host.PICTURE (u64 captured)
      }
      c.tree = Some t
    }
  }
  if !c.announced && (host.own < 0 || displayed.ack[host.own].present) then {
    c.announced = true
    let _ = send c.ready host.Boot { }
  }
  host.shown c.peers displayed f (u64 framecompositens)
}

-- What follows a present of frame composited: how long the input it
-- shows took to it, the tree for the inspector, the frame in flight and
-- the clients whose present it holds; t0 to t1 is what it took to draw.
fn composite c ref Caps, t0 int, t1 int = {
  use std.scene.store std.scene.host
  if inputdirtyns != 0 then {
    let now = u64 (monotime ())
    add inputpresentus (if now > inputdirtyns then int ((now - inputdirtyns) / 1000) else 0)
  }
  inflight = true
  frameinputns = inputdirtyns
  inputdirtyns = 0
  host.dirty = store.stillmoving != store.effects
  waving = store.effects != 0
  let took = host.us (t1 - t0)
  framecompositens = (t1 - t0) * 1000000000 / cpuHz ()
  add compositeus took
  if store.composited <= REPORTED then print "compositor: frame " store.composited " composited in " took " us\n"
}

-- Invalidate the old frame before changing dimensions. The nonzero width
-- tells the gateway to wait for HDR even before the first SDR present.
fn beginpicture c ref Caps, w u32, h u32 = {
  if let t = c.tree then {
    use std.scene.host
    store t.bytes host.PICTURE (u64 0)
    store t.bytes host.PICTURE host.Picture { w = w, h = h, pitch = std.paint.sdr.pitchof w }
    c.tree = Some t
  }
}

-- Publish the frame number after every row of that frame is in the tree.
fn takepicture c ref Caps, g ref std.wgpu.Gpu, kind gpu.TargetKind, id int = {
  if let t = c.tree then {
    use std.scene.host
    let target = gpu.targets[int (u32 kind)]
    if !std.paint.sdr.capture g target t.bytes[host.PICTURE_ROWS..host.PICTURE_ROWS + int target.pitch * int target.h] then host.fail "the frame was not read back"
    store t.bytes host.PICTURE (u64 id)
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
fn fits -> bool = int (std.paint.sdr.pitchof std.scene.host.mode.w) * int std.scene.host.mode.h <= std.scene.host.PICTURE_MAX

-- No picture: the inspector's shot is the Display's again.
fn nopicture c ref Caps = {
  if let t = c.tree then {
    store t.bytes std.scene.host.PICTURE std.scene.host.Picture { }
    c.tree = Some t
  }
}

-- ---- The tree for the inspector (docs/m6.md 6) ----

-- A pending frame can outlive another input event. Keep the inspector's
-- cursor, targets, buttons and modifiers with the pixels of that frame.
global headers arr 2 std.scene.host.TreeHeader

fn routingheader f ref std.scene.host.Snapshot -> std.scene.host.TreeHeader = {
  use std.scene.host
  let none = host.Hit { slot = -1 }
  let keys = if host.onscreen f focus.slot then focus else none
  let held = if host.onscreen f grab.slot then grab else none
  let under = if f.cursor then host.pickframe f (f.px / f.zoom) (f.py / f.zoom) (-1) else none
  let over = if held.slot >= 0 then held else if host.chainin f && !under.above then none else under
  host.TreeHeader { w = f.w, h = f.h, tiles = f.tiles, clients = f.clients, pointerx = f.px, pointery = f.py, cursorshown = (if f.cursor then 1 else 0), buttons = buttonsheld, modifiers = modifiers, undercell = host.cellof over, undernode = over.node, focuscell = host.cellof keys, focusnode = keys.node, grabcell = host.cellof held, grabnode = held.node }
}

-- The scene into the tree object: the frame
-- zeroed while the records are written, every node of every live client
-- in the renderer's order with its origin and its visible part on the
-- display, the frame as the trailer, then the frame in the header; store
-- puts a barrier before each, since the reader is another cell. With a
-- home, the clients it does not show come after its tree, each node not
-- visible and of no tile (TREE_NO_TILE).
fn treewrite v view byte, f ref std.scene.host.Snapshot = {
  use std.scene.host
  let t0 = cpuTicks ()
  store v 0 (u64 0)
  let count = host.min f.frame.rows.len host.TREE_NODES_MAX
  for i in 0..count {
    var row = f.frame.rows[i].tree
    if f.zoom != 1 then {
      row.x = row.x * f.zoom
      row.y = row.y * f.zoom
      row.visx = row.visx * f.zoom
      row.visy = row.visy * f.zoom
      row.visw = row.visw * f.zoom
      row.vish = row.vish * f.zoom
      row.node.w = row.node.w * f.zoom
      row.node.h = row.node.h * f.zoom
      row.scrollx = row.scrollx * f.zoom
      row.scrolly = row.scrolly * f.zoom
    }
    store v (host.TREE_HEADER_BYTES + i * host.TREE_NODE_BYTES) row
  }
  store v (host.TREE_HEADER_BYTES + count * host.TREE_NODE_BYTES) (u64 f.frame.id)
  let took = host.us (cpuTicks () - t0)
  var header = headers[f.frame.id % 2]
  header.count = u32 count
  header.truncated = if count < f.frame.rows.len then 1 else 0
  header.writeus = u32 took
  store v 0 header
  store v 0 (u64 f.frame.id)
  add treeus took
}

-- The run's numbers, in one line. Input to screen ends where the frame
-- is known to be shown: at the Display's frame event, and on the
-- window's surface at the tick after the frame's present, which is not
-- the glass (docs/m7.md 7). Input to its frame's present ends where the
-- frame left this cell, on either path: from there to the glass is
-- vzrun's to say.
fn summary = {
  print "compositor: " std.scene.store.composited " frames from " std.scene.host.seen " clients, all gone; composites: min " compositeus.min ", mean " (mean compositeus) ", max " compositeus.max " us; turns after a vblank: min " turnus.min ", mean " (mean turnus) ", max " turnus.max " us (under 0.5, 1, 2, 4 ms and from 4: "
  print turnbins[0] ", " turnbins[1] ", " turnbins[2] ", " turnbins[3] ", " turnbins[4] "); " std.scene.host.refusals " refusals, " std.scene.store.resourcesheld " resources, " inputrecords " input records, " inputsent " pointer and key messages, " inputlost " lost to full queues; "
  print "hit tests: min " hitus.min ", mean " (mean hitus) ", max " hitus.max " us over " hitus.n "; input to screen: min " inputscreenus.min ", mean " (mean inputscreenus) ", max " inputscreenus.max " us over " inputscreenus.n "; input to its frame's present: min " inputpresentus.min ", mean " (mean inputpresentus) ", max " inputpresentus.max " us over " inputpresentus.n
  if treeus.n != 0 then print "; tree: min " treeus.min ", mean " (mean treeus) ", max " treeus.max " us over " treeus.n " writes"
  if captureus.n != 0 then print "; pictures: min " captureus.min ", mean " (mean captureus) ", max " captureus.max " us over " captureus.n
  print "\n"
}

-- The kit assets are required. A replacement preview can
-- fall back to its file icon if its mapping does not fit.
fn install peers ref std.scene.host.PeerCaps, a std.scene.Resource, object cap Memory -> bool = {
  let r = std.scene.store.Resource { kind = u32 a.kind, w = a.w, h = a.h, format = a.format, size = a.size, hash = a.hash }
  if let bytes = map object then {
    std.scene.host.hold peers 0 r std.paint.Mapped { object, bytes }
    return true
  }
  false
}

-- Local commands originate from Home's own UI coroutine.
-- The local command channel carries no Memory gifts. Install the
-- new image before the layout that names it and release the old
-- name once the nodes no longer refer to it.
-- Home also describes its windows to handle input. An empty diff
-- is already on screen. Release the description without a GPU frame.
-- A drop can reveal a slot beyond the edge of the viewport.
-- Settle the scroll and the tile together, with the same curve.
fn localcommand c ref Caps, m std.scene.Msg = {
  use std.scene.host std.scene
  let cmd = try decode scene.Up m
  if cmd.kind == scene.MsgPresent then {
    use std.scene.store std.ui home.rail
    for i in 0..ui.assets.len { try install c.peers ui.assets[i].desc (clone ui.assets[i].object) }
    let previous = c.image
    select {
      recv c.images update => if let asset = update then {
        let a = asset.desc
        c.image = None
        if store.resourceof 0 a.hash < 0 && host.resourcecaps < store.RESOURCES && host.clients[0].held + a.size <= store.RESOURCE_SIZE_MAX then {
          let _ = install c.peers a (clone asset.object)
        }
        if store.resourceof 0 a.hash >= 0 then c.image = Some a.hash
      }
      default => { }
    }
    let zoomed = host.zoom != rail.zoom
    host.zoom = rail.zoom
    let settling = if rail.dropping || rail.revealing then ui.find (ui.mix rail.scrollkey 2) else u32 0
    ui.changes { remove id node bytes =>
      var n = node
      if id == settling then {
        n.curve = scene.EaseOut
        n.duration = if rail.revealing then 100 else u32 rail.SLIDE
      }
      if remove then assert store.delete 0 id else assert store.put 0 n bytes 0 (host.cellcheck 0 n) == scene.NoReason
    }
    for i in 0..ui.nstates { assert store.state 0 ui.stateouts[i] == scene.NoReason }
    for i in 0..ui.ndrawn {
      let why = store.list 0 ui.drawns[i].id (ui.drawnbytes i) 0 ui.drawns[i].len
      if why == scene.BadFull then ui.listfull () else assert why == scene.NoReason
    }
    if let old = previous then {
      let kept = if let fresh = c.image then scene.samename old fresh else false
      if !kept then host.release c.peers 0 old
    }
    host.embeds c.peers
    routes ()
    host.clients[0].heard = false
    if zoomed || ui.records != 0 || ui.nstates != 0 || ui.ndrawn != 0 || ui.assets.len != 0 then {
      host.clients[0].presented = true
      host.dirty = true
    } else {
      let shown = host.snapshots[host.visible].frame.id
      host.tell c.peers 0 (encode scene.Frame { kind = scene.MsgFrame, frame = u64 shown, shown = lastshown, period = host.mode.period }) "the unchanged local frame"
    }
  } else if cmd.kind == scene.MsgCaret then host.reportcaret 0 cmd.caret else if cmd.kind == scene.MsgKeys then givekeys cmd.cell else if cmd.kind == scene.MsgInfo then {
    let i = host.info 0
    host.clients[0].told = i
    host.tell c.peers 0 (encode i) "the local window size"
  } else panic "desktop: invalid local scene command"
  updatecaret c
}
