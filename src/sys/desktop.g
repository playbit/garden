-- The display owner selects input targets from the shown snapshot and drives presentation.

fn run = {
  let out, boot = endpoint std.scene.host.Boot
  let _, unused = channel std.scene.Msg
  drive boot out None unused
}

type Local = rec replies wchan std.scene.Msg, icons std.ui.Asset, color std.ui.Asset

fn drive boot rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, local opt Local, commands rchan std.scene.Msg = {
  use std.scene.host std.scene
  var first = try recv boot
  if first.kind != u32 BootDisplay then host.fail "the first boot message is not the Display: run with compositor=<this cell>"
  stay = first.flags & BOOT_DISPLAY_STAY != 0
  let fwdtx, fwdrx = channel host.Fwd
  if let d = first.display then {
    var caps = Caps { display = d, boot = boot, ready = ready, shown = std.display.frames host.Shown, records = std.input.events InputRecord, fwd = fwdrx, peers = host.PeerCaps { fwdtx = fwdtx }, commands = commands }
    if first.flags & BOOT_DISPLAY_GPU == 0 then host.fail "no GPU's cell on the line, and the compositor draws with it: run with gpu=<its cell> and _build/apps/gpu.bin"
    if let grants = local then {
      var ui = grants
      host.home = 0
      host.seen = 1
      host.clients[0] = host.Client { used = true, cell = first.cell, gen = 1 }
      scene.store.stamps[0] = scene.store.Stamp { cell = first.cell, gen = 1 }
      scene.store.make 0
      caps.peers.txs[0] = Some (clone ui.replies)
      install caps.peers ui.icons
      install caps.peers ui.color
    }
    var second = try recv caps.boot
    while second.kind != u32 BootGpuCell {
      bootmsg caps second false
      second = try recv caps.boot
    }
    if let tx = second.gpusend then {
      if let rx = second.gpurecv then std.wgpu.runsurfaceon tx rx { g s =>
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
-- start it was presented: a cell's counter starts when sv makes its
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
    let owed = window && treeheld && captured != host.snapshots[host.visible].frame.id && fits ()
    if window && (inflight || host.dirty && (!ready || waits ()) || owed) then std.wgpu.asktick g
    let slept = g.window.asleep
    waitgpu c g
    turn c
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
    var draw = !window && host.dirty && !inflight
    if window then {
      if let t = std.wgpu.ticked g then {
        tickheard = cpuTicks ()
        quiet = if host.dirty || inflight then 0 else quiet + 1
        for k in 0..host.CLIENTS { host.clients[k].heard = false }
        if inflight then onframe c host.Shown { u64 store.composited, u64 (monotime ()), host.mode.period }
        ready = t.drawable
        if u64 quiet * host.mode.period >= REST then rest = true
      }
      draw = host.dirty && ready && !inflight && !g.window.asleep && !waits ()
    }
    let visible = ref host.snapshots[host.visible]
    let capturing = window && treeheld && rest && !draw && captured != visible.frame.id && int (std.paint.sdr.pitchof visible.w) * int visible.h <= PICTURE_MAX && (g.window.asleep || !inflight && !host.dirty)
    if draw || capturing then {
      let k = store.composited % BUFFERS
      let offscreenpicture = !window && treeheld && fits ()
      if capturing then beginpicture c visible.w visible.h else if offscreenpicture then beginpicture c host.mode.w host.mode.h
      var t0 = cpuTicks ()
      if draw then {
        store.sync g c.peers.res c.fonts ((store.composited + 1) % 2)
        let scale = f32 halves / 2
        let ux = f32 pixelw / f32 displayw / scale
        let uy = f32 pixelh / f32 displayh / scale
        host.compose (store.composited + 1) (if window then windowtick g.lasttick.count else displaytick ()) (f32 rawx * ux) (f32 rawy * uy) cursorshown scale ux uy treeheld
        if treeheld then {
          let next = (store.composited + 1) % 2
          headers[next] = routingheader host.snapshots[next]
        }
      }
      let snap = if capturing then host.visible else (store.composited + 1) % 2
      let passes = if offscreenpicture && halves != 2 then 2 else 1
      for pass in 0..passes {
        let picture = capturing || pass == 1
        let target = if picture then gpu.PictureTarget else if window then gpu.SurfaceTarget else gpu.DisplayTarget
        if picture then gpu.maketarget g target host.snapshots[snap].w host.snapshots[snap].h
        gpu.frame g c.fonts host.snapshots[snap] target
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
          if store.composited == 1 then { let _ = send c.ready host.Boot { } }
          ready = false
          composite c t0 t1
          if window && store.composited == 1 then print "compositor: frame 1 presented " (host.us t1) " us after the cell's start\n"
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
    if host.seen != 0 && host.live () == 0 && !stay && (!host.dirty && !inflight || window && g.window.asleep) then {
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

-- A KEYS of the home's (cell/scene.h): the keys to the client of cell
-- from now on, as a press on its root would give them, or back to the
-- home; to a client that is not there yet when it comes (keysto), unless a
-- press gave them elsewhere first.
fn givekeys cell u32 = {
  use std.scene.host
  if treeheld then host.dirty = true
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

-- The next event, waited for, the gpu cell's notes among them and first,
-- so that a tick is not kept waiting by whatever else comes.
fn waitgpu c ref Caps, g ref std.wgpu.Gpu = select {
  recv g.rx n => std.wgpu.heard g n
  recv c.shown f => onframe c f
  recv c.commands m => localcommand c m
  recv c.records r => oninput c r
  recv c.boot b => {
    var m = b
    bootmsg c m true
  }
  recv c.fwd w => {
    var x = w
    clientmsg c x
  }
}

-- Every event that is there, taken, the forwarders let run first, until
-- a turn brings no message of init's or a client's. What an event ended
-- of the surfaces is told before the next is taken, so that a program
-- hears an end before what the next input sends it (cell/scene.h,
-- "Surfaces"), and here alone, since what sends is compiled into each
-- place that tells; an end that did not go is tried again once a turn.
-- What an event made of a field that its program is to hear is told
-- the same way (std.scene.host.tellfields).
fn turn c ref Caps = {
  var more = true
  var told = false
  while more {
    yield ()
    more = false
    var any = true
    while any {
      use std.scene.field std.scene.host
      let keys = keyscene ()
      if keys != field.keyscene then {
        field.keyscene = keys
        field.owed = true
        host.dirty = true
      }
      if !told || std.scene.store.endings != host.toldendings then host.tellends c.peers
      if field.owed then refocus ()
      if field.owed || !told && host.fieldskept then host.tellfields c.peers
      told = true
      select {
        recv c.shown f => onframe c f
        recv c.commands m => localcommand c m
        recv c.records r => oninput c r
        recv c.boot b => {
          var m = b
          bootmsg c m true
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

const BOOT_DISPLAY_STAY u32 = 1
const BOOT_DISPLAY_GPU u32 = 2
const BUTTON_RIGHT u32 = 3

type Caps = rec
  fonts std.paint.emoji.Fonts,
  peers std.scene.host.PeerCaps,
  input opt cap Input,
  tree opt std.paint.Mapped,
  display cap Display,
  boot rchan std.scene.host.Boot,
  heldboot opt rchan std.scene.host.Boot,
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
global pointerx f32 = 0
global pointery f32 = 0

-- The pointer as sv last said it, in the Display's pixels: pointerx and
-- pointery are it in units, anew when the scale changes.
global rawx int = 0

global rawy int = 0

-- The keys of the scale's that are down: a bit for = and one for -, so
-- that their release goes to no client either.
global scaledown u32 = 0

global buttonsheld u32 = 0

-- The buttons whose press the grab was told of, a bit a button: the
-- release of one goes to the grab only then, and a new grab begins with
-- none. A press that fell on nothing, that ended a chain and went to
-- nobody, or whose grab went with its client, is released to nobody,
-- whatever a second button took hold of meanwhile.
global buttonstold u32 = 0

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
-- At capacity a GONE may still be draining its last messages. Finish that
-- handoff before admitting the next CLIENT, in init's boot-channel order.
fn bootmsg c ref Caps, m ref std.scene.host.Boot, running bool = {
  use std.scene.host
  if m.kind == u32 BootInput then {
    if let i = m.input then c.input = Some i else host.fail "the Input"
    return
  }
  if m.kind == u32 BootTree then {
    if let t = m.memory then {
      if let v = map t then {
        if v.len >= TREE_SIZE then {
          c.tree = Some std.paint.Mapped { mem = t, bytes = v }
          treeheld = true
          host.dirty = true
          return
        }
      }
    }
    host.fail "the tree object"
  }
  host.attach c.peers m
  routes ()
  if running && host.live () == host.CLIENTS then {
    for k in 0..host.CLIENTS {
      if host.clients[k].leaving && !host.clients[k].gone then {
        let _, closed = channel host.Boot
        c.heldboot = Some (clone c.boot)
        c.boot = closed
        break
      }
    }
  }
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
  use std.scene.host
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
-- One whose type is not struct scene_msg_client the runtime drops and
-- counts before it is a value (docs/lang.md 3).
fn clientmsg c ref Caps, w ref std.scene.host.Fwd = {
  use std.scene.host
  host.receive c.peers w
  if w.end && host.live () < host.CLIENTS then { if let boot = c.heldboot then c.boot = boot }
  routes ()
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

-- The cursor: an arrow of 11 x 19, '#' black, '.' white, drawn last over
-- every tile at the pointer, so that a scripted frame has it too.
const CURSOR str = "#          ##         #.#        #..#       #...#      #....#     #.....#    #......#   #.......#  #........# #.....######..#..#    #.# #..#   ##  #..#   #    #..#       #..#        ##                                "

-- The wheel over a scroll group that scrolls along its axis: moved by
-- delta units, clamped so that the content's far edge never passes the
-- clip's, and its client told when it moved. What it cannot take goes
-- nowhere: a group at its end moves no other. Its bars show in place of
-- any other group's, but not while the pointer is on a bar of that one or
-- a button holds one: the band is over what the wheel scrolls there, and
-- a drag goes on wherever the pointer is. A group with no bar, a thin
-- row, takes no other's place: the bars that show stay.
fn wheel h std.scene.host.Hit, axis u32, delta f32 = {
  use std.scene.store std.scene std.scene.host
  let i = host.scrollnode h
  if i < 0 then return
  let cur = store.nodes[i].cur[if axis == 0 then store.SY else store.SX]
  let clip = if axis == 0 then store.nodes[i].n.h else store.nodes[i].n.w
  let content = if axis == 0 then store.nodes[i].n.contenth else store.nodes[i].n.contentw
  let got = std.paint.low (std.paint.high (cur + delta) (clip - content)) 0
  if got == cur then return
  scrolled h i (int axis) got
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

-- ---- Scrollbars (cell/scene.h, "Scrollbars") ----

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
  use std.scene.host
  let i = host.scrollnode grab
  if i < 0 then return
  let axis = grab.bar - 1
  let r = std.scene.store.rail i axis true host.snapshots[host.visible].frame.scale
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

-- ---- Surfaces (cell/scene.h, "Surfaces") ----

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

const KEY_ESC u32 = 1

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

-- ---- Fields (cell/scene.h, "Fields") ----

-- The field of hit h, when the hit is of one that is there still: its
-- entry, or -1.
fn fieldof h std.scene.host.Hit -> int = if h.slot >= 0 && h.field && std.scene.host.hitnode h >= 0 then std.scene.field.of h.slot h.node else -1

-- The scene whose chosen field has the keys: the focus's, while its
-- client is on screen. Said to the fields before the programs are told
-- of them (turn).
fn keyscene -> int = if std.scene.host.onscreen std.scene.host.snapshots[std.scene.host.visible] focus.slot then focus.slot else -1

-- A press on a field chooses it; one on any other node leaves its
-- client's chosen field as it was, since the client says when none has
-- the keys (FieldBlur). The left button on a field is the field's: a caret
-- where it came, the word at the second press in a row and all at the
-- third, a press counting with the one before it when it comes within
-- CLICK_NS of it and CLICK_SLOP pixels on each axis.
fn fieldpress r InputRecord = {
  use std.scene.field std.scene
  let k = grab.slot
  let had = field.chosen[k] - 1
  let e = fieldof grab
  if e >= 0 && had != e then {
    if had >= 0 then field.blur had
    field.chosen[k] = e + 1
    field.owed = true
    scene.host.dirty = true
  }
  if e < 0 || r.code != scene.BUTTON_LEFT then return
  let near = rawx - clickx <= CLICK_SLOP && clickx - rawx <= CLICK_SLOP && rawy - clicky <= CLICK_SLOP && clicky - rawy <= CLICK_SLOP
  clicks = if clicked == e && near && r.time - clickat < CLICK_NS then clicks + 1 else 1
  clicked = e
  clickat = r.time
  clickx = rawx
  clicky = rawy
  fielddrag = true
  field.press e (int (localx grab * 64)) (int (localy grab)) clicks (modifiers & scene.MOD_SHIFT != 0)
  scene.host.dirty = true
}

const CLICK_NS u64 = 500000000
const CLICK_SLOP int = 5

global clicks int = 0
global clicked int = -1
global clickat u64 = 0
global clickx int = 0
global clicky int = 0

-- Whether the left button holds a field: the pointer's moves select.
global fielddrag bool = false

-- What the wheel moved a field by and its rows have not: they move by
-- whole units.
global fieldwheel f32 = 0

-- The field each key that is down went to, by its code: which field
-- it is of all that were made (std.scene.field.Field, born), 0 for a
-- key no field took. The key is that field's until it is up: its
-- repeats are applied while the field still has the keys and go
-- nowhere once it has not, so that a key held across a Tab, a press
-- elsewhere, another program's taking the keys or the field's end
-- types nothing into what has them next, a field made where the old
-- one was neither. A Tab's own repeats are the field's it moved the
-- keys to, and move them on.
global keyfield arr 768 u32 = arr 768 u32

-- The node a key message names: the chosen field of the client that
-- has the keys, or with none what a press gave them to.
fn keynode -> u32 = {
  let e = std.scene.field.chosen[focus.slot] - 1
  if e >= 0 then std.scene.field.fields[e].node else focus.node
}

-- The pointer moved while the left button holds a field: its selection
-- follows.
fn fielddragged = {
  if !fielddrag then return
  let e = fieldof grab
  if e >= 0 then std.scene.field.drag e (int (localx grab * 64)) (int (localy grab))
}

-- The left button is up: no bar and no field is held by it.
fn fieldreleased = {
  barheld = false
  if fielddrag then std.scene.field.release ()
  fielddrag = false
}

-- True when the wheel, moved by delta units along axis, was over a
-- field, hit h: the rows of a field of more lines than it shows move,
-- and its program hears nothing of the wheel. A field whose rows the
-- wheel would move is asked before a group that scrolls around it
-- (input), and such a group has the wheel once the field is at its
-- rows' end.
fn fieldwheeled h std.scene.host.Hit, axis u32, delta f32 -> bool = {
  let e = fieldof h
  if e < 0 then return false
  if axis != 0 then return true
  fieldwheel = fieldwheel - delta
  let whole = int fieldwheel
  fieldwheel = fieldwheel - f32 whole
  if std.scene.field.wheel e whole then std.scene.host.dirty = true
  true
}

-- True when key record r is the field's that has the keys, the chosen
-- field of the client that has them: the field applies it, and its
-- program hears nothing of it, nor of its repeats and its release,
-- whatever has the keys by then: a repeat is applied while that field
-- has the keys still, and dropped once another has them or none
-- (keyfield). A key the field does not take at its press
-- (std.scene.field.key) goes on to the program with its repeats and its
-- release, a paste's with its ticket. Tab moves the keys to the
-- client's next field in view that a press could reach, Shift-Tab to
-- the one before, and is the program's when there is no other
-- (std.scene.field.tab, std.scene.store.covered). A submit, a copy and
-- a cut begin the text's telling, at the press alone: a held key does
-- none again.
fn fieldkey r InputRecord -> bool = {
  use std.scene.field std.scene std.scene.host
  if r.code >= 768 then return false
  let code = int r.code
  let e = field.chosen[focus.slot] - 1
  let owner = keyfield[code]
  if r.value != 1 && owner == 0 then return false
  if r.value == 0 || r.value == 2 && (e < 0 || owner != field.fields[e].born) then {
    if r.value == 0 then keyfield[code] = 0
    return true
  }
  keyfield[code] = 0
  if e < 0 then return false
  let back = modifiers & scene.MOD_SHIFT != 0
  var to = -1
  if r.code == field.KEY_TAB && modifiers & (0xFFFFFFFF ^ scene.MOD_SHIFT) == 0 then {
    host.uncover focus.slot
    to = field.tab e back
  }
  var did = field.CHANGED
  if to >= 0 then {
    field.blur e
    field.chosen[focus.slot] = to + 1
    field.owed = true
  } else did = field.key e r.code modifiers r.time
  if r.value == 1 && (did == field.PASS || did == field.PASTE) then return false
  keyfield[code] = field.fields[if to >= 0 then to else e].born
  if r.value == 1 && (did == field.SUBMIT || did == field.COPY || did == field.CUT) then {
    let what = if did == field.SUBMIT then scene.TEXT_SUBMIT else if did == field.COPY then scene.TEXT_COPY else scene.TEXT_CUT
    let _ = host.take focus.slot e what r.time
  }
  if did == field.CHANGED || r.value == 1 && did != field.QUIET then {
    host.dirty = true
    if inputdirtyns == 0 then inputdirtyns = r.time
  }
  true
}

fn repoint c ref Caps, h std.scene.host.Hit, time u64, motion bool = {
  let changed = !samehit h target
  if changed then {
    if told then pointer c target std.scene.PointerLeave 0 0 time
    target = h
    told = target.slot >= 0 && !target.quiet && target.bar == 0
    if told then pointer c target std.scene.PointerEnter 0 0 time
  } else target = h
  if (motion || changed) && told then pointer c target std.scene.PointerMove 0 0 time
  restate ()
  rebar ()
}

-- Whether the target's client was told the pointer came onto it: one
-- that is quiet when the pointer comes (cell/scene.h, SCENE_NODE_QUIET)
-- is not, and then hears nothing of the pointer's moves or its going
-- either, whatever it says by then. One that was told hears of both.
global told bool = false

-- The nodes the scene last showed as hovered and as pressed (cell/scene.h,
-- "States"): the pointer's target, and the grab.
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

-- Each scene is told which field of its has the keys, none for a scene
-- whose client has them not (std.scene.store.keyed): what has a look
-- for focus goes to it, and no client hears of it.
fn refocus = {
  for k in 0..std.scene.host.CLIENTS {
    use std.scene.field
    let e = if field.keyscene == k then field.chosen[k] - 1 else -1
    if std.scene.store.keyed k (if e >= 0 then field.fields[e].node else 0) then std.scene.host.dirty = true
  }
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

-- The pointer in units of the frame on screen: sv says it in the
-- Display's pixels, and a frame says how many of its units one is.
fn mapinput = {
  let f = ref std.scene.host.snapshots[std.scene.host.visible]
  pointerx = f32 rawx * f.frame.ux
  pointery = f32 rawy * f.frame.uy
}

fn localx h std.scene.host.Hit -> f32 = f32 rawx * h.ux - h.ox
fn localy h std.scene.host.Hit -> f32 = f32 rawy * h.uy - h.oy

fn pointer c ref Caps, h std.scene.host.Hit, what std.scene.PointerAction, button u32, value f32, time u64 = {
  if h.slot < 0 || h.bar != 0 || h.field then return
  tellinput c h.slot (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = h.node, button = button, x = localx h, y = localy h, value = value, buttons = buttonsheld, time = time })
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
  input c r
  scrolltell c
}

-- oninput's record, but for telling a client of a scroll.
fn input c ref Caps, r InputRecord = {
  use std.scene.host std.scene
  lastinput = r.time
  inputrecords = inputrecords + 1
  if !cursorshown || rawx != int r.x || rawy != int r.y then host.dirty = true
  cursorshown = true
  rawx = int r.x
  rawy = int r.y
  mapinput ()
  if r.kind == Move then {
    host.dirty = true
    if inputdirtyns == 0 then inputdirtyns = r.time
    if barheld then bardrag ()
    fielddragged ()
    repoint c (pointerhit ()) r.time true
    return
  }
  if r.kind == Button then {
    if treeheld then host.dirty = true
    if r.code < scene.BUTTON_LEFT || r.code > BUTTON_RIGHT then host.fail "a button that is not one"
    if r.value != 0 then {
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
      if grab.slot >= 0 && grab.bar == 0 then {
        focus = grab
        grantafter = -1
        keyswanted = false
        fieldpress r
      }
      if free && grab.bar != 0 && r.code == scene.BUTTON_LEFT then {
        barheld = true
        barpress ()
      }
      if grab.slot >= 0 then buttonstold = buttonstold | u32 1 << r.code
      pointer c grab scene.PointerDown r.code 0 r.time
      restate ()
      rebar ()
    } else {
      buttonsheld = buttonsheld & (0xFFFFFFFF ^ u32 1 << r.code)
      if r.code == scene.BUTTON_LEFT then fieldreleased ()
      if buttonstold & u32 1 << r.code != 0 then pointer c grab scene.PointerUp r.code 0 r.time
      buttonstold = buttonstold & (0xFFFFFFFF ^ u32 1 << r.code)
      if buttonsheld == 0 then {
        grab = host.Hit { slot = -1 }
        repoint c (pointerhit ()) r.time false
      } else rebar ()
    }
    return
  }
  if r.kind == Wheel then {
    if r.code > 1 then host.fail "a wheel of no axis"
    let moved = wheelunits r.value
    if moved == 0 then return
    let h = if grab.slot >= 0 then grab else chained (host.pick pointerx pointery (-1))
    let over = fieldof h
    if r.code == 0 && over >= 0 && scene.field.wheels over (moved < 0) then {
      let _ = fieldwheeled h r.code moved
      if host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    let sc = chained (host.pick pointerx pointery (int r.code))
    if sc.slot >= 0 then {
      wheel sc r.code moved
      if host.dirty && inputdirtyns == 0 then inputdirtyns = r.time
      return
    }
    if fieldwheeled h r.code moved then return
    pointer c h scene.PointerWheel r.code moved r.time
    return
  }
  if r.kind == Key then {
    let before = modifiers
    modifier r.code (r.value != 0)
    if treeheld && modifiers != before then host.dirty = true
    if scalekey c r then return
    if chainkey r then {
      if r.value == 1 && r.code == KEY_ESC then endchain ()
      return
    }
    if !host.onscreen host.snapshots[host.visible] focus.slot then return
    if fieldkey r then return
    let action = if r.value == 0 then scene.KeyUp else if r.value == 1 then scene.KeyDown else scene.KeyRepeat
    tellinput c focus.slot (encode scene.Key { kind = scene.MsgKey, node = keynode (), code = r.code, value = action, modifiers = modifiers, gesture = r.gesture, time = r.time })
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
-- counter, a register, then tells the time since without a call to sv.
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
fn onframe c ref Caps, f std.scene.host.Shown = {
  use std.scene.host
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
  host.visible = std.scene.store.composited % 2
  let displayed = ref host.snapshots[host.visible]
  hiddenroutes previous displayed
  mapinput ()
  if cursorshown then {
    let before = target
    if grab.slot >= 0 then grab = host.relocate displayed grab
    let h = pointerhit ()
    if target.slot >= 0 && !samehit target h then target = host.relocate displayed target
    repoint c h lastinput (localx before != localx h || localy before != localy h)
  }
  if let t = c.tree then {
    treewrite t.bytes displayed
    c.tree = Some t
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
  host.dirty = store.stillmoving != 0
  let took = host.us (t1 - t0)
  framecompositens = (t1 - t0) * 1000000000 / cpuHz ()
  add compositeus took
  if store.composited <= REPORTED then print "compositor: frame " store.composited " composited in " took " us\n"
}

-- Invalidate the old frame before changing dimensions. The nonzero width
-- tells the gateway to wait for HDR even before the first SDR present.
fn beginpicture c ref Caps, w u32, h u32 = {
  if let t = c.tree then {
    store t.bytes PICTURE (u64 0)
    store t.bytes PICTURE Picture { w = w, h = h, pitch = std.paint.sdr.pitchof w }
    c.tree = Some t
  }
}

-- Publish the frame number after every row of that frame is in the tree.
fn takepicture c ref Caps, g ref std.wgpu.Gpu, kind gpu.TargetKind, id int = {
  if let t = c.tree then {
    let target = gpu.targets[int (u32 kind)]
    if !std.paint.sdr.capture g target t.bytes[PICTURE_ROWS..PICTURE_ROWS + int target.pitch * int target.h] then std.scene.host.fail "the frame was not read back"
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
fn fits -> bool = int (std.paint.sdr.pitchof std.scene.host.mode.w) * int std.scene.host.mode.h <= PICTURE_MAX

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
  use std.scene.host
  let none = host.Hit { slot = -1 }
  let keys = if host.onscreen f focus.slot then focus else none
  let held = if host.onscreen f grab.slot then grab else none
  let under = if f.cursor then host.pickframe f f.px f.py (-1) else none
  let over = if held.slot >= 0 then held else if host.chainin f && !under.above then none else under
  host.TreeHeader { w = f.w, h = f.h, tiles = f.tiles, clients = f.clients, pointerx = f.px, pointery = f.py, cursorshown = (if f.cursor then 1 else 0), buttons = buttonsheld, modifiers = modifiers, undercell = host.cellof over, undernode = over.node, focuscell = host.cellof keys, focusnode = (if keys.slot >= 0 then keynode () else 0), grabcell = host.cellof held, grabnode = held.node }
}

-- The scene into the tree object (cell/scene.h, the tree): the frame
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
  for i in 0..count { store v (128 + i * 504) f.frame.rows[i].tree }
  store v (128 + count * 504) (u64 f.frame.id)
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

fn install peers ref std.scene.host.PeerCaps, asset ref std.ui.Asset = {
  let a = asset.desc
  let r = std.scene.store.Resource { kind = u32 a.kind, w = a.w, h = a.h, cellw = a.cellw, cellh = a.cellh, first = a.first, count = a.count, format = a.format, size = a.size, hash = a.hash }
  let object = clone asset.object
  let bytes = try map object
  std.scene.host.hold peers 0 r std.paint.Mapped { object, bytes }
}

-- Local commands originate from Home's own UI coroutine.
fn localcommand c ref Caps, m std.scene.Msg = {
  use std.scene.host std.scene
  let cmd = try decode scene.Up m
  if cmd.kind == scene.MsgPresent then {
    use std.ui std.scene.store
    ui.changes { remove id n bytes =>
      if remove then assert store.delete 0 id else assert store.put 0 n bytes 0 (host.cellcheck 0 n) == scene.NoReason
    }
    for i in 0..ui.nstates { assert store.state 0 ui.stateouts[i] == scene.NoReason }
    for i in 0..ui.nfieldouts {
      let d = ui.fieldout i
      if d.id != 0 then assert host.fielddone 0 d ui.fieldbytes[ui.fieldoffs[i]..ui.fieldoffs[i] + int d.size] == scene.NoReason
    }
    ui.fieldssent ()
    host.embeds c.peers
    routes ()
    host.clients[0].presented = true
    host.clients[0].heard = false
    host.dirty = true
  } else if cmd.kind == scene.MsgKeys then givekeys cmd.cell else if cmd.kind == scene.MsgInfo then {
    let i = host.info 0
    host.clients[0].told = i
    host.tell c.peers 0 (encode i) "the local window size"
  } else panic "desktop: invalid local scene command"
}
